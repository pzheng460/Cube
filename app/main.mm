#import "PaneView.h"
#import "ThemeEditor.h"
#import "Language.h"
#import "Menus.h"
#import "CubeThemes.h"
#import "ShortcutGuide.h"
#import "TransferQueue.h"
#import "CommandPalette.h"
#include <cube/pty.hpp>
#include <cstdio>
#include <cstring>
#include <unistd.h>

namespace {
cube::Launch launchCommand;
NSString* toolTip(SEL action) {
    if (action==@selector(toggleFiles:)) return CubeText(@"Toggle Files  ⇧⌘E",@"显示或隐藏文件栏  ⇧⌘E");
    if (action==@selector(showShortcuts:)) return CubeText(@"Keyboard Shortcuts  ⌘/",@"快捷键  ⌘/");
    return CubeText(@"Command & Vim Guide  ⇧⌘L",@"命令指南与 Vim 操作  ⇧⌘L");
}
}

@interface CubeDelegate : NSObject<NSApplicationDelegate>
@end

@implementation CubeDelegate {
    NSMutableSet<NSWindow*>* _windows;
    BOOL _waitingToQuit;
}
- (void)applicationDidFinishLaunching:(NSNotification*)note {
    _windows = [NSMutableSet set];
    [ShortcutGuide installWithContext:^NSString*(NSWindow* window) {
        if (![window.contentView isKindOfClass:PaneView.class]) return nil;
        return [(PaneView*)window.contentView shortcutContext];
    }];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowClosing:)
                                              name:NSWindowWillCloseNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(transfersChanged:)
                                              name:CubeTransfersChanged object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(languageChanged:)
                                              name:CubeLanguageChanged object:nil];
    [self openWindow:nil command:&launchCommand];
    launchCommand.workspace.reset(); // The tab owns the connection from here on.
    [NSApp activate];
}
- (void)languageChanged:(NSNotification*)note {
    for (NSWindow* window in _windows) {
        for (NSTitlebarAccessoryViewController* accessory in window.titlebarAccessoryViewControllers) {
            for (NSView* view in accessory.view.subviews) {
                if (![view isKindOfClass:NSButton.class]) continue;
                NSButton* button=(NSButton*)view;
                if (button.action!=@selector(showCommandHints:) && button.action!=@selector(showShortcuts:) &&
                    button.action!=@selector(toggleFiles:)) continue;
                button.toolTip=toolTip(button.action);
                button.accessibilityLabel=button.toolTip;
            }
        }
    }
}
- (void)windowClosing:(NSNotification*)note {
    NSWindow* window = note.object;
    if (![_windows containsObject:window]) return;
    // Ordering out the last visible window must not end a live PTY.
    // Wait until AppKit has completed a real close before releasing it.
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_windows removeObject:window];
        if (!self->_windows.count && !TransferQueue.shared.busy) [NSApp terminate:nil];
    });
}
- (void)transfersChanged:(NSNotification*)note {
    if (TransferQueue.shared.busy) return;
    if (_waitingToQuit) {
        _waitingToQuit=NO;
        [NSApp replyToApplicationShouldTerminate:YES];
    } else if (!_windows.count) [NSApp terminate:nil];
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication*)sender {
    if (!TransferQueue.shared.busy) return NSTerminateNow;
    auto alert=[NSAlert new];
    alert.messageText=CubeText(@"Files are still transferring",@"文件传输尚未完成");
    alert.informativeText=CubeText(@"Quitting now will cancel active and queued transfers.",@"现在退出会取消正在传输和排队中的任务。");
    [alert addButtonWithTitle:CubeText(@"Keep Transferring",@"继续传输")];
    [alert addButtonWithTitle:CubeText(@"Cancel Transfers and Quit",@"取消传输并退出")].hasDestructiveAction=YES;
    if ([alert runModal]!=NSAlertSecondButtonReturn) return NSTerminateCancel;
    if (!TransferQueue.shared.busy) return NSTerminateNow;
    _waitingToQuit=YES;
    [TransferQueue.shared cancelAll];
    return NSTerminateLater;
}
- (void)newWindow:(id)sender { [self openWindow:nil command:nullptr]; }
- (NSWindow*)terminalWindow {
    NSWindow* key = NSApp.keyWindow;
    if ([_windows containsObject:key]) return key;
    NSWindow* main = NSApp.mainWindow;
    return [_windows containsObject:main] ? main : nil;
}
- (void)newLocalTab:(id)sender { [self openWindow:self.terminalWindow command:nullptr]; }
- (void)newTab:(id)sender {
    NSWindow* parent = self.terminalWindow;
    TerminalView* active = [(PaneView*)parent.contentView activePane];
    if (!active) { [self newLocalTab:sender]; return; }
    auto profile = [active tabProfile];
    [self openWindow:parent command:&profile];
}
- (void)showThemes:(id)sender {
    NSWindow* parent=self.terminalWindow;
    TerminalView* pane=[(PaneView*)parent.contentView activePane];
    if (parent) [ThemeEditor showForWindow:parent host:pane.themeHost port:pane.themePort];
}
- (void)showShortcuts:(id)sender {
    NSWindow* parent = self.terminalWindow;
    if (parent) [ShortcutGuide showForWindow:parent context:[(PaneView*)parent.contentView shortcutContext]];
}
- (void)commandPalette:(id)sender { [self showPalette:NO]; }
- (void)showCommandHints:(id)sender {
    [CommandPalette showShellCommandsForWindow:self.terminalWindow];
}
- (void)connectToHost:(id)sender { [self showPalette:YES]; }
- (void)showPalette:(BOOL)hostsOnly {
    NSWindow* parent = self.terminalWindow;
    if (!parent) return;
    [CommandPalette showForWindow:parent hostsOnly:hostsOnly
        connect:^(NSString* host, NSString* port, NSString* session, BOOL plain) {
            if (![self->_windows containsObject:parent]) return;
            cube::Launch profile;
            profile.host = host.UTF8String;
            profile.port = port.UTF8String;
            profile.session = session.UTF8String;
            profile.noTmux = plain;
            if (!profile.host.empty() && profile.build()) {
                [self openWindow:parent command:&profile];
                return;
            }
            auto alert = [NSAlert new];
            alert.messageText = CubeText(@"Could not prepare SSH connection",@"无法准备 SSH 连接");
            alert.informativeText = CubeText(@"Check the host, port and session name in SSH Connection Options.",@"请在 SSH 连接选项中检查主机、端口和会话名称。");
            [alert runModal];
        }];
}
- (void)newWindowForTab:(id)sender { [self newTab:sender]; }
- (void)newSSH:(id)sender { [self showSessionDialog:YES]; }
- (void)newMux:(id)sender { [self showSessionDialog:NO]; }
- (void)showSessionDialog:(BOOL)remote {
    NSWindow* parent = self.terminalWindow;
    auto alert = [NSAlert new];
    alert.messageText = remote ? CubeText(@"Connect via SSH",@"通过 SSH 连接") : CubeText(@"Open tmux session",@"打开 tmux 会话");
    alert.informativeText = remote
        ? CubeText(@"Use your OpenSSH settings. Cube starts a separate tmux session when available. Enter a session name to create or join it.",@"沿用你的 OpenSSH 设置。远端支持 tmux 时，Cube 会自动启动独立会话。也可输入名称来创建或加入指定会话。")
        : CubeText(@"Create a local session or attach to an existing one.",@"创建新的本地会话或连接已有会话。");
    [alert addButtonWithTitle:remote ? CubeText(@"Connect",@"连接") : CubeText(@"Open",@"打开")];
    [alert addButtonWithTitle:CubeText(@"Cancel",@"取消")];
    auto field = [](NSString* placeholder) {
        auto text = [NSTextField textFieldWithString:@""];
        text.placeholderString = placeholder;
        [text.widthAnchor constraintGreaterThanOrEqualToConstant:224].active = YES;
        return text;
    };
    auto host = field(CubeText(@"user@host or SSH alias",@"用户@主机 或 SSH 别名"));
    auto port = field(CubeText(@"Use SSH config",@"使用 SSH 配置"));
    auto session = field(remote ? CubeText(@"Optional",@"可选") : CubeText(@"Session name",@"会话名称"));
    if (!remote) session.stringValue = @"main";
    auto plain = [NSButton checkboxWithTitle:CubeText(@"Plain SSH (no tmux)",@"普通 SSH（不使用 tmux）") target:nil action:nil];
    auto row = [](NSString* label,NSView* value) {
        return @[[NSTextField labelWithString:label],value];
    };
    auto grid = [NSGridView gridViewWithViews:remote
        ? @[row(CubeText(@"Host",@"主机"),host),row(CubeText(@"Port",@"端口"),port),row(@"tmux",session),row(@"",plain)] : @[row(CubeText(@"Session",@"会话"),session)]];
    grid.rowSpacing = 8;
    grid.frame = NSMakeRect(0,0,306,remote ? 122 : 26);
    alert.accessoryView = grid;
    alert.window.initialFirstResponder = remote ? host : session;
    while ([alert runModal] == NSAlertFirstButtonReturn) {
        cube::Launch profile;
        profile.host = host.stringValue.UTF8String;
        profile.port = port.stringValue.UTF8String;
        profile.session = session.stringValue.UTF8String;
        profile.noTmux = remote && plain.state==NSControlStateValueOn;
        if ((!remote || !profile.host.empty()) && profile.build()) {
            [self openWindow:parent command:&profile];
            return;
        }
        alert.informativeText = remote
            ? CubeText(@"Check the host and port. Use letters, digits, underscores and hyphens in session names. Leave the name blank for plain SSH.",@"请检查主机和端口。会话名可用字母、数字、下划线和连字符。普通 SSH 请留空。")
            : CubeText(@"Use letters, digits, underscores and hyphens. Start with a letter, digit or underscore.",@"可用字母、数字、下划线和连字符。请以字母、数字或下划线开头。");
    }
}
- (void)openWindow:(NSWindow*)parent command:(const cube::Launch*)command {
    NSRect rect = parent ? parent.contentView.bounds : NSMakeRect(0,0,942,632);
    auto style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                 NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    auto window = [[NSWindow alloc] initWithContentRect:rect styleMask:style
                                               backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    window.title = @"Cube";
    window.tabbingIdentifier = @"cube.shell";
    window.tabbingMode = NSWindowTabbingModeDisallowed;
    window.contentMinSize = NSMakeSize(280,146);
    window.backgroundColor = [NSColor colorWithSRGBRed:16./255 green:20./255 blue:25./255 alpha:1];
    window.titlebarAppearsTransparent = YES;
    window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    auto view = [[PaneView alloc] initWithFrame:rect];
    if (view) {
        window.contentView = view;
    }
    cube::Launch profile = command ? *command : cube::Launch{};
    if (!view || ![view start:&profile]) {
        NSString* reason = view && errno!=ENODEV ? [NSString stringWithUTF8String:strerror(errno)] : CubeText(@"Metal is unavailable on this display.",@"这台显示器不支持 Metal。");
        NSAlert* alert = [NSAlert new];
        alert.messageText = CubeText(@"Could not start Cube",@"无法启动 Cube");
        alert.informativeText = reason;
        [alert runModal];
        if (!_windows.count) [NSApp terminate:nil];
        return;
    }
    auto accessory = [NSTitlebarAccessoryViewController new];
    accessory.layoutAttribute = NSLayoutAttributeRight;
    accessory.view = [[NSView alloc] initWithFrame:NSMakeRect(0,0,96,24)];
    auto tool = ^(CGFloat x, NSString* symbol, id target, SEL action) {
        auto tip=toolTip(action);
        auto icon = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:tip];
        auto button = [NSButton buttonWithImage:icon target:target action:action];
        button.bordered = NO;
        button.toolTip = tip;
        button.frame = NSMakeRect(x,0,28,24);
        button.contentTintColor = NSColor.secondaryLabelColor;
        [accessory.view addSubview:button];
    };
    tool(0,@"sidebar.left",view,@selector(toggleFiles:));
    tool(30,@"keyboard",self,@selector(showShortcuts:));
    tool(60,@"book",self,@selector(showCommandHints:));
    [window addTitlebarAccessoryViewController:accessory];
    [_windows addObject:window];
    if (parent) {
        window.tabbingMode = NSWindowTabbingModePreferred;
        [parent addTabbedWindow:window ordered:NSWindowAbove];
    } else {
        [window center];
        if (NSApp.keyWindow) {
            NSRect frame = NSApp.keyWindow.frame;
            [window cascadeTopLeftFromPoint:NSMakePoint(frame.origin.x+22,NSMaxY(frame)-22)];
        }
    }
    [window makeKeyAndOrderFront:nil];
    [view requestFrame];
    window.tabbingMode = NSWindowTabbingModeAutomatic;
}
- (void)applicationWillTerminate:(NSNotification*)note {
    for (NSWindow* window in _windows) [(PaneView*)window.contentView shutdown];
}
@end

