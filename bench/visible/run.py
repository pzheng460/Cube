"""Serial full-window captures. The terminal probes only send to their own child PTY."""
import argparse,sys,os,tempfile,json,gzip,subprocess,time,hashlib
from pathlib import Path
sys.dont_write_bytecode=True
HERE=Path(__file__).resolve().parent

def capture(args,mode,work,output,n,*,config=None,power=None,ssh_root=None):
    alac=mode.startswith('alac')
    style=mode.split('-')[-1]
    root=args.root.resolve()
    cube=root/args.cube
    exe=root/'alac/alacritty' if alac else cube/'CubeVisible'
    print(time.strftime('%H:%M:%S'),mode,work,output.name,flush=True)
    if output.exists(): raise FileExistsError(output)
    with tempfile.TemporaryDirectory(prefix="cube-visible-") as tmp:
        cwd=Path(tmp)
        trace=cwd/'trace'
        env=dict(HOME=tmp,PATH='/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin',
            LANG='en_US.UTF-8',SHELL='/bin/sh',CUBE_FONT='Menlo',CUBE_THEME_CONFIG=str(cwd/'config.json'),
            CUBE_PROBE_FILE=str(trace),CUBE_BENCH_TRACE=str(trace),PYTHONDONTWRITEBYTECODE='1')
        env.update(dict(pair.split('=',1) for pair in args.env))
        if alac:
            config=HERE/'alac'/(style+'.toml')
            cmd=[exe,'--config-file',config]
            theme=config.read_text()
        else:
            tint,blur={"solid":(100,0),"glass":(70,24),"photo":(74,0)}[style]
            theme=dict(mode=style,tint=tint,blur=blur)
            settings=config if config is not None else dict(version=1,default="Ink",themes=dict(Ink=theme),hosts={})
            (cwd/'config.json').write_text(json.dumps(settings))
            cmd=[exe] if config is not None else [exe,'--low-latency']
        cmd+=['-e']
        if work.startswith('ssh'):
            loopback=(ssh_root or root)/'ssh/loopback'
            cmd+=[loopback,'--trace',cwd/'ssh.log']
            if work=='ssh-tmux': cmd+=['--tmux']
            if work=='ssh5': cmd+=['--interval-ms','5']
            cmd+=['--']
        seconds=30 if work=='long' else n if work=='throughput' else args.seconds
        volume=1500 if work=='long' else args.saturation
        cmd += [sys.executable,'-B',HERE/'child.py',work,cwd/'pty.json',str(seconds),str(volume)]
        if power and work=='mixed': cmd+=['--quiet']
        start=time.monotonic_ns()
        with open(cwd/'log','w') as log,open(cwd/'proc','w') as proc,open(cwd/'power','w') as watts:
            p=subprocess.Popen(cmd,cwd=tmp,env=env,stdout=log,stderr=log)
            samplers=[]
            timeout=False
            try:
                for tool,stream in [(cube/'proc',proc),(power,watts)]:
                    if tool: samplers.append(subprocess.Popen([tool,str(p.pid)],stdout=stream,stderr=log))
                p.wait(timeout=80 if work=='long' else 38)
            except subprocess.TimeoutExpired:
                if not power: raise
                timeout=True
            finally:
                for child in [p,*samplers]:
                    if child.poll() is not None: continue
                    if child is p: child.terminate()
                    try: child.wait(timeout=3)
                    except subprocess.TimeoutExpired: child.kill(); child.wait()
        end=time.monotonic_ns()
        log=(cwd/'log').read_text()
        missing=not (cwd/'pty.json').exists()
        if not power and (p.returncode or missing):
            print(log[-2200:]); raise RuntimeError(('exit',p.returncode,mode,work))
        info={} if missing else json.loads((cwd/'pty.json').read_text())
        if 'error' in info:
            if not power: raise RuntimeError(info)
            info={'error':'PTY child failed'}
        raw=trace.read_text().splitlines() if trace.exists() else []
        vis=[json.loads(l[8:]) for l in log.splitlines() if l.startswith("VISIBLE ")]
        data=dict(version=1,name=mode,task=work,round=n,theme=theme,begin=start,end=end,visibility=vis,
                  trace=raw,pty=info,usage=(cwd/'proc').read_text().splitlines()[1:],
                  sha256=hashlib.sha256(exe.read_bytes()).hexdigest())
        if alac:
            data['binary']=hashlib.sha256((root/'alac/probe/alacritty').read_bytes()).hexdigest()
            data['placement']=hashlib.sha256((root/'alac/placement.dylib').read_bytes()).hexdigest()
        if (cwd/'ssh.log').exists():
            data['ssh']=(cwd/'ssh.log').read_text().splitlines()
            data['ssh_sha256']=hashlib.sha256(loopback.read_bytes()).hexdigest()
        if power:
            data.update(power=(cwd/'power').read_text().splitlines()[1:],config=config,
                        timeout=timeout,exit_code=p.returncode,sampler_exit=[s.returncode for s in samplers])
        return data

def run(args,mode,work,output,n):
    data=capture(args,mode,work,output,n)
    with gzip.open(output,'wt') as f: json.dump(data,f,separators=(',',':'))
    from report import summary
    print(summary(data)[0],flush=True)

if __name__=='__main__':
    ap=argparse.ArgumentParser()
    ap.add_argument('output',type=Path)
    ap.add_argument('--root',type=Path,default=Path('build-visible'))
    ap.add_argument('--cube',default='current')
    ap.add_argument('--modes',nargs='+',default=['solid','alac-solid','glass','alac-glass','photo'])
    ap.add_argument('--tasks',nargs='+',default=['mixed','ssh'])
    ap.add_argument('--seconds',type=int,default=5)
    ap.add_argument('--saturation',type=int,default=300)
    ap.add_argument('--rounds',type=int,default=1)
    ap.add_argument('--offset',type=int,default=0)
    ap.add_argument('--env',action='append',default=[])
    args=ap.parse_args()
    args.output.mkdir(parents=True,exist_ok=True)
    for n in range(args.offset,args.offset+args.rounds):
        for j,task in enumerate(args.tasks):
            order=list(args.modes)
            i=n//2%len(order)
            order=order[i:]+order[:i]
            if (n+j)%2: order.reverse()
            for mode in order:
                run(args,mode,task,args.output/f'{mode}-{task}-{n}.json.gz',n)
