#import "Language.h"
#import "view_snapshot.h"
#import "CommandPalette.h"
#import "CommandGuide.h"
#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>

// Use the real AppKit field editor, table and responder chain. No app activation,
// system event injection, user SSH configuration or preferences changes.
@interface CommandPalette (Storage)
+ (NSArray*)storedConnections;
+ (void)saveConnections:(NSArray*)records;
+ (NSString*)sshHome;
- (void)showPanel:(NSPanel*)panel;
@end

static NSArray* saved;
static NSString* tempHome;
static NSPanel* panel;
static NSWindow* parent;
static NSArray* connections;
static NSString* selectedAction;
static NSString* inserted;
static int historyReads;

// A non-activated accessory has no system key window. Supply its two test
// windows to AppKit's normal targetForAction: / sendAction: lookup.
@interface FixtureApplication : NSApplication
@end
@implementation FixtureApplication
- (NSWindow*)keyWindow { return panel.visible ? panel : (parent ?: super.keyWindow); }
- (NSWindow*)mainWindow { return parent ?: super.mainWindow; }
- (BOOL)sendAction:(SEL)action to:(id)target from:(id)sender {
    assert(action != NSSelectorFromString(@"insertShellCommand:")); // No focus-based dispatch.
    return [super sendAction:action to:target from:sender];
}
@end

@interface FixturePalette : CommandPalette
@end
@implementation FixturePalette
+ (NSArray*)storedConnections { ++historyReads; return saved; }
+ (void)saveConnections:(NSArray*)records { saved = [records copy]; }
+ (NSString*)sshHome { return tempHome; }
- (void)showPanel:(NSPanel*)window {
    panel = window;
    window.alphaValue = 0;
    window.ignoresMouseEvents = YES;
    [super showPanel:window];
}
@end

static void display(NSWindow* window, BOOL hostsOnly);

@interface FixtureTerminal : NSView <NSMenuItemValidation>
@property(nonatomic,weak) FixtureTerminal* activePane;
@property(nonatomic) uint64_t commandGeneration;
@property(nonatomic) BOOL isVimForeground;
@end
@implementation FixtureTerminal
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)validateMenuItem:(NSMenuItem*)item { return item.action != @selector(splitDown:); }
- (void)commandPalette:(id)sender { display(self.window, NO); }
- (void)connectToHost:(id)sender { display(self.window, YES); }
- (void)showCommandHints:(id)sender { [FixturePalette showShellCommandsForWindow:self.window]; }
- (void)insertShellCommand:(NSString*)text {
    assert(!panel.visible && NSApp.keyWindow == self.window && self.window.firstResponder == self);
    assert(!inserted && [text isKindOfClass:NSString.class]);
    assert([text rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location == NSNotFound);
    inserted = [text copy];
}
- (void)newTab:(id)sender { selectedAction = NSStringFromSelector(_cmd); }
- (void)newWindow:(id)sender { selectedAction = NSStringFromSelector(_cmd); }
- (void)newLocalTab:(id)sender { selectedAction = NSStringFromSelector(_cmd); }
- (void)splitRight:(id)sender { selectedAction = NSStringFromSelector(_cmd); }
- (void)splitDown:(id)sender { selectedAction = NSStringFromSelector(_cmd); }
- (void)newSSH:(id)sender { selectedAction = NSStringFromSelector(_cmd); }
- (void)newMux:(id)sender { selectedAction = NSStringFromSelector(_cmd); }
- (void)reconnect:(id)sender { selectedAction = NSStringFromSelector(_cmd); }
- (void)stopReconnect:(id)sender { selectedAction = NSStringFromSelector(_cmd); }
- (void)sshDetails:(id)sender { selectedAction = NSStringFromSelector(_cmd); }
@end

static void display(NSWindow* window, BOOL hostsOnly) {
    selectedAction = nil;
    connections = nil;
    inserted = nil;
    panel = nil;
    [FixturePalette showForWindow:window hostsOnly:hostsOnly
                          connect:^(NSString* host, NSString* port, NSString* session, BOOL plain) {
        assert(!connections);
        connections = @[host,port,session,@(plain)];
    }];
    assert(panel && panel.visible && panel.alphaValue == 0);
    assert([panel.firstResponder isKindOfClass:NSTextView.class]);
}

static void show(NSWindow* window, BOOL hostsOnly) {
    // Route the same menu selectors as the application inside the test process.
    NSMenu* menu = [NSMenu new];
    NSString* key = hostsOnly ? @"K" : @"P";
    SEL selector = hostsOnly ? @selector(connectToHost:) : @selector(commandPalette:);
    [menu addItemWithTitle:key action:selector keyEquivalent:key];
    auto e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand | NSEventModifierFlagShift
        timestamp:0 windowNumber:window.windowNumber context:nil characters:key
        charactersIgnoringModifiers:key isARepeat:NO keyCode:hostsOnly ? 40 : 35];
    assert([menu performKeyEquivalent:e] && panel.visible);
}

