import sys,math,gzip,json
from collections import defaultdict
from statistics import median
from pathlib import Path

def dist(v):
    if not v: return []
    v=sorted(v)
    return [round(x,3) for x in (median(v),v[math.ceil(.95*len(v))-1],max(v))]

def summary(r):
    t=r['task']
    alac=r['name'].startswith('alac')
    pty=r['pty']
    events=defaultdict(list)
    for s in r['trace']:
        tag,*values=s.split(',')
        events[tag].append(tuple(map(int,values)))
    settled=next((v['ts_ns'] for v in r['visibility'] if v['reason']=='settled'),float('inf'))
    visible=[v for v in r['visibility'] if v['ts_ns']>=settled and v['reason']!='close']
    out=dict(visible=bool(visible) and all(v['uncovered'] and v['builtin'] and not v['key'] for v in visible))
    series={}
    if t=='throughput':
        out.update({k:dist(v)[0] for k,v in pty['samples'].items()})
        out['rtt']=dist(pty['rtt_us'])
        return out,dict(**pty['samples'],rtt=pty['rtt_us'])
    assert pty['grid']==[108,32]
    if alac:
        keys={i:t for t,i in events['key']}
        frames=[(mark,ts,0,0) for ts,mark in events['frame']]
    else:
        keys=dict(events['key'])
        presents=dict(events['present'])
        gpus={n:dur for n,dur,*_ in events['gpu']}
        frames=[(mark,ts,presents.get(i,0),gpus.get(i,0)) for i,mark,ts,cpu in events['submit']]
        out['callbacks']=[len(frames),len(presents),len(gpus)]
    first=defaultdict(dict)
    by_stamp=defaultdict(set)
    for mark,ts,pt,gpu in frames:
        if pt: by_stamp[pt].add(mark)
    # Scroll payloads also use numeric line numbers. Never match those
    # as echoes even if a marker was lost at the end of the input phase.
    cutoff=pty.get('fixed',[float('inf')])[0]
    for mark,ts,pt,gpu in frames:
        if mark not in keys or ts<keys[mark] or ts>=cutoff: continue
        first['submit'].setdefault(mark,ts)
        if pt and pt<cutoff and len(by_stamp[pt])==1: first['display'][mark]=min(pt,first['display'].get(mark,pt))
    if t not in ('long','scroll'):
        assert sorted(keys)==list(range(1,81)) and len(pty['arrivals'])==80
        for k,lo,hi in ([('idle',1,40),('busy',41,80)] if t in ('mixed','typing') else [(t,1,80)]):
            receive={i:pty['arrivals'][i-1] for i in keys}
            for j,d in [('send',receive),('submit',first['submit']),('display',first['display']),('after_rx',first['display'])]:
                if not d: continue
                values=[(d[i]-(receive if j=='after_rx' else keys)[i])/1e6 for i in range(lo,hi+1) if i in d]
                out[k+'_'+j]=[len(values),*dist(values)]
                series[k+'_'+j]=values
    for k in ('fixed','saturation'):
        if k not in pty: continue
        begin,end,mb=pty[k]
        lo,hi=begin+250000000,end-100000000
        if hi<=lo: continue
        out[k+'_MiBs']=round(mb*1e9/(end-begin),2)
        for j in range(1,2 if alac else 3):
            times={}
            for frame in frames:
                if j==2 and len(by_stamp[frame[2]])!=1: continue
                if lo<=frame[j]<hi: times[frame[j]]=frame[0]
            stamps=[]; last=None
            for ts,m in sorted(times.items()):
                if m!=last: stamps.append(ts)
                last=m
            intervals=[(b-a)/1e6 for a,b in zip(stamps,stamps[1:])]
            name=k+('_submit' if j==1 else '_display')
            out[name]=[round(len(stamps)*1e9/(hi-lo),2),*dist(intervals),sum(x>12.5 for x in intervals)]
            series[name]=intervals
    return out,series
if __name__=='__main__':
    for f in sys.argv[1:]:
        with gzip.open(f,'rt') as stream: row=json.load(stream)
        print(Path(f).name,summary(row)[0])
