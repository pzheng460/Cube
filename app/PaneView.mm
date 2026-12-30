#import "Language.h"
#import "PaneView.h"
#import "CubeThemes.h"
#import "ThemeBackdrop.h"
#import "FileSidebar.h"
#import <QuartzCore/QuartzCore.h>
#include "SplitLayout.hpp"
#include <cerrno>
#include <cstring>

using Layout = cube::SplitLayout;
using Direction = Layout::Direction;
namespace {
constexpr CGFloat filesMin=248, filesDefault=318, filesMax=600;
NSRect aligned(Layout::Rect r) {
    // Round shared edges together, including on non-Retina displays.
    return NSMakeRect(round(r.x),round(r.y),round(r.x+r.w)-round(r.x),round(r.y+r.h)-round(r.y));
}

void addSplitActions(NSMenu* menu) {
    [menu addItemWithTitle:CubeText(@"Split Right",@"向右分屏") action:@selector(splitRight:) keyEquivalent:@"d"];
    [menu addItemWithTitle:CubeText(@"Split Down",@"向下分屏") action:@selector(splitDown:) keyEquivalent:@"D"];
}

void addZoomAction(NSMenu* menu) {
    auto item = [menu addItemWithTitle:CubeText(@"Zoom Split",@"放大分屏") action:@selector(togglePaneZoom:) keyEquivalent:@"\r"];
    item.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
}
}

@interface PaneView ()
- (void)moveDivider:(int)number to:(CGFloat)point;
- (void)resetDivider:(int)number;
@end

// The visible rule is one point wide. The larger transparent hit area
// extends into the terminal's padding without covering any cells.
@interface PaneDivider : NSView
@property (nonatomic) int number;
@property (nonatomic) BOOL vertical;
@property (nonatomic, strong) NSDictionary* theme;
@end

@implementation PaneDivider {
    NSTrackingArea* _tracking;
    CGFloat _offset;
    BOOL _hovered, _dragging;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent*)event { return YES; }
- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:_vertical ? NSCursor.resizeLeftRightCursor : NSCursor.resizeUpDownCursor];
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:
        NSTrackingMouseEnteredAndExited|NSTrackingActiveAlways|NSTrackingInVisibleRect
        owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (void)drawRect:(NSRect)dirty {
    bool highlight = _hovered || _dragging;
    NSRect line = self.bounds;
    CGFloat width = highlight ? 3 : 1;
    if (_vertical) {
        line.origin.x = floor(NSMidX(line)-width/2);
        line.size.width = width;
    } else {
        line.origin.y = floor(NSMidY(line)-width/2);
        line.size.height = width;
    }
    NSColor* color = cube::themeColor(_theme[highlight ? @"accent" : @"divider"]);
    [color setFill];
    NSRectFill(line);
}
- (void)mouseEntered:(NSEvent*)e { _hovered = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent*)e { _hovered = NO; self.needsDisplay = YES; }
- (CGFloat)position:(NSEvent*)e {
    NSPoint p = [self.superview convertPoint:e.locationInWindow fromView:nil];
    return _vertical ? p.x : p.y;
}
- (void)mouseDown:(NSEvent*)e {
    if (e.clickCount==2) {
        [(PaneView*)self.superview resetDivider:_number];
        return;
    }
    _offset = [self position:e] - (_vertical ? NSMidX(self.frame) : NSMidY(self.frame));
    _dragging = YES;
    self.needsDisplay = YES;
}
- (void)mouseDragged:(NSEvent*)e {
    if (_dragging) [(PaneView*)self.superview moveDivider:_number to:[self position:e]-_offset];
}
- (void)mouseUp:(NSEvent*)e {
    _dragging = NO;
    self.needsDisplay = YES;
}
@end

@implementation PaneView {
    Layout _layout;
    NSMutableDictionary<NSNumber*,TerminalView*>* _panes;
    NSMutableDictionary<NSNumber*,PaneDivider*>* _handles;
    int _active;
    BOOL _zoomed, _closed;
    FileSidebar* _files;
    PaneDivider* _filesDivider;
    CGFloat _filesWidth;
    NSDictionary* _theme;
    ThemeBackdrop* _backdrop;
}

+ (NSDictionary*)themeForWindow:(NSWindow*)window {
    PaneView* host=(PaneView*)window.contentView;
    if ([host isKindOfClass:PaneView.class] && host.activePane) return host.activePane.theme;
    return [CubeThemes themeForHost:@"" port:@""];
}

