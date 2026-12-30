#import "Language.h"
#import "TerminalView.h"
#import "Mouse.hpp"
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <cube/pty.hpp>
#include <cassert>
#include <cstdio>
#include <cstring>
#include <termios.h>
#include <unistd.h>

using namespace cube;

static void links() {
    Screen s(14, 6);
    s.put_ascii("see (https://example.invalid/a(b)).", {});
    for (auto point : {NSMakePoint(5, 0), NSMakePoint(2, 1), NSMakePoint(0, 2)}) {
        auto url = mouse::link(s, point.x, point.y);
        assert([url.absoluteString isEqualToString:@"https://example.invalid/a(b)"]);
    }
    assert(!mouse::link(s, 0, 0) && !mouse::link(s, 6, 2));
    for (auto text : {"file:///tmp/x", "ftp://example.invalid", "javascript:alert(1)",
                      "javascript:https://example.invalid", "http://", "https://a:b@host.invalid"}) {
        s.reset();
        s.put_ascii(text, {});
        assert(!mouse::link(s, 2, 0));
    }
    s.reset();
    s.put_ascii("HTTP://example", {});
    s.carriage_return();
    s.linefeed({});
    s.put_ascii(".invalid", {});
    assert(!mouse::link(s, 1, 1));
    assert([[mouse::link(s, 2, 0).host lowercaseString] isEqualToString:@"example"]);
}

// Use isolated pasteboards and synthetic events. Never open a real URL,
// send global mouse events or write to the system clipboard.
@interface TerminalView (MouseTest)
- (BOOL)sendBytes:(std::string_view)bytes;
- (void)openWebURL:(NSURL*)url;
- (NSString*)selectedText;
- (void)scrollRows:(int)n;
@end

@interface MouseTerminal : TerminalView
@property(nonatomic) BOOL remoteFixture;
@property(nonatomic) BOOL capture;
@property(nonatomic, copy) NSString* sent;
@property(nonatomic, copy) NSURL* opened;
@end
@implementation MouseTerminal
- (BOOL)isRemote { return self.remoteFixture; }
- (BOOL)filesAvailable { return YES; }
- (BOOL)acceptsFileSource:(NSString*)key {
    return [key isEqualToString:self.remoteFixture ? @"remote" : @"local"];
}
- (BOOL)sendBytes:(std::string_view)bytes {
    if (!self.capture) return [super sendBytes:bytes];
    self.sent = [[NSString alloc] initWithBytes:bytes.data() length:bytes.size() encoding:NSUTF8StringEncoding];
    return YES;
}
- (void)openWebURL:(NSURL*)url { self.opened = url; }
@end

@interface UploadHost : NSObject
@property(copy) NSArray<NSString*>* upload;
@end
@implementation UploadHost
- (BOOL)terminal:(TerminalView*)view offerUpload:(NSArray<NSString*>*)paths {
    self.upload=paths;
    return YES;
}
@end

@interface DropFixture : NSObject
@property(nonatomic, strong) NSPasteboard* draggingPasteboard;
@property(nonatomic, weak) id draggingSource;
@end
@implementation DropFixture
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy; }
@end

@interface WheelFixture : NSObject
@property(nonatomic) NSPoint locationInWindow;
@property(nonatomic) CGFloat scrollingDeltaX, scrollingDeltaY;
@property(nonatomic) NSEventModifierFlags modifierFlags;
@end
@implementation WheelFixture
- (NSEventPhase)phase { return NSEventPhaseNone; }
- (BOOL)hasPreciseScrollingDeltas { return NO; }
@end

