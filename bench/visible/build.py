"""Instrument a private build only. Keep production sources and bundle untouched."""
from pathlib import Path
import importlib.util
import json, shutil, subprocess, sys
sys.dont_write_bytecode = True
here = Path(__file__).resolve().parent
spec=importlib.util.spec_from_file_location("theme_probe",here.parent/'themes'/'build.py')
probe=importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)
probe.PLACE = '    placeBenchView(window.contentView);'
probe.KEYS=probe.KEYS.replace('4150','3450').replace('350*NSEC','25*NSEC').replace('usleep(400000);','').replace('k<=40','k<=80')
def stage(source, dst):
    src=dst/'source'
    digest=probe.stage(source,src)
    main=src/'app/main.mm'
    main.write_text(main.read_text().replace('#import "CubeThemes.h"','#import "CubeThemes.h"\nextern "C" void placeBenchView(NSView*);'))
    hdr=src/'app/Probe.hpp'
    hdr.write_text(hdr.read_text().replace('std::fprintf(trace(),"gpu,%u,%.0f\\n",index,duration);',
        'std::fprintf(trace(),"gpu,%u,%.0f,%.0f\\n",index,duration,result.GPUEndTime*1e9);'))
    (dst/'manifest.json').write_text(json.dumps(dict(sha256=digest,compiler=subprocess.check_output(['clang++','--version'],text=True).splitlines()[0])))
    cm=src/'CMakeLists.txt'
    cm.write_text(cm.read_text().replace('app/main.mm resources/Cube.icns','app/main.mm app/place.o resources/Cube.icns'))
    return src

def compile_probe(dst, placement=None):
    src=dst/'source'
    build=dst/'build'
    run=lambda *cmd: subprocess.run(cmd,check=True)
    run("clang","-fobjc-arc","-O3","-mmacosx-version-min=14.0","-c",placement or here/"alac/place.m","-o",src/"app/place.o")
    run("clang","-O3",here/"proc.c","-o",dst/"proc")
    run("cmake","-G","Ninja","-S",src,"-B",build,"-DCMAKE_BUILD_TYPE=Release","-DCUBE_BENCH=OFF","-DCUBE_LTO=OFF","-DBUILD_TESTING=OFF")
    run("cmake","--build",build,"--target","Cube","-j","6")
    shutil.copy2(build/'Cube.app/Contents/MacOS/Cube',dst/'CubeVisible')
if __name__=="__main__":
    source,dst=map(lambda s: Path(s).resolve(),sys.argv[1:])
    stage(source,dst)
    compile_probe(dst)