+ (void)installMenu:(NSMenu*)menu {
    addSplitActions(menu);
    [menu addItemWithTitle:CubeText(@"Split Left",@"向左分屏") action:@selector(splitLeft:) keyEquivalent:@""];
    [menu addItemWithTitle:CubeText(@"Split Up",@"向上分屏") action:@selector(splitUp:) keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:CubeText(@"Previous Split",@"上一个分屏") action:@selector(selectPreviousPane:) keyEquivalent:@"["];
    [menu addItemWithTitle:CubeText(@"Next Split",@"下一个分屏") action:@selector(selectNextPane:) keyEquivalent:@"]"];
    struct Arrow { Direction direction; NSString* label; unichar key; };
    const Arrow arrows[] = {
        {Direction::Left,CubeText(@"Left",@"向左"),NSLeftArrowFunctionKey},
        {Direction::Right,CubeText(@"Right",@"向右"),NSRightArrowFunctionKey},
        {Direction::Up,CubeText(@"Up",@"向上"),NSUpArrowFunctionKey},
        {Direction::Down,CubeText(@"Down",@"向下"),NSDownArrowFunctionKey}
    };
    for (bool resize : {false,true}) {
        [menu addItem:NSMenuItem.separatorItem];
        for (const auto& arrow : arrows) {
            NSString* verb = resize ? CubeText(@"Resize Split ",@"调整分屏大小 · ") : CubeText(@"Focus Split ",@"切换分屏 · ");
            auto item = [menu addItemWithTitle:[verb stringByAppendingString:arrow.label]
                                        action:resize ? @selector(resizePane:) : @selector(focusPane:)
                                 keyEquivalent:[NSString stringWithCharacters:&arrow.key length:1]];
            item.keyEquivalentModifierMask = NSEventModifierFlagCommand |
                (resize ? NSEventModifierFlagControl : NSEventModifierFlagOption);
            item.tag = NSInteger(arrow.direction);
        }
    }
    [menu addItem:NSMenuItem.separatorItem];
    auto equal = [menu addItemWithTitle:CubeText(@"Equalize Splits",@"均分空间") action:@selector(equalizePanes:) keyEquivalent:@"="];
    equal.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagControl;
    addZoomAction(menu);
}
- (void)addPaneItemsToMenu:(NSMenu*)menu {
    [menu addItem:NSMenuItem.separatorItem];
    addSplitActions(menu);
    if (_panes.count>1) {
        addZoomAction(menu);
        [menu addItemWithTitle:CubeText(@"Close Split",@"关闭分屏") action:@selector(closePane:) keyEquivalent:@"w"];
    }
}
- (BOOL)validateMenuItem:(NSMenuItem*)item {
    if (_closed) return NO;
    SEL a = item.action;
    if (a==@selector(toggleFiles:)) {
        item.state = _files ? NSControlStateValueOn : NSControlStateValueOff;
        return YES;
    }
    if (a==@selector(focusFiles:)) return YES;
    if (a==@selector(splitRight:) || a==@selector(splitLeft:)) return _layout.canSplit(_active,true);
    if (a==@selector(splitDown:) || a==@selector(splitUp:)) return _layout.canSplit(_active,false);
    if (a==@selector(closePane:)) {
        item.title = self.paneCount>1 ? CubeText(@"Close Split",@"关闭分屏") : CubeText(@"Close",@"关闭");
        return YES;
    }
    if (a==@selector(togglePaneZoom:)) item.title = _zoomed ? CubeText(@"Restore Splits",@"还原分屏") : CubeText(@"Zoom Split",@"放大分屏");
    if (a==@selector(focusPane:)) return _layout.neighbor(_active,Direction(item.tag))!=0;
    if (a==@selector(resizePane:)) {
        auto d = Direction(item.tag);
        BOOL x = d==Direction::Left || d==Direction::Right;
        return !_zoomed && (_layout.neighbor(_active,x ? Direction::Left : Direction::Up)
                         || _layout.neighbor(_active,x ? Direction::Right : Direction::Down));
    }
    if (a==@selector(equalizePanes:)) return self.paneCount>1 && !_zoomed;
    return self.paneCount>1;
}

- (BOOL)isFlipped { return YES; }
- (TerminalView*)activePane { return _panes[@(_active)]; }
- (NSUInteger)paneCount { return _panes.count; }
- (BOOL)zoomed { return _zoomed; }

