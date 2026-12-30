// Time the main-thread settings update and asynchronous image readiness.
// No on-screen presentation. The measured presentation probe is in themes/.
#import "CubeThemes.h"
#import "PaneView.h"
#import "ThemeBackdrop.h"
#import <QuartzCore/QuartzCore.h>
#import <ImageIO/ImageIO.h>
#include <cube/pty.hpp>
#include <algorithm>
#include <array>
#include <cstdio>

namespace {
NSDictionary* config(NSDictionary* overrides) {
    return @{@"version":@1,@"default":@"Ink",@"themes":@{@"Ink":overrides},@"hosts":@{}};
}

bool measure(NSString* root,PaneView* host) {
    auto path=[root stringByAppendingPathComponent:@"wallpaper.png"];
    auto image=[&](NSString* name,NSString* file,int blur=0) -> id {
        [CubeThemes preview:nil];
        auto s=config(@{@"mode":@"photo",@"tint":@74,@"blur":@(blur),@"image":file});
        double start=CACurrentMediaTime();
        [CubeThemes preview:s];
        auto surface=(ThemeBackdrop*)host.subviews.firstObject;
        if (![surface isKindOfClass:ThemeBackdrop.class]) return nil;
        while (!surface.layer.contents && CACurrentMediaTime()-start<5)
            CFRunLoopRunInMode(kCFRunLoopDefaultMode,.0005,true);
        double elapsed=CACurrentMediaTime()-start;
        if (!surface.layer.contents) return nil;
        CGImageRef bitmap=(__bridge CGImageRef)surface.layer.contents;
        std::printf("%-22s %7.2f ms  %zux%zu  %.2f MiB\n",name.UTF8String,1000*elapsed,
            CGImageGetWidth(bitmap),CGImageGetHeight(bitmap),CGImageGetHeight(bitmap)*CGImageGetBytesPerRow(bitmap)/1048576.);
        return surface.layer.contents;
    };
    id art=image(@"Built-in",@"");
    if (!art) return false;
    // Use a deterministic local file, independent of a user's photo library.
    auto dest=CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],CFSTR("public.png"),1,nil);
    if (!dest) return false;
    CGImageDestinationAddImage(dest,(__bridge CGImageRef)art,nil);
    bool ok=CGImageDestinationFinalize(dest);
    CFRelease(dest);
    if (!ok) return false;
    id photo=image(@"Custom PNG",path);
    if (!photo || photo==art || image(@"Custom PNG (cached)",path)!=photo) return false;
    id blurred=image(@"PNG + 12px blur",path,12);
    if (!blurred || blurred==photo || image(@"PNG + blur (cached)",path,12)!=blurred) return false;

    auto a=config(@{@"mode":@"photo",@"image":path,@"blur":@12,@"tint":@74});
    auto b=config(@{@"mode":@"photo",@"image":path,@"blur":@12,@"tint":@65,@"fg":@"#F1EFF5"});
    std::array<double,200> times;
    for (int i=-20;i<int(times.size());++i) @autoreleasepool {
        double start=CACurrentMediaTime();
        [CubeThemes preview:i%2 ? a : b];
        if (i>=0) times[i]=1e6*(CACurrentMediaTime()-start);
        if (host.subviews.firstObject.layer.contents!=blurred) return false;
    }
    std::sort(times.begin(),times.end());
    std::printf("Tint + foreground (200 updates, cached image): P50 %.2f us  P95 %.2f us\n",times[99],times[189]);
    return true;
}
}

int main(int argc,char** argv) {
    cube::Pty::handleSpawn(argc,argv);
    @autoreleasepool {
        char temp[]="/private/tmp/cube-theme-bench-XXXXXX";
        if (!mkdtemp(temp)) return 1;
        auto root=[NSString stringWithUTF8String:temp];
        setenv("CUBE_THEME_CONFIG",[root stringByAppendingPathComponent:@"themes.json"].fileSystemRepresentation,1);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        NSRect size=NSMakeRect(0,0,942,632);
        auto window=[[NSWindow alloc] initWithContentRect:size styleMask:NSWindowStyleMaskTitled
                                                 backing:NSBackingStoreBuffered defer:NO];
        window.releasedWhenClosed=NO;
        auto host=[[PaneView alloc] initWithFrame:size];
        window.contentView=host;
        cube::Launch profile;
        profile.command={"/bin/cat"};
        bool ok=[host start:&profile] && measure(root,host);
        [host shutdown];
        [window close];
        [NSFileManager.defaultManager removeItemAtPath:root error:nil];
        return ok ? 0 : 1;
    }
}
