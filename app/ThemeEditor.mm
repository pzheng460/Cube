#import "ThemeEditor.h"
#import "CubeThemes.h"
#import "Language.h"
#import "FileStore.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <algorithm>
#include <cmath>

namespace {
ThemeEditor* current;
constexpr CGFloat width=450, bodyHeight=548, globalHeight=158, footerHeight=80;
NSArray* languages() { return @[@"system",@"en",@"zh-Hans"]; }
NSArray* builtins() { return @[@"Ink",@"Dusk",@"Paper"]; }
NSColor* ink() { return cube::themeColor(@"#19343A"); }
NSColor* teal() { return cube::themeColor(@"#136958"); }
NSColor* muted() { return cube::themeColor(@"#526369"); }
NSTextField* label(NSView* parent,NSString* title,NSRect rect,CGFloat size=13,NSFontWeight weight=NSFontWeightRegular) {
    auto t=[NSTextField labelWithString:title];
    t.frame=rect;
    t.font=[NSFont systemFontOfSize:size weight:weight];
    t.textColor=ink();
    t.lineBreakMode=NSLineBreakByTruncatingTail;
    t.maximumNumberOfLines=1;
    [parent addSubview:t];
    return t;
}
void line(NSView* parent,CGFloat y) {
    auto sep=[[NSBox alloc] initWithFrame:NSMakeRect(20,y,width-40,1)];
    sep.boxType=NSBoxSeparator;
    [parent addSubview:sep];
}
NSString* trim(NSString* s) {
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
NSString* hex(NSColor* color) {
    auto c=[color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!c) return nil;
    auto byte=[](CGFloat v){return unsigned(std::round(std::clamp(v,0.,1.)*255));};
    return [NSString stringWithFormat:@"#%02X%02X%02X",byte(c.redComponent),byte(c.greenComponent),byte(c.blueComponent)];
}
double luminance(NSString* value) {
    auto channel=[](NSUInteger n) {
        double v=(n&255)/255.;
        return v<=.04045 ? v/12.92 : std::pow((v+.055)/1.055,2.4);
    };
    auto rgb=cube::parseColor(value);
    return .2126*channel(rgb>>16)+.7152*channel(rgb>>8)+.0722*channel(rgb);
}
NSArray* fonts() {
    auto result=[NSMutableOrderedSet orderedSetWithObjects:@"Menlo",@"Monaco",@"Courier New",nil];
    auto manager=NSFontManager.sharedFontManager;
    for (NSString* family in [manager.availableFontFamilies sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        if ([family hasPrefix:@"."]) continue;
        auto f=[manager fontWithFamily:family traits:0 weight:5 size:14];
        if (f.fixedPitch) [result addObject:family];
    }
    return result.array;
}
}

@interface ThemeCanvas : NSView @end
@implementation ThemeCanvas
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [cube::themeColor(@"#F8FAFA") setFill];
    NSRectFill(NSIntersectionRect(self.bounds,dirty));
}
@end

// A compact sample of the actual preset, including any local overrides.
@interface ThemeCard : NSButton
@property(nonatomic) NSDictionary* theme;
@property(nonatomic) BOOL chosen;
@end
@implementation ThemeCard
- (void)drawRect:(NSRect)dirty {
    auto bg=cube::themeColor(_theme[@"bg"]), fg=cube::themeColor(_theme[@"fg"]);
    auto accent=cube::themeColor(_theme[@"accent"]);
    auto path=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,3,3) xRadius:8 yRadius:8];
    [bg setFill];
    [path fill];
    [cube::themeMix(bg,fg,.23) setStroke];
    [path stroke];
    if (_chosen || self.highlighted) {
        [teal() setStroke];
        auto border=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,1,1) xRadius:10 yRadius:10];
        border.lineWidth=2;
        [border stroke];
    }
    auto font=[NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    [@"›" drawAtPoint:NSMakePoint(13,9) withAttributes:@{NSFontAttributeName:[NSFont monospacedSystemFontOfSize:17 weight:NSFontWeightBold],NSForegroundColorAttributeName:accent}];
    [self.title drawAtPoint:NSMakePoint(28,11) withAttributes:@{NSFontAttributeName:font,NSForegroundColorAttributeName:fg}];
    if (_chosen) [@"✓" drawAtPoint:NSMakePoint(NSWidth(self.bounds)-28,11)
        withAttributes:@{NSFontAttributeName:font,NSForegroundColorAttributeName:accent}];
    NSArray* colors=_theme[@"ansi"];
    for (NSUInteger i=0;i<6;++i) {
        [cube::themeColor(colors[i+1]) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(14+i*17,36,14,5) xRadius:2 yRadius:2] fill];
    }
}
@end

@interface ThemePanel : NSPanel @end
@implementation ThemePanel
- (BOOL)performKeyEquivalent:(NSEvent*)e {
    if ((e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask)==NSEventModifierFlagCommand &&
        [e.charactersIgnoringModifiers isEqual:@"w"]) { [self close]; return YES; }
    return [super performKeyEquivalent:e];
}
- (void)cancelOperation:(id)sender { [self close]; }
@end

@interface ThemeEditor () <NSWindowDelegate,NSTextFieldDelegate,NSTableViewDelegate,NSTableViewDataSource>
@end

@implementation ThemeEditor {
    ThemePanel* _window;
    NSDictionary* _draft;
    NSString *_name, *_host, *_port, *_key;
    NSMutableDictionary<NSString*,NSControl*>* _controls;
    NSMutableDictionary<NSString*,NSTextField*>* _outputs;
    NSArray<ThemeCanvas*>* _pages;
    NSTextField *_status,*_origin,*_photo,*_surfaceHint,*_modeHint;
    NSSegmentedControl *_language,*_performance;
    NSScrollView* _scroll;
    NSButton* _suggestions;
    NSPopUpButton *_scope,*_themes,*_base,*_fonts,*_bindTheme;
    NSSegmentedControl *_tabs;
    NSTableView* _bindings;
    NSArray<NSString*> *_keys, *_faces;
    FileStore* _images;
    BOOL _pending, _saved;
}
+ (void)showForWindow:(NSWindow*)parent host:(NSString*)host port:(NSString*)port {
    if (current) { [current display:current->_window]; return; }
    current=[self new];
    [current present:parent host:host ?: @"" port:port ?: @""];
}
- (void)display:(NSPanel*)window { [window makeKeyAndOrderFront:nil]; }

