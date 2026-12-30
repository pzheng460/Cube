#import "Language.h"
#import "ShortcutGuide.h"
#include <cassert>
#include <cstdio>

// Only the test panel's content view is rendered, never the desktop.
static NSWindow* parent;
static NSPanel* panel;
static NSString* context;
static NSString* output;
static BOOL compact;

@interface ShortcutGuide (Test)
- (void)displayPanel:(NSPanel*)window compact:(BOOL)isCompact;
@end

@interface TestGuide : ShortcutGuide
@end
@implementation TestGuide
+ (BOOL)holdEnabled { return YES; }
- (void)displayPanel:(NSPanel*)window compact:(BOOL)isCompact {
    panel = window;
    compact = isCompact;
    assert(window.ignoresMouseEvents == isCompact);
    window.alphaValue = 0;
    window.ignoresMouseEvents = YES;
    [super displayPanel:window compact:isCompact];
}
@end

@interface TestApplication : NSApplication
@end
@implementation TestApplication
- (NSWindow*)keyWindow { return panel.visible && !compact ? panel : (parent ?: super.keyWindow); }
- (NSWindow*)mainWindow { return parent ?: super.mainWindow; }
- (BOOL)isActive { return parent ? YES : super.isActive; }
@end

@interface TestTerminal : NSView
@end
@implementation TestTerminal
- (BOOL)acceptsFirstResponder { return YES; }
- (void)keyDown:(NSEvent*)e {}
- (void)mouseDown:(NSEvent*)e {}
@end

static void pump(double seconds) {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static void screenshot(NSString* name) {
    if (!output) return;
    NSView* v = panel.contentView;
    [v layoutSubtreeIfNeeded];
    [v displayIfNeeded];
    auto bitmap = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:bitmap];
    auto png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    assert([png writeToFile:[output stringByAppendingPathComponent:name] atomically:YES]);
}

static void menu(NSString* name, NSArray<NSArray<NSString*>*>* items) {
    auto group = [NSApp.mainMenu addItemWithTitle:name action:nil keyEquivalent:@""];
    group.submenu = [[NSMenu alloc] initWithTitle:name];
    for (NSArray<NSString*>* item in items)
        [group.submenu addItemWithTitle:item[0] action:NSSelectorFromString(item[1]) keyEquivalent:item[2]];
}

static NSString* listing() {
    return [[(id)panel.delegate valueForKey:@"document"] accessibilityLabel];
}
static void search(NSString* term) {
    auto field = (NSTextView*)panel.firstResponder;
    assert([field isKindOfClass:NSTextView.class]);
    [field selectAll:nil];
    [field insertText:term replacementRange:NSMakeRange(NSNotFound,0)];
}
static void flags(NSEventModifierFlags modifiers, unsigned short code=55) {
    auto e = [NSEvent keyEventWithType:NSEventTypeFlagsChanged location:NSZeroPoint
        modifierFlags:modifiers timestamp:0 windowNumber:parent.windowNumber context:nil
        characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:code];
    [NSApp sendEvent:e];
}

