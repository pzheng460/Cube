#import "CommandHints.h"
#import "Language.h"
#import "CommandCatalog.h"
#import "CubeThemes.h"
#import <QuartzCore/QuartzCore.h>

NSString* cube::echoedCommand(const Frame& frame) {
    if (frame.cursor<0 || !frame.rows || !frame.cols || frame.historyOffset ||
        frame.cursor>=frame.rows*frame.cols) return nil;
    int y=frame.cursor/frame.cols, end=frame.cursor%frame.cols;
    auto& line=frame.lines[(frame.base+y)%frame.rows];
    if (!line.valid || end<2) return nil;
    auto cp=[&](int x){return line.cells[x].cp;};
    // Avoid accepting a suggestion before existing text. Allow a shell's
    // right-aligned prompt separated by a wide run of blanks.
    for (int i=end;i<std::min(end+8,frame.cols);++i) if (cp(i)!=U' ') return nil;
    int start=end;
    for (;start>0 && end-start<=64;--start) {
        char32_t c=cp(start-1);
        if (c==U' ' || (c>=U'a' && c<=U'z') || (c>=U'A' && c<=U'Z') ||
            (c>=U'0' && c<=U'9') || c==U'-' || c==U'.' || c==U'_' || c==U'/') continue;
        break;
    }
    if (start==0 || end-start>64 || cp(start)!=U' ') return nil;
    constexpr std::u32string_view prompts=U"$%#>❯➜›»λ➤❱❮";
    if (prompts.find(cp(start-1))==prompts.npos) return nil;
    // Do not treat a redirection/comment on the command line as a second
    // prompt, or offer shell snippets in a Python or SQLite console.
    if (cp(start-1)==U'>' && ((start>=2 && cp(start-2)==U'>') ||
        (start==7 && cp(0)==U's' && cp(1)==U'q' && cp(2)==U'l' &&
         cp(3)==U'i' && cp(4)==U't' && cp(5)==U'e'))) return nil;
    for (int i=0;i<start-2;++i)
        if (prompts.find(cp(i))!=prompts.npos && cp(i+1)==U' ') return nil;
    ++start;
    // In particular, don't offer suggestions for leading-space private lines.
    if (start<end && cp(start)==U' ') return nil;
    char text[65]{};
    for (int i=start;i<end;++i) text[i-start]=char(cp(i));
    return [NSString stringWithUTF8String:text];
}

// The table never becomes first responder. Scrolling and clicking a result
// must not detach the input method from the active terminal.
@interface HintTable : NSTableView
@end
@implementation HintTable
- (BOOL)acceptsFirstResponder { return NO; }
- (void)mouseDown:(NSEvent*)event {
    NSInteger row=[self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (row<0) return;
    [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [self sendAction:self.action to:self.target];
}
@end

@interface CommandHints () <NSTableViewDataSource,NSTableViewDelegate>
@end
@implementation CommandHints {
    NSScrollView* _scroll;
    NSTableView* _list;
    NSArray<CubeCommand*>* _matches;
    NSTextField *_caption, *_keys;
}
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    self.wantsLayer=YES;
    self.layer.cornerRadius=10;
    self.layer.cornerCurve=kCACornerCurveContinuous;
    self.layer.borderWidth=1;
    self.layer.masksToBounds=YES;
    _caption=[NSTextField labelWithString:@""];
    _caption.font=[NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
    [self addSubview:_caption];
    _keys=[NSTextField labelWithString:@""];
    _keys.font=[NSFont systemFontOfSize:11];
    _keys.textColor=NSColor.secondaryLabelColor;
    _keys.lineBreakMode=NSLineBreakByTruncatingTail;
    [self addSubview:_keys];
    _scroll=[NSScrollView new];
    _scroll.drawsBackground=NO;
    _scroll.hasVerticalScroller=YES;
    _scroll.autohidesScrollers=YES;
    _scroll.scrollerStyle=NSScrollerStyleOverlay;
    _list=[[HintTable alloc] initWithFrame:NSMakeRect(0,0,380,100)];
    _list.style=NSTableViewStylePlain;
    _list.headerView=nil;
    _list.rowHeight=28;
    _list.intercellSpacing=NSZeroSize;
    _list.focusRingType=NSFocusRingTypeNone;
    _list.backgroundColor=NSColor.clearColor;
    _list.columnAutoresizingStyle=NSTableViewLastColumnOnlyAutoresizingStyle;
    [_list addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"suggestion"]];
    _list.delegate=self;
    _list.dataSource=self;
    _list.target=self;
    _list.action=@selector(accept:);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(languageChanged:)
                                              name:CubeLanguageChanged object:nil];
    [self languageChanged:nil];
    _scroll.documentView=_list;
    [self addSubview:_scroll];
    return self;
}
- (void)languageChanged:(NSNotification*)note {
    _list.accessibilityLabel=CubeText(@"Shell command suggestions",@"Shell 命令建议");
    if (!_matches.count) return;
    NSInteger row=_list.selectedRow;
    [_list reloadData];
    [self selectRow:std::max(NSInteger(0),row)];
}
- (void)dismiss {
    [self removeFromSuperview];
    _prefix=nil;
    _matches=nil;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView*)table { return _matches.count; }