- (void)add:(NSControl*)c to:(NSView*)parent key:(NSString*)key frame:(NSRect)frame action:(SEL)action {
    c.identifier=key;
    c.frame=frame;
    c.target=self;
    c.action=action;
    _controls[key]=c;
    [parent addSubview:c];
}
- (NSButton*)button:(NSString*)title key:(NSString*)key in:(NSView*)parent frame:(NSRect)rect action:(SEL)action {
    auto b=[NSButton buttonWithTitle:title target:self action:action];
    [self add:b to:parent key:key frame:rect action:action];
    return b;
}
- (void)icon:(NSString*)symbol key:(NSString*)key tip:(NSString*)tip in:(NSView*)parent x:(CGFloat)x {
    auto b=[NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:tip] target:self action:nil];
    b.bordered=NO;
    b.contentTintColor=ink();
    b.toolTip=tip;
    [self add:b to:parent key:key frame:NSMakeRect(x,116,30,27) action:@selector(edit:)];
}
- (NSPopUpButton*)popup:(NSString*)key title:(NSString*)title in:(NSView*)parent frame:(NSRect)r {
    auto b=[[NSPopUpButton alloc] initWithFrame:r pullsDown:NO];
    [self add:b to:parent key:key frame:r action:@selector(pick:)];
    [b setAccessibilityLabel:title];
    return b;
}
- (NSSegmentedControl*)segments:(NSArray*)items key:(NSString*)key in:(NSView*)parent frame:(NSRect)r {
    auto c=[NSSegmentedControl segmentedControlWithLabels:items trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:nil];
    c.segmentStyle=NSSegmentStyleRounded;
    c.selectedSegment=0;
    [self add:c to:parent key:key frame:r action:@selector(pick:)];
    return c;
}
- (void)slider:(NSString*)key title:(NSString*)title min:(double)min max:(double)max in:(NSView*)parent y:(CGFloat)y {
    label(parent,title,NSMakeRect(20,y+4,144,20));
    auto slider=[NSSlider sliderWithValue:min minValue:min maxValue:max target:self action:nil];
    slider.continuous=YES;
    slider.trackFillColor=teal();
    [slider setAccessibilityLabel:title];
    [self add:slider to:parent key:key frame:NSMakeRect(164,y,202,24) action:@selector(adjust:)];
    auto out=label(parent,@"",NSMakeRect(367,y+4,62,19),12);
    out.alignment=NSTextAlignmentRight;
    out.font=[NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
    _outputs[key]=out;
}
- (void)color:(NSString*)key title:(NSString*)title in:(NSView*)parent at:(NSPoint)p {
    BOOL ansi=[key hasPrefix:@"ansi."];
    auto well=[NSColorWell colorWellWithStyle:NSColorWellStyleMinimal];
    well.supportsAlpha=NO;
    [well setAccessibilityLabel:title];
    [self add:well to:parent key:key frame:NSMakeRect(p.x,p.y,ansi ? 43 : 29,27) action:@selector(colorChanged:)];
    if (ansi) return;
    auto text=[NSTextField textFieldWithString:@""];
    text.font=[NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    text.textColor=ink();
    text.bordered=NO;
    text.drawsBackground=NO;
    text.usesSingleLineMode=YES;
    text.delegate=self;
    [text setAccessibilityLabel:[title stringByAppendingString:CubeText(@" hex value",@"的十六进制色值")]];
    [self add:text to:parent key:[@"hex." stringByAppendingString:key] frame:NSMakeRect(p.x+35,p.y+4,78,20)
        action:@selector(enterHex:)];
}
- (void)terminalPage:(NSView*)v {
    for (NSUInteger i=0;i<3;i++) {
        NSString* title=@[CubeText(@"Accent",@"强调色"),CubeText(@"Text",@"文字"),CubeText(@"Background",@"背景")][i];
        label(v,title,NSMakeRect(20+i*145,7,121,20),12,NSFontWeightMedium);
        [self color:@[@"accent",@"fg",@"bg"][i] title:title in:v at:NSMakePoint(20+i*145,31)];
    }
    line(v,75);
    label(v,CubeText(@"Font",@"字体"),NSMakeRect(20,96,140,20));
    _fonts=[self popup:@"font" title:CubeText(@"Terminal font",@"终端字体") in:v frame:NSMakeRect(161,91,271,28)];
    [self slider:@"size" title:CubeText(@"Font size",@"字号") min:9 max:36 in:v y:135];
    [self slider:@"lh" title:CubeText(@"Line height",@"行高") min:1.1 max:1.9 in:v y:177];
    line(v,218);
    label(v,CubeText(@"Cursor",@"光标"),NSMakeRect(20,243,140,20));
    [self segments:@[CubeText(@"Block",@"方块"),CubeText(@"Bar",@"竖线"),CubeText(@"Underline",@"下划线")] key:@"shape" in:v frame:NSMakeRect(160,238,272,28)];
    label(v,CubeText(@"The cursor follows the accent unless you assign a color.",@"未单独设置光标颜色时，光标使用强调色。"),NSMakeRect(20,281,410,20),12).textColor=muted();
}
- (void)colorsPage:(NSView*)v {
    NSArray* keys=@[@"cursor",@"sel",@"panel",@"tab",@"divider",@"remote"];
    NSArray* titles=@[CubeText(@"Cursor",@"光标"),CubeText(@"Selection",@"选区"),CubeText(@"Sidebar",@"侧边栏"),CubeText(@"Tabs",@"标签页"),CubeText(@"Divider",@"分隔线"),@"SSH"];
    for (NSUInteger i=0;i<keys.count;i++) {
        CGFloat x=20+214*(i%2), y=9+42*(i/2);
        label(v,titles[i],NSMakeRect(x,y+5,78,20));
        [self color:keys[i] title:titles[i] in:v at:NSMakePoint(x+83,y)];
    }
    line(v,144);
    label(v,CubeText(@"ANSI colors",@"ANSI 颜色"),NSMakeRect(20,165,165,19),13,NSFontWeightSemibold);
    label(v,CubeText(@"Standard above, bright below",@"上排为标准色，下排为亮色"),NSMakeRect(204,165,226,19),12).alignment=NSTextAlignmentRight;
    NSArray* names=@[CubeText(@"Black",@"黑色"),CubeText(@"Red",@"红色"),CubeText(@"Green",@"绿色"),CubeText(@"Yellow",@"黄色"),CubeText(@"Blue",@"蓝色"),CubeText(@"Magenta",@"品红色"),CubeText(@"Cyan",@"青色"),CubeText(@"White",@"白色")];
    for (NSUInteger i=0;i<16;++i)
        [self color:[NSString stringWithFormat:@"ansi.%lu",i]
             title:[NSString stringWithFormat:@"ANSI %lu · %@%@",i,i>7 ? CubeText(@"Bright ",@"亮") : @"",names[i%8]]
             in:v at:NSMakePoint(20+52*(i%8),195+38*(i/8))];
    label(v,CubeText(@"Programs using true color keep their own RGB values.",@"使用真彩色的程序会保留自己的 RGB 色值。"),NSMakeRect(20,281,410,20),12).textColor=muted();
}
- (void)backgroundPage:(NSView*)v {
    [self segments:@[CubeText(@"Solid",@"纯色"),CubeText(@"Glass",@"毛玻璃"),CubeText(@"Photo",@"图片")] key:@"mode" in:v frame:NSMakeRect(17,7,416,29)];
    [self slider:@"tint" title:CubeText(@"Base opacity",@"背景不透明度") min:20 max:100 in:v y:53];
    [self slider:@"panelTint" title:CubeText(@"Sidebar opacity",@"侧边栏不透明度") min:20 max:100 in:v y:92];
    [self slider:@"blur" title:CubeText(@"Blur",@"模糊程度") min:0 max:44 in:v y:131];
    line(v,173);
    _photo=label(v,@"",NSMakeRect(20,192,233,20),13,NSFontWeightSemibold);
    [self segments:@[CubeText(@"Fill",@"填充"),CubeText(@"Fit",@"适应")] key:@"fit" in:v frame:NSMakeRect(267,186,165,28)];
    [self button:CubeText(@"Choose Image…",@"选择图片…") key:@"choose" in:v frame:NSMakeRect(20,222,148,32) action:@selector(chooseImage:)];
    [self button:CubeText(@"Use Mountains",@"使用内置山景") key:@"mountains" in:v frame:NSMakeRect(177,222,144,32) action:@selector(restorePhoto:)];
    _surfaceHint=label(v,@"",NSMakeRect(20,281,415,20),12);
    _surfaceHint.textColor=muted();
}
- (void)sshPage:(NSView*)v {
    label(v,CubeText(@"SSH destinations",@"SSH 主机"),NSMakeRect(20,7,380,19),13,NSFontWeightSemibold);
    label(v,CubeText(@"Match a host alias or user@host. Leave the port blank for any port.",@"填写主机别名或 user@host。端口留空可匹配任意端口。"),
          NSMakeRect(20,31,416,19),12).textColor=muted();
    for (NSString* key in @[@"host",@"port"]) {
        BOOL host=[key isEqual:@"host"];
        auto c=[NSTextField textFieldWithString:host ? _host : _port];
        c.placeholderString=host ? CubeText(@"Host or user@host",@"主机或 user@host") : CubeText(@"Port",@"端口");
        c.usesSingleLineMode=YES;
        [c setAccessibilityLabel:c.placeholderString];
        [self add:c to:v key:key frame:NSMakeRect(host ? 20 : 209,63,host ? 180 : 60,24) action:@selector(bind:)];
    }
    _bindTheme=[self popup:@"bindTheme" title:CubeText(@"SSH theme",@"SSH 主题") in:v frame:NSMakeRect(275,60,157,28)];
    auto scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(20,137,410,164)];
    scroll.borderType=NSBezelBorder;
    scroll.hasVerticalScroller=YES;
    scroll.autohidesScrollers=YES;
    _bindings=[[NSTableView alloc] initWithFrame:scroll.bounds];
    [_bindings setAccessibilityLabel:CubeText(@"SSH theme assignments",@"SSH 主机与主题绑定")];
    _bindings.delegate=self;
    _bindings.dataSource=self;
    _bindings.headerView=nil;
    _bindings.rowHeight=30;
    _bindings.usesAlternatingRowBackgroundColors=YES;
    for (NSString* key in @[@"Host",@"Theme"]) {
        auto column=[[NSTableColumn alloc] initWithIdentifier:key];
        column.width=[key isEqual:@"Host"] ? 248 : 140;
        [_bindings addTableColumn:column];
    }
    scroll.documentView=_bindings;
    [v addSubview:scroll];
    [self button:CubeText(@"Remove",@"移除") key:@"unbind" in:v frame:NSMakeRect(20,94,102,31) action:@selector(unbind:)];
    [self button:CubeText(@"Add or Update",@"添加或更新") key:@"bind" in:v frame:NSMakeRect(288,94,142,31) action:@selector(bind:)];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView*)table { return _keys.count; }
- (NSView*)tableView:(NSTableView*)table viewForTableColumn:(NSTableColumn*)col row:(NSInteger)row {
    auto field=(NSTextField*)[table makeViewWithIdentifier:col.identifier owner:self];
    if (!field) {
        field=[NSTextField labelWithString:@""];
        field.identifier=col.identifier;
        field.lineBreakMode=NSLineBreakByTruncatingMiddle;
        field.frame=NSMakeRect(2,7,col.width-6,18);
    }
    NSString* k=_keys[row];
    field.stringValue=[col.identifier isEqual:@"Host"] ? k : _draft[@"hosts"][k];
    field.toolTip=field.stringValue;
    return field;
}
- (void)tableViewSelectionDidChange:(NSNotification*)note {
    NSInteger row=_bindings.selectedRow;
    _controls[@"unbind"].enabled=row>=0;
    if (row<0 || row>=NSInteger(_keys.count)) return;
    NSString* alias=_keys[row], *port=@"";
    [_bindTheme selectItemWithTitle:_draft[@"hosts"][alias]];
    auto colon=[alias rangeOfString:@":" options:NSBackwardsSearch];
    if (colon.location!=NSNotFound) {
        NSString* host=[alias substringToIndex:colon.location];
        NSString* number=[alias substringFromIndex:NSMaxRange(colon)];
        if ([host hasSuffix:@"]"]) {
            host=[host stringByReplacingOccurrencesOfString:@"[" withString:@""];
            host=[host substringToIndex:host.length-1];
        }
        if (number.length && [[CubeThemes bindingKey:host port:number] isEqual:alias]) {
            alias=host;
            port=number;
        }
    }
    _controls[@"host"].stringValue=alias;
    _controls[@"port"].stringValue=port;
}
- (void)present:(NSWindow*)parent host:(NSString*)host port:(NSString*)port {
    _draft=CubeThemes.settings;
    _images=[[FileStore alloc] initWithProfile:cube::Launch{}];
    _host=[host copy];
    _port=[port copy];
    _key=host.length ? [CubeThemes bindingKey:host port:port] : nil;
    _faces=fonts();
    NSRect area=(parent.screen ?: NSScreen.mainScreen).visibleFrame;
    CGFloat height=MIN(globalHeight+bodyHeight+footerHeight,NSHeight(area)-56);
    auto frame=NSMakeRect(0,0,width,height);
    _window=[[ThemePanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable
        backing:NSBackingStoreBuffered defer:NO];
    _window.titlebarAppearsTransparent=YES;
    _window.titlebarSeparatorStyle=NSTitlebarSeparatorStyleNone;
    _window.releasedWhenClosed=NO;
    _window.delegate=self;
    _window.appearance=[NSAppearance appearanceNamed:NSAppearanceNameAqua];
    _window.backgroundColor=cube::themeColor(@"#F8FAFA");
    _window.collectionBehavior=NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorMoveToActiveSpace;
    [self buildContent];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(languageChanged:)
        name:CubeLanguageChanged object:nil];
    auto r=_window.frame;
    CGFloat x=parent ? NSMaxX(parent.frame)+12 : NSMidX(area)-NSWidth(r)/2;
    if (parent && x+NSWidth(r)>NSMaxX(area)-14) {
        x=NSMinX(parent.frame)-NSWidth(r)-12;
        if (x<NSMinX(area)+14) x=NSMaxX(area)-NSWidth(r)-14;
    }
    r.origin=NSMakePoint(round(x),round((parent ? NSMidY(parent.frame) : NSMidY(area))-NSHeight(r)/2));
    [_window setFrame:[_window constrainFrameRect:r toScreen:parent.screen ?: NSScreen.mainScreen] display:NO];
    if (parent) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(cancel:)
        name:NSWindowWillCloseNotification object:parent];
    [self display:_window];
}

