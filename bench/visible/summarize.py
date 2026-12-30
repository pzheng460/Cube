"""Summarize audited visible-window captures without starting a terminal.

python3 -B bench/visible/summarize.py build-visible/results build-visible/before build-visible/summary.json
"""
import argparse
import gzip
import json
import sys
from collections import defaultdict
from pathlib import Path
from statistics import median

sys.dont_write_bytecode = True
if __package__:
    from .check import audit
    from .report import summary
else:
    from check import audit
    from report import summary

ROOT = Path(__file__).resolve().parents[2] / "build-visible"
MS = 1_000_000
NOTES = {
    "latency_ms": "send = key to child, submit = key to submission, display = key to Metal presentation, after_rx = child to Metal presentation. Unavailable measurements are null.",
    "distribution": "Pooled observations, P50 median, P95 nearest rank. Threshold counts use unrounded samples. FPS and MiB/s for scrolling are medians of report.summary run values.",
    "windows": "Echo usage from first key to last child receipt per phase. Scroll usage and intervals exclude first 250 ms and last 100 ms. No deltas or intervals cross runs.",
    "usage": "Terminal process only. CPU is percent of one core. energy_w is the process energy counter delta in nJ per ns, not wall power. Both use summed deltas over summed sampled time. phys_mib is median physical footprint across samples.",
    "gpu_ms": "Metal command duration grouped by submission timestamp in the same phase window. Not GPU utilization or display latency.",
    "throughput": "MiB/s except rtt_us in microseconds.",
}