static void drops(MouseTerminal* view) {
    DropFixture* drag = [DropFixture new];
    id<NSDraggingInfo> info = (id)drag;
    NSPasteboard* board = drag.draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
    view.capture = YES;
    assert(([board writeObjects:@[[NSURL fileURLWithPath:@"/tmp/a b" isDirectory:NO],
                                  [NSURL fileURLWithPath:@"/tmp/c'd" isDirectory:NO]]]));
    assert([view draggingEntered:info] == NSDragOperationCopy && [view performDragOperation:info]);
    assert([view.sent isEqualToString:@"'/tmp/a b' '/tmp/c'\\''d'"]);
    view.sent = nil;
    assert(![view insertFilePaths:@[@"/tmp/bad\nname"]]);
    view.remoteFixture = YES;
    assert([view draggingEntered:info] == NSDragOperationNone && ![view performDragOperation:info]);
    assert(!view.sent);
    auto host=[UploadHost new];
    view.paneHost=(id<TerminalPaneHost>)host;
    assert([view draggingEntered:info]==NSDragOperationCopy && [view performDragOperation:info]);
    assert(([host.upload isEqual:@[@"/tmp/a b",@"/tmp/c'd"]] && !view.sent));
    view.paneHost=nil;

    [board clearContents];
    NSString* type = @"dev.cube.terminal.paths";
    NSDictionary* payload = @{@"source":@"remote", @"paths":@[@"/tmp/data $(id)"]};
    assert([board setPropertyList:payload forType:type]);
    assert(![view performDragOperation:info]); // external source claiming a workspace
    drag.draggingSource = view.window;
    view.remoteFixture = NO;
    assert(![view performDragOperation:info]);
    view.remoteFixture = YES;
    assert([view performDragOperation:info] && [view.sent isEqualToString:@"'/tmp/data $(id)'"]);
    auto item = ^NSPasteboardItem*(NSString* key, NSString* path) {
        auto pasteItem = [NSPasteboardItem new];
        NSDictionary* data = @{@"source":key, @"paths":@[path]};
        assert([pasteItem setPropertyList:data forType:type]);
        return pasteItem;
    };
    [board clearContents];
    assert(([board writeObjects:@[item(@"remote",@"/one"),item(@"remote",@"/two")]]));
    assert([view performDragOperation:info] && [view.sent isEqualToString:@"'/one' '/two'"]);
    [board clearContents];
    assert(([board writeObjects:@[item(@"remote",@"/one"),item(@"other",@"/two")]]));
    view.sent = nil;
    assert(![view performDragOperation:info] && !view.sent);
    view.remoteFixture = NO;
    [board clearContents];
    assert([board setString:@"echo hello\n" forType:NSPasteboardTypeString]);
    assert(![view performDragOperation:info]);
    [board releaseGlobally];
    view.capture = NO;
}

static NSEvent* mouseEvent(NSView* view, NSEventType type, NSPoint p, NSEventModifierFlags mods = 0) {
    return [NSEvent mouseEventWithType:type location:[view convertPoint:p toView:nil]
        modifierFlags:mods timestamp:0 windowNumber:view.window.windowNumber context:nil
        eventNumber:0 clickCount:1 pressure:1];
}

static void waitUntil(BOOL (^condition)(), int line) {
    auto deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!condition() && deadline.timeIntervalSinceNow > 0) @autoreleasepool {
        auto event = [NSApp nextEventMatchingMask:NSEventMaskAny
            untilDate:[NSDate dateWithTimeIntervalSinceNow:0.01] inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
        [NSApp updateWindows];
    }
    if (!condition()) { std::fprintf(stderr, "mouse timeout at %d\n", line); std::abort(); }
}
#define WAIT(c) waitUntil(^BOOL{ return (c); }, __LINE__)

static int child() {
    termios mode{};
    if (tcgetattr(0, &mode)) return 2;
    cfmakeraw(&mode);
    if (tcsetattr(0, TCSANOW, &mode)) return 3;
    for (int i = 0; i < 80; ++i) dprintf(1, "line %d\r\n", i);
    dprintf(1, "\033[Hhttps://example.invalid/abc\033]2;mouse-ready\007");
    char c;
    if (read(0, &c, 1) != 1 || c != 'b') return 4;
    dprintf(1, "\033[?2004h\033]2;editing\007");
    if (read(0, &c, 1) != 1 || c != 't') return 4;
    dprintf(1, "\033[?1002h\033[?1006h\033]2;tracking\007");
    constexpr char expected[] = "\033[<0;1;1M\033[<0;1;1m";
    for (char ch : std::string_view(expected))
        if (read(0, &c, 1) != 1 || c != ch) return 5;
    dprintf(1, "\033]2;reported\007");
    constexpr char wheel[] = "\033[<64;1;1M\033[<64;1;1M\033[<64;1;1M"
                             "\033[<67;1;1M\033[<67;1;1M\033[<67;1;1M";
    for (char ch : std::string_view(wheel))
        if (read(0, &c, 1) != 1 || c != ch) return 6;
    dprintf(1, "\033]2;wheel\007");
    for (;;) pause();
}

