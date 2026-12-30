#import "CommandPalette.h"
#import "Language.h"
#import "CommandGuide.h"
#import "CubeThemes.h"
#import "PaneView.h"
#import <QuartzCore/QuartzCore.h>
#include "SSHHosts.hpp"
#include <algorithm>

namespace {
using Destination = NSDictionary<NSString*,id>;
using Connect = void (^)(NSString*, NSString*, NSString*, BOOL);
NSString* const historyKey = @"CubeRecentSSHHosts";
CommandPalette* current;
constexpr NSUInteger maxRecent = 20;

TerminalView* commandPane(NSWindow* parent) {
    auto host = (PaneView*)parent.contentView;
    return [host respondsToSelector:@selector(activePane)] ? host.activePane : nil;
}

Destination* destination(NSString* host, NSString* port = @"", NSString* session = @"", BOOL plain = NO) {
    return @{@"host":host, @"port":port ?: @"", @"session":session ?: @"", @"plain":@(plain)};
}

NSMutableArray<Destination*>* history(NSArray* records) {
    auto entries = [NSMutableArray<Destination*> array];
    for (id d in records) {
        if (![d isKindOfClass:NSDictionary.class]) continue;
        bool ok = true;
        for (NSString* key in @[@"host",@"port",@"session"])
            if (![d[key] isKindOfClass:NSString.class] || [d[key] length] > 255) ok = false;
        if (ok && [d[@"host"] length]) {
            BOOL plain = [d[@"plain"] isKindOfClass:NSNumber.class] && [d[@"plain"] boolValue];
            [entries addObject:destination(d[@"host"],d[@"port"],d[@"session"],plain)];
        }
        if (entries.count == maxRecent) break;
    }
    return entries;
}

NSColor* accent;
NSTextField* label(NSString* text, NSRect r, CGFloat points, NSFontWeight weight) {
    auto field = [NSTextField labelWithString:text];
    field.frame = r;
    field.font = [NSFont systemFontOfSize:points weight:weight];
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    return field;
}
NSImage* icon(NSString* symbol) {
    return [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
}
}

@interface PaletteEntry : NSObject
@property(copy) NSString *name, *hint, *symbol, *text;
@property(copy) NSString *english, *chinese;
@property(strong) CubeCommand* command;
@property(strong) CubeVimTip* tip;
@property SEL action;
@property(copy) Destination* target;
@property BOOL recent;
@property int score;
@end
@implementation PaletteEntry
@end

@interface CommandPalette () <NSWindowDelegate,NSTextFieldDelegate,NSTableViewDataSource,NSTableViewDelegate>
- (void)forget:(id)sender;
- (void)cancel:(id)sender;
- (void)toggleMode:(id)sender;
@end

@interface PalettePanel : NSPanel
@property(weak) CommandPalette* owner;
@end
@implementation PalettePanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
- (BOOL)performKeyEquivalent:(NSEvent*)e {
    const auto flags = e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    if (flags == NSEventModifierFlagCommand) {
        if (e.keyCode == 51) { [self.owner forget:nil]; return YES; }
        if ([e.charactersIgnoringModifiers isEqual:@"w"]) { [self.owner cancel:nil]; return YES; }
    }
    return [super performKeyEquivalent:e];
}
@end

@interface PaletteContent : NSView
@end
@implementation PaletteContent
- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return YES; }
@end

@interface PaletteRow : NSTableRowView
@end
@implementation PaletteRow
- (void)drawSelectionInRect:(NSRect)dirty {
    [[accent colorWithAlphaComponent:.16] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,1,1) xRadius:7 yRadius:7] fill];
}
@end

@implementation CommandPalette {
    __weak NSWindow* _parent;
    __weak TerminalView* _commandPane;
    uint64_t _commandGeneration;
    PalettePanel* _panel;
    NSTextField* _query;
    NSTableView* _table;
    NSButton *_mode, *_forget;
    NSTextField* _help;
    NSMutableArray<PaletteEntry*> *_rows, *_actions;
    NSArray<NSString*>* _aliases;
    NSString* _config;
    Connect _connect;
    BOOL _hostsOnly, _shellOnly, _navigated, _inVim;
    CommandGuide* _guide;
}

+ (NSArray*)storedConnections { return [NSUserDefaults.standardUserDefaults arrayForKey:historyKey]; }
+ (void)saveConnections:(NSArray*)records {
    [NSUserDefaults.standardUserDefaults setObject:records forKey:historyKey];
}
+ (NSString*)sshHome { return NSHomeDirectory(); }
- (void)showPanel:(NSPanel*)panel { [panel makeKeyAndOrderFront:nil]; }

