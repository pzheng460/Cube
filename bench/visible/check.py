#!/usr/bin/env python3
"""Audit raw visible-window trials without launching either application.

    python3 -B bench/visible/check.py [build-visible/results | FILE.json.gz ...]

INVALID means unusable evidence or disagreement with report.summary (exit 1).
MISSING lists unmatched echo IDs (exit 2). MISS is a performance result only.
The Metal clock records presentation events, not a physical pixel measurement.
"""
import argparse
from collections import defaultdict
import gzip
import json
import math
from pathlib import Path
import re
import sys

sys.dont_write_bytecode = True
if __package__:
    from .report import summary
else:
    from report import summary

MS = 1_000_000
SECOND = 1000 * MS
SSH = {"ssh", "ssh5", "ssh-tmux"}
KEYS = SSH | {"mixed", "typing"}
STREAM = {"mixed", "scroll", "long"}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def strictly_increasing(values):
    return all(a < b for a, b in zip(values, values[1:]))


def p95(values):
    return sorted(values)[(95 * len(values) - 1) // 100]


def stats(values):
    if not values:
        return []
    s = sorted(values)
    mid = (s[(len(s)-1)//2] + s[len(s)//2]) / 2
    return [round(v, 3) for v in (mid, p95(values), s[-1])]


def visibility(row, begin, end):
    records = row["visibility"]
    stamps = [v["ts_ns"] for v in records]
    require(strictly_increasing(stamps) and row["begin"] <= stamps[0] < stamps[-1] <= row["end"],
            "window clock/order")
    settled, = [v for v in records if v["reason"] == "settled"]
    close = next((v["ts_ns"] for v in records if v["reason"] == "close"), row["end"])
    first = settled["ts_ns"]
    require(first < close and (not begin or first <= begin <= end <= close), "work outside settled window")
    # place.m's 1s timer is independent of occlusion notifications. A notification
    # must not mask a missing sample. Allow 0.5s jitter including the final gap.
    ticks = [first]
    for v in records:
        if not first <= v["ts_ns"] < close:
            continue
        if v["reason"] == "sample":
            ticks.append(v["ts_ns"])
        require(all(v[k] == 1 for k in ("builtin", "visible", "contained", "onscreen", "uncovered", "alpha"))
                and all(v[k] == 0 for k in ("overlaps", "active", "key", "mouse"))
                and v["refresh"] == 120, "covered, active or wrong display at " + str(v["ts_ns"]))
        require(all(v[k] == settled[k] for k in ("pid", "window", "frame", "screen", "scale", "level")),
                "window identity/geometry changed")
        x, y, w, h = v["frame"]
        a, b, width, height = v["screen"]
        require(a <= x < x+w <= a+width and b <= y < y+h <= b+height and v["scale"] > 0,
                "window outside screen")
    ticks.append(close)
    gap = max(b-a for a, b in zip(ticks, ticks[1:]))
    require(gap <= 1500*MS, f"visibility gap {gap/SECOND:.2f}s")
    return len(ticks)-2, gap


def ssh(row):
    if row["task"] not in SSH:
        require("ssh" not in row, "unexpected SSH trace")
        return ""
    handshake, status = row["ssh"]
    fields = dict(token.split("=", 1) for token in handshake.split())
    expected = dict(host="127.0.0.1", transport="tcp", auth="ed25519", user="test", pty="108x32",
                    tmux="1" if row["task"] == "ssh-tmux" else "0",
                    interval_ms="5" if row["task"] == "ssh5" else "default")
    require(status == "exit=0" and 0 < int(fields["port"]) < 65536
            and len(fields) == len(handshake.split())
            and all(fields.get(k) == v for k, v in expected.items()), "wrong SSH transport, interval, tmux or exit")
    require(fields["kex"].lower() not in ("", "none", "null", "(null)"), "missing SSH key exchange")
    for k in ("cipher_in", "cipher_out"):
        require(re.fullmatch(r"chacha20-poly1305@openssh\.com|aes(128|192|256)-(ctr|gcm@openssh\.com)",
                             fields[k]), "unverified SSH cipher " + fields[k])
    return "/".join(sorted({fields["cipher_in"], fields["cipher_out"]}))


def theme(row, events, alac):
    mode = row["name"].split("-")[-1]
    config = row["theme"]
    if alac:
        require(mode in ("solid", "glass") and config == (Path(__file__).parent / "alac" /
                (mode + ".toml")).read_text(), "Alacritty configuration mismatch")
        return
    # Glass uses a translucent window. Photo retains an opaque window but
    # requires a transparent Metal layer over the same cached image both times.
    tint, blur, opaque, backdrop = {
        "solid": (100, 0, (1, 1), (0, 0, 0, 0)),
        "glass": (70, 24, (0, 0), (1, 1, 0, 0)),
        "photo": (74, 0, (0, 1), (1, 0, 1, 1)),
    }[mode]
    require(config == dict(mode=mode, tint=tint, blur=blur), "Cube theme mismatch")
    if row["task"] in KEYS or events["surface"] or events["backdrop"]:
        require(events["surface"] == [(108, 32, *opaque)], "wrong surface opacity/grid")
        require(events["backdrop"] == [(phase, *backdrop, 0) for phase in (0, 1)],
                "missing or mismatched backdrop")


def read_frames(row, events, alac, end):
    if alac:
        frames = events["frame"]
        require(len(frames) == len(events["after"]) and all(t <= u and m == n
                for (t, m), (u, n) in zip(frames, events["after"])), "incomplete swap pairs")
        return [(m, t, 0) for t, m in frames], 0
    submits = events["submit"]
    present = dict(events["present"])
    gpu = {i: (d, t) for i, d, t in events["gpu"]}
    ids = set(range(1, len(submits)+1))
    require([s[0] for s in submits] == sorted(ids), "submit sequence")
    frames = []
    missing = set()
    for callbacks, kind in ((present, "present"), (gpu, "gpu")):
        require(len(callbacks) == len(events[kind]) and callbacks.keys() <= ids, kind + " duplicate/orphan")
        lost = ids - callbacks.keys()
        # AppKit may close after the final cursor reset, before its callback.
        require(lost == set(range(len(callbacks)+1, len(ids)+1)) and len(lost) <= 3
                and all(submits[i-1][2] > end for i in lost), kind + " callback gap inside workload")
        missing.update(lost)
    for i, mark, ts, cpu in submits:
        pt = present.get(i, 0)
        require(cpu > 0 and (pt == 0 or ts <= pt <= row["end"]), "invalid Metal presentation clock")
        if i in gpu:
            duration, finish = gpu[i]
            require(0 < duration <= finish and ts <= finish <= row["end"] and (not pt or finish <= pt),
                    f"invalid GPU timing #{i}")
        frames.append((mark, ts, pt))
    return frames, len(missing)


def audit(row):
    task, pty = row["task"], row["pty"]
    alac = row["name"].startswith("alac-")
    require(task in KEYS | STREAM | {"throughput"} and row["version"] == 1 and "error" not in pty,
            "unknown task/schema or child error")
    require(row["name"] in ("solid", "photo", "glass", "alac-solid", "alac-glass"), "unknown terminal/theme")
    require(re.fullmatch("[0-9a-f]{64}", row["sha256"]), "missing executable digest")
    if alac and ("binary" in row or "placement" in row):
        require(all(re.fullmatch("[0-9a-f]{64}", row[k]) for k in ("binary", "placement")),
                "incomplete Alacritty probe identity")
    events = defaultdict(list)
    for line in row["trace"]:
        name, *fields = line.split(",")
        events[name].append(tuple(map(int, fields)))
    cipher = ssh(row)
    theme(row, events, alac)
    keys = [(i, t) for t, i in events["key"]] if alac else events["key"]
    arrivals = pty.get("arrivals", [])
    grid = [pty["cols"], pty["rows"]] if task == "throughput" else pty["grid"]
    require(grid == [108, 32], "wrong PTY grid")
    count = 80 if task in KEYS else 0
    require([i for i, t in keys] == list(range(1, count+1)) and len(arrivals) == count,
            f"expected {count} keys and arrivals, got {len(keys)}/{len(arrivals)}")
    require(strictly_increasing([t for i, t in keys]) and strictly_increasing(arrivals)
            and all(t <= rx for (_, t), rx in zip(keys, arrivals)), "key/arrival clock or ordering")
    if task in ("typing", "mixed"):
        require(pty.get("record_bytes") == 96, "busy log writes must end on whole records")
        start, stop, volume = pty["background"]
        require((volume * 2**20) % 96 == 0, "partial background record")
        require(arrivals[39] <= start < arrivals[40] <= arrivals[-1] <= stop and volume > 0,
                "missing background load during busy typing")
    phases = [k for k in ("fixed", "saturation") if k in pty]
    require(("fixed" in phases if task in STREAM else not phases), "missing or unexpected scroll workload")
    begin = keys[0][1] if keys else pty["fixed"][0] if phases else 0
    end = arrivals[-1] if arrivals else 0
    for phase in phases:
        start, stop, mb = pty[phase]
        require(end < start < stop-350*MS and mb > 0, phase + " timing or volume")
        end = stop
    if task == "long":
        require(pty["fixed"][2] == 720 and pty["saturation"][2] == 1500, "long-test size")
    samples, gap = visibility(row, begin, end)
    if not phases and arrivals:
        end += 200*MS  # Child sleeps 250ms after the final echo.
    if task == "throughput":
        end = row["visibility"][-1]["ts_ns"] - 100*MS
    frames, tail = read_frames(row, events, alac, end)
    require(frames and strictly_increasing([t for _, t, _ in frames])
            and row["begin"] <= frames[0][1] <= frames[-1][1] <= row["end"], "frame sequence or clock")
    if keys:
        require(any(m == 900000 and t <= begin for m, t, _ in frames), "missing typing trigger")
    # Only unique, unambiguous marker transitions count. A log's marker
    # wraps every 32768 lines, so globally deduplicating IDs is incorrect.
    by_time = defaultdict(set)
    for m, ts, pt in frames:
        if pt:
            by_time[pt].add(m)
    streams = {"submit": [(ts, m) for m, ts, pt in frames]}
    if not alac:
        streams["display"] = sorted((pt, next(iter(ms))) for pt, ms in by_time.items() if len(ms) == 1)
    metrics, series = {"visible": True}, {}
    if not alac and task != "throughput":
        metrics["callbacks"] = [len(events[k]) for k in ("submit", "present", "gpu")]
    missing, misses = [], []
    if keys:
        cutoff = pty["fixed"][0] if phases else row["end"]
        received = dict(enumerate(arrivals, 1))
        matches = {"send": received}
        for stage, observations in streams.items():
            first = {}
            for ts, m in observations:
                if m in received and begin <= ts < cutoff:
                    require(ts >= received[m], f"echo {m} before arrival")
                    first.setdefault(m, ts)
            lost = sorted(received.keys() - first.keys())
            if lost:
                missing.append(f"{stage}={lost}")
            if first:
                matches[stage] = first
        if "display" in matches:
            matches["after_rx"] = matches["display"]
        for part in (["idle", "busy"] if task in ("mixed", "typing") else [task]):
            group = keys[:40] if part == "idle" else keys[40:] if part == "busy" else keys
            for stage, stamps in matches.items():
                k = part + "_" + stage
                values = [(stamps[i] - (received[i] if stage == "after_rx" else t))/MS
                          for i, t in group if i in stamps]
                series[k] = values
                metrics[k] = [len(values), *stats(values)]
                if stage == "display" and len(values) == len(group) and p95(values) >= 12:
                    misses.append(f"{part} P95={p95(values):.3f}ms")
    for phase in phases:
        start, stop, mb = pty[phase]
        metrics[phase + "_MiBs"] = round(mb*SECOND/(stop-start), 2)
        lo, hi = start + 250*MS, stop - 100*MS
        for stage, observations in streams.items():
            times, previous = [], None
            for ts, marker in observations:
                if lo <= ts < hi and marker != previous:
                    require(0 <= marker < 32768, "invalid scrolling marker")
                    times.append(ts)
                    previous = marker
            k = phase + "_" + stage
            intervals = [(b-a)/MS for a, b in zip(times, times[1:])]
            fps = len(times)*SECOND/(hi-lo)
            metrics[k] = [round(fps, 2), *stats(intervals), sum(dt > 12.5 for dt in intervals)]
            series[k] = intervals
            if stage == "display" and (not 119 <= fps <= 121 or not intervals or p95(intervals) > 9.1):
                misses.append(f"{phase} {fps:.2f}fps" + (f"/{p95(intervals):.2f}ms" if intervals else ""))
    if task == "throughput":
        require(set(pty["samples"]) == {"ascii", "lines", "color", "utf8", "tui"}, "throughput cases")
        series = dict(pty["samples"], rtt=pty["rtt_us"])
        for k, values in series.items():
            require(len(values) == (240 if k == "rtt" else 4)
                    and all(math.isfinite(x) and x > 0 for x in values), "invalid throughput " + k)
            metrics[k] = stats(values) if k == "rtt" else stats(values)[0]
    actual, raw = summary(row)
    for k, v in metrics.items():
        require(actual.get(k) == v, f"summary {k} expected {v}, got {actual.get(k)}")
    require(series == raw, "summary sample series mismatch")
    return samples, gap, tail, cipher, count, missing, misses


def main():
    cli = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    cli.add_argument("paths", type=Path, nargs="*",
                     default=[Path(__file__).resolve().parents[2] / "build-visible/results"])
    args = cli.parse_args()
    files = []
    for path in args.paths:
        group = sorted(path.glob("*.json.gz")) if path.is_dir() else [path]
        if not group:
            cli.error(f"no measurements in {path}")
        files.extend(group)
    invalid = absent = slow = samples = tail = keys = max_gap = tested = 0
    ciphers = set()
    for path in files:
        try:
            with gzip.open(path, "rt") as source:
                row = json.load(source)
                result = audit(row)
        except (AssertionError, ValueError, TypeError, KeyError, IndexError, OSError, EOFError) as e:
            print(f"INVALID {path.name} {e}")
            invalid += 1
            continue
        n, gap, lost, cipher, count, missing, misses = result
        tested += not row["name"].startswith("alac-") and row["task"] != "throughput"
        samples += n
        max_gap = max(gap, max_gap)
        tail += lost
        keys += count
        if cipher:
            ciphers.add(cipher)
        if missing:
            print("MISSING", path.name, *missing)
            absent += 1
        if misses:
            print("MISS", path.name, ", ".join(misses))
            slow += 1
    print(f"{len(files)} files, invalid={invalid}, missing={absent}, "
          f"performance misses={slow}/{tested} Cube presentation runs")
    print(f"Valid traces with keys={keys}, visibility samples={samples}, max gap={max_gap/SECOND:.3f}s, "
          f"shutdown-only callback gaps={tail}, SSH={','.join(sorted(ciphers)) or 'n/a'}")
    return 1 if invalid else 2 if absent else 0


if __name__ == "__main__":
    sys.exit(main())
