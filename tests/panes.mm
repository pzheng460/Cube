#import "PaneView.h"
#import "CubeThemes.h"
#import "ThemeBackdrop.h"
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <cube/pty.hpp>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

// Keep the app in the background while testing both key-window transitions.
@interface FixtureWindow : NSWindow
@property(nonatomic) BOOL fixtureKey;
@end
@implementation FixtureWindow
- (BOOL)isKeyWindow { return self.fixtureKey; }
@end

// Run as the split's login shell. No user startup files, real PTY and resizes.
static int child() {
    termios t{};
    if (tcgetattr(0,&t)) return 2;
    cfmakeraw(&t);
    tcsetattr(0,TCSANOW,&t);
    const char* ready = "\033[?1004h\033]2;ready\007";
    write(1,ready,strlen(ready));
    char c;
    int events=0;
    while (read(0,&c,1)==1) {
        if (c=='q') return 0;
        if (c=='\033') {
            if (read(0,&c,1)!=1 || c!='[' || read(0,&c,1)!=1) return 3;
            dprintf(1,"\033]2;%c%d\007",c,++events);
            continue;
        }
        winsize w{};
        ioctl(0,TIOCGWINSZ,&w);
        dprintf(1,"\033]2;%c-%dx%d\007",c,w.ws_col,w.ws_row);
    }
    return 0;
}

static void waitUntil(BOOL (^satisfied)(), int line) {
    auto deadline = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!satisfied() && deadline.timeIntervalSinceNow>0) @autoreleasepool {
        NSEvent* event = [NSApp nextEventMatchingMask:NSEventMaskAny
            untilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]
            inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
        [NSApp updateWindows];
    }
    if (!satisfied()) { fprintf(stderr,"Timed out at line %d\n",line); abort(); }
}
#define WAIT(condition) waitUntil(^BOOL{ return (condition); },__LINE__)

static void type(TerminalView* view, NSString* text) {
    [view insertText:text replacementRange:NSMakeRange(NSNotFound,0)];
}

// AppKit dispatches shortcuts and mouse events only to the test menu / view.
static void shortcut(NSMenu* menu, NSString* key, NSEventModifierFlags flags=0) {
    auto event=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand|flags timestamp:0 windowNumber:0
        context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:0];
    assert([menu performKeyEquivalent:event]);
}

static NSEvent* mouse(NSView* root, NSEventType kind, NSPoint p, NSInteger count=1) {
    return [NSEvent mouseEventWithType:kind location:[root convertPoint:p toView:nil]
        modifierFlags:0 timestamp:0 windowNumber:root.window.windowNumber context:nil
        eventNumber:0 clickCount:count pressure:1];
}

