"""Build a private visible probe and a separate read-only power sampler."""
from pathlib import Path
import argparse
import subprocess
import sys

sys.dont_write_bytecode=True
HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(HERE.parent))
from visible import build as shared


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("source",type=Path)
    parser.add_argument("destination",type=Path)
    args=parser.parse_args()
    dst=args.destination.resolve()
    # The mode is observed from the live frame scheduler, before any probe
    # key can fire. A numeric event remains compatible with the frame decoder.
    shared.probe.KEYS=r"""
    static bool modeRecorded=false;
    if (!modeRecorded) {
        modeRecorded=true;
        std::fprintf(probe::trace(),"mode,%d,%llu\n",int(_pacing.mode()),probe::now());
    }
""" + shared.probe.KEYS
    shared.stage(args.source.resolve(),dst)
    source=(shared.here/"alac/place.m").read_text()
    if source.count("w.level=NSStatusWindowLevel;")!=1:
        raise ValueError("Check window level in visible/alac/place.m")
    placement=dst/"place.m"
    placement.write_text(source.replace("w.level=NSStatusWindowLevel;","w.level=NSStatusWindowLevel+1;"))
    shared.compile_probe(dst,placement)
    subprocess.run(["clang++","-std=c++23","-O2",HERE/"power.cpp","-framework","CoreFoundation",
                    "-o",dst.parent/"power"],check=True)


if __name__=="__main__":
    main()