static void run() {
    parent = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,964,702)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    parent.releasedWhenClosed = NO;
    parent.alphaValue = 0;
    parent.ignoresMouseEvents = YES;
    auto terminal = [[TestTerminal alloc] initWithFrame:parent.contentView.bounds];
    parent.contentView = terminal;
    [parent makeKeyAndOrderFront:nil];
    [parent makeFirstResponder:terminal];
    NSApp.mainMenu = [NSMenu new];
    menu(@"Cube",@[@[@"Keyboard Shortcuts…",@"showShortcuts:",@"/"]]);
    menu(@"Shell",@[@[@"Command Palette…",@"commandPalette:",@"P"],
        @[@"Command Guide",@"showCommandHints:",@"L"], @[@"New Tab",@"newTab:",@"t"], @[@"New Window",@"newWindow:",@"n"],
        @[@"New Local Tab",@"newLocalTab:",@"t"], @[@"Connect via SSH…",@"connectToHost:",@"K"],
        @[@"Reconnect SSH",@"reconnect:",@"r"], @[@"Open tmux Session…",@"newMux:",@"T"]]);
    auto shell = [NSApp.mainMenu itemWithTitle:@"Shell"].submenu;
    [shell itemWithTitle:@"New Local Tab"].keyEquivalentModifierMask =
        NSEventModifierFlagOption | NSEventModifierFlagCommand;
    menu(@"View",@[@[@"Show Files",@"toggleFiles:",@"E"],
        @[@"Switch Focus Between Files and Terminal",@"focusFiles:",@"e"]]);
    auto view = [NSApp.mainMenu itemWithTitle:@"View"].submenu;
    [view itemWithTitle:@"Switch Focus Between Files and Terminal"].keyEquivalentModifierMask =
        NSEventModifierFlagOption | NSEventModifierFlagCommand;
    menu(@"Split",@[@[@"Split Right",@"splitRight:",@"d"], @[@"Split Down",@"splitDown:",@"D"],
        @[@"Previous Split",@"selectPreviousPane:",@"["], @[@"Next Split",@"selectNextPane:",@"]"]]);
    [TestGuide installWithContext:^NSString*(NSWindow* w) { return w==parent ? context : nil; }];
    context = @"Files";
    [TestGuide showForWindow:parent context:context];
    assert(panel.visible && !compact && panel.canBecomeKeyWindow);
    assert([listing() containsString:@"Split Right"] && [listing() containsString:@"Rename"]);
    assert([listing() hasPrefix:@"Files\nShow Files  ⇧|⌘|E"]);
    NSView* document=[(id)panel.delegate valueForKey:@"document"];
    [(NSTextView*)panel.firstResponder doCommandBySelector:@selector(moveDown:)];
    assert(document.visibleRect.origin.y>0);
    [(NSTextView*)panel.firstResponder doCommandBySelector:@selector(moveUp:)];
    assert(document.visibleRect.origin.y==0);
    screenshot(@"files.png");
    search(@"vim");
    assert([listing() containsString:@"Command Guide"]);
    search(@"分屏");
    assert([listing() containsString:@"Split Right"] && ![listing() containsString:@"Rename"]);
    screenshot(@"search.png");
    search(@"cmd+d");
    assert([listing() containsString:@"Split Right"]);
    search(@"上移");
    assert([listing() containsString:@"Move up  K|or|↑"]);
    search(@"unmatched word");
    assert(![listing() containsString:@"New Tab"]);
    [(NSTextView*)panel.firstResponder doCommandBySelector:@selector(cancelOperation:)];
    assert(!panel.visible && parent.firstResponder==terminal);
    auto item = [shell itemWithTitle:@"New Tab"];
    item.title = @"New Remote Tab";
    item.keyEquivalent = @"b";
    context = @"SSH";
    [TestGuide showForWindow:parent context:context];
    assert([listing() hasPrefix:@"SSH & tmux\nNew Remote Tab  ⌘|B"]);
    item.title = @"New Tab";
    item.keyEquivalent = @"t";
    [TestGuide showForWindow:parent context:context];
    assert(!panel.visible);
    [TestGuide showForWindow:parent context:context];
    screenshot(@"ssh.png");
    [TestGuide showForWindow:parent context:context];

    // Use process-local events only. A chord or early release cancels the timer.
    constexpr auto cmd = NSEventModifierFlagCommand;
    flags(cmd);
    flags(0);
    pump(0.75);
    assert(!panel.visible);
    flags(cmd);
    flags(cmd | NSEventModifierFlagShift,56);
    flags(cmd,56);
    pump(0.85);
    assert(!panel.visible);
    flags(0);
    flags(cmd);
    pump(0.85);
    assert(compact && panel.visible && !panel.canBecomeKeyWindow && parent.firstResponder==terminal);
    screenshot(@"hold-ssh.png");
    flags(0);
    assert(!panel.visible);
    context=@"Terminal";
    flags(cmd);
    pump(0.85);
    assert(panel.visible && compact);
    screenshot(@"hold-terminal.png");
    auto e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:parent.windowNumber context:nil characters:@"g"
        charactersIgnoringModifiers:@"g" isARepeat:NO keyCode:5];
    // An accessory app doesn't receive keyDown: in the background. Verify
    // that AppKit's local dispatch still sees the exact original event.
    __block BOOL delivered=NO;
    id token=[NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent*(NSEvent* key) {
        delivered=key==e;
        return key;
    }];
    [NSApp sendEvent:e];
    [NSEvent removeMonitor:token];
    assert(!panel.visible && delivered);
    flags(0);
    context=@"Files";
    flags(cmd);
    pump(0.85);
    assert(panel.visible && compact);
    screenshot(@"hold-files.png");
    [NSApp sendEvent:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(8,8)
        modifierFlags:0 timestamp:0 windowNumber:parent.windowNumber context:nil eventNumber:1
        clickCount:1 pressure:1]];
    assert(!panel.visible);
    flags(0);
    [TestGuide showForWindow:parent context:@"Terminal"];
    screenshot(@"terminal.png");
    [CubeLanguage setPreference:@"zh-Hans"];
    assert([panel.title isEqual:@"快捷键"] && [listing() containsString:@"重命名"]);
    assert([listing() containsString:@"鼠标与链接"]);
    [CubeLanguage setPreference:@"en"];
    assert([listing() containsString:@"Rename"]);
    [parent close];
    assert(!panel.visible);
    [TestGuide installWithContext:nil];
    parent=nil;
}
int main(int argc, char** argv) {
    @autoreleasepool {
        if (argc==2) output=[NSString stringWithUTF8String:argv[1]];
        [TestApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!NSScreen.mainScreen) return 77;
        [NSApp finishLaunching];
        run();
        puts("Shortcut contexts, search, key delivery and transient hints passed");
    }
}