def dist(values):
    v = sorted(values)
    n = len(v)
    return dict(n=n, p50=round(median(v), 6) if n else None,
                p95=round(v[(95*n-1)//100], 6) if n else None,
                max=round(v[-1], 6) if n else None)


def usage(parts):
    # Each part has a separate clock range. Integrate counters within runs only.
    samples = [p["proc"] for p in parts]
    dt, cpu, energy = (sum(v[-1][i] - v[0][i] for v in samples) for i in (0, 4, 5))
    gpu = None
    if parts[0]["metal"]:
        gpu = dist(d for p in parts for d in p["gpu"])
    return dict(samples=sum(map(len, samples)), elapsed_ns=dt, cpu_ns=cpu, energy_nj=energy,
                cpu_pct=round(100*cpu/dt, 6), energy_w=round(energy/dt, 6),
                phys_mib=round(median(v[1] for group in samples for v in group)/2**20, 6),
                gpu_ms=gpu)


def aggregate(groups):
    result = dict(echo={}, scroll={}, throughput={})
    for (task, key), parts in groups.items():
        def values(name):
            return [x for p in parts for x in p["series"].get(name, [])]

        if task == "throughput":
            result["throughput"] = {k: dist(values(k)) for k in ("ascii","lines","color","utf8","tui")}
            result["throughput"]["rtt_us"] = dist(values("rtt"))
            continue
        row = dict(runs=len(parts), usage=usage(parts))
        if task == "echo":
            result["echo"][key] = row
            row["expected"] = sum(p["expected"] for p in parts)
            for stage in ("send", "submit", "after_rx", "display"):
                if not parts[0]["metal"] and stage in ("display", "after_rx"):
                    row[stage] = None
                    continue
                v = values(key + "_" + stage)
                row[stage] = dict(**dist(v), missing=row["expected"]-len(v), ge12=sum(x>=12 for x in v))
        else:
            result["scroll"].setdefault(task, {})[key] = row
            row["mib_s"] = round(median(p["out"][key+"_MiBs"] for p in parts), 3)
            for stage in ("submit", "display"):
                if not parts[0]["metal"] and stage == "display":
                    row[stage] = None
                    continue
                name = key + "_" + stage
                v = values(name)
                row[stage] = dict(fps=round(median(p["out"][name][0] for p in parts), 3),
                    interval_ms=dict(**dist(v), gt12_5=sum(x>12.5 for x in v), gt16_8=sum(x>16.8 for x in v)))
    return result


def trial(r, path):
    ticks, gap, tail, cipher, count, missing, misses = audit(r)
    out, series = summary(r)
    task, pty = r["task"], r["pty"]
    metal = not r["name"].startswith("alac-")
    events = defaultdict(list)
    for line in r["trace"]:
        tag, *fields = line.split(",")
        events[tag].append(tuple(map(int, fields)))
    run = dict(source=path.name, task=task, round=r["round"], sha256=r["sha256"],
               audit=dict(visibility_samples=ticks, max_gap_ns=gap, shutdown_gaps=tail,
                          cipher=cipher or None, keys=count, missing=missing, misses=misses),
               summary=out, windows_ns={})
    run["window_level"] = next(x["level"] for x in r["visibility"] if x["reason"]=="settled")
    if metal:
        run["present_zero"] = sum(t == 0 for _, t in events["present"])
    else:
        for k in ("binary", "placement"):
            if k in r:
                run[k] = r[k]
    groups = {}
    if task == "throughput":
        run["mib_s_samples"] = pty["samples"]
        groups[task, task] = [dict(series=series)]
    else:
        proc = [tuple(map(int, line.split(","))) for line in r["usage"]]
        if (not proc or any(len(v)!=8 or min(v)<0 for v in proc) or
                any(a[0]>=b[0] or a[4]>b[4] or a[5]>b[5] for a,b in zip(proc, proc[1:]))):
            raise ValueError("missing or invalid usage samples")
        gpu = {i:duration/MS for i,duration,_ in events["gpu"]}

        def phase(group, key, lo, hi, expected=0):
            samples = [v for v in proc if lo <= v[0] < hi]
            if len(samples) < 2:
                raise ValueError(f"{key} has fewer than two process samples")
            durations = [gpu[i] for i,_,ts,_ in events["submit"] if lo <= ts < hi and i in gpu]
            run["windows_ns"][key] = dict(begin=lo, end=hi, first=samples[0][0], last=samples[-1][0])
            groups[group, key] = [dict(metal=metal, out=out, series=series, expected=expected,
                                       proc=samples, gpu=durations)]

        if count:
            keys = [v[1 if metal else 0] for v in events["key"]]
            arrivals = pty["arrivals"]
            if task in ("mixed","typing"):
                phase("echo", "idle", keys[0], arrivals[39], 40)
                phase("echo", "busy", keys[40], arrivals[79], 40)
            else:
                phase("echo", task, keys[0], arrivals[-1], len(arrivals))
        for key in ("fixed", "saturation"):
            if key in pty:
                begin, end, _ = pty[key]
                phase(task, key, begin+250*MS, end-100*MS)
    run.update(aggregate(groups))
    return run, groups


def directory(folder):
    records, parts = defaultdict(list), defaultdict(lambda: defaultdict(list))
    seen = set()
    for path in sorted(folder.glob("*.json.gz")):
        try:
            with gzip.open(path, "rt") as stream:
                r = json.load(stream)
            mode = r["name"]
            identity = (mode, r["task"], r["round"])
            if identity in seen:
                raise ValueError(f"duplicate run {identity}")
            seen.add(identity)
            run, groups = trial(r, path)
            records[mode].append(run)
            for group, measurements in groups.items():
                parts[mode][group].extend(measurements)
        except Exception as e:
            raise ValueError(f"{path}: {e}") from e
    if not records:
        raise ValueError(f"No measurements in {folder}")
    result = {}
    for mode, runs in records.items():
        # Placement is separate from the instrumented renderer. Pin it
        # within each window level, including the disclosed coverage retry.
        for level in {r["window_level"] for r in runs}:
            if len({r.get("placement") for r in runs if r["window_level"]==level}) != 1:
                raise ValueError(f"{folder}: multiple placement modules for {mode} at level {level}")
        if len({(r["sha256"], r.get("binary")) for r in runs}) != 1:
            raise ValueError(f"{folder}: multiple executables for {mode}")
        result[mode] = dict(**aggregate(parts[mode]), runs=sorted(runs, key=lambda r:(r["task"],r["round"])))
    return result


def build(results, before):
    return dict(version=1, notes=NOTES, sources=dict(results=results.name, before=before.name),
                results=directory(results), before=directory(before))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results", type=Path, nargs="?", default=ROOT/"results")
    parser.add_argument("before", type=Path, nargs="?", default=ROOT/"before")
    parser.add_argument("output", type=Path, nargs="?", default=ROOT/"summary.json")
    args = parser.parse_args()
    data = build(args.results, args.before)
    args.output.write_text(json.dumps(data, indent=2, ensure_ascii=False, allow_nan=False)+"\n", encoding="utf-8")
    print(args.output)