int main(int argc, char** argv) {
    cube::Pty::handleSpawn(argc,argv);
    @autoreleasepool {
        bool help = argc==2 && !strcmp(argv[1],"--help");
        if (help || !launchCommand.parse(argc,argv)) {
            fprintf(help ? stdout : stderr,
                    "Usage: Cube [--mode MODE] [-e program [args...]]\n"
                    "       Cube [--mode MODE] --tmux SESSION\n"
                    "       Cube [--mode MODE] --ssh [USER@]HOST [--port PORT] [--tmux SESSION | --no-tmux]\n"
                    "MODE: auto (default), performance, efficiency. --low-latency aliases --mode performance.\n"
                    "SSH uses tmux when available. New tabs and splits share the connection.\n");
            return help ? 0 : 2;
        }
        if ([NSFileManager.defaultManager.currentDirectoryPath isEqualToString:@"/"])
            [NSFileManager.defaultManager changeCurrentDirectoryPath:NSHomeDirectory()];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        __attribute__((objc_precise_lifetime)) CubeDelegate* delegate = [CubeDelegate new];
        NSApp.delegate = delegate;
        if (!launchCommand.performanceMode.empty())
            [CubeThemes setSessionPerformanceMode:[NSString stringWithUTF8String:launchCommand.performanceMode.c_str()]];
        [CubeMenus install];
        [NSApp run];
    }
    return 0;
}
