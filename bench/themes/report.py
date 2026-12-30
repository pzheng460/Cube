"""Recalculate per-launch observations, pooled distributions and microbenchmark medians."""
import argparse
from collections import defaultdict
import gzip
import itertools
import json
import math
from statistics import median


def stats(values):
    values = sorted(values)
    if not values:
        raise ValueError("No matching samples")
    return dict(n=len(values),p50=round(median(values),3),
                p95=round(values[math.ceil(len(values)*.95)-1],3),maximum=round(values[-1],3))


def decode(run):
    events = defaultdict(list)
    for line in run["app"] + run["pty"]:
        kind,*values = line.split(",")
        events[kind].append(tuple(map(int,values)))
    if len(events["submit"])!=len(events["present"]) or len(events["gpu"])!=len(events["submit"]):
        raise ValueError("Incomplete frame callbacks")
    presents = dict(events["present"])
    gpu = dict(events["gpu"])
    received = dict(events["receive"])
    keys = dict(events["key"])
    if sorted(keys)!=list(range(1,41)) or sorted(received)!=sorted(keys):
        raise ValueError("Invalid PTY key sequence")
    if not (events["grid"]==[(108,32)] and events["ok"] and events["drained"] and
            events["end"][0][0]==589824):
        raise ValueError("Unexpected window size, scroll length or cursor report")
    start,end = (events[name][0][1] for name in ("start","end"))
    lo,hi = start+250_000_000,end-100_000_000
    echo,submit,updates = {},{},{}
    groups = {"typing":[],"scroll":[]}
    for seq,mark,t,cpu in events["submit"]:
        pt = presents[seq]
        if pt and pt<t:
            raise ValueError("Incompatible clocks")
        if mark-900000 in keys:
            i = mark-900000
            submit.setdefault(i,(t-keys[i])/1e6)
            if pt:
                echo[i]=min((pt-keys[i])/1e6,echo.get(i,math.inf))
        if 0<mark<900000 and lo<=pt<hi:
            updates[pt]=max(mark,updates.get(pt,0))
        if keys[1]<=t<=keys[40]:
            groups["typing"].append((t,cpu,gpu[seq],pt))
        if lo<=t<hi:
            groups["scroll"].append((t,cpu,gpu[seq],pt))
    stamps=[]
    latest=0
    for t,mark in sorted(updates.items()):
        if mark>latest:
            stamps.append(t)
            latest=mark
    intervals=[(b-a)/1e6 for a,b in zip(stamps,stamps[1:])]
    series=dict(echo=list(echo.values()),submit=list(submit.values()),
                pty=[(t-keys[i])/1e6 for i,t in received.items()],interval=intervals)
    result=dict(mode=run["mode"],round=run["round"],missing=sorted(keys.keys()-echo.keys()),
                duration_ms=round((end-start)/1e6,3),fps=round(len(stamps)*1e9/(hi-lo),3),
                changes=len(stamps),long_intervals=sum(dt>12.5 for dt in intervals))
    for name,times in groups.items():
        result[name+"_cpu"]=round(100*(times[-1][1]-times[0][1])/(times[-1][0]-times[0][0]),3)
        result[name+"_submits"]=len(times)
        result[name+"_zero"]=sum(not t[3] for t in times)
        series[name+"_gpu"]=[t[2]/1e3 for t in times]
    result.update({k:stats(v) for k,v in series.items()})
    return result,series


def micros(samples):
    grouped = defaultdict(lambda:defaultdict(list))
    checks = {}
    for sample in samples:
        target = grouped[sample["build"]]
        for line in sample["cube-bench"].splitlines()[3:]:
            name,_,rate,_,_,checksum = line.rsplit(None,5)
            if checks.setdefault(name,checksum)!=checksum:
                raise ValueError("Checksum mismatch: "+name)
            target[name].append(float(rate))
        for line in sample["cube-metal-bench"].splitlines()[-2:]:
            count,uploaded,*values = line.split()
            if count!=uploaded:
                raise ValueError("Unexpected dirty rows")
            for key,value in zip(("cpu","cpu95","gpu","gpu95"),values):
                target[count+" rows "+key].append(float(value))
    return {name:{k:round(median(v),3) for k,v in log.items()} for name,log in grouped.items()}


def summarize(data):
    by_mode = defaultdict(list)
    for run in data["runs"]:
        by_mode[run["mode"]].append(decode(run))
    modes={}
    for name,samples in by_mode.items():
        observations,series = zip(*samples)
        metrics = {k:stats(itertools.chain.from_iterable(record[k] for record in series)) for k in series[0]}
        for key in ("typing_cpu","scroll_cpu","fps"):
            values=[run[key] for run in observations]
            metrics[key]=[min(values),round(median(values),3),max(values)]
        for key in ("long_intervals","typing_zero","scroll_zero","typing_submits","scroll_submits"):
            metrics[key]=sum(run[key] for run in observations)
        metrics["missing"]=sum(len(run["missing"]) for run in observations)
        modes[name]=metrics
    return dict(modes=modes,micro=micros(data["micro"]),runs=[r for group in by_mode.values() for r,_ in group])


if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("trace")
    args=parser.parse_args()
    with gzip.open(args.trace,"rt",encoding="utf-8") as f:
        print(json.dumps(summarize(json.load(f)),indent=2))