static NSTextView* editor() { return (NSTextView*)panel.firstResponder; }
static void type(NSString* s) {
    [editor() selectAll:nil];
    [editor() insertText:s replacementRange:NSMakeRange(NSNotFound,0)];
}
static void command(SEL action) { [editor() doCommandBySelector:action]; }
static NSString* selected() {
    return [[(id)panel.delegate valueForKey:@"selected"] valueForKey:@"name"];
}

static CommandGuide* guide() {
    auto browser=(CommandGuide*)[(id)panel.delegate valueForKey:@"guide"];
    assert(browser);
    return browser;
}
static void topic(NSString* name) {
    NSSegmentedControl* tabs=guide().tabs;
    for (NSInteger i=0;i<tabs.segmentCount;++i) if ([[tabs labelForSegment:i] isEqual:name]) {
        tabs.selectedSegment=i;
        assert([tabs sendAction:tabs.action to:tabs.target]);
        return;
    }
    assert(false);
}
static void run(NSString* preview) {
    char directory[] = "/tmp/cube-palette-XXXXXX";
    assert(mkdtemp(directory));
    tempHome = [NSString stringWithUTF8String:directory];
    auto ssh = std::filesystem::path(directory) / ".ssh";
    std::filesystem::create_directories(ssh);
    std::ofstream(ssh / "config") << "HoSt host2 test-stage *.ignored\n";
    auto w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,800,600)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    w.alphaValue = 0;
    w.ignoresMouseEvents = YES;
    auto terminal = [[FixtureTerminal alloc] initWithFrame:w.contentView.bounds];
    terminal.activePane = terminal;
    terminal.commandGeneration = 1;
    w.contentView = terminal;
    parent = w;
    [w makeKeyAndOrderFront:nil];
    assert([w makeFirstResponder:terminal]);

    saved = @[@"bad",@{@"port":@1}];
    for (int i=0;i<25;++i)
        [FixturePalette rememberHost:[NSString stringWithFormat:@"host%d",i] port:@"22" session:@"" plain:NO];
    assert(saved.count == 20);
    for (int i=0;i<2;++i)
        [FixturePalette rememberHost:@"host24" port:@"2200" session:@"work" plain:NO];
    [FixturePalette rememberHost:@"host24" port:@"2200" session:@"" plain:NO];
    [FixturePalette rememberHost:@"host24" port:@"2200" session:@"" plain:YES];
    assert(saved.count==20 && [saved[0][@"plain"] boolValue] && ![saved[1][@"plain"] boolValue]);
    show(w,YES);
    auto deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (![(id)panel.delegate valueForKey:@"aliases"] && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    assert([[(id)panel.delegate valueForKey:@"aliases"] count] == 2);
    assert([selected() isEqual:@"host24"]);
    type(@"ssh config");
    assert([selected() isEqual:@"Edit SSH Config…"] && !connections);
    [CubeLanguage setPreference:@"zh-Hans"];
    assert([selected() isEqual:@"编辑 SSH 配置…"] && !connections);
    [CubeLanguage setPreference:@"en"];
    assert([selected() isEqual:@"Edit SSH Config…"]);
    type(@"host2");
    assert([selected() isEqual:@"host2"]); // Exact alias wins over recent prefix.
    command(@selector(moveDown:));
    assert(![selected() isEqual:@"host2"]);
    command(@selector(moveUp:));
    assert([selected() isEqual:@"host2"] && !connections);
    command(@selector(insertNewline:));
    assert(([connections isEqual:@[@"host2",@"",@"",@NO]]));
    assert(!panel.visible && w.firstResponder==terminal);

    show(w,YES);
    command(@selector(insertNewline:));
    assert(([connections isEqual:@[@"host24",@"2200",@"",@YES]]));
    show(w,YES);
    auto forget = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:panel.windowNumber
        context:nil characters:@"\x7f" charactersIgnoringModifiers:@"\x7f" isARepeat:NO keyCode:51];
    assert([panel performKeyEquivalent:forget] && saved.count==19 && !connections);
    command(@selector(moveDown:));
    command(@selector(insertNewline:));
    assert(([connections isEqual:@[@"host24",@"2200",@"work",@NO]]));

    show(w,YES);
    type(@"me@test.invalid");
    assert(!connections);
    command(@selector(insertNewline:));
    assert(([connections isEqual:@[@"me@test.invalid",@"",@"",@NO]]));
    show(w,NO);
    type(@"split down");
    assert(!selected());
    command(@selector(cancelOperation:));
    assert(!connections && !selectedAction && !panel.visible);
    NSDictionary* actions = @{@"new tab":@"newTab:", @"new window":@"newWindow:",
        @"local tab":@"newLocalTab:", @"spri":@"splitRight:", @"adv ssh":@"newSSH:",
        @"tmux":@"newMux:", @"reconnect ssh":@"reconnect:", @"stop":@"stopReconnect:",
        @"ssh details":@"sshDetails:"};
    for (NSString* query in actions) {
        show(w,NO);
        type(query);
        auto matched = selected();
        command(@selector(insertNewline:));
        if (![selectedAction isEqual:actions[query]])
            NSLog(@"query %@ matched %@ got %@ key %@ target %@",query,matched,selectedAction,
                  NSApp.keyWindow,[NSApp targetForAction:NSSelectorFromString(actions[query])]);
        assert([selectedAction isEqual:actions[query]]);
        assert(w.firstResponder==terminal && !panel.visible);
    }
    // Existing actions retain priority. Shell matches are appended only to
    // a nonempty general search, never to the SSH picker.
    show(w,YES);
    type(@"git status");
    assert(!selected() && !inserted && !connections);
    command(@selector(cancelOperation:));
    show(w,NO);
    type(@"git");
    assert([selected() isEqual:@"git status"] && !inserted);
    command(@selector(moveDown:));
    assert([selected() isEqual:@"git log"]);
    command(@selector(insertNewline:));
    assert([inserted isEqual:@"git log"] && !connections && !selectedAction);

    // Searching the general palette for an editor operation opens a lesson only.
    show(w,NO);
    type(@"怎么退出vim");
    assert([selected() isEqual:@"Quit the current window"]);
    [CubeLanguage setPreference:@"zh-Hans"];
    assert([selected() isEqual:@"退出当前窗口"]);
    command(@selector(insertNewline:));
    assert(guide().vimPage && [selected() isEqual:@"退出当前窗口"] && !inserted);
    command(@selector(cancelOperation:));
    // The action in the general palette opens the dedicated browser.
    show(w,NO);
    type(@"shell commands");
    assert([selected() containsString:@"Shell 命令"]);
    [CubeLanguage setPreference:@"en"];
    assert([selected() containsString:@"Shell Commands"]);
    int reads = historyReads;
    command(@selector(insertNewline:));
    assert(panel.visible && [selected() isEqual:@"pwd"]);
    auto capture=^(NSString* name) {
        if (preview) saveTestView(panel.contentView,[[preview stringByDeletingLastPathComponent] stringByAppendingPathComponent:name]);
    };
    assert(!guide().vimPage && !guide().pinned);
    for (NSString* name in @[@"Files",@"System",@"Remote",@"Dev",@"All"]) {
        topic(name);
        assert(selected().length);
    }
    topic(@"Start");
    assert([selected() isEqual:@"pwd"] && [guide().action.title containsString:@"Insert"]);
    capture(@"intro-en.png");
    [CubeLanguage setPreference:@"zh-Hans"];
    assert([selected() isEqual:@"pwd"] && [guide().action.title containsString:@"插入"]);
    capture(@"intro.png");
    for (NSString* name in @[@"文件",@"系统",@"远程",@"开发",@"全部"]) {
        topic(name);
        assert(selected().length);
    }
    topic(@"入门");
    type(@"怎么新建文件夹");
    assert([selected() isEqual:@"mkdir "] && !inserted);
    capture(@"mkdir.png");
    command(@selector(insertNewline:));
    assert(!panel.visible && [inserted isEqual:@"mkdir "]); // No example name or newline
    inserted=nil;
    [FixturePalette showShellCommandsForWindow:w];
    topic(@"Vim");
    assert(guide().vimPage && [selected() isEqual:@"开始打字（插入模式）"]);
    command(@selector(moveDown:));
    command(@selector(moveDown:));
    assert([selected() isEqual:@"保存并退出"]);
    [CubeLanguage setPreference:@"en"];
    assert([selected() isEqual:@"Save and quit"] && [guide().help.stringValue containsString:@"Vim"]);
    capture(@"vim-en.png");
    [CubeLanguage setPreference:@"zh-Hans"];
    assert([selected() isEqual:@"保存并退出"]);
    capture(@"vim.png");
    type(@"怎么退出vim");
    assert([selected() isEqual:@"退出当前窗口"]);
    type(@":q!");
    assert([selected() isEqual:@"不保存退出"]);
    [CubeLanguage setPreference:@"en"];
    assert([selected() isEqual:@"Quit without saving"]);
    [CubeLanguage setPreference:@"zh-Hans"];
    assert([selected() isEqual:@"不保存退出"]);
    capture(@"discard.png");
    command(@selector(insertNewline:));
    assert(!panel.visible && !inserted && !connections);

    // With a local editor in the foreground even a Shell row must stay read-only.
    terminal.isVimForeground=YES;
    [FixturePalette showShellCommandsForWindow:w];
    assert(guide().vimPage);
    topic(@"入门");
    assert([selected() isEqual:@"pwd"]);
    command(@selector(insertNewline:));
    assert(!inserted && !panel.visible);
    terminal.isVimForeground=NO;
    [FixturePalette showShellCommandsForWindow:w];
    type(@"复制一行");
    assert([selected() isEqual:@"复制一行"]);
    [guide().pin performClick:nil];
    assert(panel.visible && guide().pinned && w.firstResponder==terminal);
    [guide().action performClick:nil];
    assert(panel.visible && !inserted);
    [guide().close performClick:nil];
    assert(!panel.visible && !inserted);
    [FixturePalette showShellCommandsForWindow:w];
    if (preview) { type(@"git"); saveTestView(panel.contentView,preview); }
    type(@"隐藏文件");
    assert([selected() isEqual:@"ls -la"]);
    type(@"hidden files");
    assert([selected() isEqual:@"ls -la"] && !inserted);
    type(@"ssh -p");
    assert([selected() isEqual:@"ssh -p "]);
    command(@selector(insertNewline:));
    assert([inserted isEqual:@"ssh -p "] && !connections && !selectedAction);
    assert(reads == historyReads);

    inserted = nil;
    [FixturePalette showShellCommandsForWindow:w];
    type(@"git status");
    // SSH ended and returned to a local shell in the same view.
    terminal.commandGeneration += 1;
    command(@selector(insertNewline:));
    assert(panel.visible && !inserted && [selected() isEqual:@"git status"]);
    command(@selector(cancelOperation:));
    assert(!panel.visible && !inserted && w.firstResponder == terminal);

    // Switching to another pane with the same generation is also stale.
    show(w,NO);
    type(@"git status");
    auto other = [[FixtureTerminal alloc] initWithFrame:NSZeroRect];
    other.commandGeneration = terminal.commandGeneration;
    [terminal addSubview:other];
    terminal.activePane = other;
    command(@selector(insertNewline:));
    assert(panel.visible && !inserted);
    command(@selector(cancelOperation:));
    terminal.activePane = terminal;
    [other removeFromSuperview];
    [FixturePalette showShellCommandsForWindow:w];
    type(@"git status");
    command(@selector(insertNewline:));
    assert(!panel.visible && [inserted isEqual:@"git status"]);
    show(w,YES);
    [w close];
    parent = nil;
    assert(!panel.visible && !connections);
    std::filesystem::remove_all(directory);
}

int main(int argc,char** argv) {
    @autoreleasepool {
        setenv("CUBE_LANGUAGE","en",1);
        [CubeLanguage setPreference:@"en"];
        [FixtureApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!NSScreen.mainScreen) return 77;
        [NSApp finishLaunching];
        run(argc==2 ? [NSString stringWithUTF8String:argv[1]] : nil);
        puts("Palette field editor, host history and responder actions passed");
    }
}
