"""Follow matched keys through Metal. Print observations, including coalesced echoes."""
import argparse
import gzip
import json
from collections import defaultdict
from pathlib import Path
from check import audit, p95

def inspect(path, groups):
    with gzip.open(path, 'rt') as f:
        r = json.load(f)
    if r['name'].startswith('alac-') or not r['pty'].get('arrivals'):
        return
    audit(r)
    events = defaultdict(list)
    for line in r['trace']:
        kind, *values = line.split(',')
        events[kind].append(tuple(map(int, values)))
    completed = {i: ts for i, _, ts in events['gpu']}
    presented = dict(events['present'])
    marks = defaultdict(set)
    by_id = defaultdict(list)
    cutoff = r['pty']['fixed'][0] if 'fixed' in r['pty'] else r['end']
    for frame, marker, ts, _ in events['submit']:
        if ts >= cutoff:
            continue
        by_id[marker].append((frame, ts))
        pt = presented.get(frame, 0)
        if 0 < pt < cutoff:
            marks[pt].add(marker)
    unique = defaultdict(list)
    for t, ids in marks.items():
        if len(ids) == 1:
            unique[next(iter(ids))].append(t)
    for i, key in events['key']:
        scene = r['task']
        if scene in ('mixed', 'typing'):
            scene = 'idle' if i <= 40 else 'busy'
        g = groups[r['name'], scene]
        arrivals = r['pty']['arrivals']
        rx = arrivals[i-1]
        if not unique[i] or not by_id[i]:
            delay = (rx-key)/1e6
            next_us = (arrivals[i]-rx)/1e3 if i < len(arrivals) else None
            print(f"Unmatched {path.name} id={i} submitted={bool(by_id[i])} "
                  f"key_to_rx_ms={delay:.3f} next_rx_gap_us={next_us}")
            continue
        frame, ts = by_id[i][0]
        when = min(unique[i])
        done = completed[frame]
        g.append(((rx-key)/1e6, (ts-rx)/1e6, (done-ts)/1e6, (done-key)/1e6,
                  (when-done)/1e6, (when-key)/1e6, presented.get(frame) == 0))

def long_frames(path):
    with gzip.open(path, 'rt') as f:
        r = json.load(f)
    if r['name'].startswith('alac-') or r['task'] != 'long':
        return
    audit(r)
    events = defaultdict(list)
    for line in r['trace']:
        tag, *fields = line.split(',')
        events[tag].append(tuple(map(int,fields)))
    finishes = {i:end for i,_,end in events['gpu']}
    markers = {i:m for i,m,_,_ in events['submit']}
    times = defaultdict(list)
    for i, pt in events['present']:
        if pt:
            times[pt].append(i)
    for name in ('fixed','saturation'):
        start, end, _ = r['pty'][name]
        prev = last_mark = None
        delays = []
        for ts, frames in sorted(times.items()):
            if not start+250_000_000 <= ts < end-100_000_000:
                continue
            marks = {markers[i] for i in frames}
            if len(marks)!=1 or last_mark in marks:
                continue
            last_mark, = marks
            if prev is not None and ts-prev>12_500_000:
                # Conservative in case several copies share one timestamp.
                delays.append(max(finishes[i] for i in frames)-prev)
            prev = ts
        print(path.name, name, len(delays), sum(d<=1e9/120 for d in delays))

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder",type=Path)
    args = parser.parse_args()
    groups = defaultdict(list)
    for path in sorted(args.folder.glob("*.json.gz")):
        inspect(path, groups)
    print("mode scene n p95_ms(key->rx rx->first_submit submit->gpu_end key->gpu_end "
          "gpu_end->first_display key->first_display) ge12 gpu_done_by_5_of_ge12 zero_first_of_ge12")
    for (mode, scene), rows in sorted(groups.items()):
        slow = [r for r in rows if r[5] >= 12]
        stats = [f"{p95([r[i] for r in rows]):.3f}" for i in range(6)] if rows else ["NA"]*6
        print(mode, scene, len(rows), *stats, len(slow), sum(r[3]<=5 for r in slow), sum(r[6] for r in slow))

    print("file phase intervals_gt_12.5ms gpu_finished_within_previous_presentation_plus_8.333ms")
    for path in sorted(args.folder.glob("*-long-*.json.gz")):
        long_frames(path)

if __name__=='__main__':
    main()