static void liveThemes(PaneView* host, TerminalView* a, TerminalView* b) {
    auto apply=^(NSDictionary* settings) {
        [CubeThemes preview:@{@"version":@1,@"default":@"Ink",@"hosts":@{},@"themes":@{@"Ink":settings}}];
    };
    NSMutableDictionary* global=[CubeThemes.settings mutableCopy];
    for (NSString* mode in @[@"efficiency",@"performance"]) {
        global[@"performanceMode"]=mode;
        [CubeThemes preview:global];
        for (TerminalView* view in @[a,b]) {
            auto link=(CADisplayLink*)[view valueForKey:@"link"];
            int hz=host.window.screen.maximumFramesPerSecond;
            if ([mode isEqual:@"efficiency"]) hz=std::min(hz,60);
            assert(link && link.preferredFrameRateRange.maximum==hz);
        }
    }
    [CubeThemes preview:nil];
    NSNumber* width=[a valueForKey:@"cols"];
    auto original=a.frame;
    assert(host.window.opaque && a.opaque && b.opaque);
    apply(@{@"mode":@"glass",@"tint":@70,@"blur":@24});
    auto backdrop=(ThemeBackdrop*)host.subviews.firstObject;
    assert([backdrop isKindOfClass:ThemeBackdrop.class] && NSEqualRects(backdrop.frame,host.bounds));
    assert(!host.window.opaque && !a.opaque && !b.opaque && !a.layer.opaque && !b.layer.opaque);
    assert([backdrop.subviews.firstObject isKindOfClass:NSVisualEffectView.class]);
    assert(![backdrop hitTest:NSMakePoint(30,30)]);
    apply(@{@"mode":@"photo",@"tint":@74});
    assert(backdrop.subviews.count==0 && host.window.opaque);
    WAIT(backdrop.layer.contents!=nil);
    id cached=backdrop.layer.contents;
    assert(CGImageGetWidth((__bridge CGImageRef)cached)==2400);
    apply(@{@"mode":@"photo",@"fit":@"contain",@"tint":@65});
    assert(backdrop.layer.contents==cached && [backdrop.layer.contentsGravity isEqual:kCAGravityResizeAspect]);
    assert([width isEqual:[a valueForKey:@"cols"]] && NSEqualRects(original,a.frame));
    auto old=host.bounds.size;
    [host.window setContentSize:NSMakeSize(old.width+16,old.height+8)];
    [host.window displayIfNeeded];
    assert(NSEqualRects(host.bounds,backdrop.frame) && backdrop.layer.contents==cached);
    [host.window setContentSize:old];
    apply(@{@"mode":@"photo",@"blur":@3,@"tint":@50});
    WAIT(backdrop.layer.contents && backdrop.layer.contents!=cached);
    // Replace a pending request with a user-selected image.
    auto png=[[NSData alloc] initWithBase64EncodedString:
        @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" options:0];
    auto path=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    assert([png writeToFile:path atomically:YES]);
    apply(@{@"mode":@"photo",@"blur":@24,@"tint":@70});
    auto custom=@{@"mode":@"photo",@"image":path,@"tint":@70};
    apply(custom);
    WAIT(backdrop.layer.contents && CGImageGetWidth((__bridge CGImageRef)backdrop.layer.contents)==1);
    // Simulate the settings panel's Reload after a local file disappears.
    assert([NSFileManager.defaultManager removeItemAtPath:path error:nil]);
    [NSNotificationCenter.defaultCenter postNotificationName:CubeThemeChanged object:CubeThemes.class
        userInfo:@{@"reload":@YES}];
    WAIT(backdrop.layer.contents && CGImageGetWidth((__bridge CGImageRef)backdrop.layer.contents)==2400);
    apply(@{@"size":@21,@"lh":@1.8});
    assert([[a valueForKey:@"cols"] intValue]<[width intValue]);
    [CubeThemes preview:nil];
    assert(a.opaque && b.opaque && host.window.opaque && !backdrop.superview);
    assert([width isEqual:[a valueForKey:@"cols"]] && host.activePane==b);
}

static void run() {
    auto rect=NSMakeRect(0,0,940,630);
    auto win=[[FixtureWindow alloc] initWithContentRect:rect
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed=NO;
    auto host=[[PaneView alloc] initWithFrame:rect];
    win.contentView=host;
    cube::Launch profile;
    profile.command={"/bin/sh","-c","exec \"$SHELL\" -i"};
    assert([host start:&profile]);
    TerminalView* a=host.activePane;
    assert(a && host.paneCount==1 && win.firstResponder==a);
    win.ignoresMouseEvents=YES;
    win.level=NSFloatingWindowLevel;
    win.hasShadow=NO;
    win.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorIgnoresCycle;
    NSRect screen=NSScreen.mainScreen.frame;
    NSPoint corner=NSMakePoint(NSMaxX(screen)-64,NSMinY(screen)+70-NSHeight(win.frame));
    [win setFrameOrigin:corner];
    [win orderFrontRegardless];
    [win setFrameOrigin:corner];
    [host requestFrame];
    WAIT([win.title isEqualToString:@"ready"]);
    type(a,@"a");
    WAIT([win.title hasPrefix:@"a-"]);
    NSString* large=win.title;

    NSMenu* menu=[NSMenu new];
    [PaneView installMenu:menu];
    for (NSMenuItem* item in menu.itemArray)
        if (!item.separatorItem) item.target=host;
    shortcut(menu,@"d");
    TerminalView* b=host.activePane;
    assert(b!=a && win.firstResponder==b && host.paneCount==2);
    assert(NSMaxX(a.frame)<NSMinX(b.frame) && fabs(a.frame.size.width-b.frame.size.width)<=1);
    WAIT([win.title isEqualToString:@"ready"]);
    type(a,@"a");
    WAIT(![a.paneTitle isEqualToString:large]);
    assert([win.title isEqualToString:@"ready"]);
    NSString* small=a.paneTitle;
    assert([small hasPrefix:@"a-"]);
    type(b,@"a");
    WAIT([win.title isEqualToString:small]);
    assert(a.layer.opacity<0.8 && b.layer.opacity==1);
    liveThemes(host,a,b);
    auto before=a.frame;
    NSPoint divider=NSMakePoint(NSMaxX(a.frame)+2,100);
    auto handle=[host hitTest:[host convertPoint:divider toView:host.superview]];
    assert(handle && handle!=a && handle!=b && handle!=host);
    [handle mouseDown:mouse(host,NSEventTypeLeftMouseDown,divider)];
    divider.x+=55;
    [handle mouseDragged:mouse(host,NSEventTypeLeftMouseDragged,divider)];
    [handle mouseUp:mouse(host,NSEventTypeLeftMouseUp,divider)];
    assert(a.frame.size.width==before.size.width+55 && host.activePane==b);
    [handle mouseDown:mouse(host,NSEventTypeLeftMouseDown,divider,2)];
    assert(NSEqualRects(a.frame,before));
    shortcut(menu,@"\uf703",NSEventModifierFlagControl|NSEventModifierFlagFunction|NSEventModifierFlagNumericPad);
    assert(a.frame.size.width==before.size.width+10);
    shortcut(menu,@"=",NSEventModifierFlagControl);
    assert(NSEqualRects(a.frame,before));
    shortcut(menu,@"D",NSEventModifierFlagShift);
    TerminalView* c=host.activePane;
    assert(host.paneCount==3 && NSMinY(c.frame)>NSMaxY(b.frame));
    WAIT([win.title isEqualToString:@"ready"]);
    shortcut(menu,@"[");
    assert(host.activePane==b);
    shortcut(menu,@"]");
    assert(host.activePane==c);
    shortcut(menu,@"\r",NSEventModifierFlagShift);
    assert(host.zoomed && !c.hidden && a.hidden && b.hidden);
    assert(NSEqualRects(c.frame,host.bounds));
    shortcut(menu,@"\r",NSEventModifierFlagShift);
    assert(!host.zoomed && !a.hidden && !b.hidden);
    shortcut(menu,@"\uf700",NSEventModifierFlagOption|NSEventModifierFlagFunction|NSEventModifierFlagNumericPad);
    assert(host.activePane==b);
    const NSPoint click=NSMakePoint(34,34);
    [a mouseDown:mouse(host,NSEventTypeLeftMouseDown,click)];
    [a mouseUp:mouse(host,NSEventTypeLeftMouseUp,click)];
    assert(host.activePane==a && [win.title isEqualToString:small]);

    // A background exit must not close the tab or steal focus.
    type(c,@"q");
    WAIT(host.paneCount==2);
    assert(host.activePane==a && win.firstResponder==a);
    assert(b.frame.size.height==host.bounds.size.height);
    // DECSET 1004 goes to the selected PTY only, and permissions do not
    // follow focus across panes. No pasteboard data is read or written.
    win.fixtureKey=YES;
    [host windowDidBecomeKey:[NSNotification notificationWithName:NSWindowDidBecomeKeyNotification object:win]];
    WAIT([a.paneTitle isEqualToString:@"I1"]);
    assert([b.paneTitle isEqualToString:small]);
    auto clipboard=[[NSMenuItem alloc] initWithTitle:@"Clip" action:@selector(toggleClipboard:) keyEquivalent:@""];
    [a toggleClipboard:nil];
    assert([a validateMenuItem:clipboard] && clipboard.state==NSControlStateValueOn);
    shortcut(menu,@"]");
    WAIT([a.paneTitle isEqualToString:@"O2"] && [b.paneTitle isEqualToString:@"I1"]);
    assert([a validateMenuItem:clipboard] && clipboard.state==NSControlStateValueOff);
    win.fixtureKey=NO;
    [host windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:win]];
    WAIT([b.paneTitle isEqualToString:@"O2"]);
    assert([a.paneTitle isEqualToString:@"O2"]);
    shortcut(menu,@"[");
    shortcut(menu,@"\r",NSEventModifierFlagShift);
    assert(host.zoomed && b.hidden);
    type(b,@"z");
    shortcut(menu,@"]");
    assert(!host.zoomed && host.activePane==b && win.firstResponder==b);
    WAIT([win.title hasPrefix:@"z-"]);
    [host closePane:nil];
    assert(host.paneCount==1 && host.activePane==a && win.firstResponder==a);
    assert(NSEqualRects(a.frame,host.bounds));
    type(a,@"a");
    WAIT([win.title isEqualToString:large]);
    [host splitLeft:nil];
    assert(NSMaxX(host.activePane.frame)<NSMinX(a.frame));
    TerminalView* left=host.activePane;
    [host splitUp:nil];
    assert(NSMaxY(host.activePane.frame)<NSMinY(left.frame));
    [host togglePaneZoom:nil];
    [host closePane:nil];
    assert(!host.zoomed && host.activePane==left && !a.hidden);
    [host closePane:nil];
    assert(host.paneCount==1 && host.activePane==a);
    win.fixtureKey=YES;
    [host windowDidBecomeKey:[NSNotification notificationWithName:NSWindowDidBecomeKeyNotification object:win]];
    WAIT([a.paneTitle hasPrefix:@"I"]);
    [a toggleClipboard:nil];
    [host toggleFiles:nil];
    WAIT([a.paneTitle hasPrefix:@"O"]);
    assert([a validateMenuItem:clipboard] && clipboard.state==NSControlStateValueOff);
    [host toggleFiles:nil];
    WAIT([a.paneTitle hasPrefix:@"I"]);
    // No valid shell: split creation must not resize or discard the live pane.
    setenv("SHELL","/no/such/cube-shell",1);
    assert(![host trySplit:YES before:NO]);
    assert(host.paneCount==1 && host.activePane==a && NSEqualRects(a.frame,host.bounds));
    type(a,@"q");
    WAIT(!win.isVisible);
    [host shutdown];
}

int main(int argc,char** argv) {
    cube::Pty::handleSpawn(argc,argv);
    if (argc==2 && !strcmp(argv[1],"-i")) return child();
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!MTLCreateSystemDefaultDevice() || !NSScreen.mainScreen) return 77;
        auto path=NSBundle.mainBundle.executablePath;
        assert(path.isAbsolutePath);
        setenv("SHELL",path.fileSystemRepresentation,1);
        setenv("CUBE_FONT","Menlo",1);
        [NSApp finishLaunching];
        run();
    }
    puts("Cube pane PTY, layout, focus, zoom, isolation and lifetime passed");
}
