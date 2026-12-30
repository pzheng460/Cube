#import "Language.h"
#import "ShortcutGuide.h"
#import "CubeThemes.h"
#import "PaneView.h"
#import <QuartzCore/QuartzCore.h>
#include <algorithm>
#include <cmath>
#include <vector>

namespace {
ShortcutGuide *active, *watcher;
NSString* const disabledKey = @"CubeDisableHoldForShortcuts";

// At most one keyboard guide is presented at a time.
NSColor *foreground, *panel, *accent, *divider, *background, *keycap, *secondary;
void box(NSRect r, CGFloat radius, NSColor* color) {
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}
void rule(CGFloat x, CGFloat y, CGFloat w) {
    [divider setFill];
    NSRectFill(NSMakeRect(x,y,w,1));
}
CGFloat draw(NSString* text, CGFloat x, CGFloat center, CGFloat size, NSFontWeight weight,
             NSColor* color, CGFloat width=1000, bool right=false) {
    auto attrs = @{NSFontAttributeName:[NSFont systemFontOfSize:size weight:weight],
                   NSForegroundColorAttributeName:color};
    auto measured = [text sizeWithAttributes:attrs];
    CGFloat w = std::clamp(ceil(measured.width),0.,std::max(0.,width));
    auto rect = NSMakeRect(right ? x-w : x,round(center-measured.height/2),w,ceil(measured.height));
    [text drawWithRect:rect options:NSStringDrawingTruncatesLastVisibleLine |
        NSStringDrawingUsesLineFragmentOrigin attributes:attrs context:nil];
    return w;
}
void symbol(NSString* name, CGFloat x, CGFloat y, CGFloat size) {
    auto img = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    auto cfg = [NSImageSymbolConfiguration configurationWithPaletteColors:@[accent]];
    img = [img imageWithSymbolConfiguration:cfg];
    if (!img) return;
    CGFloat ratio = size / std::max(img.size.width,img.size.height);
    NSSize scaled = NSMakeSize(round(img.size.width*ratio),round(img.size.height*ratio));
    [img drawInRect:NSMakeRect(round(x-scaled.width/2),round(y-scaled.height/2),scaled.width,scaled.height)
           fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}

NSString* groupTitle(NSString* group) {
    if (!CubeChinese()) return group;
    static NSDictionary* names=@{@"Terminal":@"终端", @"Files":@"文件", @"SSH & tmux":@"SSH 与 tmux",
        @"Mouse & links":@"鼠标与链接", @"Splits":@"分屏", @"View":@"显示", @"Edit":@"编辑", @"Window":@"窗口"};
    return names[group] ?: group;
}

NSString* glyph(NSString* group) {
    if ([group isEqual:@"Files"]) return @"folder";
    if ([group hasPrefix:@"SSH"]) return @"server.rack";
    if ([group isEqual:@"Splits"]) return @"rectangle.split.2x1";
    if ([group isEqual:@"Terminal"]) return @"terminal";
    if ([group hasPrefix:@"Mouse"]) return @"cursorarrow";
    if ([group isEqual:@"Window"]) return @"macwindow";
    if ([group isEqual:@"Edit"]) return @"text.cursor";
    return @"keyboard";
}

NSString* menuKeys(NSMenuItem* item) {
    auto key = item.keyEquivalent;
    if (!key.length) return nil;
    auto flags = item.keyEquivalentModifierMask;
    if (![key isEqual:key.lowercaseString] || [key isEqual:@"{"] || [key isEqual:@"}"])
        flags |= NSEventModifierFlagShift;
    switch ([key characterAtIndex:0]) {
        case '{': key=@"["; break;
        case '}': key=@"]"; break;
        case NSUpArrowFunctionKey: key=@"↑"; break;
        case NSDownArrowFunctionKey: key=@"↓"; break;
        case NSLeftArrowFunctionKey: key=@"←"; break;
        case NSRightArrowFunctionKey: key=@"→"; break;
        case NSPageUpFunctionKey: key=@"Page Up"; break;
        case NSPageDownFunctionKey: key=@"Page Down"; break;
        case '\r': key=@"Return"; break;
        case '\t': key=@"Tab"; break;
        case ' ': key=@"Space"; break;
        case 0x7f: key=@"⌫"; break;
        default: key=key.uppercaseString;
    }
    auto parts = [NSMutableArray<NSString*> array];
    if (flags & NSEventModifierFlagControl) [parts addObject:@"⌃"];
    if (flags & NSEventModifierFlagOption) [parts addObject:@"⌥"];
    if (flags & NSEventModifierFlagShift) [parts addObject:@"⇧"];
    if (flags & NSEventModifierFlagCommand) [parts addObject:@"⌘"];
    [parts addObject:key];
    return [parts componentsJoinedByString:@"|"];
}

NSString* aliases(NSString* action) {
    static NSDictionary* const words = @{
        @"newWindow:":@"新建窗口", @"newTab:":@"新建标签页", @"newLocalTab:":@"本地标签页",
        @"connectToHost:":@"连接远程主机", @"newMux:":@"会话", @"reconnect:":@"重新连接 重连",
        @"showThemes:":@"主题 设置 毛玻璃 背景 字体 theme wallpaper font glass", @"commandPalette:":@"命令面板 搜索", @"showCommandHints:":@"常用命令行 新手 入门 指南 提示 补全 搜索 浏览 git ssh 命令示例 保存 退出 vim shell command suggestions", @"closePane:":@"关闭分屏", @"splitRight:":@"向右分屏",
        @"splitDown:":@"向下分屏", @"focusPane:":@"切换分屏", @"resizePane:":@"调整分屏大小",
        @"togglePaneZoom:":@"缩放分屏", @"equalizePanes:":@"均分", @"copy:":@"复制",
        @"paste:":@"粘贴", @"selectAll:":@"全选", @"clearHistory:":@"清除历史回滚",
        @"zoomIn:":@"放大字体", @"zoomOut:":@"缩小字体", @"resetZoom:":@"重置字体",
        @"toggleFullScreen:":@"全屏", @"toggleFiles:":@"切换文件栏", @"focusFiles:":@"聚焦文件栏"
    };
    return words[action] ?: @"";
}

struct Hint {
    NSString *section, *title, *keys, *terms;
    int rank;
    bool matches(NSString* query) const {
        if (!query.length) return true;
        auto caps = [keys stringByReplacingOccurrencesOfString:@"|" withString:@""];
        auto haystack = [[NSString stringWithFormat:@"%@ %@ %@ %@",section,title,terms,caps] lowercaseString];
        auto modifiers = @{@"cmd":@"⌘", @"command":@"⌘", @"option":@"⌥", @"alt":@"⌥",
                           @"shift":@"⇧", @"ctrl":@"⌃", @"control":@"⌃", @"enter":@"return"};
        for (NSString* token in [query.lowercaseString componentsSeparatedByCharactersInSet:
                                  [NSCharacterSet characterSetWithCharactersInString:@" +\t"]]) {
            if (!token.length) continue;
            if ([query containsString:@"+"] && token.length==1) {
                if (![[keys.lowercaseString componentsSeparatedByString:@"|"] containsObject:token]) return false;
                continue;
            }
            if ([haystack containsString:token]) continue;
            if (!modifiers[token] || ![haystack containsString:modifiers[token]]) return false;
        }
        return true;
    }
};

using Hints = std::vector<Hint>;
void readMenu(Hints& result, NSMenu* menu, NSString* context, NSArray<NSString*>* priority,
              NSString* __strong& guideKeys) {
    for (NSMenuItem* item in menu.itemArray) {
        if (item.hidden || item.separatorItem) continue;
        if (item.submenu) { readMenu(result,item.submenu,context,priority,guideKeys); continue; }
        auto keys = menuKeys(item);
        if (!keys || !item.action || !item.title.length) continue;
        auto action = NSStringFromSelector(item.action);
        if ([action isEqual:@"showShortcuts:"]) guideKeys=keys;
        NSString* section = menu.identifier ?: menu.title;
        if ([section isEqual:@"Shell"]) section = @"Terminal";
        if ([section isEqual:@"Split"]) section = @"Splits";
        if ([action.lowercaseString containsString:@"file"]) section = @"Files";
        if ([@[@"reconnect:",@"connectToHost:",@"newMux:",@"sshDetails:",@"stopReconnect:",@"returnToShell:"]
              containsObject:action]) section = @"SSH & tmux";
        auto idx = [priority indexOfObject:action];
        if ([context isEqual:@"SSH"] && idx != NSNotFound) section = @"SSH & tmux";
        if ([context isEqual:@"Terminal"] && [action isEqual:@"commandPalette:"]) section = @"Terminal";
        NSString* terms = [NSString stringWithFormat:@"%@ %@ %@",action,aliases(action),
            [section isEqual:@"Splits"] ? @"分屏" : [section isEqual:@"Files"] ? @"文件" : @""];
        result.push_back({section,item.title,keys,terms,idx==NSNotFound ? 80 : int(idx)});
    }
}

Hints shortcuts(NSString* context, bool compact, NSString* __strong& guideKeys) {
    Hints rows;
    bool files = [context isEqual:@"Files"], ssh = [context isEqual:@"SSH"];
    NSArray* priority = ssh ? @[@"newTab:",@"newLocalTab:",@"splitRight:",@"splitDown:",
                                 @"connectToHost:",@"reconnect:",@"newMux:"] :
                        files ? @[@"toggleFiles:",@"focusFiles:"] :
                                @[@"commandPalette:",@"showCommandHints:",@"newTab:",@"splitRight:",@"splitDown:",
                                  @"connectToHost:",@"toggleFiles:",@"newWindow:"];
    readMenu(rows,NSApp.mainMenu,context,priority,guideKeys);
    auto file = [&](NSString* name, NSString* keys, NSString* tags, int index=80) {
        rows.push_back({@"Files", name, keys, [@"文件 " stringByAppendingString:tags],files ? index : 80});
    };
    file(CubeText(@"Move up",@"向上移动"),@"K|or|↑",@"上移 导航",2);
    file(CubeText(@"Move down",@"向下移动"),@"J|or|↓",@"下移 导航",3);
    file(CubeText(@"Parent folder",@"返回上级目录"),@"H|or|←",@"返回上级",5);
    file(CubeText(@"Enter folder or preview file",@"进入文件夹或预览文件"),@"L|or|→|or|Return",@"打开 进入 目录 预览 双击",4);
    file(CubeText(@"Mark or unmark items",@"标记或取消标记"),@"Space",@"多选 标记 选择",6);
    file(CubeText(@"Filter files",@"筛选文件"),@"/",@"搜索 筛选 过滤",7);
    file(CubeText(@"Show hidden files",@"显示隐藏文件"),@".",@"隐藏 显示");
    file(CubeText(@"New file",@"新建文件"),@"A",@"创建 新建");
    file(CubeText(@"New folder",@"新建文件夹"),@"⇧|A",@"创建 新建 目录");
    file(CubeText(@"Rename",@"重命名"),@"R",@"重命名 改名");
    file(CubeText(@"Copy",@"复制"),@"Y",@"复制");
    file(CubeText(@"Cut",@"剪切"),@"X",@"剪切");
    file(CubeText(@"Paste",@"粘贴"),@"P",@"粘贴");
    file(CubeText(@"Move to Trash after confirmation",@"确认后移到废纸篓"),@"D",@"删除 废纸篓");
    file(CubeText(@"Upload to the active SSH directory",@"上传到当前 SSH 目录"),CubeText(@"Drop on SSH terminal",@"拖到 SSH 终端"),@"上传 拖放 SSH 终端");
    file(CubeText(@"Download from SSH to Finder",@"从 SSH 下载到访达"),CubeText(@"Drag to Finder",@"拖到访达"),@"下载 拖放 远程");
    file(CubeText(@"Upload local files or folders to SSH",@"上传本地文件或文件夹到 SSH"),@"U",@"上传 拖入 远程");
    file(CubeText(@"Download selected SSH files to a folder",@"下载选中的 SSH 文件到文件夹"),@"S",@"保存 下载 远程");
    file(CubeText(@"Open image preview",@"打开图片预览"),CubeText(@"Double-click",@"双击"),@"图片 大图 预览 缩放");
    file(CubeText(@"Insert path without running it",@"只插入路径"),@"⇧|Return",@"插入路径",8);
    file(CubeText(@"Close filter or preview, then focus terminal",@"关闭筛选或预览，返回终端"),@"Esc",@"退出 终端",9);
    rows.push_back({@"Mouse & links",CubeText(@"Enter folder or preview file",@"进入文件夹或预览文件"),CubeText(@"Double-click",@"双击"),@"文件 打开 目录 预览 双击",80});
    rows.push_back({@"Mouse & links",CubeText(@"Open a link",@"打开链接"),CubeText(@"⌘|Click",@"⌘|单击"),@"鼠标 链接 打开",80});
    rows.push_back({@"Mouse & links",CubeText(@"Move cursor in a local shell on an ASCII line",@"在本地终端的 ASCII 行内移动光标"),CubeText(@"⌥|Click",@"⌥|单击"),@"鼠标 本地 光标",80});
    rows.push_back({@"Mouse & links",CubeText(@"Select a word in the terminal",@"选中单词"),CubeText(@"Double-click",@"双击"),@"鼠标 选择 单词 双击",80});
    rows.push_back({@"Mouse & links",CubeText(@"Select a terminal row",@"选中整行"),CubeText(@"Triple-click",@"连按三次"),@"鼠标 选择 整行 三击",80});
    rows.push_back({@"Mouse & links",CubeText(@"Select text in a TUI",@"在终端应用中选择文本"),CubeText(@"⇧|Drag",@"⇧|拖动"),@"选择 文本 鼠标 tmux",80});
    rows.push_back({@"Mouse & links",CubeText(@"Insert a quoted path in a local shell",@"在本地终端插入带引号的路径"),CubeText(@"Drop files",@"拖入文件"),@"拖入 文件 路径 本地",80});
    rows.push_back({@"Mouse & links",CubeText(@"Reset a split divider",@"重置分屏分隔线"),CubeText(@"Double-click divider",@"双击分隔线"),@"分隔线 还原 双击",80});
    rows.push_back({@"Terminal",CubeText(@"Scroll by one page",@"滚动一页"),@"⇧|Page Up|or|⇧|Page Down",@"滚动 翻页",80});

    if (compact) {
        std::erase_if(rows,[&](const Hint& h) {
            return h.rank >= 80 || (files && h.rank < 2);
        });
        std::stable_sort(rows.begin(),rows.end(),[](const auto& a,const auto& b){return a.rank<b.rank;});
    } else {
        auto sections=@[files ? @"Files" : ssh ? @"SSH & tmux" : @"Terminal",
            @"Terminal",@"Splits",@"SSH & tmux",@"Files",@"Mouse & links",@"Edit",@"View",@"Window",@"Cube"];
        std::stable_sort(rows.begin(),rows.end(),[&](const auto& a,const auto& b) {
            auto left=[sections indexOfObject:a.section], right=[sections indexOfObject:b.section];
            return left==right ? a.rank<b.rank : left<right;
        });
    }
    return rows;
}

CGFloat keycaps(NSString* keys, CGFloat right, CGFloat mid) {
    for (NSString* key in [keys componentsSeparatedByString:@"|"].reverseObjectEnumerator) {
        if ([key isEqual:@"or"]) {
            draw(CubeText(key,@"或"),right-3,mid,11,NSFontWeightRegular,secondary,30,true);
            right -= 23;
            continue;
        }
        CGFloat fontSize = key.length==1 ? 14 : 12;
        auto attrs = @{NSFontAttributeName:[NSFont systemFontOfSize:fontSize weight:NSFontWeightMedium]};
        CGFloat width = std::max(25.,ceil([key sizeWithAttributes:attrs].width)+14);
        NSRect r=NSMakeRect(right-width,mid-11,width,23);
        box(r,5.5,divider);
        box(NSInsetRect(r,1,1),5,keycap);
        draw(key,NSMinX(r)+width/2-std::ceil([key sizeWithAttributes:attrs].width)/2,
             mid,fontSize,NSFontWeightMedium,foreground);
        right -= width+4;
    }
    return right;
}
}

@interface GuidePanel : NSPanel
@property BOOL compact;
@end
@implementation GuidePanel
- (BOOL)canBecomeKeyWindow { return !_compact; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

// One document draws the visible rows. It owns neither menu targets nor key bindings.
@interface GuideDocument : NSView
- (void)populate:(const Hints&)rows query:(NSString*)query compact:(BOOL)compact;
@property(readonly) NSInteger count;
@end
@implementation GuideDocument {
    Hints _rows;
    BOOL _compact;
}
- (BOOL)isFlipped { return YES; }
- (NSInteger)count { return _rows.size(); }
- (void)populate:(const Hints&)rows query:(NSString*)query compact:(BOOL)compact {
    _compact=compact;
    _rows.clear();
    auto summary=[NSMutableString string];
    NSString* section=nil;
    CGFloat h=0;
    for (const auto& row:rows) {
        if (!row.matches(query)) continue;
        if (!compact && ![section isEqual:row.section]) {
            section=row.section;
            h+=36;
            [summary appendFormat:@"%@\n",groupTitle(section)];
        }
        h+=34;
        _rows.push_back(row);
        [summary appendFormat:@"%@  %@\n",row.title,row.keys];
    }
    self.accessibilityLabel=summary;
    self.frameSize=NSMakeSize(self.frame.size.width,std::max(70.,h+8));
    self.needsDisplay=YES;
}
- (void)drawRect:(NSRect)dirty {
    CGFloat y=0, end=self.bounds.size.width-23;
    NSString* section=nil;
    if (_rows.empty()) {
        draw(CubeText(@"No matching shortcuts",@"没有匹配的快捷键"),24,27,15,NSFontWeightMedium,foreground);
        draw(CubeText(@"Try an action, a key, or a modifier like cmd.",@"试试操作名称、按键或 cmd 等修饰键。"),24,50,13,NSFontWeightRegular,secondary);
    }
    for (const auto& item:_rows) {
        if (!_compact && ![section isEqual:item.section]) {
            section=item.section;
            symbol(glyph(section),31,y+19,16);
            auto w=draw(groupTitle(section),47,y+19,13,NSFontWeightSemibold,accent);
            rule(59+w,y+19,end-59-w);
            y+=36;
        }
        if (y>NSMaxY(dirty)) break;
        if (y+34>=NSMinY(dirty)) {
            auto left=keycaps(item.keys,end,y+17);
            draw(item.title,24,y+17,14,NSFontWeightRegular,foreground,left-32);
        }
        y+=34;
    }
}
@end

@interface GuideSurface : NSView
@property(copy) NSString* context;
@property(copy) NSString* guideKeys;
@property BOOL compact;
@property BOOL filtering;
@property NSInteger count;
@end
@implementation GuideSurface
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    CGFloat w=self.bounds.size.width,h=self.bounds.size.height;
    box(self.bounds,15,divider);
    box(NSInsetRect(self.bounds,1,1),14,panel);
    if (_compact) {
        symbol(glyph(_context),32,26,19);
        draw([groupTitle(_context) stringByAppendingString:CubeText(@" shortcuts",@"快捷键")],51,26,16,NSFontWeightSemibold,accent);
        rule(24,49,w-48);
        draw(CubeText(@"Search all shortcuts",@"搜索所有快捷键"),24,h-24,13,NSFontWeightMedium,secondary);
        keycaps(_guideKeys,w-23,h-24);
    } else {
        symbol(@"keyboard",35,30,25);
        draw(CubeText(@"Keyboard Shortcuts",@"快捷键"),57,30,18,NSFontWeightSemibold,foreground);
        keycaps(_guideKeys,w-23,30);
        box(NSMakeRect(19,58,w-38,40),9,divider);
        box(NSMakeRect(20,59,w-40,38),8,background);
        symbol(@"magnifyingglass",39,78,17);
        NSString* noun=_filtering ? CubeText(_count==1 ? @"match" : @"matches",@"项匹配") :
                                   CubeText(@"shortcuts",@"项快捷键");
        NSString* result = [NSString stringWithFormat:@"%ld %@",long(_count),noun];
        draw(result,w-33,78,13,NSFontWeightMedium,secondary,102,true);
        draw(CubeText(@"↑ ↓   Scroll",@"↑ ↓   滚动"),24,h-23,12,NSFontWeightRegular,secondary);
        draw(CubeText(@"Esc   Close",@"Esc   关闭"),w-24,h-23,12,NSFontWeightRegular,secondary,140,true);
    }
    rule(24,h-46,w-48);
}
@end

@interface ShortcutGuide () <NSWindowDelegate,NSTextFieldDelegate>
@end
@implementation ShortcutGuide {
    id _monitor;
    NSString* (^_context)(NSWindow*);
    NSTimer* _timer;
    BOOL _commandDown;
    __weak NSWindow* _parent;
    GuidePanel* _panel;
    GuideSurface* _surface;
    GuideDocument* _document;
    NSTextField* _search;
    NSScrollView* _scroll;
    Hints _entries;
    CGFloat _maxHeight;
}

+ (BOOL)holdEnabled { return ![NSUserDefaults.standardUserDefaults boolForKey:disabledKey]; }
+ (void)toggleHold:(NSMenuItem*)sender {
    BOOL disabled=self.holdEnabled;
    [NSUserDefaults.standardUserDefaults setBool:disabled forKey:disabledKey];
    sender.state = disabled ? NSControlStateValueOff : NSControlStateValueOn;
    [watcher stopHold];
}

+ (void)installWithContext:(NSString* (^)(NSWindow*))context {
    auto center = NSNotificationCenter.defaultCenter;
    if (watcher) {
        [watcher stopHold];
        [center removeObserver:watcher];
        if (watcher->_monitor) [NSEvent removeMonitor:watcher->_monitor];
        watcher = nil;
    }
    if (!context) return;
    watcher = [self new];
    watcher->_context = [context copy];
    for (NSNotificationName name in @[NSApplicationDidResignActiveNotification,
            NSWindowDidResignKeyNotification,NSMenuDidBeginTrackingNotification])
        [center addObserver:watcher selector:@selector(interrupted:) name:name object:nil];
    auto mask = NSEventMaskFlagsChanged | NSEventMaskKeyDown | NSEventMaskKeyUp |
        NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown |
        NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp | NSEventMaskOtherMouseUp |
        NSEventMaskLeftMouseDragged | NSEventMaskRightMouseDragged | NSEventMaskOtherMouseDragged |
        NSEventMaskMouseMoved | NSEventMaskScrollWheel;
    watcher->_monitor=[NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent*(NSEvent* event) {
        [watcher observe:event];
        return event;
    }];
}

- (void)stopHold {
    [_timer invalidate];
    _timer=nil;
    if (active && active->_panel.compact) [active dismiss:NO];
}
- (void)interrupted:(NSNotification*)note {
    [self stopHold];
    if (![note.name isEqual:NSMenuDidBeginTrackingNotification]) _commandDown=NO;
}
- (void)observe:(NSEvent*)event {
    // Never inspect typed characters. A chord disarms the hint until Command
    // is released, even when the other modifier is lifted first.
    if (event.type != NSEventTypeFlagsChanged) {
        if (_commandDown) [self stopHold];
        return;
    }
    const auto flags = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl |
        NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagFunction);
    BOOL down = (flags & NSEventModifierFlagCommand)!=0;
    BOOL first = down && !_commandDown;
    _commandDown = down;
    [self stopHold];
    if (!first || flags!=NSEventModifierFlagCommand || (event.keyCode!=55 && event.keyCode!=54) ||
        active || !self.class.holdEnabled || !NSApp.active) return;
    __weak NSWindow* parent = NSApp.keyWindow;
    if (!parent || parent.attachedSheet || !_context(parent)) return;
    __weak ShortcutGuide* weakSelf=self;
    _timer=[NSTimer scheduledTimerWithTimeInterval:.62 repeats:NO block:^(NSTimer* timer) {
        auto owner=weakSelf;
        auto window=parent;
        if (!owner || !window || owner->_timer!=timer || !owner->_commandDown || active ||
            !NSApp.active || NSApp.keyWindow!=window || window.attachedSheet) return;
        owner->_timer=nil;
        NSString* context=owner->_context(window);
        if (context) [owner.class show:window context:context compact:YES];
    }];
}

