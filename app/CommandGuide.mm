#import "CommandGuide.h"
#import "Language.h"
#import <QuartzCore/QuartzCore.h>

namespace {
enum Page : NSInteger { Start, Files, System, Remote, Development, Vim, All };
NSArray<NSString*>* labels() {
    return CubeChinese() ? @[@"入门",@"文件",@"系统",@"远程",@"开发",@"Vim",@"全部"] :
                          @[@"Start",@"Files",@"System",@"Remote",@"Dev",@"Vim",@"All"];
}
NSTextField* field(NSView* parent, NSRect frame, NSFont* font, NSColor* color) {
    auto text=[NSTextField labelWithString:@""];
    text.font=font;
    text.frame=frame;
    text.textColor=color;
    text.maximumNumberOfLines=1;
    text.lineBreakMode=NSLineBreakByTruncatingTail;
    [parent addSubview:text];
    return text;
}
void rule(NSView* parent, CGFloat y) {
    auto line=[[NSBox alloc] initWithFrame:NSMakeRect(0,y,NSWidth(parent.bounds),1)];
    line.boxType=NSBoxSeparator;
    [parent addSubview:line];
}
}

@implementation CommandGuide {
    NSTextField *_kind, *_example, *_instruction;
    NSColor* _accent;
    BOOL _inVim;
}
- (instancetype)initWithContent:(NSView*)content accent:(NSColor*)accent inVim:(BOOL)vim {
    if (!(self=[super init])) return nil;
    _accent=accent;
    _inVim=vim;
    CGFloat w=NSWidth(content.bounds), h=NSHeight(content.bounds);
    _pin=[NSButton buttonWithTitle:@"" image:[NSImage imageWithSystemSymbolName:@"pin" accessibilityDescription:nil]
                              target:nil action:nil];
    _pin.frame=NSMakeRect(w-152,12,106,31);
    _pin.imagePosition=NSImageLeading;
    [_pin setButtonType:NSButtonTypePushOnPushOff];
    _pin.refusesFirstResponder=YES;
    [content addSubview:_pin];
    _close=[NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:nil] target:nil action:nil];
    _close.bordered=NO;
    _close.frame=NSMakeRect(w-42,13,28,28);
    _close.contentTintColor=NSColor.secondaryLabelColor;
    _close.refusesFirstResponder=YES;
    [content addSubview:_close];

    _tabs=[NSSegmentedControl segmentedControlWithLabels:labels() trackingMode:NSSegmentSwitchTrackingSelectOne
                                                  target:nil action:nil];
    _tabs.frame=NSMakeRect(14,55,w-28,32);
    _tabs.segmentDistribution=NSSegmentDistributionFillEqually;
    _tabs.selectedSegment=vim ? Vim : Start;
    [content addSubview:_tabs];
    CGFloat bottom=h-150;
    _listFrame=NSMakeRect(8,95,w-16,bottom-102);
    rule(content,bottom);
    _kind=field(content,NSMakeRect(20,bottom+11,w-40,18),
                [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold],accent);
    _example=field(content,NSMakeRect(20,bottom+34,w-40,23),
                   [NSFont monospacedSystemFontOfSize:15 weight:NSFontWeightMedium],NSColor.labelColor);
    _instruction=field(content,NSMakeRect(20,bottom+61,w-40,40),
                       [NSFont systemFontOfSize:13],NSColor.secondaryLabelColor);
    _instruction.maximumNumberOfLines=2;
    _instruction.lineBreakMode=NSLineBreakByWordWrapping;
    rule(content,h-49);
    _help=field(content,NSMakeRect(20,h-33,w-184,19),[NSFont systemFontOfSize:12],NSColor.secondaryLabelColor);
    _action=[NSButton buttonWithTitle:@"" target:nil action:nil];
    _action.frame=NSMakeRect(w-158,h-40,144,32);
    _action.bezelStyle=NSBezelStyleRounded;
    _action.refusesFirstResponder=YES;
    [content addSubview:_action];
    [self refreshLanguage];
    return self;
}

- (void)refreshLanguage {
    _pin.title=self.pinned ? CubeText(@"Unpin",@"取消固定") : CubeText(@"Pin Guide",@"边看边练");
    _pin.toolTip=CubeText(@"Keep the guide visible while you type. Drag a blank area to move it.",
                          @"固定到屏幕一侧，回到终端输入时仍可对照查看。拖动空白处可移动。");
    _close.accessibilityLabel=CubeText(@"Close Guide",@"关闭指南");
    _close.toolTip=CubeText(@"Close Guide  Esc",@"关闭指南  Esc");
    _tabs.accessibilityLabel=CubeText(@"Browse commands and Vim tips by task",@"按用途浏览命令和 Vim 操作");
    auto names=labels();
    for (NSInteger i=0;i<_tabs.segmentCount;++i) [_tabs setLabel:names[i] forSegment:i];
}

- (void)showVimPage { _tabs.selectedSegment=Vim; }
- (BOOL)vimPage { return _tabs.selectedSegment==Vim; }
- (BOOL)pinned { return _pin.state==NSControlStateValueOn; }