+ (void)rememberHost:(NSString*)host port:(NSString*)port session:(NSString*)session plain:(BOOL)plain {
    if (!host.length || host.length > 255 || port.length > 255 || session.length > 255) return;
    auto d = destination(host,port,session,plain);
    auto recent = history([self storedConnections]);
    [recent removeObject:d];
    [recent insertObject:d atIndex:0];
    if (recent.count > maxRecent) [recent removeLastObject];
    [self saveConnections:recent];
}

+ (void)showShellCommandsForWindow:(NSWindow*)parent {
    if (!parent) return;
    if (current) {
        BOOL toggle = current->_shellOnly && current->_parent == parent;
        [current cancel:nil];
        if (toggle) return;
    }
    current = [self new];
    current->_parent = parent;
    current->_shellOnly = YES;
    [current present];
}

+ (void)showForWindow:(NSWindow*)parent hostsOnly:(BOOL)only connect:(Connect)connect {
    if (current && current->_shellOnly) [current cancel:nil];
    if (current) {
        if (current->_hostsOnly != only) [current toggleMode:nil];
        else [current cancel:nil];
        return;
    }
    if (!parent) return;
    current = [self new];
    current->_parent = parent;
    current->_connect = [connect copy];
    current->_hostsOnly = only;
    [current present];
}

- (void)addAction:(NSString*)action title:(NSString*)english chinese:(NSString*)chinese icon:(NSString*)symbol keys:(NSString*)hint {
    SEL sel = NSSelectorFromString(action);
    NSString* name = CubeText(english,chinese);
    // Resolve availability before the field editor takes over the key window.
    id receiver = [NSApp targetForAction:sel];
    if (!receiver) return;
    if ([receiver respondsToSelector:@selector(validateMenuItem:)]) {
        auto item = [[NSMenuItem alloc] initWithTitle:name action:sel keyEquivalent:@""];
        if (![receiver validateMenuItem:item]) return;
    }
    auto entry = [PaletteEntry new];
    entry.action = sel;
    entry.english = english;
    entry.chinese = chinese;
    entry.symbol = symbol;
    entry.hint = hint;
    [_actions addObject:entry];
}

- (void)collectActions {
    _actions = [NSMutableArray array];
    [self addAction:@"newTab:" title:@"New Tab" chinese:@"新建标签页" icon:@"plus.square.on.square" keys:@"⌘T"];
    [self addAction:@"newWindow:" title:@"New Window" chinese:@"新建窗口" icon:@"macwindow" keys:@"⌘N"];
    [self addAction:@"splitRight:" title:@"Split Right" chinese:@"向右分屏" icon:@"rectangle.split.2x1" keys:@"⌘D"];
    [self addAction:@"splitDown:" title:@"Split Down" chinese:@"向下分屏" icon:@"rectangle.split.1x2" keys:@"⇧⌘D"];
    [self addAction:@"toggleFiles:" title:@"Toggle File Browser" chinese:@"显示或隐藏文件浏览器" icon:@"sidebar.left" keys:@"⇧⌘E"];
    [self addAction:@"focusFiles:" title:@"Switch Focus Between Files and Terminal" chinese:@"在文件与终端之间切换焦点" icon:@"folder" keys:@"⌥⌘E"];
    [self addAction:@"showThemes:" title:@"Settings · Performance, Themes, Fonts & Backgrounds" chinese:@"设置 · 性能、主题、字体与背景" icon:@"gearshape" keys:@"⌘,"];
    [self addAction:@"showCommandHints:" title:@"Shell Commands · Basics and Vim" chinese:@"Shell 命令 · 入门指南与 Vim 操作" icon:@"book" keys:@"⇧⌘L"];
    [self addAction:@"showShortcuts:" title:@"Keyboard Shortcuts" chinese:@"键盘快捷键" icon:@"keyboard" keys:@"⌘/"];
    [self addAction:@"newLocalTab:" title:@"New Local Tab" chinese:@"新建本地标签页" icon:@"terminal" keys:@"⌥⌘T"];
    [self addAction:@"newMux:" title:@"Open tmux Session…" chinese:@"打开 tmux 会话…" icon:@"square.stack" keys:@"⇧⌘T"];
    [self addAction:@"newSSH:" title:@"Advanced SSH Connection Options…" chinese:@"高级 SSH 连接选项…" icon:@"server.rack" keys:@""];
    [self addAction:@"reconnect:" title:@"Reconnect SSH" chinese:@"重新连接 SSH" icon:@"arrow.clockwise" keys:@"⌘R"];
    [self addAction:@"stopReconnect:" title:@"Stop Reconnecting SSH" chinese:@"停止重连 SSH" icon:@"stop.circle" keys:@""];
    [self addAction:@"sshDetails:" title:@"SSH Details…" chinese:@"SSH 详情…" icon:@"info.circle" keys:@""];
}

