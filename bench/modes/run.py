"""Collect visible Cube mode runs. Retry only documented window occlusion."""
import argparse
import gzip
import json
from pathlib import Path
import sys
import time

sys.dont_write_bytecode=True
HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(HERE.parent))
from visible import check, run as visible

MODES=("auto","performance","efficiency")


def save(path,row):
    path.parent.mkdir(exist_ok=True,parents=True)
    with gzip.open(path,"xt",encoding="utf-8") as out:
        json.dump(row,out,separators=(",",":"))


def covered(row):
    settled=False
    for v in row["visibility"]:
        if v["reason"]=="settled": settled=True
        if v["reason"]=="close": break
        if settled and (v["overlaps"] or not v["visible"] or not v["onscreen"] or not v["contained"]):
            return True
    return False


def trial(args,mode,task,n):
    output=args.output/f"{mode}-{task}-{n}.json.gz"
    config=dict(version=1,default="Ink",themes=dict(Ink=dict(mode="solid",tint=100,blur=0)),hosts={})
    if mode!="auto" or n!=0:
        config["performanceMode"]=mode
    for attempt in range(1,args.retries+2):
        row=visible.capture(args,"solid",task,output,n,config=config,power=args.root.resolve()/"power",
                            ssh_root=args.ssh_root.resolve())
        observed=[int(s.split(",")[1]) for s in row["trace"] if s.startswith("mode,")]
        row.update(mode=mode,mode_id=observed[0] if len(observed)==1 else None,attempt=attempt)
        if covered(row):
            rejected=args.output/"rejected"/f"{mode}-{task}-{n}-{attempt}.json.gz"
            row["rejection"]="window occlusion"
            save(rejected,row)
            print("Occluded",rejected.name,flush=True)
            if attempt>args.retries:
                raise RuntimeError("Window remained occluded after allowed retries")
            time.sleep(.5)
            continue
        # Store the original trace even on a scheduler miss or missing key.
        # Neither condition can trigger a replacement trial.
        save(output,row)
        if observed != [MODES.index(mode)]:
            raise RuntimeError(f"{mode} scheduler mismatch: {observed}")
        if row["sampler_exit"]!=[0,0] or not row["power"] or not row["usage"]:
            raise RuntimeError("No valid counters. Check macOS IOReport permissions.")
        if row["timeout"] or row["exit_code"]:
            raise RuntimeError("Terminal launch did not finish normally")
        _,_,_,_,keys,missing,misses=check.audit(row)
        if task=="mixed":
            lo,hi=row["pty"]["quiet"]
            first=min(int(s.split(",")[2]) for s in row["trace"] if s.startswith("key,"))
            check.visibility(row,lo,hi)
            if hi-lo<2_500_000_000 or hi>first:
                raise ValueError("Invalid stationary phase")
        print(mode,task,"keys",keys,"missing",missing,"misses",misses,"power",len(row["power"]),flush=True)
        return


def main():
    p=argparse.ArgumentParser()
    p.add_argument("output",type=Path)
    p.add_argument("--root",type=Path,default=Path("build-modes"))
    p.add_argument("--cube",default="current")
    p.add_argument("--ssh-root",type=Path,default=Path("build-visible"))
    p.add_argument("--modes",nargs="+",choices=MODES,default=MODES)
    p.add_argument("--tasks",nargs="+",choices=("mixed","ssh"),default=("mixed","ssh"))
    p.add_argument("--rounds",type=int,default=2)
    p.add_argument("--offset",type=int,default=0)
    p.add_argument("--retries",type=int,default=1,choices=(0,1,2))
    p.add_argument("--seconds",type=int,default=5)
    p.add_argument("--saturation",type=int,default=300)
    p.set_defaults(env=[])
    args=p.parse_args()
    if args.rounds<1 or args.offset<0: p.error("invalid round range")
    args.output.mkdir(parents=True,exist_ok=True)
    for n in range(args.offset,args.offset+args.rounds):
        for i,task in enumerate(args.tasks):
            shift=n//2%len(args.modes)
            order=args.modes[shift:]+args.modes[:shift]
            if (n+i)%2: order=order[::-1]
            for mode in order:
                trial(args,mode,task,n)


if __name__=="__main__":
    main()
