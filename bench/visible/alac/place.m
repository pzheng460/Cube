// Test binaries only. Compare window geometry in the WindowServer coordinate
// space. No display image, window titles or other applications' names are read.
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

static CGDirectDisplayID displayID(NSScreen *s) {
    return [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
}
static void proof(NSWindow *w, const char *reason) {
    if (!w) return;
    unsigned long long ts=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    NSRect f=w.frame, s=w.screen.frame;
    CGRect r=CGRectZero;
    BOOL onScreen=NO;
    int overlapping=0,pointers=0;
    CGDirectDisplayID display=displayID(w.screen);
    NSArray *list=CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,kCGNullWindowID));
    for (NSDictionary *item in list) {
        if ([item[(__bridge id)kCGWindowNumber] integerValue]!=w.windowNumber) continue;
        onScreen=CGRectMakeWithDictionaryRepresentation(
            (__bridge CFDictionaryRef)item[(__bridge id)kCGWindowBounds], &r);
        break;
    }
    for (NSDictionary *item in list) {
        if ([item[(__bridge id)kCGWindowNumber] integerValue]==w.windowNumber) break;
        if ([item[(__bridge id)kCGWindowAlpha] doubleValue]<=0) continue;
        CGRect above;
        if (!CGRectMakeWithDictionaryRepresentation(
                (__bridge CFDictionaryRef)item[(__bridge id)kCGWindowBounds], &above) ||
            !CGRectIntersectsRect(r,above)) continue;
        int layer=[item[(__bridge id)kCGWindowLayer] intValue];
        if (layer==CGWindowLevelForKey(kCGCursorWindowLevelKey) &&
            CGRectGetWidth(above)<=64 && CGRectGetHeight(above)<=64) ++pointers;
        else ++overlapping;
    }
    BOOL contained=onScreen && display && CGRectContainsRect(CGDisplayBounds(display),r)
        && NSContainsRect(s,f);
    BOOL visible=w.visible && (w.occlusionState & NSWindowOcclusionStateVisible);
    BOOL uncovered=visible && contained && !overlapping;
    fprintf(stderr,"VISIBLE {\"ts_ns\":%llu,\"reason\":\"%s\",\"pid\":%d,\"window\":%ld,"
        "\"builtin\":%d,\"visible\":%d,\"uncovered\":%d,\"onscreen\":%d,\"contained\":%d,"
        "\"overlaps\":%d,\"pointers\":%d,\"key\":%d,\"active\":%d,\"mouse\":%d,\"level\":%ld,"
        "\"frame\":[%.2f,%.2f,%.2f,%.2f],\"screen\":[%.2f,%.2f,%.2f,%.2f],"
        "\"scale\":%.2f,\"alpha\":%.2f,\"refresh\":%ld}\n",
        ts,reason,getpid(),(long)w.windowNumber,display && CGDisplayIsBuiltin(display),
        visible,uncovered,onScreen,contained,overlapping,pointers,w.keyWindow,NSApp.active,
        !w.ignoresMouseEvents,(long)w.level,f.origin.x,f.origin.y,f.size.width,f.size.height,
        s.origin.x,s.origin.y,s.size.width,s.size.height,w.backingScaleFactor,w.alphaValue,
        (long)w.screen.maximumFramesPerSecond);
}
void placeBenchView(NSView *view) {
    NSWindow *w=view.window;
    NSScreen *screen=nil;
    for (NSScreen *candidate in NSScreen.screens) {
        if (CGDisplayIsBuiltin(displayID(candidate))) { screen=candidate; break; }
    }
    if (!screen || !w || NSWidth(w.frame)>NSWidth(screen.frame) || NSHeight(w.frame)>NSHeight(screen.frame)) {
        fprintf(stderr,"No built-in screen large enough for the visible probe.\n");
        exit(77);
    }
    w.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces |
        NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorFullScreenAuxiliary |
        NSWindowCollectionBehaviorIgnoresCycle;
    w.hasShadow=NO;
    w.ignoresMouseEvents=YES;
    w.level=NSStatusWindowLevel;
    NSRect bounds=screen.frame;
    NSPoint center=NSMakePoint(round(NSMidX(bounds)-NSWidth(w.frame)/2),
                                round(NSMidY(bounds)-NSHeight(w.frame)/2));
    [w setFrameOrigin:center];
    [w orderFrontRegardless];
    [w setFrameOrigin:center];
    __weak NSWindow *weak=w;
    NSTimer *timer=[NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *tick) {
        NSWindow *current=weak;
        if (current) proof(current,"sample");
        else [tick invalidate];
    }];
    __weak NSTimer *sampling=timer;
    NSNotificationCenter *events=NSNotificationCenter.defaultCenter;
    [events addObserverForName:NSWindowDidChangeOcclusionStateNotification object:w queue:nil
        usingBlock:^(NSNotification *note){ proof(weak,"occlusion"); }];
    [events addObserverForName:NSWindowWillCloseNotification object:w queue:nil
        usingBlock:^(NSNotification *note){
            [sampling invalidate];
            proof(weak,"close");
        }];
    proof(w,"placed");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,150*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if (sampling.valid) proof(weak,"settled");
    });
}