- (void)present {
    TerminalView* pane = commandPane(_parent);
    _commandPane = pane;
    _commandGeneration = pane.commandGeneration;
    if (!_shellOnly) [self collectActions];
    auto screen = _parent.screen ?: NSScreen.mainScreen;
    NSRect area = screen.visibleFrame, frame = _parent.frame;
    CGFloat w = std::min(_shellOnly ? 626. : 574.,area.size.width-30);
    CGFloat h = std::min(_shellOnly ? 604. : 445.,area.size.height-30);
    CGFloat x = std::clamp(NSMidX(frame)-w/2, NSMinX(area)+10, NSMaxX(area)-w-10);
    CGFloat y = std::clamp(NSMaxY(frame)-h-66, NSMinY(area)+10, NSMaxY(area)-h-10);
    _panel = [[PalettePanel alloc] initWithContentRect:NSMakeRect(round(x),round(y),w,h)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    _panel.owner = self;
    _panel.delegate = self;
    _panel.releasedWhenClosed = NO;
    _panel.floatingPanel = YES;
    _panel.opaque = NO;
    _panel.hasShadow = YES;
    _panel.backgroundColor = NSColor.clearColor;
    auto theme=[PaneView themeForWindow:_parent];
    accent=cube::themeColor(theme[@"accent"]);
    _panel.appearance = cube::themeAppearance(theme);
    _panel.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary |
                                NSWindowCollectionBehaviorMoveToActiveSpace;
    _panel.excludedFromWindowsMenu = YES;
    auto content = [[PaletteContent alloc] initWithFrame:NSMakeRect(0,0,w,h)];
    _panel.contentView = content;
    content.wantsLayer = YES;
    content.layer.cornerRadius = 15;
    content.layer.cornerCurve = kCACornerCurveContinuous;
    content.layer.masksToBounds = YES;
    content.layer.borderWidth = 1;
    content.layer.borderColor = cube::themeColor(theme[@"divider"]).CGColor;
    content.layer.backgroundColor = cube::themeColor(theme[@"panel"]).CGColor;
    if (_shellOnly) {
        _inVim=pane.isVimForeground;
        _panel.movableByWindowBackground=YES;
        _guide=[[CommandGuide alloc] initWithContent:content accent:accent inVim:_inVim];
        _guide.tabs.target=self;
        _guide.tabs.action=@selector(changeTopic:);
        _guide.pin.target=self;
        _guide.pin.action=@selector(togglePin:);
        _guide.close.target=self;
        _guide.close.action=@selector(cancel:);
        _guide.action.target=self;
        _guide.action.action=@selector(accept:);
    } else for (double top : {55.,h-39}) {
        auto rule = [[NSBox alloc] initWithFrame:NSMakeRect(0,top,w,1)];
        rule.boxType = NSBoxSeparator;
        [content addSubview:rule];
    }
    auto search = [NSImageView imageViewWithImage:icon(@"magnifyingglass")];
    search.contentTintColor = accent;
    search.frame = NSMakeRect(17,17,21,21);
    [content addSubview:search];
    _query = [[NSTextField alloc] initWithFrame:NSMakeRect(46,14,w-(_shellOnly ? 205 : 178),28)];
    _query.font = [NSFont systemFontOfSize:18];
    _query.bordered = NO;
    _query.drawsBackground = NO;
    _query.focusRingType = NSFocusRingTypeNone;
    _query.usesSingleLineMode = YES;
    _query.delegate = self;
    [content addSubview:_query];
    _mode = [NSButton buttonWithTitle:@"" target:self action:@selector(toggleMode:)];
    _mode.frame = NSMakeRect(w-129,14,118,28);
    _mode.controlSize = NSControlSizeSmall;
    _mode.refusesFirstResponder = YES;
    _mode.hidden = _shellOnly;
    [content addSubview:_mode];

    auto scroll = [[NSScrollView alloc] initWithFrame:_guide ? _guide.listFrame : NSMakeRect(8,61,w-16,h-105)];
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.scrollerStyle = NSScrollerStyleOverlay;
    _table = [[NSTableView alloc] initWithFrame:scroll.bounds];
    _table.backgroundColor = NSColor.clearColor;
    _table.headerView = nil;
    _table.style = NSTableViewStylePlain;
    _table.intercellSpacing = NSZeroSize;
    _table.floatsGroupRows = NO;
    _table.focusRingType = NSFocusRingTypeNone;
    _table.allowsEmptySelection = YES;
    _table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    auto column = [[NSTableColumn alloc] initWithIdentifier:@"item"];
    column.width = scroll.contentSize.width;
    [_table addTableColumn:column];
    _table.delegate = self;
    _table.dataSource = self;
    _table.target = self;
    _table.action = @selector(rowClicked:);
    _table.doubleAction = @selector(accept:);
    scroll.documentView = _table;
    [content addSubview:scroll];
    if (_guide) _help=_guide.help;
    else {
        _help = label(@"",NSMakeRect(19,h-28,w-160,18),12,NSFontWeightRegular);
        _help.textColor = NSColor.secondaryLabelColor;
        [content addSubview:_help];
    }
    _forget = [NSButton buttonWithTitle:@"" target:self action:@selector(forget:)];
    _forget.controlSize = NSControlSizeSmall;
    _forget.frame = NSMakeRect(w-121,h-33,106,28);
    _forget.refusesFirstResponder = YES;
    [content addSubview:_forget];

    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(cancel:)
                                              name:NSWindowWillCloseNotification object:_parent];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(languageChanged:)
                                              name:CubeLanguageChanged object:nil];
    _panel.initialFirstResponder = _query;
    [self reload];
    [self showPanel:_panel];
    [_panel makeFirstResponder:_query];
    if (_shellOnly) return;

    // Configuration can include slow filesystems. Keep traversal off the main queue.
    __weak CommandPalette* weakSelf = self;
    NSString* home = [self.class sshHome];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        @autoreleasepool {
            auto names = [NSMutableArray<NSString*> array];
            for (const auto& alias : cube::sshAliases(home.fileSystemRepresentation))
                [names addObject:[NSString stringWithUTF8String:alias.c_str()]];
            [names sortUsingSelector:@selector(localizedStandardCompare:)];
            NSString* path = [home stringByAppendingPathComponent:@".ssh/config"].stringByResolvingSymlinksInPath;
            NSNumber* regular = nil;
            [[NSURL fileURLWithPath:path] getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                auto owner = weakSelf;
                if (!owner || owner != current) return;
                owner->_aliases = names;
                if (regular.boolValue) owner->_config = path;
                [owner reload];
            });
        }
    });
}