- (BOOL)start:(const cube::Launch*)profile {
    _panes = [NSMutableDictionary dictionary];
    _handles = [NSMutableDictionary dictionary];
    _layout.resize(self.bounds.size.width,self.bounds.size.height);
    self.wantsLayer = YES;
    self.layer.backgroundColor = self.window.backgroundColor.CGColor;
    self.window.delegate = self;
    self.window.acceptsMouseMovedEvents = YES;
    TerminalView* view = [[TerminalView alloc] initWithFrame:self.bounds];
    if (!view) { errno = ENODEV; return NO; }
    view.paneHost = self;
    [self addSubview:view];
    if (![view start:profile]) return NO;
    _active = 1;
    _panes[@1] = view;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(languageChanged:) name:CubeLanguageChanged object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(syncTheme:) name:CubeThemeChanged object:nil];
    [self.window makeFirstResponder:view];
    [self updateFocus];
    return YES;
}

- (NSString*)shortcutContext {
    if (_files.containsFocus) return @"Files";
    return self.activePane.isRemote ? @"SSH" : @"Terminal";
}
- (BOOL)terminal:(TerminalView*)view offerUpload:(NSArray<NSString*>*)paths {
    if (_closed || self.activePane!=view || !view.isRemote || !view.filesAvailable) return NO;
    if (!_files) {
        [self toggleFiles:nil];
        [self.window makeFirstResponder:view];
    }
    return [_files offerUpload:paths];
}
// The active session owns the window material. Each Metal layer retains
// its own host palette and metrics, including when moving between splits.
- (void)syncTheme:(NSNotification*)note {
    if (_closed || !self.activePane) return;
    NSDictionary* next=self.activePane.theme;
    BOOL reload=[note.userInfo[@"reload"] boolValue] && [next[@"mode"] isEqual:@"photo"];
    if (reload) [_backdrop invalidateImage];
    else if ([_theme isEqual:next]) return;
    _theme=next;
    BOOL glass=[next[@"mode"] isEqual:@"glass"];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.window.appearance=cube::themeAppearance(next);
    self.window.opaque=!glass;
    self.window.backgroundColor=glass ? NSColor.clearColor : cube::themeColor(next[@"tab"]);
    self.window.titlebarAppearsTransparent=!glass;
    self.layer.backgroundColor=glass ? nil : cube::themeColor(next[@"bg"]).CGColor;
    if ([next[@"mode"] isEqual:@"solid"]) {
        [_backdrop removeFromSuperview];
        _backdrop=nil;
    } else {
        if (!_backdrop) {
            _backdrop=[[ThemeBackdrop alloc] initWithFrame:self.bounds];
            [self addSubview:_backdrop positioned:NSWindowBelow relativeTo:nil];
        }
        [_backdrop applyTheme:next];
    }
    for (PaneDivider* handle in _handles.allValues) {
        handle.theme=next;
        handle.needsDisplay=YES;
    }
    _filesDivider.theme=next;
    _filesDivider.needsDisplay=YES;
    [_files applyTheme:next];
    [CATransaction commit];
}
- (void)terminalConnectionChanged:(TerminalView*)view {
    if (view==self.activePane) {
        [self syncTheme:nil];
        [_files bindTo:view];
    }
}
- (CGFloat)filesWidth {
    if (!_files) return 0;
    return std::clamp(_filesWidth,filesMin,std::max(filesMin,self.bounds.size.width-_layout.minimum().w));
}
- (void)updateMinimum {
    const auto minimum = _layout.minimum();
    self.window.contentMinSize = NSMakeSize(std::max(280.,minimum.w)+(_files ? filesMin : 0.),
                                            std::max(_files ? 300. : 146.,minimum.h));
}
- (void)toggleFiles:(id)sender {
    if (_closed) return;
    if (_files) {
        [self.window makeFirstResponder:self.activePane];
        [_files shutdown];
        [_files removeFromSuperview];
        [_filesDivider removeFromSuperview];
        _files = nil;
        _filesDivider = nil;
    } else {
        if (!_filesWidth) _filesWidth = filesDefault;
        _files = [[FileSidebar alloc] initWithFrame:NSMakeRect(0,0,_filesWidth,NSHeight(self.bounds))];
        [_files applyTheme:_theme];
        [self addSubview:_files];
        _filesDivider = [[PaneDivider alloc] initWithFrame:NSZeroRect];
        _filesDivider.vertical = YES;
        _filesDivider.theme = _theme;
        [self updateDividerTip];
        [self addSubview:_filesDivider];
    }
    [self updateMinimum];
    NSSize size = self.bounds.size, minimum = self.window.contentMinSize;
    if (_files && (size.width<minimum.width || size.height<minimum.height))
        [self.window setContentSize:NSMakeSize(MAX(size.width,minimum.width),MAX(size.height,minimum.height))];
    [self applyLayout];
    [_files bindTo:self.activePane];
    [_files focusList];
}
- (void)focusFiles:(id)sender {
    if (!_files) [self toggleFiles:sender];
    else if (_files.containsFocus) [self.window makeFirstResponder:self.activePane];
    else [_files focusList];
}