static void run() {
    auto rect = NSMakeRect(0, 0, 740, 440);
    auto win = [[NSWindow alloc] initWithContentRect:rect
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    win.ignoresMouseEvents = YES;
    win.level = NSFloatingWindowLevel;
    win.hasShadow = NO;
    auto view = [[MouseTerminal alloc] initWithFrame:rect];
    win.contentView = view;
    Launch launch;
    setenv("CUBE_SSH_INTEGRATION", "0", 1);
    setenv("SHELL", NSBundle.mainBundle.executablePath.fileSystemRepresentation, 1);
    assert([view start:&launch]);
    auto screen = NSScreen.mainScreen.frame;
    auto corner = NSMakePoint(NSMaxX(screen)-64, NSMinY(screen)+72-NSHeight(rect));
    [win setFrameOrigin:corner];
    [win orderFrontRegardless];
    [win setFrameOrigin:corner];
    [view requestFrame];
    WAIT([view.paneTitle isEqualToString:@"mouse-ready"]);
    drops(view);

    auto p = NSMakePoint(14, 14);
    auto menu = [view menuForEvent:mouseEvent(view, NSEventTypeRightMouseDown, p)];
    for (NSString* title in @[@"Copy", @"Paste", @"Select All", @"Open Link", @"Copy Link"])
        assert([menu itemWithTitle:title].target == view);
    assert([menu itemWithTitle:@"Command & Vim Guide…"].action == NSSelectorFromString(@"showCommandHints:"));
    assert([menu itemWithTitle:@"Keyboard Shortcuts…"].action == NSSelectorFromString(@"showShortcuts:"));
    assert([menu itemWithTitle:@"Show Files"].action == NSSelectorFromString(@"toggleFiles:"));
    [CubeLanguage setPreference:@"zh-Hans"];
    auto translated = [view menuForEvent:mouseEvent(view, NSEventTypeRightMouseDown, p)];
    assert([translated itemWithTitle:@"打开链接"].target == view);
    assert([translated itemWithTitle:@"命令指南与 Vim 操作…"].action == NSSelectorFromString(@"showCommandHints:"));
    [CubeLanguage setPreference:@"en"];
    auto click = ^(NSEventModifierFlags flags) {
        [view mouseDown:mouseEvent(view, NSEventTypeLeftMouseDown, p, flags)];
        [view mouseUp:mouseEvent(view, NSEventTypeLeftMouseUp, p, flags)];
    };
    click(NSEventModifierFlagCommand);
    assert([view.opened.absoluteString isEqualToString:@"https://example.invalid/abc"]);
    view.opened = nil;
    [view insertText:@"b" replacementRange:NSMakeRange(NSNotFound, 0)];
    WAIT([view.paneTitle isEqualToString:@"editing"]);
    view.capture = YES;
    click(NSEventModifierFlagOption);
    assert([view.sent hasPrefix:@"\033[D"]);
    assert([view insertFilePaths:@[@"/tmp/a b"]]);
    assert([view.sent isEqualToString:@"\033[200~'/tmp/a b'\033[201~"]);
    view.capture = NO;
    [view scrollRows:10];
    CALayer* thumb = view.layer.sublayers.firstObject;
    WAIT(!thumb.hidden);
    auto grab = NSMakePoint(NSMidX(thumb.frame), NSMidY(thumb.frame));
    auto bottom = NSMakePoint(grab.x, NSHeight(rect)-1);
    [view mouseDown:mouseEvent(view, NSEventTypeLeftMouseDown, grab)];
    [view mouseDragged:mouseEvent(view, NSEventTypeLeftMouseDragged, bottom)];
    [view mouseUp:mouseEvent(view, NSEventTypeLeftMouseUp, bottom)];
    WAIT(thumb.hidden);
    [view insertText:@"t" replacementRange:NSMakeRange(NSNotFound, 0)];
    WAIT([view.paneTitle isEqualToString:@"tracking"]);
    click(NSEventModifierFlagCommand);
    WAIT([view.paneTitle isEqualToString:@"reported"]);
    assert(!view.opened);
    [view mouseDown:mouseEvent(view, NSEventTypeLeftMouseDown, p, NSEventModifierFlagShift)];
    [view mouseDragged:mouseEvent(view, NSEventTypeLeftMouseDragged, NSMakePoint(70, 14))];
    [view mouseUp:mouseEvent(view, NSEventTypeLeftMouseUp, NSMakePoint(70, 14))];
    assert([[view selectedText] hasPrefix:@"https"]);
    auto wheel = [WheelFixture new];
    wheel.locationInWindow = [view convertPoint:p toView:nil];
    wheel.scrollingDeltaY = -1;
    wheel.modifierFlags = NSEventModifierFlagShift;
    [view scrollWheel:(id)wheel];
    wheel.modifierFlags = 0;
    wheel.scrollingDeltaY = 1;
    [view scrollWheel:(id)wheel];
    wheel.scrollingDeltaY = 0;
    wheel.scrollingDeltaX = -1;
    [view scrollWheel:(id)wheel];
    WAIT([view.paneTitle isEqualToString:@"wheel"]);
    [view shutdown];
    [win close];
}

int main(int argc, char** argv) {
    cube::Pty::handleSpawn(argc, argv);
    if (argc == 2 && !std::strcmp(argv[1], "-i")) return child();
    @autoreleasepool {
        links();
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!MTLCreateSystemDefaultDevice() || !NSScreen.mainScreen) return 77;
        [NSApp finishLaunching];
        run();
    }
}