- (void)dismiss:(BOOL)restore {
    if (current != self) return;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    _panel.delegate = nil;
    [_panel orderOut:nil];
    if (restore && _parent.isVisible) [_parent makeKeyAndOrderFront:nil];
    current = nil;
}
- (void)windowDidResignKey:(NSNotification*)note {
    if (!_guide.pinned) [self dismiss:NO];
}
- (void)changeTopic:(id)sender {
    _query.stringValue=@"";
    [self filterChanged];
    [_panel makeFirstResponder:_query];
}
- (void)togglePin:(id)sender {
    [_guide refreshLanguage];
    if (!_guide.pinned) {
        [_panel makeFirstResponder:_query];
        return;
    }
    NSRect area=(_parent.screen ?: NSScreen.mainScreen).visibleFrame;
    NSRect frame=_panel.frame, parent=_parent.frame;
    CGFloat right=NSMaxX(area)-NSWidth(frame)-8;
    // Prefer unused space beside the target window. On a laptop keep the
    // left edge of the editor and the command line visible.
    CGFloat x=(NSMaxX(parent)>right && NSMinX(parent)>NSMinX(area)+NSWidth(frame)+8)
        ? NSMinX(area)+8 : right;
    [_panel setFrameOrigin:NSMakePoint(x,NSMaxY(area)-NSHeight(frame)-8)];
    [self returnToInput];
}
- (void)returnToInput {
    if (!_guide.pinned) { [self dismiss:YES]; return; }
    NSWindow* parent=_parent;
    auto pane=[self commandTarget];
    if (!pane) { [self dismiss:NO]; return; }
    [parent makeKeyAndOrderFront:nil];
    [parent makeFirstResponder:pane];
}
- (void)cancel:(id)sender { [self dismiss:![sender isKindOfClass:NSNotification.class]]; }
- (void)toggleMode:(id)sender {
    _hostsOnly = !_hostsOnly;
    _query.stringValue = @"";
    _navigated = NO;
    [_table deselectAll:nil];
    [self reload];
    [_panel makeFirstResponder:_query];
}