+ (void)showForWindow:(NSWindow*)parent context:(NSString*)context {
    BOOL dismiss = active && !active->_panel.compact && active->_parent==parent;
    [watcher stopHold];
    [active dismiss:YES];
    if (!dismiss && parent) [self show:parent context:context compact:NO];
}
+ (void)show:(NSWindow*)parent context:(NSString*)context compact:(BOOL)compact {
    active = [self new];
    active->_parent = parent;
    [active present:context ?: @"Terminal" compact:compact];
}
- (void)displayPanel:(NSPanel*)panel compact:(BOOL)compact {
    if (compact) [panel orderFront:nil];
    else [panel makeKeyAndOrderFront:nil];
}

- (void)present:(NSString*)context compact:(BOOL)compact {
    NSString* guideKeys=nil;
    _entries = shortcuts(context,compact,guideKeys);
    if (compact && _entries.empty()) { active=nil; return; }
    auto screen = _parent.screen ?: NSScreen.mainScreen;
    auto area = screen.visibleFrame, frame = _parent.frame;
    CGFloat w = std::min(compact ? 414. : 596.,area.size.width-32);
    CGFloat h = std::min(compact ? 110.+_entries.size()*34. : 566.,area.size.height-32);
    _maxHeight=h;
    CGFloat x = std::clamp(NSMidX(frame)-w/2,NSMinX(area)+12,NSMaxX(area)-w-12);
    CGFloat y = std::clamp(NSMidY(frame)-h/2,NSMinY(area)+12,NSMaxY(area)-h-12);
    auto mask = compact ? NSWindowStyleMaskNonactivatingPanel : NSWindowStyleMaskBorderless;
    _panel = [[GuidePanel alloc] initWithContentRect:NSMakeRect(round(x),round(y),w,h)
                                          styleMask:mask backing:NSBackingStoreBuffered defer:NO];
    _panel.compact=compact;
    _panel.delegate=self;
    _panel.releasedWhenClosed=NO;
    _panel.ignoresMouseEvents=compact;
    _panel.floatingPanel=YES;
    _panel.opaque=NO;
    _panel.hasShadow=YES;
    _panel.backgroundColor=NSColor.clearColor;
    _panel.excludedFromWindowsMenu=YES;

    NSDictionary* theme=[PaneView themeForWindow:_parent];
    _panel.appearance=cube::themeAppearance(theme);
    foreground=cube::themeColor(theme[@"fg"]);
    panel=cube::themeColor(theme[@"panel"]);
    divider=cube::themeColor(theme[@"divider"]);
    accent=cube::themeColor(theme[@"accent"]);
    background=cube::themeColor(theme[@"bg"]);
    secondary=cube::themeMix(panel,foreground,.74);
    keycap=cube::themeMix(panel,foreground,.09);
    _panel.collectionBehavior=NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorMoveToActiveSpace;
    _surface=[[GuideSurface alloc] initWithFrame:NSMakeRect(0,0,w,h)];
    _surface.context=context;
    _surface.guideKeys=guideKeys;
    _surface.compact=compact;
    _panel.contentView=_surface;
    CGFloat top=compact ? 54 : 104;
    _scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(0,top,w,h-top-47)];
    _scroll.drawsBackground=NO;
    _scroll.hasVerticalScroller=!compact;
    _scroll.autohidesScrollers=YES;
    _scroll.scrollerStyle=NSScrollerStyleOverlay;
    _document=[[GuideDocument alloc] initWithFrame:_scroll.bounds];
    _document.accessibilityElement=YES;
    _document.accessibilityRole=NSAccessibilityStaticTextRole;
    _scroll.documentView=_document;
    [_surface addSubview:_scroll];
    if (!compact) {
        _search=[[NSTextField alloc] initWithFrame:NSMakeRect(55,67,w-195,24)];
        _search.font=[NSFont systemFontOfSize:15];
        _search.bordered=NO;
        _search.drawsBackground=NO;
        _search.focusRingType=NSFocusRingTypeNone;
        _search.usesSingleLineMode=YES;
        _search.delegate=self;
        [_surface addSubview:_search];
        _panel.initialFirstResponder=_search;
    }
    [self updateLabels];
    [self update];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(languageChanged:)
        name:CubeLanguageChanged object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(parentClosed:)
        name:NSWindowWillCloseNotification object:_parent];
    [self displayPanel:_panel compact:compact];
    if (!compact) [_panel makeFirstResponder:_search];
}

