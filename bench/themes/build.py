"""Build a measured copy of Cube outside the checkout's production sources."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

HERE = Path(__file__).resolve().parent

PLACE = r"""
    window.restorable = NO;
    window.ignoresMouseEvents = YES;
    window.hasShadow = NO;
    window.level = NSFloatingWindowLevel;
    window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
        NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorFullScreenAuxiliary |
        NSWindowCollectionBehaviorIgnoresCycle;
    auto screen = NSScreen.screens.firstObject;
    auto bounds = screen.frame;
    auto edge = NSMakePoint(NSMaxX(bounds)-78, NSMinY(bounds)-NSHeight(window.frame)+87);
    [window setFrameOrigin:edge];
    [window orderFrontRegardless];
    [window setFrameOrigin:edge];
    auto visible = NSIntersectionRect(bounds,window.frame);
    std::fprintf(stderr,"geometry,%.0f,%.0f,%.0f,%.0f,%.1f,%ld,%d\n",
        NSWidth(window.frame),NSHeight(window.frame),NSWidth(visible),NSHeight(visible),
        window.backingScaleFactor,(long)screen.maximumFramesPerSecond,(int)window.keyWindow);
"""

KEYS = r"""
    static bool started=false;
    if (!started && probe::marker(_frame)==900000) {
        started=true;
        std::fprintf(probe::trace(),"surface,%d,%d,%d,%d\n", _frame.cols,_frame.rows,
                     (int)_surface.opaque,(int)self.window.opaque);
        for (int phase : {0,1}) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,phase ? 4150*NSEC_PER_MSEC : 350*NSEC_PER_MSEC),
                           dispatch_get_main_queue(),^{ probe::backdrop(self.window,phase); });
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            usleep(400000);
            for (int k=1;k<=40;++k) {
                usleep(1000*(45+(k*17)%31));
                dispatch_async(dispatch_get_main_queue(),^{
                    auto t=probe::now();
                    [self sendBytes:"x"];
                    std::fprintf(probe::trace(),"key,%d,%llu\n",k,t);
                });
            }
        });
    }
"""

THEME = r"""
    NSDictionary* theme=[CubeThemes themeForHost:@"" port:@""];
    std::fprintf(stderr,"theme,%s,%d,%d\n",[theme[@"mode"] UTF8String],
                 [theme[@"tint"] intValue],[theme[@"blur"] intValue]);
"""


def stage(source, target):
    if target.exists():
        raise SystemExit(f"Choose a new staging directory, {target} exists")
    target.mkdir(parents=True)
    for directory in ("app", "src", "include", "resources", "bench"):
        shutil.copytree(source / directory, target / directory,
                        ignore=shutil.ignore_patterns("themes", "__pycache__"))
    shutil.copy2(source / "CMakeLists.txt", target)
    digest = hashlib.sha256()
    for file in sorted(p for p in target.rglob("*") if p.is_file()):
        digest.update(str(file.relative_to(target)).encode()+b"\0"+file.read_bytes())
    app = target / "app"
    shutil.copy2(HERE / "Probe.hpp", app)

    def patch(file, key, replacement):
        path = app / file
        text = path.read_text()
        if text.count(key) != 1:
            raise ValueError(f"Check instrumentation site in {file} near {key}")
        path.write_text(text.replace(key, replacement))

    # Do not activate, steal focus, send global input, hide the pointer or
    # present a modal alert on a test machine lacking a working Metal device.
    patch("main.mm", "NSApplicationActivationPolicyRegular", "NSApplicationActivationPolicyAccessory")
    patch("main.mm", "[NSApp activate];", "")
    patch("main.mm", '[alert runModal];\n        if (!_windows.count)', 'std::abort();\n        if (!_windows.count)')
    theme = ""
    if (app / "CubeThemes.h").exists():
        patch("main.mm", '#import "PaneView.h"', '#import "PaneView.h"\n#import "CubeThemes.h"')
        theme = THEME
    patch("main.mm", "[window makeKeyAndOrderFront:nil];", PLACE+theme)
    patch("TerminalView.mm", "[NSCursor setHiddenUntilMouseMoves:YES];", "")
    for file in ("TerminalView.mm","Renderer.mm"):
        patch(file,'#import "Renderer.hpp"','#import "Renderer.hpp"\n#include "Probe.hpp"')
    patch("TerminalView.mm", "    _lastDraw = now;", "    _lastDraw = now;"+KEYS)
    patch("Renderer.mm", "        [command commit];",
          "        if (drawable) probe::watch(command,drawable,f);\n        [command commit];")
    return digest.hexdigest()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("source", type=Path)
    p.add_argument("destination", type=Path)
    args = p.parse_args()
    work = args.destination.resolve()
    src = work/"source"
    build = work/"build"
    digest = stage(args.source.resolve(), src)
    run = lambda *cmd: subprocess.run(cmd, check=True)
    run("cmake", "-S", src, "-B", build, "-DCMAKE_BUILD_TYPE=Release",
        "-DCUBE_BENCH=ON", "-DCUBE_LTO=OFF", "-DBUILD_TESTING=OFF")
    run("cmake", "--build", build, "--target", "Cube", "cube-bench", "cube-metal-bench", "-j", "4")
    run("clang++","-O3","-std=c++23",HERE/"load.cpp","-o",work/"load")
    # Use a separate, unbundled program name for this process. The app's
    # installed bundle and preference domain are never launched.
    shutil.copy2(build/"Cube.app/Contents/MacOS/Cube",work/"CubeThemeProbe")
    (work/"manifest.json").write_text(json.dumps({"source_sha256":digest,
        "compiler":subprocess.check_output(["clang++","--version"],text=True).splitlines()[0]}))


if __name__ == "__main__":
    main()