- (void)addSection:(NSString*)title entries:(NSMutableArray<PaletteEntry*>*)entries {
    if (!entries.count) return;
    auto header = [PaletteEntry new];
    header.name = title;
    [_rows addObject:header];
    [entries sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(PaletteEntry* a, PaletteEntry* b) {
        return a.score > b.score ? NSOrderedAscending :
               a.score < b.score ? NSOrderedDescending : NSOrderedSame;
    }];
    [_rows addObjectsFromArray:entries];
}

- (PaletteEntry*)selected {
    NSInteger i = _table.selectedRow;
    return i < 0 || i >= NSInteger(_rows.count) ? nil : _rows[i];
}

- (void)appendActionsAndHosts:(NSString*)query {
    auto actions = [NSMutableArray<PaletteEntry*> array];
    auto tools = [NSMutableArray<PaletteEntry*> array];
    auto recent = [NSMutableArray<PaletteEntry*> array];
    auto aliases = [NSMutableArray<PaletteEntry*> array];
    bool sshPrefix = [query.lowercaseString hasPrefix:@"ssh "];
    bool namedCommand = false;
    NSString* term = sshPrefix ? [query substringFromIndex:4] : query;
    auto scoreCommand = [&](PaletteEntry* item) {
        item.name = CubeText(item.english,item.chinese);
        item.score = cube::paletteScore(item.english.UTF8String,query.UTF8String);
        // Avoid fuzzy byte-by-byte matching of unrelated multibyte characters.
        if (query.length && [item.chinese localizedCaseInsensitiveContainsString:query])
            item.score = std::max(item.score,cube::paletteScore(item.chinese.UTF8String,query.UTF8String));
        // "SSH Details" and "SSH Config" name actions as well as possible hosts.
        if (sshPrefix && ([item.english localizedCaseInsensitiveContainsString:query] ||
                          [item.chinese localizedCaseInsensitiveContainsString:query])) {
            namedCommand = true;
            item.score = 12000;
        }
        return item.score >= 0;
    };
    for (PaletteEntry* item in _actions) {
        if (!scoreCommand(item)) continue;
        if (!_hostsOnly) [actions addObject:item];
        else if ([@[@"newSSH:",@"reconnect:",@"stopReconnect:",@"sshDetails:"]
                  containsObject:NSStringFromSelector(item.action)]) [tools addObject:item];
    }
    if (_config) {
        auto edit = [PaletteEntry new];
        edit.english = @"Edit SSH Config…";
        edit.chinese = @"编辑 SSH 配置…";
        edit.symbol = @"square.and.pencil";
        edit.hint = @"~/.ssh/config";
        edit.action = @selector(editConfig:);
        if (scoreCommand(edit)) [tools addObject:edit];
    }
    auto known = [NSMutableSet<NSString*> set];
    auto addHost = ^(Destination* d, BOOL saved) {
        NSString* host = d[@"host"];
        auto parts = [NSMutableArray<NSString*> array];
        if ([d[@"plain"] boolValue]) [parts addObject:CubeText(@"Plain SSH",@"普通 SSH")];
        if ([d[@"port"] length]) [parts addObject:[CubeText(@"Port ",@"端口 ") stringByAppendingString:d[@"port"]]];
        if ([d[@"session"] length]) [parts addObject:[@"tmux " stringByAppendingString:d[@"session"]]];
        NSString* hint = [parts componentsJoinedByString:@"   "];
        if (!parts.count) [known addObject:host];
        int score = cube::paletteScore(host.UTF8String,term.UTF8String);
        if (score < 0 && hint.length) score = cube::paletteScore(hint.UTF8String,term.UTF8String);
        if (score < 0) return;
        auto row = [PaletteEntry new];
        row.name = host;
        row.hint = hint;
        row.symbol = saved ? @"clock.arrow.circlepath" : @"server.rack";
        row.target = d;
        row.recent = saved;
        row.score = score;
        [(saved ? recent : aliases) addObject:row];
    };
    for (Destination* d in history([self.class storedConnections])) addHost(d,YES);
    for (NSString* host in _aliases)
        if (![known containsObject:host]) addHost(destination(host),NO);
    if (term.length && (_hostsOnly || sshPrefix || [term containsString:@"@"]) &&
        ![known containsObject:term] &&
        [term rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location == NSNotFound) {
        auto item = [PaletteEntry new];
        item.name = [CubeText(@"Connect to ",@"连接到 ") stringByAppendingString:term];
        item.symbol = @"arrow.up.right";
        item.hint = @"SSH";
        item.target = destination(term);
        auto direct = [NSMutableArray arrayWithObject:item];
        // Give a fully typed user@host precedence over fuzzy suggestions.
        if ([term containsString:@"@"] || (sshPrefix && !namedCommand)) {
            item.score = 11000;
            [self addSection:CubeText(@"Quick connect",@"快速连接") entries:direct];
        } else [tools insertObject:item atIndex:0];
    }
    [self addSection:CubeText(@"Commands",@"操作") entries:actions];
    [self addSection:CubeText(@"Recent connections",@"最近的连接") entries:recent];
    [self addSection:CubeText(@"From SSH config",@"SSH 配置中的主机") entries:aliases];
    [self addSection:@"SSH" entries:tools];
    if (_hostsOnly && !recent.count && !aliases.count && !term.length) {
        auto empty = [PaletteEntry new];
        empty.name = !_aliases ? CubeText(@"Reading SSH config…",@"正在读取 SSH 配置…") : CubeText(@"No saved hosts yet. Type user@host to connect.",@"还没有保存的主机。输入 user@host 即可连接。");
        [_rows insertObject:empty atIndex:0];
    }
}

- (void)languageChanged:(NSNotification*)note {
    [_guide refreshLanguage];
    [self reload];
}

- (void)reload {
    _query.accessibilityLabel = _shellOnly ? CubeText(@"Search shell commands and Vim tips by task",@"按用途搜索 Shell 命令和 Vim 操作") :
                                             CubeText(@"Search Cube",@"搜索 Cube");
    _forget.title = CubeText(@"Forget  ⌘⌫",@"移除记录  ⌘⌫");
    PaletteEntry* previous = _navigated ? self.selected : nil;
    NSString* query = [_query.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _query.placeholderString = _shellOnly ? CubeText(@"Try a task like “create a folder” or “quit Vim”",@"想做什么？试试「新建文件夹」或「退出 Vim」") :
        _hostsOnly ? CubeText(@"Find a host or type user@host",@"查找主机或输入 user@host") : CubeText(@"Search commands and SSH hosts",@"搜索操作、命令与 SSH 主机");
    _mode.title = _hostsOnly ? CubeText(@"Commands  ⇧⌘P",@"操作  ⇧⌘P") : CubeText(@"SSH hosts  ⇧⌘K",@"SSH 主机  ⇧⌘K");
    _rows = [NSMutableArray array];
    if (!_shellOnly) [self appendActionsAndHosts:query];
    if (_shellOnly || (!_hostsOnly && query.length)) {
        auto commands = [NSMutableArray<PaletteEntry*> array];
        auto tips = [NSMutableArray<PaletteEntry*> array];
        NSArray* lessons=_guide ? [_guide tipsForQuery:query] : [CubeVimTip matches:query];
        for (CubeVimTip* tip in lessons) {
            auto row=[PaletteEntry new];
            row.name=tip.title;
            row.hint=tip.keys;
            row.tip=tip;
            row.symbol=tip.caution ? @"exclamationmark.triangle" : @"keyboard";
            row.score=-1;
            [tips addObject:row];
        }
        NSArray* matches=_guide ? [_guide commandsForQuery:query] : [CubeCommand matches:query prefixOnly:NO];
        for (CubeCommand* match in matches) {
            auto row = [PaletteEntry new];
            row.name = match.text;
            row.text = match.text;
            row.command = match;
            row.hint = [NSString stringWithFormat:@"%@ · %@",match.category,match.detail];
            row.symbol = @"terminal";
            // Keep the catalog's order without outranking actions or hosts.
            row.score = -1;
            [commands addObject:row];
        }
        NSString* title=_guide ? (query.length ? CubeText(@"Matching commands",@"命令搜索结果") : _guide.section) : CubeText(@"Shell Commands",@"常用命令");
        if (_guide && commands.count)
            title=[NSString stringWithFormat:CubeText(@"%@   ·   %lu",@"%@   ·   %lu 项"),title,(unsigned long)commands.count];
        NSString* vim=[NSString stringWithFormat:CubeText(@"Vim   ·   %lu      Press Esc for Normal mode, then follow the steps.",@"Vim   ·   %lu 项      先按 Esc 回到普通模式，再按步骤操作"),(unsigned long)tips.count];
        BOOL vimFirst=_guide.vimPage || _inVim;
        if (vimFirst) [self addSection:vim entries:tips];
        [self addSection:title entries:commands];
        if (!vimFirst) [self addSection:vim entries:tips];
    }
    if (!_rows.count) {
        auto empty = [PaletteEntry new];
        empty.name = _shellOnly ? CubeText(@"No matching commands. Try a different search.",@"没有匹配的命令，试试其他关键词。") :
            CubeText(@"No matches. Try another name or type ssh user@host.",@"没有匹配项。换个名称，或输入 ssh user@host。");
        [_rows addObject:empty];
    }
    [_table reloadData];
    NSInteger next = -1;
    for (NSInteger i = 0; i < NSInteger(_rows.count); ++i) {
        auto item = _rows[i];
        if (!item.symbol) continue;
        if (next < 0 || item.score > _rows[next].score) next = i;
        if (previous && (item == previous || (item.tip && item.tip == previous.tip) ||
                         (item.action && item.action == previous.action) || [item.target isEqual:previous.target] ||
                         [item.text isEqual:previous.text])) {
            next = i;
            break;
        }
    }
    if (_guide && !_navigated && _rows.count) [_table scrollRowToVisible:0];
    if (next >= 0) [self select:next];
    else [_table deselectAll:nil];
    [self updateHelp];
}

- (void)controlTextDidChange:(NSNotification*)note { [self filterChanged]; }
- (void)filterChanged {
    _navigated = NO;
    [_table deselectAll:nil];
    [self reload];
}
- (void)select:(NSInteger)i {
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
    [_table scrollRowToVisible:i];
}
- (void)step:(NSInteger)delta {
    _navigated = YES;
    NSInteger n = _rows.count, i = _table.selectedRow;
    for (NSInteger count = 0; count < n; ++count) {
        i = (i+delta+n)%n;
        if (_rows[i].symbol) { [self select:i]; break; }
    }
}
- (BOOL)control:(NSControl*)control textView:(NSTextView*)editor doCommandBySelector:(SEL)sel {
    if (editor.hasMarkedText) return NO;
    if (sel == @selector(moveUp:)) [self step:-1];
    else if (sel == @selector(moveDown:) || sel == @selector(insertTab:)) [self step:1];
    else if (sel == @selector(insertBacktab:)) [self step:-1];
    else if (sel == @selector(insertNewline:)) [self accept:nil];
    else if (sel == @selector(cancelOperation:)) [self cancel:nil];
    else return NO;
    return YES;
}
- (void)rowClicked:(id)sender {
    _navigated = YES;
    [_panel makeFirstResponder:_query];
}
- (void)updateHelp {
    _forget.hidden = !self.selected.recent;
    if (_guide) {
        [_guide preview:self.selected.command tip:self.selected.tip];
        return;
    }
    if (self.selected.tip) {
        _help.stringValue=CubeText(@"↩  Show Vim steps      esc  Close",@"↩  查看 Vim 操作步骤      esc  关闭");
        return;
    }
    _help.stringValue = self.selected.text ? CubeText(@"↑↓  Select      ↩  Insert without running      esc  Close",@"↑↓  选择      ↩  只插入，不运行      esc  关闭") :
                       self.selected.target ? CubeText(@"↑↓  Select      ↩  Connect      esc  Close",@"↑↓  选择      ↩  连接      esc  关闭") :
                                               CubeText(@"↑↓  Select      ↩  Open      esc  Close",@"↑↓  选择      ↩  打开      esc  关闭");
}
- (void)tableViewSelectionDidChange:(NSNotification*)note { [self updateHelp]; }

- (void)forget:(id)sender {
    auto item = self.selected;
    if (!item.recent) return;
    auto recent = history([self.class storedConnections]);
    [recent removeObject:item.target];
    [self.class saveConnections:recent];
    [self reload];
    [_panel makeFirstResponder:_query];
}

- (void)editConfig:(id)sender {
    auto workspace = NSWorkspace.sharedWorkspace;
    auto editor = [workspace URLForApplicationWithBundleIdentifier:@"com.apple.TextEdit"];
    if (!editor || !_config) { NSBeep(); return; }
    [workspace openURLs:@[[NSURL fileURLWithPath:_config]] withApplicationAtURL:editor
          configuration:NSWorkspaceOpenConfiguration.configuration
      completionHandler:^(NSRunningApplication*, NSError* error) { if (error) NSBeep(); }];
}

- (TerminalView*)commandTarget {
    NSWindow* parent = _parent;
    TerminalView* pane = _commandPane;
    if (!pane || !parent.visible || pane.window != parent || commandPane(parent) != pane ||
        pane.commandGeneration != _commandGeneration) return nil;
    return pane;
}

- (void)accept:(id)sender {
    auto entry = self.selected;
    if (!entry.symbol || (sender == _table && _table.clickedRow != _table.selectedRow)) return;
    // An editor lesson is always read-only, including on Return and double click.
    if (entry.tip && !_guide) {
        NSWindow* parent=_parent;
        Class browser=self.class;
        [self dismiss:YES];
        [browser showShellCommandsForWindow:parent];
        if (current) {
            [current->_guide showVimPage];
            current->_query.stringValue=entry.tip.title;
            [current filterChanged];
        }
        return;
    }
    if (entry.tip || _inVim) { [self returnToInput]; return; }
    if (entry.text && ![self commandTarget]) {
        _help.stringValue = CubeText(@"The terminal or session changed. Reopen the panel.",@"终端或会话已切换，请重新打开面板。");
        return;
    }
    __attribute__((objc_precise_lifetime)) CommandPalette* owner = self;
    [self returnToInput];
    if (entry.text) {
        // Focus restoration can itself trigger delegate callbacks. Recheck
        // the original session and never fall back to a different responder.
        TerminalView* pane = [owner commandTarget];
        if (pane) [pane insertShellCommand:entry.text];
        else NSBeep();
    } else if (entry.target) {
        auto d = entry.target;
        owner->_connect(d[@"host"],d[@"port"],d[@"session"],[d[@"plain"] boolValue]);
    } else if (entry.action == @selector(editConfig:)) [owner editConfig:nil];
    else if (![NSApp sendAction:entry.action to:nil from:nil]) NSBeep();
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)table { return _rows.count; }
- (BOOL)tableView:(NSTableView*)table isGroupRow:(NSInteger)i { return !_rows[i].symbol; }
- (BOOL)tableView:(NSTableView*)table shouldSelectRow:(NSInteger)i { return _rows[i].symbol != nil; }
- (CGFloat)tableView:(NSTableView*)table heightOfRow:(NSInteger)i { return _rows[i].symbol ? 36 : 28; }
- (NSTableRowView*)tableView:(NSTableView*)table rowViewForRow:(NSInteger)i {
    return [[PaletteRow alloc] initWithFrame:NSZeroRect];
}
- (NSView*)tableView:(NSTableView*)table viewForTableColumn:(NSTableColumn*)column row:(NSInteger)i {
    auto item = _rows[i];
    CGFloat w = table.bounds.size.width;
    if (!item.symbol) {
        auto title = label(item.name,NSMakeRect(0,0,w,28),12,NSFontWeightMedium);
        title.textColor = NSColor.secondaryLabelColor;
        title.alignment = NSTextAlignmentLeft;
        title.stringValue = [@"   " stringByAppendingString:item.name];
        return title;
    }
    auto view = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0,0,w,36)];
    auto image = [NSImageView imageViewWithImage:icon(item.symbol)];
    image.frame = NSMakeRect(12,8,20,20);
    image.contentTintColor = item.tip.caution ? NSColor.systemOrangeColor : accent;
    [view addSubview:image];
    if (_guide) {
        NSString* value=item.tip ? item.tip.keys : item.command.text;
        NSString* task=item.tip ? item.tip.title : item.command.detail;
        auto keys=label(value,NSZeroRect,13,NSFontWeightMedium);
        keys.font=[NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightMedium];
        keys.textColor=NSColor.secondaryLabelColor;
        keys.alignment=NSTextAlignmentRight;
        CGFloat keyWidth=std::min(w*.49,keys.intrinsicContentSize.width+6);
        keys.frame=NSMakeRect(w-keyWidth-18,9,keyWidth,19);
        keys.autoresizingMask=NSViewMinXMargin;
        auto title=label(task,NSMakeRect(44,8,w-keyWidth-76,21),14,NSFontWeightMedium);
        title.autoresizingMask=NSViewWidthSizable;
        [view addSubview:title];
        [view addSubview:keys];
        view.textField=title;
        view.toolTip=[NSString stringWithFormat:@"%@   %@",task,value];
        return view;
    }
    CGFloat detail = 0;
    if (item.hint.length) {
        auto hint = label(item.hint,NSZeroRect,12,NSFontWeightRegular);
        hint.textColor = NSColor.secondaryLabelColor;
        // Account for the table's row and scroller insets when it fits the
        // column to its final content width.
        hint.alignment = NSTextAlignmentRight;
        detail = std::min(hint.intrinsicContentSize.width+26,w*0.48);
        hint.frame = NSMakeRect(w-detail-14,10,detail,17);
        hint.autoresizingMask = NSViewMinXMargin;
        [view addSubview:hint];
    }
    auto name = label(item.name,NSMakeRect(44,8,w-detail-72,21),14,NSFontWeightMedium);
    if (item.text) name.font = [NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightMedium];
    name.autoresizingMask = NSViewWidthSizable;
    [view addSubview:name];
    view.textField = name;
    view.toolTip = item.hint.length ? [NSString stringWithFormat:@"%@   %@",item.name,item.hint] : item.name;
    return view;
}
@end