- (void)updateDividerTip {
    _filesDivider.toolTip = CubeText(@"Drag to resize Files · Double-click to reset",@"拖动调整文件栏宽度，双击重置");
}

- (void)languageChanged:(NSNotification*)note {
    [self updateDividerTip];
    [self updateTitle];
}

- (void)updateTitle {
    NSString* title = self.activePane.paneTitle ?: @"Cube";
    self.window.title = _zoomed ? [@"⛶  " stringByAppendingString:title] : title;
}
- (void)terminalTitleChanged:(TerminalView*)view {
    if (view == self.activePane) [self updateTitle];
}
- (void)updateFocus {
    [self syncTheme:nil];
    BOOL key = self.window.keyWindow && !_files.containsFocus;
    for (NSNumber* n in _panes) {
        BOOL selected = n.intValue==_active;
        [_panes[n] setPaneActive:selected && key dimmed:!selected];
    }
    [_files bindTo:self.activePane];
    [self updateTitle];
}
- (void)terminalDidFocus:(TerminalView*)view {
    if (_closed) return;
    for (NSNumber* n in _panes) {
        if (_panes[n]!=view) continue;
        _active = n.intValue;
        [self updateFocus];
        return;
    }
}
- (void)selectPane:(int)number {
    TerminalView* view = _panes[@(number)];
    if (!view || view==self.activePane) return;
    if (_zoomed) [self togglePaneZoom:nil];
    [self.window makeFirstResponder:view];
}

- (void)applyLayout {
    if (!_panes || _closed) return;
    CGFloat left = self.filesWidth;
    NSSize size = self.bounds.size;
    _backdrop.frame = self.bounds;
    _files.frame = NSMakeRect(0,0,left,size.height);
    _filesDivider.frame = NSMakeRect(left-4,0,8,size.height);
    _layout.resize(size.width-left,size.height);
    for (const auto& p : _layout.panes()) {
        auto view = _panes[@(p.id)];
        BOOL hidden = _zoomed && p.id!=_active;
        if (!hidden) {
            NSRect target = _zoomed ? NSMakeRect(left,0,size.width-left,size.height)
                                    : NSOffsetRect(aligned(p.rect),left,0);
            if (!NSEqualRects(view.frame,target)) view.frame = target;
        }
        if (view.hidden!=hidden) {
            view.hidden = hidden;
            [view updateVisibility];
        }
    }
    for (const auto& d : _layout.dividers()) {
        auto handle = _handles[@(d.id)];
        auto r = NSOffsetRect(aligned(d.rect),left,0);
        handle.frame = NSInsetRect(r,d.vertical ? -3 : 0,d.vertical ? 0 : -3);
        handle.hidden = _zoomed;
    }
}
- (void)structureChanged {
    for (PaneDivider* handle in _handles.allValues) [handle removeFromSuperview];
    [_handles removeAllObjects];
    for (const auto& d : _layout.dividers()) {
        auto handle = [[PaneDivider alloc] initWithFrame:NSZeroRect];
        handle.number = d.id;
        handle.theme = _theme;
        handle.vertical = d.vertical;
        _handles[@(d.id)] = handle;
        [self addSubview:handle];
    }
    [self updateMinimum];
    [self applyLayout];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (!_panes || _closed) return;
    [self applyLayout];
}
- (void)moveDivider:(int)number to:(CGFloat)point {
    if (!number) _filesWidth = std::clamp(round(point),filesMin,filesMax);
    else _layout.move(number,point-(_handles[@(number)].vertical ? self.filesWidth : 0));
    [self applyLayout];
}
- (void)resetDivider:(int)number {
    if (!number) _filesWidth = filesDefault;
    else _layout.reset(number);
    [self applyLayout];
}

