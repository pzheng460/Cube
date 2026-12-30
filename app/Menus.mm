#import "Menus.h"
#import "Language.h"
#import "PaneView.h"
#import "ShortcutGuide.h"

namespace {
NSMenu* submenu(NSMenu* bar, NSString* title, NSString* translated=nil) {
    NSString* key=title;
    if (translated) title=CubeText(title,translated);
    NSMenuItem* item = [bar addItemWithTitle:title action:nil keyEquivalent:@""];
    item.submenu = [[NSMenu alloc] initWithTitle:title];
    item.submenu.identifier=key;
    return item.submenu;
}
}

@implementation CubeMenus
+ (void)install {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(rebuild:)
                                                  name:CubeLanguageChanged object:nil];
    });
    [self rebuild:nil];
}
+ (void)chooseLanguage:(NSMenuItem*)item {
    [CubeLanguage setPreference:item.representedObject];
}
+ (void)rebuild:(NSNotification*)note {
    auto bar = [NSMenu new];
    auto app = submenu(bar,@"Cube");
    [app addItemWithTitle:CubeText(@"About Cube",@"关于 Cube") action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:CubeText(@"Settings…",@"设置…") action:@selector(showThemes:) keyEquivalent:@","];
    [app addItem:NSMenuItem.separatorItem];
    auto languages=submenu(app,@"Language",@"语言");
    NSArray* codes=@[@"system",@"en",@"zh-Hans"];
    NSArray* names=@[CubeText(@"Follow System",@"跟随系统"),@"English",@"简体中文"];
    for (NSUInteger i=0;i<codes.count;++i) {
        auto item=[languages addItemWithTitle:names[i] action:@selector(chooseLanguage:) keyEquivalent:@""];
        item.target=self;
        item.representedObject=codes[i];
        item.state=[CubeLanguage.preference isEqual:codes[i]] ? NSControlStateValueOn : NSControlStateValueOff;
    }
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:CubeText(@"Hide Cube",@"隐藏 Cube") action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:CubeText(@"Quit Cube",@"退出 Cube") action:@selector(terminate:) keyEquivalent:@"q"];
    auto shell = submenu(bar,@"Shell",@"终端");
    [shell addItemWithTitle:CubeText(@"Command Palette…",@"命令面板…") action:@selector(commandPalette:) keyEquivalent:@"P"];
    [shell addItemWithTitle:CubeText(@"Command & Vim Guide…",@"命令指南与 Vim 操作…") action:@selector(showCommandHints:) keyEquivalent:@"L"];
    [shell addItem:NSMenuItem.separatorItem];
    [shell addItemWithTitle:CubeText(@"New Window",@"新建窗口") action:@selector(newWindow:) keyEquivalent:@"n"];
    [shell addItemWithTitle:CubeText(@"New Tab",@"新建标签页") action:@selector(newTab:) keyEquivalent:@"t"];
    auto local = [shell addItemWithTitle:CubeText(@"New Local Tab",@"新建本地标签页") action:@selector(newLocalTab:) keyEquivalent:@"t"];
    local.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    [shell addItem:NSMenuItem.separatorItem];
    [shell addItemWithTitle:CubeText(@"Connect via SSH…",@"通过 SSH 连接…") action:@selector(connectToHost:) keyEquivalent:@"K"];
    [shell addItemWithTitle:CubeText(@"SSH Connection Options…",@"SSH 连接选项…") action:@selector(newSSH:) keyEquivalent:@""];
    [shell addItemWithTitle:CubeText(@"SSH Session Details…",@"SSH 会话详情…") action:@selector(sshDetails:) keyEquivalent:@""];
    [shell addItemWithTitle:CubeText(@"Open tmux Session…",@"打开 tmux 会话…") action:@selector(newMux:) keyEquivalent:@"T"];
    [shell addItemWithTitle:CubeText(@"Reconnect SSH",@"重新连接 SSH") action:@selector(reconnect:) keyEquivalent:@"r"];
    [shell addItemWithTitle:CubeText(@"Stop Automatic Reconnect",@"停止自动重连") action:@selector(stopReconnect:) keyEquivalent:@""];
    [shell addItemWithTitle:CubeText(@"Disconnect and Return to Local Shell",@"断开连接并返回本地终端") action:@selector(returnToShell:) keyEquivalent:@""];
    [shell addItem:NSMenuItem.separatorItem];
    [shell addItemWithTitle:CubeText(@"Close",@"关闭") action:@selector(closePane:) keyEquivalent:@"w"];
    auto edit = submenu(bar,@"Edit",@"编辑");
    [edit addItemWithTitle:CubeText(@"Cut",@"剪切") action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:CubeText(@"Copy",@"复制") action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:CubeText(@"Paste",@"粘贴") action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:CubeText(@"Select All",@"全选") action:@selector(selectAll:) keyEquivalent:@"a"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:CubeText(@"Clear Scrollback",@"清除滚动历史") action:@selector(clearHistory:) keyEquivalent:@"k"];
    [edit addItemWithTitle:CubeText(@"Use Option as Meta in This Pane",@"在当前分屏中将 Option 用作 Meta") action:@selector(toggleMeta:) keyEquivalent:@""];
    [edit addItemWithTitle:CubeText(@"Allow OSC 52 Clipboard Writes in This Pane",@"允许当前分屏通过 OSC 52 写入剪贴板") action:@selector(toggleClipboard:) keyEquivalent:@""];
    [PaneView installMenu:submenu(bar,@"Split",@"分屏")];
    auto view = submenu(bar,@"View",@"显示");
    [view addItemWithTitle:CubeText(@"Show Files",@"显示文件栏") action:@selector(toggleFiles:) keyEquivalent:@"E"];
    auto focus = [view addItemWithTitle:CubeText(@"Switch Focus Between Files and Terminal",@"在文件栏和终端之间切换焦点") action:@selector(focusFiles:) keyEquivalent:@"e"];
    focus.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
    [view addItemWithTitle:CubeText(@"Keyboard Shortcuts…",@"快捷键…") action:@selector(showShortcuts:) keyEquivalent:@"/"];
    auto hold = [view addItemWithTitle:CubeText(@"Hold ⌘ to Show Shortcuts",@"长按 ⌘ 显示快捷键") action:@selector(toggleHold:) keyEquivalent:@""];
    hold.target = ShortcutGuide.class;
    hold.state = ShortcutGuide.holdEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [view addItem:NSMenuItem.separatorItem];
    [view addItemWithTitle:CubeText(@"Larger Text",@"放大字号") action:@selector(zoomIn:) keyEquivalent:@"="];
    [view addItemWithTitle:CubeText(@"Smaller Text",@"缩小字号") action:@selector(zoomOut:) keyEquivalent:@"-"];
    [view addItemWithTitle:CubeText(@"Actual Size",@"重置字号") action:@selector(resetZoom:) keyEquivalent:@"0"];
    auto fs = [view addItemWithTitle:CubeText(@"Enter Full Screen",@"进入全屏") action:@selector(toggleFullScreen:) keyEquivalent:@"f"];
    fs.keyEquivalentModifierMask = NSEventModifierFlagControl | NSEventModifierFlagCommand;
    auto window = submenu(bar,@"Window",@"窗口");
    [window addItemWithTitle:CubeText(@"Minimize",@"最小化") action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window addItemWithTitle:CubeText(@"Zoom",@"缩放") action:@selector(performZoom:) keyEquivalent:@""];
    [window addItemWithTitle:CubeText(@"Show Previous Tab",@"显示上一个标签页") action:@selector(selectPreviousTab:) keyEquivalent:@"{"];
    [window addItemWithTitle:CubeText(@"Show Next Tab",@"显示下一个标签页") action:@selector(selectNextTab:) keyEquivalent:@"}"];
    [window addItemWithTitle:CubeText(@"Merge All Windows",@"合并所有窗口") action:@selector(mergeAllWindows:) keyEquivalent:@""];
    NSApp.mainMenu = bar;
    NSApp.windowsMenu = window;
}
@end