// Rebuild labels and accessibility descriptions in place. The window, draft,
// active preview and any wallpaper request survive a language change.
- (void)buildContent {
    BOOL defaultScope=_scope && _scope.indexOfSelectedItem==0;
    _controls=[NSMutableDictionary dictionary];
    _outputs=[NSMutableDictionary dictionary];
    _window.title=CubeText(@"Cube Settings",@"Cube 设置");
    NSRect frame=_window.contentView.bounds;
    CGFloat height=NSHeight(frame);
    auto root=[[ThemeCanvas alloc] initWithFrame:frame];
    _window.contentView=root;
    auto content=[[ThemeCanvas alloc] initWithFrame:NSMakeRect(0,0,width,globalHeight+bodyHeight)];
    if (height<globalHeight+bodyHeight+footerHeight) {
        _scroll=[[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,width,height-footerHeight)];
        _scroll.drawsBackground=NO;
        _scroll.hasVerticalScroller=YES;
        _scroll.autohidesScrollers=YES;
        _scroll.scrollerStyle=NSScrollerStyleOverlay;
        _scroll.documentView=content;
        [root addSubview:_scroll];
        [content scrollPoint:NSZeroPoint];
    } else [root addSubview:content];
    label(content,CubeText(@"Language",@"语言"),NSMakeRect(20,15,91,19),13,NSFontWeightSemibold);
    _language=[self segments:@[CubeText(@"System",@"跟随系统"),@"English",@"简体中文"]
        key:@"language" in:content frame:NSMakeRect(114,9,318,29)];
    _language.selectedSegment=[languages() indexOfObject:CubeLanguage.preference];
    [_language setAccessibilityLabel:CubeText(@"Interface language",@"界面语言")];
    auto notice=CubeText(@"Language changes are saved immediately, even if you cancel.",
                         @"切换语言后立即保存，点击“取消”不会撤销语言更改。");
    [_language setAccessibilityHelp:notice];
    label(content,notice,NSMakeRect(20,41,410,18),12).textColor=muted();

    auto general=[[ThemeCanvas alloc] initWithFrame:NSMakeRect(0,60,width,globalHeight-61)];
    [content addSubview:general];
    label(general,CubeText(@"Global mode",@"全局模式"),NSMakeRect(20,15,91,19),13,NSFontWeightSemibold);
    _performance=[self segments:@[CubeText(@"Auto",@"自动"),CubeText(@"Performance",@"性能"),CubeText(@"Efficiency",@"节能")] key:@"performanceMode"
        in:general frame:NSMakeRect(114,9,318,29)];
    _performance.segmentDistribution=NSSegmentDistributionFillProportionally;
    [_performance setAccessibilityLabel:CubeText(@"Global performance mode for all sessions",@"所有会话的全局性能模式")];
    _modeHint=label(general,@"",NSMakeRect(20,41,410,18),12);
    _modeHint.textColor=muted();
    _suggestions=[NSButton checkboxWithTitle:CubeText(@"Command suggestions while typing",@"输入时显示命令提示") target:self action:nil];
    _suggestions.toolTip=CubeText(@"Open the command and Vim guide anytime with ⇧⌘L.",@"随时按 ⇧⌘L 打开命令和 Vim 指南。");
    [_suggestions setAccessibilityHelp:_suggestions.toolTip];
    [self add:_suggestions to:general key:@"commandSuggestions" frame:NSMakeRect(18,63,331,23) action:@selector(pick:)];
    auto shortcut=label(general,@"⇧⌘L",NSMakeRect(353,66,77,19),12);
    shortcut.alignment=NSTextAlignmentRight;
    shortcut.textColor=muted();
    shortcut.toolTip=_suggestions.toolTip;
    line(content,globalHeight-1);
    auto body=[[ThemeCanvas alloc] initWithFrame:NSMakeRect(0,globalHeight,width,bodyHeight)];
    [content addSubview:body];
    label(body,CubeText(@"Editing",@"编辑对象"),NSMakeRect(20,14,83,19),12,NSFontWeightMedium);
    _scope=[self popup:@"scope" title:CubeText(@"Apply theme to",@"应用主题到") in:body frame:NSMakeRect(96,8,224,28)];
    [_scope addItemWithTitle:CubeText(@"Default theme",@"默认主题")];
    if (_key.length) {
        [_scope addItemWithTitle:[@"SSH · " stringByAppendingString:_key]];
        [_scope selectItemAtIndex:defaultScope ? 0 : 1];
        _scope.toolTip=_key;
    } else {
        _scope.hidden=YES;
        label(body,CubeText(@"Default theme",@"默认主题"),NSMakeRect(99,13,220,20),13,NSFontWeightSemibold);
    }
    auto live=label(body,CubeText(@"●   Live preview",@"●   实时预览"),NSMakeRect(322,14,108,19),12,NSFontWeightMedium);
    live.textColor=teal();
    live.alignment=NSTextAlignmentRight;
    for (NSUInteger i=0;i<3;++i) {
        auto b=[ThemeCard new];
        b.title=builtins()[i];
        b.bordered=NO;
        [self add:b to:body key:[@"preset." stringByAppendingString:b.title] frame:NSMakeRect(17+i*141,44,134,56)
             action:@selector(pick:)];
    }
    _themes=[self popup:@"theme" title:CubeText(@"Current theme",@"当前主题") in:body frame:NSMakeRect(17,115,221,28)];
    [self icon:@"plus" key:@"create" tip:CubeText(@"Create a theme based on this one",@"基于当前主题新建主题") in:body x:243];
    [self icon:@"pencil" key:@"rename" tip:CubeText(@"Rename theme",@"重命名主题") in:body x:275];
    [self icon:@"trash" key:@"delete" tip:CubeText(@"Delete theme",@"删除主题") in:body x:307];
    [self button:CubeText(@"Reset",@"重置") key:@"reset" in:body frame:NSMakeRect(341,114,89,30) action:@selector(reset:)];
    _origin=label(body,@"",NSMakeRect(20,155,407,20),12);
    _origin.textColor=muted();
    _base=[self popup:@"extends" title:CubeText(@"Base theme",@"基础主题") in:body frame:NSMakeRect(129,149,303,28)];
    _tabs=[self segments:@[CubeText(@"Terminal",@"终端"),CubeText(@"Colors",@"颜色"),CubeText(@"Background",@"背景"),@"SSH"] key:@"page" in:body frame:NSMakeRect(17,187,416,30)];
    auto pages=[NSMutableArray array];
    for (int i=0;i<4;++i) {
        auto page=[[ThemeCanvas alloc] initWithFrame:NSMakeRect(0,224,width,bodyHeight-224)];
        page.hidden=i!=0;
        [body addSubview:page];
        [pages addObject:page];
    }
    _pages=pages;
    [self terminalPage:_pages[0]];
    [self colorsPage:_pages[1]];
    [self backgroundPage:_pages[2]];
    [self sshPage:_pages[3]];

    auto foot=[[ThemeCanvas alloc] initWithFrame:NSMakeRect(0,height-footerHeight,width,footerHeight)];
    [root addSubview:foot];
    line(foot,0);
    _status=label(foot,@"",NSMakeRect(20,9,410,18),12,NSFontWeightMedium);
    [self button:CubeText(@"Import…",@"导入…") key:@"import" in:foot frame:NSMakeRect(20,35,82,32) action:@selector(importFile:)];
    [self button:CubeText(@"Export…",@"导出…") key:@"export" in:foot frame:NSMakeRect(110,35,82,32) action:@selector(exportFile:)];
    auto reload=[NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.clockwise"
        accessibilityDescription:CubeText(@"Reload from file",@"从文件重新载入")] target:self action:nil];
    reload.bordered=NO;
    reload.toolTip=[CubeText(@"Reload from ",@"重新载入文件 ") stringByAppendingString:CubeThemes.path];
    [self add:reload to:foot key:@"reload" frame:NSMakeRect(196,36,31,28) action:@selector(reload:)];
    auto cancel=[self button:CubeText(@"Cancel",@"取消") key:@"cancel" in:foot frame:NSMakeRect(251,35,84,32) action:@selector(cancel:)];
    cancel.keyEquivalent=@"\033";
    auto save=[self button:CubeText(@"Save",@"保存") key:@"save" in:foot frame:NSMakeRect(343,35,87,32) action:@selector(save:)];
    save.keyEquivalent=@"\r";
    save.bezelColor=teal();
    [self populate];
}