- (BOOL)trySplit:(BOOL)vertical before:(BOOL)before {
    if (_closed || !_layout.canSplit(_active,vertical)) { errno = ENOSPC; return NO; }
    auto other = self.activePane;
    const int number = _layout.split(_active,vertical,before);
    if (!number) { errno = ENOSPC; return NO; }
    // Start at the final PTY size. Don't shrink the existing terminal until
    // both Metal and the new shell have been successfully initialized.
    auto view = [[TerminalView alloc] initWithFrame:NSOffsetRect(aligned(_layout.panes().back().rect),self.filesWidth,0) sharing:other];
    if (view) {
        view.paneHost = self;
        if (_filesDivider) [self addSubview:view positioned:NSWindowBelow relativeTo:_filesDivider];
        else [self addSubview:view];
    }
    if (!view || ![view startSplitFrom:other]) {
        int error = view ? errno : ENODEV;
        [view removeFromSuperview];
        _layout.close(number);
        errno = error;
        return NO;
    }
    _panes[@(number)] = view;
    _zoomed = NO;
    [self structureChanged];
    [self.window makeFirstResponder:view];
    return YES;
}
- (void)split:(Direction)direction {
    BOOL vertical = direction==Direction::Right || direction==Direction::Left;
    BOOL before = direction==Direction::Up || direction==Direction::Left;
    if ([self trySplit:vertical before:before]) return;
    int error = errno;
    auto alert = [NSAlert new];
    alert.messageText = CubeText(@"Could not create split",@"无法创建分屏");
    alert.informativeText = error==ENOSPC ? CubeText(@"Enlarge this pane to make room for another terminal.",@"请扩大当前分屏，给新终端留出空间。") :
                            error==ENODEV ? CubeText(@"Metal is unavailable on this display.",@"此显示器无法使用 Metal。") :
                            [NSString stringWithUTF8String:strerror(error)];
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}
- (void)splitRight:(id)sender { [self split:Direction::Right]; }
- (void)splitDown:(id)sender { [self split:Direction::Down]; }
- (void)splitLeft:(id)sender { [self split:Direction::Left]; }
- (void)splitUp:(id)sender { [self split:Direction::Up]; }
- (void)selectPreviousPane:(id)sender { [self selectPane:_layout.cycle(_active,-1)]; }
- (void)selectNextPane:(id)sender { [self selectPane:_layout.cycle(_active,1)]; }
- (void)focusPane:(NSMenuItem*)item { [self selectPane:_layout.neighbor(_active,Direction(item.tag))]; }
- (void)resizePane:(NSMenuItem*)item {
    if (_zoomed) return;
    _layout.nudge(_active,Direction(item.tag),10);
    [self applyLayout];
}
- (void)equalizePanes:(id)sender {
    if (_zoomed) return;
    _layout.balance();
    [self applyLayout];
}
- (void)togglePaneZoom:(id)sender {
    if (self.paneCount<2) return;
    _zoomed = !_zoomed;
    [self applyLayout];
    [self updateTitle];
}
- (void)closePane:(id)sender { [self terminalDidExit:self.activePane]; }
- (void)terminalDidExit:(TerminalView*)view {
    if (_closed || !view) return;
    auto key = [_panes allKeysForObject:view].firstObject;
    if (!key) return;
    if (self.paneCount==1) { [self.window close]; return; }
    int next = _layout.close(key.intValue);
    BOOL focused = key.intValue==_active;
    BOOL browsing = _files.containsFocus;
    if (focused) {
        _zoomed = NO;
        _active = next;
        if (!browsing) [self.window makeFirstResponder:nil];
    }
    [_panes removeObjectForKey:key];
    if (self.paneCount==1) _zoomed = NO;
    view.paneHost = nil;
    [view shutdown];
    [view removeFromSuperview];
    [self structureChanged];
    if (focused && !browsing) [self.window makeFirstResponder:self.activePane];
    [self updateFocus];
    if (focused && browsing && !_files.containsFocus) [_files focusList];
}
- (void)requestFrame {
    for (TerminalView* view in _panes.allValues) [view requestFrame];
}
- (void)windowDidChangeScreen:(NSNotification*)note {
    for (TerminalView* view in _panes.allValues) [view updateRefreshRate];
    [self requestFrame];
}
- (void)windowDidChangeOcclusionState:(NSNotification*)note {
    for (TerminalView* view in _panes.allValues) [view updateVisibility];
}
- (void)windowDidBecomeKey:(NSNotification*)note { [self updateFocus]; }
- (void)windowDidResignKey:(NSNotification*)note { [self updateFocus]; }
- (void)windowWillClose:(NSNotification*)note { [self shutdown]; }
- (void)shutdown {
    if (_closed) return;
    _closed = YES;
    [NSNotificationCenter.defaultCenter removeObserver:self name:CubeLanguageChanged object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:CubeThemeChanged object:nil];
    [_files shutdown];
    for (TerminalView* view in _panes.allValues) [view requestStop];
    for (TerminalView* view in _panes.allValues) {
        view.paneHost = nil;
        [view shutdown];
    }
}
@end
