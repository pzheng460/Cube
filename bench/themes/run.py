"""Measure staged native apps serially. No keyboard, accessibility or network access."""
import argparse
import datetime
import gzip
import json
from pathlib import Path
import subprocess
import tempfile
import time

MODES = {"baseline":None, "solid":("solid",100,0), "glass":("glass",70,24),
         "photo":("photo",74,0)}
# Balanced Latin square: every mode starts once and follows each other mode once.
ORDER = ((0,1,3,2),(1,2,0,3),(2,3,1,0),(3,0,2,1))


def probe(build, mode):
    with tempfile.TemporaryDirectory(prefix="cube-probe-") as tmp:
        root = Path(tmp)
        env = {"HOME":tmp,"LANG":"en_US.UTF-8","PATH":"/usr/bin:/bin:/usr/sbin:/sbin",
               "SHELL":"/bin/sh","CUBE_THEME_CONFIG":str(root/"theme.json"),
               "CUBE_BENCH_TRACE":str(root/"app.csv")}
        if MODES[mode]:
            name,tint,blur = MODES[mode]
            theme = {"mode":name, "tint":tint, "blur":blur}
            config = {"version":1,"default":"Ink","themes":{"Ink":theme},"hosts":{}}
            (root/"theme.json").write_text(json.dumps(config))
        proc = subprocess.run([build/"CubeThemeProbe","--low-latency","-e",build/"load",root/"pty.csv"],
                              cwd=root, env=env, capture_output=True, text=True, timeout=18)
        if proc.returncode:
            raise RuntimeError(proc.stderr)
        meta = [s for s in proc.stderr.splitlines() if s.startswith(("geometry,","theme,"))]
        if not meta or not meta[0].endswith(",0"):
            raise RuntimeError(proc.stderr)
        if MODES[mode] and f"theme,{name},{tint},{blur}" not in meta:
            raise RuntimeError("Theme settings did not take effect: "+proc.stderr)
        events = (root/"app.csv").read_text().splitlines()
        child = (root/"pty.csv").read_text().splitlines()
        if not any(s.startswith("ok,") for s in child):
            raise RuntimeError(f"PTY failed DSR check: {child[-4:]}, {events[-4:]}")
        checks = [s.split(",")[2:] for s in events if s.startswith("backdrop,")]
        surface = next(s.split(",") for s in events if s.startswith("surface,"))
        if len(checks)!=2 or any(check[-1]!="0" for check in checks):
            raise RuntimeError("Window focus changed unexpectedly")
        if (mode=="glass" and any(c[1]!="1" for c in checks) or
                mode=="photo" and any(c[3]!="1" for c in checks) or
                int(surface[3])!=(mode in {"baseline","solid"})):
            raise RuntimeError(f"Unexpected layers for {mode}: {surface}, {checks}")
        return dict(mode=mode, metadata=meta, app=events, pty=child)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("baseline",type=Path)
    parser.add_argument("candidate",type=Path,nargs="?")
    parser.add_argument("-o","--output",type=Path,required=True)
    parser.add_argument("--pilot",choices=MODES)
    parser.add_argument("--skip-micro",action="store_true")
    args = parser.parse_args()
    if not args.candidate and args.pilot!="baseline":
        parser.error("Provide both staged builds for comparison")
    if args.output.exists():
        parser.error(f"Choose a fresh output path; {args.output} exists")
    builds = {"baseline":args.baseline.resolve()}
    if args.candidate:
        builds["candidate"] = args.candidate.resolve()
    result = dict(runs=[], micro=[], configs=MODES,
                  macos=subprocess.check_output(["sw_vers","-productVersion"],text=True).strip(),
                  chip=subprocess.check_output(["sysctl","-n","machdep.cpu.brand_string"],text=True).strip(),
                  builds={k:json.loads((v/"manifest.json").read_text()) for k,v in builds.items()},
                  started=datetime.datetime.now(datetime.timezone.utc).isoformat())
    def save():
        with gzip.open(args.output,"wt",encoding="utf-8") as f:
            json.dump(result,f,separators=(",",":"))
    orders = [[args.pilot]] if args.pilot else [[list(MODES)[n] for n in row] for row in ORDER]
    for index,order in enumerate(orders):
        for mode in order:
            build = builds["baseline" if mode=="baseline" else "candidate"]
            sample = probe(build,mode)
            sample["round"] = index+1
            result["runs"].append(sample)
            save()
            print(index+1,mode,*sample["metadata"],len(sample["app"]),"events",flush=True)
            time.sleep(0.2)
    if not args.skip_micro:
        for i in range(2 if args.pilot else 4):
            order = list(builds) if i%2==0 else list(reversed(builds))
            for name in order:
                record = dict(build=name,round=i+1)
                for exe in ("cube-bench","cube-metal-bench"):
                    record[exe]=subprocess.check_output([builds[name]/"build"/exe],text=True,timeout=30)
                result["micro"].append(record)
                print("micro",i+1,name,flush=True)
                save()

if __name__=="__main__":
    main()