- (void)languageChanged:(NSNotification*)note {
    [self deactivateColors];
    // A menu change can arrive halfway through a hex value or host name.
    // Keep that text in the editor instead of committing a partial value.
    NSString *editing=nil, *text=nil;
    NSRange selection{};
    for (NSString* key in _controls) {
        auto field=(NSTextField*)_controls[key];
        if (![field isKindOfClass:NSTextField.class] || !field.currentEditor) continue;
        editing=key;
        text=[field.currentEditor.string copy];
        selection=field.currentEditor.selectedRange;
        field.delegate=nil;
        break;
    }
    [_window makeFirstResponder:nil];
    NSInteger page=_tabs.selectedSegment, row=_bindings.selectedRow;
    NSPoint offset=_scroll.contentView.bounds.origin;
    NSString* host=_controls[@"host"].stringValue;
    NSString* port=_controls[@"port"].stringValue;
    NSString* theme=_bindTheme.titleOfSelectedItem;
    BOOL loading=!_controls[@"save"].enabled;
    _bindings.delegate=nil;
    _bindings.dataSource=nil;
    [self buildContent];
    _tabs.selectedSegment=page;
    for (NSUInteger i=0;i<_pages.count;i++) _pages[i].hidden=i!=NSUInteger(page);
    if (row>=0) {
        [_bindings selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [_bindings scrollRowToVisible:row];
    }
    _controls[@"host"].stringValue=host;
    _controls[@"port"].stringValue=port;
    [_bindTheme selectItemWithTitle:theme];
    [_scroll.documentView scrollPoint:offset];
    if (editing) {
        auto field=(NSTextField*)_controls[editing];
        field.stringValue=text;
        if ([_window makeFirstResponder:field]) field.currentEditor.selectedRange=selection;
    }
    if (loading) {
        _controls[@"save"].enabled=NO;
        [self message:CubeText(@"Checking image…",@"正在检查图片…") problem:NO];
    }
}

- (void)message:(NSString*)text problem:(BOOL)problem {
    _status.stringValue=text ?: @"";
    _status.toolTip=text;
    _status.textColor=problem ? cube::themeColor(@"#B44521") : teal();
}
- (void)failure:(NSString*)message detail:(NSString*)detail {
    [self message:message problem:YES];
    if (detail.length) _status.toolTip=[NSString stringWithFormat:@"%@\n%@",message,detail];
}
- (void)settingsError:(NSError*)error {
    NSError* cause=error.userInfo[NSUnderlyingErrorKey];
    [self failure:error.localizedDescription detail:cause.localizedDescription];
}
- (void)cancelPhoto {
    [_images cancelReads];
    _controls[@"save"].enabled=YES;
}
- (void)updateValues {
    _performance.selectedSegment=[CubeThemes.performanceModes indexOfObject:_draft[@"performanceMode"]];
    _suggestions.state=[_draft[@"commandSuggestions"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    NSString* override=CubeThemes.sessionPerformanceMode;
    _modeHint.stringValue=override ? [NSString stringWithFormat:CubeText(@"This launch uses %@. Changes apply next launch.",@"本次启动使用%@模式。更改将在下次启动时生效。"),[_performance labelForSegment:[CubeThemes.performanceModes indexOfObject:override]]] :
        @[CubeText(@"Adapts to activity to balance typing speed and energy use.",@"根据当前活动自动平衡输入响应速度和能耗。"),
          CubeText(@"Prioritizes fast input feedback in every session.",@"所有会话均优先降低输入延迟。"),
          CubeText(@"Reduces energy use when a little extra input delay is fine.",@"降低能耗，输入延迟可能略有增加。")][_performance.selectedSegment];
    [_performance setAccessibilityHelp:_modeHint.stringValue];
    auto t=[CubeThemes resolve:_name settings:_draft];
    for (NSString* key in _outputs) {
        double value=[t[key] doubleValue];
        _controls[key].doubleValue=value;
        NSString* format=[key isEqual:@"size"] ? @"%g pt" : [key isEqual:@"lh"] ? @"%.2f" :
            [key isEqual:@"blur"] ? ([t[@"mode"] isEqual:@"glass"] ? @"%g" : @"%g px") : @"%g%%";
        _outputs[key].stringValue=[NSString stringWithFormat:format,value];
        if ([key isEqual:@"blur"] && [t[@"mode"] isEqual:@"glass"])
            _outputs[key].stringValue=!value ? CubeText(@"Off",@"关闭") : value<=12 ? CubeText(@"Light",@"轻度") : value<=28 ? CubeText(@"Medium",@"中度") : CubeText(@"Strong",@"强烈");
    }
    for (NSString* key in _controls) {
        NSColorWell* well=(NSColorWell*)_controls[key];
        if (![well isKindOfClass:NSColorWell.class]) continue;
        NSString* value=[key hasPrefix:@"ansi."] ? t[@"ansi"][[[key substringFromIndex:5] integerValue]] : t[key];
        if (!well.active) well.color=cube::themeColor(value);
        well.toolTip=[NSString stringWithFormat:@"%@  %@",well.accessibilityLabel,value];
        NSTextField* text=(NSTextField*)_controls[[@"hex." stringByAppendingString:key]];
        if (text && !text.currentEditor) text.stringValue=value.uppercaseString;
    }
    for (NSString* p in builtins()) {
        auto card=(ThemeCard*)_controls[[@"preset." stringByAppendingString:p]];
        card.theme=[CubeThemes resolve:p settings:_draft];
        card.chosen=[_name isEqual:p];
        card.needsDisplay=YES;
    }
    NSDictionary* modes=@{@"shape":@[@"block",@"bar",@"line"],@"fit":@[@"cover",@"contain"],
        @"mode":@[@"solid",@"glass",@"photo"]};
    for (NSString* k in modes)
        [(NSSegmentedControl*)_controls[k] setSelectedSegment:[modes[k] indexOfObject:t[k]]];
    BOOL solid=[t[@"mode"] isEqual:@"solid"], photo=[t[@"mode"] isEqual:@"photo"];
    _controls[@"tint"].enabled=_controls[@"blur"].enabled=!solid;
    _controls[@"fit"].enabled=photo;
    _controls[@"mountains"].enabled=photo && [t[@"image"] length];
    _photo.stringValue=[t[@"image"] length] ? [t[@"image"] lastPathComponent] : CubeText(@"Mountains",@"山景");
    _photo.toolTip=t[@"image"];
    _photo.textColor=photo ? ink() : muted();
    _surfaceHint.stringValue=solid ? CubeText(@"Solid uses the terminal background color.",@"纯色模式使用终端背景色。") :
        photo ? CubeText(@"The image stays on this Mac and is omitted from exports.",@"图片仅保存在本机，导出的主题不包含图片路径。") :
        CubeText(@"Glass uses system blur levels. Results depend on macOS.",@"毛玻璃使用系统模糊效果，效果因 macOS 版本而异。");
    double a=luminance(t[@"bg"]), b=luminance(t[@"fg"]);
    double contrast=(std::max(a,b)+.05)/(std::min(a,b)+.05);
    [self message:[NSString stringWithFormat:CubeText(@"Text contrast on solid background   %.1f ∶ 1%@",@"文字与纯色背景的对比度   %.1f ∶ 1%@"),
        contrast,contrast<4.5 ? CubeText(@"    ·    Low contrast",@"    ·    对比度偏低") : @""] problem:contrast<4.5];
}
- (void)refresh {
    [self cancelPhoto];
    [self populate];
}
- (void)populate {
    _name=_scope.indexOfSelectedItem==1 ? [CubeThemes nameForHost:_host port:_port settings:_draft] : _draft[@"default"];
    NSArray* names=[CubeThemes names:_draft];
    BOOL custom=![builtins() containsObject:_name];
    for (NSPopUpButton* popup in @[_themes,_bindTheme]) {
        [popup removeAllItems];
        [popup addItemsWithTitles:names];
        [popup selectItemWithTitle:_name];
    }
    _controls[@"rename"].enabled=_controls[@"delete"].enabled=custom;
    _base.hidden=!custom;
    _origin.stringValue=custom ? CubeText(@"Inherit from",@"继承自") : CubeText(@"Built-in theme   ·   Edits affect every session using this theme.",@"内置主题   ·   更改会应用到使用此主题的所有会话。");
    if (custom) {
        [_base removeAllItems];
        for (NSString* name in names) {
            NSString* ancestor=name;
            while (ancestor && ![ancestor isEqual:_name]) ancestor=_draft[@"themes"][ancestor][@"extends"];
            if (!ancestor) [_base addItemWithTitle:name];
        }
        [_base selectItemWithTitle:_draft[@"themes"][_name][@"extends"] ?: @"Ink"];
    }
    [_fonts removeAllItems];
    [_fonts addItemWithTitle:CubeText(@"Automatic",@"自动")];
    [_fonts addItemsWithTitles:_faces];
    NSString* font=[CubeThemes resolve:_name settings:_draft][@"font"];
    if (font.length) {
        if (![_fonts itemWithTitle:font]) [_fonts addItemWithTitle:font];
        [_fonts selectItemWithTitle:font];
    }
    [_bindings deselectAll:nil];
    _keys=[[_draft[@"hosts"] allKeys] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    [_bindings reloadData];
    _controls[@"unbind"].enabled=NO;
    [self updateValues];
}
- (void)flush {
    if (!_pending || current!=self) return;
    _pending=NO;
    [CubeThemes preview:_draft];
}
- (BOOL)apply:(NSDictionary*)next rebuild:(BOOL)rebuild continuous:(BOOL)continuous {
    if (self!=current) return NO;
    NSString* problem=[CubeThemes validationError:next];
    if (problem) { [self refresh]; [self message:problem problem:YES]; return NO; }
    _draft=[next copy];
    _window.documentEdited=YES;
    if (rebuild) [self refresh]; else [self updateValues];
    if (continuous && !_pending)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,32*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ [self flush]; });
    _pending=YES;
    if (!continuous) [self flush];
    return YES;
}
- (void)setValues:(NSDictionary*)values continuous:(BOOL)continuous {
    NSMutableDictionary* next=[_draft mutableCopy];
    NSMutableDictionary* themes=[next[@"themes"] mutableCopy];
    NSMutableDictionary* overrides=[themes[_name] mutableCopy] ?: [NSMutableDictionary dictionary];
    [overrides addEntriesFromDictionary:values];
    themes[_name]=[overrides copy];
    next[@"themes"]=[themes copy];
    [self apply:next rebuild:values[@"extends"]!=nil continuous:continuous];
}
- (void)select:(NSString*)name in:(NSMutableDictionary*)next {
    if (_scope.indexOfSelectedItem==1) {
        NSMutableDictionary* hosts=[next[@"hosts"] mutableCopy];
        hosts[_key]=name;
        next[@"hosts"]=[hosts copy];
    } else next[@"default"]=name;
    [self apply:next rebuild:YES continuous:NO];
}
- (void)deactivateColors {
    for (id c in _controls.allValues) if ([c isKindOfClass:NSColorWell.class] && [c isActive]) [c deactivate];
}
- (void)pick:(NSControl*)sender {
    NSString* key=sender.identifier;
    if (sender==_bindTheme) return;
    if (sender==_language) {
        [CubeLanguage setPreference:languages()[_language.selectedSegment]];
        return;
    }
    [_window makeFirstResponder:nil];
    [self deactivateColors];
    if (sender==_tabs) {
        for (NSUInteger i=0;i<_pages.count;i++) _pages[i].hidden=i!=NSUInteger(_tabs.selectedSegment);
    } else if (sender==_performance || sender==_suggestions) {
        NSMutableDictionary* next=[_draft mutableCopy];
        if (sender==_performance) next[key]=CubeThemes.performanceModes[_performance.selectedSegment];
        else next[key]=@(_suggestions.state==NSControlStateValueOn);
        [self apply:next rebuild:NO continuous:NO];
    } else if (sender==_scope) [self refresh];
    else if (sender==_themes || [key hasPrefix:@"preset."])
        [self select:sender==_themes ? _themes.titleOfSelectedItem : [(NSButton*)sender title] in:[_draft mutableCopy]];
    else if (sender==_fonts) {
        NSString* font=_fonts.indexOfSelectedItem ? _fonts.titleOfSelectedItem : @"";
        // Some families (notably third-party monospace fonts) have a separate
        // PostScript name which is what the renderer passes to NSFont.
        if (font.length && ![NSFont fontWithName:font size:14]) {
            auto face=[NSFontManager.sharedFontManager fontWithFamily:font traits:0 weight:5 size:14];
            font=face.fontName ?: font;
        }
        [self setValues:@{key:font} continuous:NO];
    }
    else if (sender==_base) [self setValues:@{key:_base.titleOfSelectedItem} continuous:NO];
    else {
        auto i=[(NSSegmentedControl*)sender selectedSegment];
        if ([key isEqual:@"mode"]) {
            auto t=[CubeThemes resolve:_name settings:_draft];
            NSString* mode=@[@"solid",@"glass",@"photo"][i];
            if (![mode isEqual:t[@"mode"]]) {
                [self cancelPhoto];
                [self setValues:[CubeThemes backgroundDefaults:mode] continuous:NO];
            }
        } else [self setValues:@{key:([key isEqual:@"shape"] ? @[@"block",@"bar",@"line"] : @[@"cover",@"contain"])[i]}
                     continuous:NO];
    }
}
- (void)adjust:(NSSlider*)sender {
    auto value=sender.doubleValue;
    value=[sender.identifier isEqual:@"lh"] ? round(value*20)/20 : round(value);
    [self setValues:@{sender.identifier:@(value)} continuous:YES];
}
- (void)colorChanged:(NSColorWell*)sender {
    auto key=sender.identifier;
    auto code=hex(sender.color);
    if (!code) { [self message:CubeText(@"Choose an RGB color.",@"请选择 RGB 颜色。") problem:YES]; return; }
    if ([key hasPrefix:@"ansi."]) {
        NSMutableArray* palette=[[CubeThemes resolve:_name settings:_draft][@"ansi"] mutableCopy];
        palette[[[key substringFromIndex:5] integerValue]]=code;
        [self setValues:@{@"ansi":[palette copy]} continuous:YES];
    } else [self setValues:@{key:code} continuous:YES];
}
- (void)enterHex:(NSTextField*)sender {
    NSString* value=trim(sender.stringValue).uppercaseString;
    if (value.length==6) value=[@"#" stringByAppendingString:value];
    NSString* key=[sender.identifier substringFromIndex:4];
    NSString* before=[CubeThemes resolve:_name settings:_draft][key];
    if ([value caseInsensitiveCompare:before]!=NSOrderedSame) [self setValues:@{key:value} continuous:NO];
    sender.stringValue=[[CubeThemes resolve:_name settings:_draft][key] uppercaseString];
}
- (void)controlTextDidEndEditing:(NSNotification*)note { [self enterHex:note.object]; }

- (void)bind:(id)sender {
    auto host=trim(_controls[@"host"].stringValue), port=trim(_controls[@"port"].stringValue);
    if (!host.length || (port.length && (port.length>5 || !port.integerValue || port.integerValue>65535 ||
        [port rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location!=NSNotFound))) {
        [self message:CubeText(@"Enter a host and an optional port from 1 to 65535.",@"请输入主机名。端口可留空，或填写 1 到 65535 之间的数字。") problem:YES];
        return;
    }
    auto key=[CubeThemes bindingKey:host port:port];
    NSMutableDictionary* hosts=[_draft[@"hosts"] mutableCopy];
    hosts[key]=_bindTheme.titleOfSelectedItem;
    NSMutableDictionary* next=[_draft mutableCopy];
    next[@"hosts"]=[hosts copy];
    if ([self apply:next rebuild:YES continuous:NO]) {
        auto row=[_keys indexOfObject:key];
        [_bindings selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [_bindings scrollRowToVisible:row];
    }
}
- (void)unbind:(id)sender {
    if (_bindings.selectedRow<0) return;
    NSMutableDictionary* next=[_draft mutableCopy];
    NSMutableDictionary* hosts=[_draft[@"hosts"] mutableCopy];
    [hosts removeObjectForKey:_keys[_bindings.selectedRow]];
    next[@"hosts"]=[hosts copy];
    [self apply:next rebuild:YES continuous:NO];
}
- (BOOL)available:(NSString*)name {
    if (![[CubeThemes names:_draft] containsObject:name]) return YES;
    [self message:CubeText(@"That name is already in use. Choose another name.",@"此名称已被使用，请换一个名称。") problem:YES];
    return NO;
}
- (void)create:(NSString*)name {
    if (![self available:name]) return;
    NSMutableDictionary* next=[_draft mutableCopy];
    NSMutableDictionary* themes=[next[@"themes"] mutableCopy];
    themes[name]=@{@"extends":_name};
    next[@"themes"]=[themes copy];
    [self select:name in:next];
}
// Repoint every reference in one change, including descendants and remote
// destinations that aren't currently open.
- (void)replaceName:(NSString*)name deleting:(BOOL)deleting {
    if ([builtins() containsObject:_name]) return;
    NSMutableDictionary* next=[_draft mutableCopy];
    NSMutableDictionary* themes=[next[@"themes"] mutableCopy], *hosts=[next[@"hosts"] mutableCopy];
    if (!deleting) themes[name]=themes[_name];
    [themes removeObjectForKey:_name];
    for (NSString* k in themes.allKeys) if ([themes[k][@"extends"] isEqual:_name]) {
        NSMutableDictionary* theme=[themes[k] mutableCopy];
        theme[@"extends"]=name;
        themes[k]=[theme copy];
    }
    for (NSString* k in hosts.allKeys) if ([hosts[k] isEqual:_name]) hosts[k]=name;
    if ([next[@"default"] isEqual:_name]) next[@"default"]=name;
    next[@"hosts"]=[hosts copy];
    next[@"themes"]=[themes copy];
    [self apply:next rebuild:YES continuous:NO];
}
- (void)rename:(NSString*)name {
    if (![name isEqual:_name] && [self available:name]) [self replaceName:name deleting:NO];
}
- (void)deleteTheme {
    [self replaceName:_draft[@"themes"][_name][@"extends"] ?: @"Ink" deleting:YES];
}
- (void)edit:(NSButton*)sender {
    auto alert=[NSAlert new];
    BOOL create=[sender.identifier isEqual:@"create"], remove=[sender.identifier isEqual:@"delete"];
    auto input=[NSTextField textFieldWithString:create ? @"" : _name];
    if (remove) {
        alert.messageText=[NSString stringWithFormat:CubeText(@"Delete “%@”?",@"删除“%@”吗？"),_name];
        alert.informativeText=CubeText(@"Its sessions and derived themes will use the parent theme.",@"使用此主题的会话和派生主题将改用基础主题。");
    } else {
        alert.messageText=create ? [NSString stringWithFormat:CubeText(@"New theme based on %@",@"基于“%@”新建主题"),_name] : CubeText(@"Rename theme",@"重命名主题");
        input.placeholderString=CubeText(@"Theme name",@"主题名称");
        input.frame=NSMakeRect(0,0,285,25);
        alert.accessoryView=input;
        alert.window.initialFirstResponder=input;
    }
    auto action=[alert addButtonWithTitle:create ? CubeText(@"Create",@"新建") : remove ? CubeText(@"Delete",@"删除") : CubeText(@"Rename",@"重命名")];
    action.hasDestructiveAction=remove;
    [alert addButtonWithTitle:CubeText(@"Cancel",@"取消")];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse answer) {
        if (current!=self || answer!=NSAlertFirstButtonReturn) return;
        if (remove) [self deleteTheme];
        else if (create) [self create:trim(input.stringValue)];
        else [self rename:trim(input.stringValue)];
    }];
}
- (void)reset:(id)sender {
    NSMutableDictionary* next=[_draft mutableCopy];
    NSMutableDictionary* themes=[next[@"themes"] mutableCopy];
    if ([builtins() containsObject:_name]) [themes removeObjectForKey:_name];
    else themes[_name]=@{@"extends":themes[_name][@"extends"] ?: @"Ink"};
    next[@"themes"]=[themes copy];
    [self apply:next rebuild:YES continuous:NO];
}
- (void)choosePhoto:(NSString*)path {
    auto name=_name;
    [self cancelPhoto];
    _controls[@"save"].enabled=NO;
    [self message:CubeText(@"Checking image…",@"正在检查图片…") problem:NO];
    [_images perform:@"image" path:path sources:@[] completion:^(NSDictionary* result,NSString* error) {
        if (self!=current || ![name isEqual:self->_name]) return;
        self->_controls[@"save"].enabled=YES;
        if (!result[@"image"]) {
            [self failure:CubeText(@"Choose a supported image up to 24 MiB.",@"请选择不超过 24 MiB 且格式受支持的图片。") detail:error];
            return;
        }
        auto theme=[CubeThemes resolve:name settings:self->_draft];
        BOOL photo=[theme[@"mode"] isEqual:@"photo"];
        [self setValues:@{@"image":path,@"mode":@"photo",@"tint":photo ? theme[@"tint"] : @74,@"blur":photo ? theme[@"blur"] : @0}
             continuous:NO];
    }];
}
- (void)chooseImage:(id)sender {
    auto panel=[NSOpenPanel openPanel];
    panel.prompt=CubeText(@"Choose Image",@"选择图片");
    panel.allowedContentTypes=@[UTTypeImage];
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse answer) {
        if (answer==NSModalResponseOK && current==self) [self choosePhoto:panel.URL.path];
    }];
}
- (void)restorePhoto:(id)sender {
    [self cancelPhoto];
    [self setValues:@{@"image":@""} continuous:NO];
}
- (void)importData:(NSData*)data {
    NSMutableDictionary* next=[_draft mutableCopy];
    NSError* error=nil;
    NSString* name=[CubeThemes importTheme:data into:next error:&error];
    if (name) [self select:name in:next];
    else [self settingsError:error];
}
- (void)importFile:(id)sender {
    auto panel=[NSOpenPanel openPanel];
    panel.prompt=CubeText(@"Import Theme",@"导入主题");
    panel.allowedContentTypes=@[UTTypeJSON];
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse answer) {
        if (answer!=NSModalResponseOK || current!=self) return;
        NSError* error=nil;
        auto attrs=[NSFileManager.defaultManager attributesOfItemAtPath:panel.URL.path error:&error];
        if (!attrs || ![attrs.fileType isEqual:NSFileTypeRegular] || attrs.fileSize>2*1024*1024) {
            [self failure:CubeText(@"Choose a theme JSON file up to 2 MiB.",@"请选择不超过 2 MiB 的主题 JSON 文件。")
                   detail:error.localizedDescription];
            return;
        }
        auto data=[NSData dataWithContentsOfURL:panel.URL options:0 error:&error];
        if (data) [self importData:data];
        else [self failure:CubeText(@"Cannot read the theme file.",@"无法读取主题文件。") detail:error.localizedDescription];
    }];
}
- (void)exportFile:(id)sender {
    auto panel=[NSSavePanel savePanel];
    panel.prompt=CubeText(@"Export Theme",@"导出主题");
    panel.allowedContentTypes=@[UTTypeJSON];
    panel.nameFieldStringValue=[[_name stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByAppendingString:@".json"];
    panel.message=CubeText(@"Exports this theme without local image paths or SSH bindings.",@"导出的主题不包含本地图片路径或 SSH 绑定。");
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse answer) {
        if (answer!=NSModalResponseOK || current!=self) return;
        NSError* error=nil;
        NSData* data=[CubeThemes exportTheme:self->_name settings:self->_draft];
        if (![data writeToURL:panel.URL options:NSDataWritingAtomic error:&error])
            [self failure:CubeText(@"Could not export theme.",@"无法导出主题。") detail:error.localizedDescription];
        else [self message:CubeText(@"Theme exported.",@"已导出主题。") problem:NO];
    }];
}
- (void)reloadFile {
    NSError* error=nil;
    if (![CubeThemes reload:&error]) { [self settingsError:error]; return; }
    _pending=NO;
    [_images cancelReads];
    [CubeThemes preview:nil];
    _draft=CubeThemes.settings;
    _window.documentEdited=NO;
    [self refresh];
    [self message:CubeText(@"Reloaded settings from disk.",@"已从磁盘重新载入设置。") problem:NO];
}
- (void)reload:(id)sender {
    if (!_window.documentEdited) { [self reloadFile]; return; }
    auto alert=[NSAlert new];
    alert.messageText=CubeText(@"Discard edits and reload settings?",@"放弃更改并重新载入设置吗？");
    alert.informativeText=CubeThemes.path;
    [alert addButtonWithTitle:CubeText(@"Reload",@"重新载入")].hasDestructiveAction=YES;
    [alert addButtonWithTitle:CubeText(@"Cancel",@"取消")];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse answer) {
        if (answer==NSAlertFirstButtonReturn && current==self) [self reloadFile];
    }];
}
- (void)cancel:(id)sender { [_window close]; }
- (void)save:(id)sender {
    if (!_controls[@"save"].enabled) return;
    [_window makeFirstResponder:nil];
    NSError* error=nil;
    if (![CubeThemes save:_draft error:&error]) { [self settingsError:error]; return; }
    _saved=YES;
    [_window close];
}
- (void)windowWillClose:(NSNotification*)note {
    if (self!=current) return;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self deactivateColors];
    [_images cancelReads];
    _pending=NO;
    _window.delegate=nil;
    if (!_saved) [CubeThemes preview:nil];
    current=nil;
}
@end