- (void)updateLabels {
    _panel.title=CubeText(@"Keyboard Shortcuts",@"快捷键");
    _search.placeholderString=CubeText(@"Search by action or key",@"搜索操作或按键");
    _search.accessibilityLabel=CubeText(@"Search shortcuts",@"搜索快捷键");
}
- (void)languageChanged:(NSNotification*)note {
    NSString* guideKeys=nil;
    _entries=shortcuts(_surface.context,_panel.compact,guideKeys);
    _surface.guideKeys=guideKeys;
    [self updateLabels];
    [self update];
}
- (void)update {
    [_document populate:_entries query:_search.stringValue compact:_panel.compact];
    if (!_panel.compact) {
        auto frame=_panel.frame;
        CGFloat height=std::min(_maxHeight,_document.frame.size.height+151);
        if (height!=frame.size.height) {
            frame.origin.y=NSMaxY(frame)-height;
            frame.size.height=height;
            [_panel setFrame:frame display:YES];
            _scroll.frame=NSMakeRect(0,104,frame.size.width,height-151);
        }
    }
    [_document scrollPoint:NSZeroPoint];
    _surface.count=_document.count;
    _surface.filtering=_search.stringValue.length>0;
    _surface.needsDisplay=YES;
}
- (void)controlTextDidChange:(NSNotification*)notification { [self update]; }
- (BOOL)control:(NSControl*)control textView:(NSTextView*)editor doCommandBySelector:(SEL)action {
    if (editor.hasMarkedText) return NO;
    if (action==@selector(cancelOperation:)) { [self dismiss:YES]; return YES; }
    NSRect visible=_document.visibleRect;
    CGFloat y=visible.origin.y;
    if (action==@selector(moveUp:)) y-=34;
    else if (action==@selector(moveDown:)) y+=34;
    else if (action==@selector(pageUp:) || action==@selector(scrollPageUp:)) y-=visible.size.height;
    else if (action==@selector(pageDown:) || action==@selector(scrollPageDown:)) y+=visible.size.height;
    else return NO;
    [_document scrollPoint:NSMakePoint(0,std::max(0.,y))];
    return YES;
}
- (void)dismiss:(BOOL)restore {
    if (active!=self) return;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    _panel.delegate=nil;
    [_panel orderOut:nil];
    if (restore && _parent.visible) [_parent makeKeyAndOrderFront:nil];
    active=nil;
}
- (void)parentClosed:(NSNotification*)note { [self dismiss:NO]; }
- (void)windowDidResignKey:(NSNotification*)note { [self dismiss:NO]; }
@end