- (NSString*)section {
    switch (_tabs.selectedSegment) {
        case Start: return CubeText(@"Start here",@"从这里开始");
        case Files: return CubeText(@"Browse folders, read files and search",@"浏览文件夹、阅读和查找文件");
        case System: return CubeText(@"Disk space, processes and system information",@"磁盘、进程和系统信息");
        case Remote: return CubeText(@"SSH, tmux and networking",@"SSH、tmux 和网络");
        case Development: return CubeText(@"Git, containers, packages and builds",@"Git、容器、包管理和构建");
        case Vim: return CubeText(@"Vim tips",@"Vim 操作");
        default: return CubeText(@"All commands",@"全部命令");
    }
}

- (NSArray<CubeCommand*>*)commandsForQuery:(NSString*)query {
    // Search across categories so beginners don't have to classify a task.
    if (query.length) return [CubeCommand matches:query prefixOnly:NO];
    if (self.vimPage) return @[];
    NSArray<CubeCommand*>* all=[CubeCommand matches:@"" prefixOnly:NO];
    if (_tabs.selectedSegment==All) return all;
    auto result=[NSMutableArray<CubeCommand*> array];
    if (_tabs.selectedSegment==Start) {
        for (NSString* text in @[@"pwd",@"ls",@"cd ",@"cd ..",@"mkdir ",@"touch ",@"cat ",@"find . -name ",
                                 @"vim ",@"ssh ",@"clear",@"man "]) {
            for (CubeCommand* cmd in all) if ([text isEqual:cmd.text]) { [result addObject:cmd]; break; }
        }
        return result;
    }
    NSArray<NSString*>* categories;
    switch (_tabs.selectedSegment) {
        case Files: categories=@[@"Files",@"Search",@"Shell"]; break;
        case System: categories=@[@"System",@"Processes",@"Disks"]; break;
        case Remote: categories=@[@"SSH",@"tmux",@"Network"]; break;
        default: categories=@[@"Git",@"Docker",@"Packages",@"Build"]; break;
    }
    for (NSString* name in categories)
        for (CubeCommand* cmd in all) if ([cmd.categoryKey isEqual:name]) [result addObject:cmd];
    return result;
}

- (NSArray<CubeVimTip*>*)tipsForQuery:(NSString*)query {
    return (self.vimPage || query.length || _tabs.selectedSegment==All) ? [CubeVimTip matches:query] : @[];
}

- (void)preview:(CubeCommand*)command tip:(CubeVimTip*)tip {
    _action.hidden=!command && !tip;
    _kind.textColor=tip.caution ? NSColor.systemOrangeColor : _accent;
    if (tip) {
        _kind.stringValue=[NSString stringWithFormat:@"Vim  /  %@     %@",tip.category,tip.caution ? CubeText(@"Watch for unsaved changes",@"请留意未保存的改动") : CubeText(@"Press these keys in order",@"按顺序操作")];
        _example.stringValue=tip.keys;
        _instruction.stringValue=tip.instruction;
        _help.stringValue=CubeText(@"For reference only. No keys are sent to Vim.",@"仅供对照，不会向 Vim 发送按键");
        _action.title=CubeText(@"Back to Terminal  ↩",@"回到终端  ↩");
    } else if (command) {
        BOOL needsValue=[command.text hasSuffix:@" "];
        _kind.stringValue=[NSString stringWithFormat:@"%@  /  %@%@",command.category,
                           [command.example isEqual:command.text] ? CubeText(@"Command",@"命令") : CubeText(@"Example",@"示例"),
                           needsValue ? CubeText(@"     Fill in your own values",@"     请换成自己的参数") : @""];
        _example.stringValue=command.example;
        _instruction.stringValue=command.instruction.length ? command.instruction : CubeText(@"You can edit the command after inserting it. Review it in the terminal, then press Enter to run it.",@"插入后可以继续编辑。确认内容无误，再在终端里按回车运行。");
        _help.stringValue=_inVim ? CubeText(@"Quit Vim before inserting a shell command.",@"当前正在使用 Vim，退出后再插入命令") :
            needsValue ? CubeText(@"Only the command is inserted. Add your own arguments.",@"只插入命令，示例中的参数留给你填写") : CubeText(@"Press Enter in the terminal to run the command.",@"插入后由你按回车运行");
        _action.title=_inVim ? CubeText(@"Back to Terminal  ↩",@"回到终端  ↩") : CubeText(@"Insert Command  ↩",@"插入命令  ↩");
    } else {
        _kind.stringValue=CubeText(@"Search for a task in your own words",@"可以直接描述你想做的事");
        _example.stringValue=CubeText(@"hidden files   ·   connect to a server   ·   quit Vim",@"查看隐藏文件   ·   连接服务器   ·   退出 Vim");
        _instruction.stringValue=CubeText(@"Try a shorter search, or choose a category above.",@"试试更短的关键词，或点击上方分类浏览。");
        _help.stringValue=CubeText(@"Esc  Close",@"Esc  关闭");
    }
    _example.toolTip=_example.stringValue;
    _instruction.toolTip=_instruction.stringValue;
    _kind.accessibilityLabel=_kind.stringValue;
}
@end