- (NSView*)tableView:(NSTableView*)table viewForTableColumn:(NSTableColumn*)column row:(NSInteger)row {
    CubeCommand* item=_matches[row];
    auto cell=(NSTableCellView*)[table makeViewWithIdentifier:@"hint" owner:self];
    if (!cell) {
        cell=[[NSTableCellView alloc] initWithFrame:NSMakeRect(0,0,column.width,28)];
        cell.identifier=@"hint";
        auto text=[NSTextField labelWithString:@""];
        text.font=[NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightMedium];
        text.lineBreakMode=NSLineBreakByTruncatingTail;
        cell.textField=text;
        [cell addSubview:text];
        auto detail=[NSTextField labelWithString:@""];
        detail.font=[NSFont systemFontOfSize:12];
        detail.textColor=NSColor.secondaryLabelColor;
        detail.lineBreakMode=NSLineBreakByTruncatingTail;
        detail.tag=10;
        [cell addSubview:detail];
    }
    CGFloat w=column.width;
    auto label=cell.textField;
    label.stringValue=item.text;
    CGFloat width=std::min(std::max(80.,label.intrinsicContentSize.width+4.),w*.56);
    label.frame=NSMakeRect(9,5,width,18);
    auto note=(NSTextField*)[cell viewWithTag:10];
    note.frame=NSMakeRect(17+width,5,std::max(0.,w-width-28),18);
    note.stringValue=item.detail;
    cell.toolTip=[NSString stringWithFormat:@"%@  ·  %@  ·  %@",item.text,item.detail,item.category];
    return cell;
}
- (void)selectRow:(NSInteger)index {
    if (!_matches.count) return;
    auto n=NSInteger(_matches.count);
    index=(index+n)%n;
    [_list selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
    [_list scrollRowToVisible:index];
    _caption.stringValue=[NSString stringWithFormat:CubeText(@"Suggestions    %ld / %ld",@"命令建议    %ld / %ld"),
                          long(index+1),long(n)];
    _keys.stringValue=NSWidth(self.bounds)>308
        ? CubeText(@"⌥↑↓  Select    ⌥↩  Complete    esc  Hide    ⇧⌘L  Guide",@"⌥↑↓  浏览     ⌥↩  补全     esc  收起     ⇧⌘L  指南")
        : CubeText(@"⌥↑↓ Select   ⌥↩ Fill   esc Hide",@"⌥↑↓ 浏览   ⌥↩ 补全   esc 收起");
}
- (BOOL)showPrefix:(NSString*)query inView:(NSView*)owner cursor:(NSRect)cursor theme:(NSDictionary*)theme {
    if (query.length<2) { [self dismiss]; return NO; }
    if (self.superview==owner && [_prefix isEqual:query]) return YES;
    _matches=[CubeCommand matches:query prefixOnly:YES];
    CGFloat w=std::min(430.,NSWidth(owner.bounds)-10.);
    CGFloat below=NSHeight(owner.bounds)-NSMaxY(cursor)-9, above=NSMinY(cursor)-9;
    int n=std::min<int>(5,_matches.count);
    bool up=below<28*n+51 && above>below;
    n=std::min(n,int(((up ? above : below)-51)/28));
    if (n<=0 || w<198) { [self dismiss]; return NO; }
    _prefix=[query copy];
    CGFloat h=51+n*28;
    CGFloat x=std::clamp(NSMinX(cursor)-9.,5.,NSWidth(owner.bounds)-w-5.);
    self.frame=NSMakeRect(round(x),round(up ? NSMinY(cursor)-h-4 : NSMaxY(cursor)+4),w,h);
    self.appearance=cube::themeAppearance(theme);
    self.layer.backgroundColor=cube::themeColor(theme[@"panel"]).CGColor;
    self.layer.borderColor=cube::themeColor(theme[@"divider"]).CGColor;
    _caption.textColor=cube::themeColor(theme[@"accent"]);
    _caption.frame=NSMakeRect(13,5,w-20,17);
    _keys.frame=NSMakeRect(12,h-21,w-20,16);
    _scroll.frame=NSMakeRect(5,25,w-10,n*28);
    _list.tableColumns.firstObject.width=_scroll.contentSize.width;
    if (!self.superview) [owner addSubview:self];
    [_list reloadData];
    [self selectRow:0];
    return YES;
}
- (void)accept:(id)sender {
    NSInteger i=_list.selectedRow;
    if (i>=0 && i<NSInteger(_matches.count) && self.insert) self.insert(_matches[i].text);
}
- (BOOL)handleKey:(NSEvent*)event {
    if (!self.superview || !event.charactersIgnoringModifiers.length) return NO;
    auto flags=event.modifierFlags & (NSEventModifierFlagControl|NSEventModifierFlagCommand|
        NSEventModifierFlagShift|NSEventModifierFlagOption);
    auto c=[event.charactersIgnoringModifiers characterAtIndex:0];
    if (!flags && c==27) { [self dismiss]; return YES; }
    if (flags!=NSEventModifierFlagOption) return NO;
    if (c==NSUpArrowFunctionKey || c==NSDownArrowFunctionKey)
        [self selectRow:_list.selectedRow+(c==NSUpArrowFunctionKey ? -1 : 1)];
    else if (c=='\r' || c==NSEnterCharacter) [self accept:nil];
    else return NO;
    return YES;
}
@end
