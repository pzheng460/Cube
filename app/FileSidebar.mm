#import "FileSidebar.h"
#import "Language.h"
#import "CubeThemes.h"
#import "FileStore.h"
#import "TerminalView.h"
#import "Mouse.hpp"
#import "ImagePanel.h"
#import "TransferQueue.h"
#import <QuartzCore/QuartzCore.h>

namespace {
struct FileColors {
    NSColor *panel, *preview, *fg, *accent, *remote, *divider, *selection;
    NSColor *muted, *control, *folder, *shell, *photo, *error;
    void apply(NSDictionary* theme) {
        using namespace cube;
        NSColor* base=themeColor(theme[@"panel"]);
        CGFloat alpha=[theme[@"panelTint"] doubleValue]/100.;
        panel=[base colorWithAlphaComponent:alpha];
        preview=[themeMix(base,themeColor(theme[@"bg"]),.6) colorWithAlphaComponent:alpha];
        fg=themeColor(theme[@"fg"]);
        accent=themeColor(theme[@"accent"]);
        remote=themeColor(theme[@"remote"]);
        divider=themeColor(theme[@"divider"]);
        selection=themeMix(base,themeColor(theme[@"sel"]),.68);
        muted=themeMix(base,fg,.70);
        control=themeMix(base,fg,.88);
        folder=themeColor(theme[@"ansi"][4]);
        shell=themeColor(theme[@"ansi"][5]);
        photo=themeColor(theme[@"ansi"][3]);
        error=themeColor(theme[@"ansi"][1]);
    }
};
NSImage* symbol(NSString* name, NSString* label, CGFloat size=13) {
    auto config=[NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightMedium];
    return [[NSImage imageWithSystemSymbolName:name accessibilityDescription:label] imageWithSymbolConfiguration:config];
}
NSTextField* label(NSView* parent, CGFloat size, NSColor* tint, CGFloat weight=NSFontWeightRegular) {
    auto field=[NSTextField labelWithString:@""];
    field.font=[NSFont systemFontOfSize:size weight:weight];
    field.textColor=tint;
    field.lineBreakMode=NSLineBreakByTruncatingTail;
    field.maximumNumberOfLines=1;
    [parent addSubview:field];
    return field;
}
NSString* bytes(NSDictionary* entry) {
    return [NSByteCountFormatter stringFromByteCount:[entry[@"size"] longLongValue]
                                         countStyle:NSByteCountFormatterCountStyleFile];
}
NSString* itemCount(NSUInteger n) {
    if (CubeChinese()) return [NSString stringWithFormat:@"%lu 项",(unsigned long)n];
    return [NSString stringWithFormat:@"%lu item%@",(unsigned long)n,n==1 ? @"" : @"s"];
}
NSString* join(NSString* path,NSString* name) {
    return [path stringByAppendingPathComponent:name];
}
// The file clipboard spans tabs but never retains a live SSH connection.
NSArray<NSString*>* clipboard;
NSString* clipboardSource;
BOOL cutting;
}

@class FileList;
@interface FileSidebar () <NSTableViewDelegate,NSTableViewDataSource,NSSearchFieldDelegate>
- (NSMenu*)fileMenu;
- (BOOL)handleKey:(NSEvent*)event;
- (void)escape;
@end

@interface FileList : NSTableView
@property(nonatomic,weak) FileSidebar* owner;
@property(nonatomic) NSInteger lead;
@property(nonatomic,strong) NSColor *leadColor,*rowColor;
@end
@implementation FileList
- (void)keyDown:(NSEvent*)event {
    if (![_owner handleKey:event]) [super keyDown:event];
}
- (void)mouseDown:(NSEvent*)event {
    self.lead=-1;
    [super mouseDown:event];
}
- (void)setLead:(NSInteger)lead {
    NSInteger previous=_lead;
    _lead=lead;
    for (auto row : {previous,lead})
        if (row>=0 && row<self.numberOfRows)
            [self rowViewAtRow:row makeIfNecessary:NO].needsDisplay=YES;
}
- (NSMenu*)menuForEvent:(NSEvent*)event {
    [self.window makeFirstResponder:self];
    self.lead=-1;
    NSInteger i=[self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (i<0) [self deselectAll:nil];
    else if (![self isRowSelected:i]) [self selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
    return [_owner fileMenu];
}
@end

@interface FilePreview : NSTextView
@property(nonatomic,weak) FileSidebar* owner;
@end
@implementation FilePreview
- (void)cancelOperation:(id)sender { [_owner escape]; }
@end

// Let the list receive context clicks and drops even in an empty folder.
@interface FilePlaceholder : NSTextField @end
@implementation FilePlaceholder
- (NSView*)hitTest:(NSPoint)point { return nil; }
@end

@interface FileRow : NSTableRowView @end
@implementation FileRow
- (void)drawBackgroundInRect:(NSRect)dirty {
    [super drawBackgroundInRect:dirty];
    FileList* table=(FileList*)self.enclosingScrollView.documentView;
    if (table.lead<0 || [table rowForView:self]!=table.lead) return;
    [table.leadColor setFill];
    NSRectFill(NSMakeRect(1,3,3,NSHeight(self.bounds)-6));
}
- (void)drawSelectionInRect:(NSRect)dirty {
    FileList* table=(FileList*)self.enclosingScrollView.documentView;
    [table.rowColor setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,6,1) xRadius:6 yRadius:6] fill];
}
@end

@interface FileCell : NSTableCellView
- (void)configure:(NSDictionary*)entry colors:(const FileColors&)colors;
@end
@implementation FileCell {
    NSTextField* _detail;
}
- (instancetype)init {
    if ((self=[super initWithFrame:NSZeroRect])) {
        self.identifier=@"file";
        auto icon=[NSImageView new];
        [self addSubview:icon];
        self.imageView=icon;
        self.textField=label(self,13,NSColor.labelColor);
        _detail=label(self,11,NSColor.secondaryLabelColor);
        _detail.alignment=NSTextAlignmentRight;
    }
    return self;
}
- (void)layout {
    [super layout];
    CGFloat w=NSWidth(self.bounds), y=floor((NSHeight(self.bounds)-18)/2);
    self.imageView.frame=NSMakeRect(15,y,18,18);
    self.textField.frame=NSMakeRect(39,y,MAX(1,w-126),18);
    _detail.frame=NSMakeRect(w-86,y+2,70,16);
}
- (void)configure:(NSDictionary*)entry colors:(const FileColors&)colors {
    NSString* name=entry[@"name"], *ext=name.pathExtension.lowercaseString;
    BOOL folder=[entry[@"dir"] boolValue], link=[entry[@"link"] boolValue];
    NSString* icon=@"doc";
    NSColor* tint=colors.muted;
    if (folder) { icon=@"folder.fill"; tint=colors.folder; }
    else if (link) { icon=@"link"; tint=colors.photo; }
    else if ([@[@"h",@"hpp",@"c",@"cpp",@"mm",@"m",@"swift",@"rs",@"js",@"ts",@"go",@"py",@"html",@"json"] containsObject:ext]) {
        icon=@"chevron.left.forwardslash.chevron.right"; tint=colors.accent;
    } else if ([@[@"sh",@"zsh",@"bash"] containsObject:ext]) {
        icon=@"terminal"; tint=colors.shell;
    } else if ([FileStore isImageName:name]) {
        icon=@"photo"; tint=colors.photo;
    } else if ([@[@"txt",@"md",@"rtf"] containsObject:ext]) {
        icon=@"doc.text"; tint=colors.control;
    }
    NSString* type=folder ? CubeText(@"Folder",@"文件夹") :
                   link ? CubeText(@"Link",@"链接") : CubeText(@"File",@"文件");
    self.imageView.image=symbol(icon,type,14);
    self.imageView.contentTintColor=tint;
    self.textField.textColor=colors.fg;
    _detail.textColor=colors.muted;
    self.textField.stringValue=name;
    self.toolTip=name;
    _detail.stringValue=folder ? @"›" : link ? type : bytes(entry);
}
@end

@implementation FileSidebar {
    FileColors _colors;
    NSDictionary* _theme;
    BOOL _statusError;
    __weak TerminalView* _pane;
    FileStore* _store;
    NSString *_source, *_path;
    NSMapTable<TerminalView*,NSDictionary*>* _saved;
    NSArray<NSDictionary*> *_entries, *_visibleEntries;
    FileList* _table;
    NSScrollView *_scroll, *_previewScroll;
    FilePreview* _preview;
    NSString *_hintEnglish, *_hintChinese;
    NSButton* _thumbnail;
    ImagePanel* _imagePanel;
    TransferStrip* _transfer;
    BOOL _pendingImage, _openWhenReady, _refreshAfterArrival;
    NSSearchField* _filter;
    NSTextField *_title, *_host, *_summary, *_empty, *_previewTitle, *_metadata;
    NSButton *_plus, *_refresh, *_close, *_up, *_folder, *_locate, *_hidden, *_expand, *_help;
    BOOL _showHidden, _expanded, _loading, _mutating, _updating;
    NSUInteger _previewID;
}
- (BOOL)isFlipped { return YES; }
- (NSButton*)button:(NSString*)icon action:(SEL)action {
    auto b=[NSButton buttonWithImage:symbol(icon,nil) target:self action:action];
    b.bordered=NO;
    [self addSubview:b];
    return b;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    self.identifier=@"files";
    _saved=[NSMapTable weakToStrongObjectsMapTable];
    _title=label(self,16,NSColor.labelColor,NSFontWeightSemibold);
    _host=label(self,11,NSColor.labelColor,NSFontWeightMedium);
    _plus=[self button:@"plus" action:@selector(showNew:)];
    _refresh=[self button:@"arrow.clockwise" action:@selector(refresh:)];
    _close=[self button:@"xmark" action:@selector(hideFiles:)];
    _up=[self button:@"arrow.up" action:@selector(up:)];
    _up.identifier=@"up";
    _folder=[NSButton buttonWithTitle:@"" target:self action:@selector(ancestors:)];
    _folder.imagePosition=NSImageRight;
    _folder.bordered=NO;
    _folder.alignment=NSTextAlignmentLeft;
    _folder.font=[NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    _folder.cell.lineBreakMode=NSLineBreakByTruncatingMiddle;
    [self addSubview:_folder];
    _locate=[self button:@"scope" action:@selector(locate:)];
    _hidden=[self button:@"eye" action:@selector(toggleHidden:)];
    _hidden.identifier=@"hidden";
    _filter=[NSSearchField new];
    _filter.identifier=@"filter";
    _filter.delegate=self;
    _filter.sendsSearchStringImmediately=YES;
    [self addSubview:_filter];

    _scroll=[NSScrollView new];
    _scroll.drawsBackground=NO;
    _scroll.hasVerticalScroller=YES;
    _scroll.autohidesScrollers=YES;
    _table=[FileList new];
    _table.owner=self;
    _table.lead=-1;
    _table.identifier=@"fileList";
    _table.headerView=nil;
    _table.style=NSTableViewStylePlain;
    _table.backgroundColor=NSColor.clearColor;
    _table.intercellSpacing=NSZeroSize;
    _table.rowHeight=28;
    _table.allowsMultipleSelection=YES;
    _table.allowsEmptySelection=YES;
    _table.allowsTypeSelect=NO;
    _table.columnAutoresizingStyle=NSTableViewUniformColumnAutoresizingStyle;
    auto col=[[NSTableColumn alloc] initWithIdentifier:@"name"];
    col.resizingMask=NSTableColumnAutoresizingMask;
    [_table addTableColumn:col];
    _table.target=self;
    _table.doubleAction=@selector(open:);
    _table.delegate=self;
    _table.dataSource=self;
    [_table setDraggingSourceOperationMask:NSDragOperationCopy|NSDragOperationMove forLocal:YES];
    [_table registerForDraggedTypes:@[NSPasteboardTypeFileURL,cube::mouse::fileType]];
    _scroll.documentView=_table;
    [self addSubview:_scroll];
    _empty=[FilePlaceholder labelWithString:@""];
    _empty.font=[NSFont systemFontOfSize:12];
    [self addSubview:_empty];
    _empty.alignment=NSTextAlignmentCenter;
    _empty.maximumNumberOfLines=3;
    _empty.lineBreakMode=NSLineBreakByWordWrapping;
    _previewTitle=label(self,12,NSColor.labelColor,NSFontWeightSemibold);
    _expand=[self button:@"arrow.up.left.and.arrow.down.right" action:@selector(togglePreview:)];
    _expand.enabled=NO;
    _metadata=label(self,11,NSColor.secondaryLabelColor);
    _previewScroll=[NSScrollView new];
    _previewScroll.hasVerticalScroller=YES;
    _previewScroll.autohidesScrollers=YES;
    _previewScroll.drawsBackground=NO;
    _preview=[[FilePreview alloc] initWithFrame:NSMakeRect(0,0,280,60)];
    _preview.owner=self;
    _preview.identifier=@"preview";
    _preview.drawsBackground=NO;
    _preview.editable=NO;
    _preview.richText=NO;
    _preview.font=[NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightRegular];
    _preview.verticallyResizable=YES;
    _preview.horizontallyResizable=NO;
    _preview.autoresizingMask=NSViewWidthSizable;
    _preview.textContainer.widthTracksTextView=YES;
    _previewScroll.documentView=_preview;
    [self addSubview:_previewScroll];
    _thumbnail=[NSButton buttonWithImage:[NSImage new] target:self action:@selector(openPhoto:)];
    _thumbnail.bordered=NO;
    _thumbnail.identifier=@"thumbnail";
    _thumbnail.imageScaling=NSImageScaleProportionallyUpOrDown;
    _thumbnail.image=nil;
    _thumbnail.hidden=YES;
    [self addSubview:_thumbnail];
    _transfer=[[TransferStrip alloc] initWithFrame:NSZeroRect];
    [self addSubview:_transfer];
    NSNotificationCenter* center=NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(transfersChanged:) name:CubeTransfersChanged object:nil];
    [center addObserver:self selector:@selector(transferArrived:) name:CubeTransferArrived object:nil];
    _summary=label(self,11,NSColor.secondaryLabelColor,NSFontWeightMedium);
    _help=[self button:@"keyboard" action:@selector(help:)];
    [center addObserver:self selector:@selector(languageChanged:) name:CubeLanguageChanged object:nil];
    [self applyTheme:[CubeThemes resolve:@"Ink" settings:@{}]];
    [self languageChanged:nil];
    return self;
}
- (void)applyTheme:(NSDictionary*)theme {
    if ([_theme isEqual:theme]) return;
    _theme=[theme copy];
    _colors.apply(theme);
    self.appearance=cube::themeAppearance(theme);
    _title.textColor=_filter.textColor=_previewTitle.textColor=_colors.fg;
    _preview.textColor=_colors.control;
    _preview.selectedTextAttributes=@{NSBackgroundColorAttributeName:_colors.selection,
                                      NSForegroundColorAttributeName:_colors.fg};
    _host.textColor=_pane.isRemote ? _colors.remote : _colors.accent;
    _metadata.textColor=_empty.textColor=_colors.muted;
    _summary.textColor=_statusError ? _colors.error : _colors.muted;
    for (NSButton* button in @[_plus,_refresh,_close,_up,_locate,_expand,_help])
        button.contentTintColor=_colors.control;
    _folder.contentTintColor=_colors.fg;
    _hidden.contentTintColor=_showHidden ? _colors.accent : _colors.control;
    _table.leadColor=_colors.accent;
    _table.rowColor=_colors.selection;
    [self refreshVisibleCells];
    [_transfer applyTheme:theme];
    self.needsDisplay=YES;
}
- (void)refreshVisibleCells {
    // Update visible views in place. A reload would discard selection,
    // scroll position and the current preview request or field editor.
    [_table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView* view,NSInteger row) {
        if (row<0 || row>=NSInteger(self->_visibleEntries.count)) return;
        FileCell* cell=(FileCell*)[view viewAtColumn:0];
        [cell configure:self->_visibleEntries[row] colors:self->_colors];
        view.needsDisplay=YES;
    }];
}
- (void)updateHostLabels {
    if (!_pane.isRemote) _host.stringValue=CubeText(@"Local",@"本机");
    _host.toolTip=_host.stringValue;
    _plus.toolTip=_pane.isRemote ? CubeText(@"Upload, download or create files",@"上传、下载或创建文件") :
                                   CubeText(@"New file or folder",@"新建文件或文件夹");
    [_plus setAccessibilityLabel:_plus.toolTip];
}
- (void)languageChanged:(NSNotification*)note {
    _title.stringValue=CubeText(@"Files",@"文件");
    [_table setAccessibilityLabel:_title.stringValue];
    _filter.placeholderString=CubeText(@"Filter files   /",@"筛选文件   /");
    [_filter setAccessibilityLabel:CubeText(@"Filter files",@"筛选文件")];
    _folder.image=symbol(@"chevron.down",CubeText(@"Show enclosing folders",@"显示上级文件夹"),10);
    _refresh.toolTip=CubeText(@"Refresh folder",@"刷新文件夹");
    _close.toolTip=CubeText(@"Hide Files  ⇧⌘E",@"隐藏文件栏  ⇧⌘E");
    _up.toolTip=CubeText(@"Parent folder  H",@"上级文件夹  H");
    _locate.toolTip=CubeText(@"Go to terminal directory",@"前往终端当前目录");
    _help.toolTip=CubeText(@"Show file shortcuts  ⌘/",@"显示文件快捷键  ⌘/");
    _thumbnail.toolTip=CubeText(@"Open image preview",@"打开图片预览");
    for (NSButton* button in @[_refresh,_close,_up,_locate,_help]) [button setAccessibilityLabel:button.toolTip];
    [self updateHostLabels];
    [self updateHiddenButton];
    [self updateExpandButton];
    [self refreshVisibleCells];
    NSString* error=_statusError ? _summary.stringValue : nil;
    [self updateControls];
    if (!_expand.enabled) _previewTitle.stringValue=self.currentEntry ? _summary.stringValue : CubeText(@"Preview",@"预览");
    else if (!_thumbnail.image) [self updateMetadata:self.currentEntry];
    if (_hintEnglish) _preview.string=CubeText(_hintEnglish,_hintChinese);
    if (error) [self showError:error];
}
- (CGFloat)transferHeight { return _transfer.hidden ? 0 : 71; }
- (void)transfersChanged:(NSNotification*)note {
    BOOL wasHidden=_transfer.hidden;
    [_transfer update];
    if (wasHidden!=_transfer.hidden) self.needsLayout=YES;
}
- (void)transferArrived:(NSNotification*)note {
    NSDictionary* info=note.userInfo;
    if (![_source isEqual:info[@"key"]]) return;
    // Let an in-flight directory change finish before requesting a fresh listing.
    if (_loading || _mutating) { _refreshAfterArrival=YES; return; }
    if (!self.ready || ![_path isEqual:info[@"folder"]]) return;
    [self load:_path select:info[@"name"]];
}
- (CGFloat)previewHeight {
    CGFloat h=NSHeight(self.bounds)-self.transferHeight;
    return _expanded ? MAX(0,h-145) : h<395 ? 0 : MIN(245.,floor(h*.325));
}
- (void)layout {
    [super layout];
    CGFloat w=NSWidth(self.bounds), h=NSHeight(self.bounds), ph=self.previewHeight, y=h-32-ph-self.transferHeight;
    _transfer.frame=NSMakeRect(0,h-32-self.transferHeight,w,self.transferHeight);
    _title.frame=NSMakeRect(13,12,48,22);
    _host.frame=NSMakeRect(65,16,w-167,16);
    _plus.frame=NSMakeRect(w-96,9,28,27);
    _refresh.frame=NSMakeRect(w-67,9,28,27);
    _close.frame=NSMakeRect(w-38,9,28,27);
    _up.frame=NSMakeRect(8,43,28,26);
    _folder.frame=NSMakeRect(40,43,w-113,26);
    _locate.frame=NSMakeRect(w-67,43,28,26);
    _hidden.frame=NSMakeRect(w-38,43,28,26);
    _filter.frame=NSMakeRect(12,76,w-25,24);
    _scroll.hidden=_expanded;
    _scroll.frame=NSMakeRect(0,109,w-4,MAX(0,y-115));
    _table.tableColumns.firstObject.width=_scroll.contentSize.width;
    _empty.frame=NSMakeRect(14,125,w-30,64);
    _metadata.hidden=_previewTitle.hidden=_expand.hidden=!ph;
    _previewScroll.hidden=!ph || _thumbnail.image!=nil;
    _thumbnail.hidden=!ph || !_thumbnail.image;
    _previewTitle.frame=NSMakeRect(14,y+11,w-61,18);
    _expand.frame=NSMakeRect(w-38,y+5,28,25);
    _metadata.frame=NSMakeRect(14,y+31,w-28,16);
    _previewScroll.frame=NSMakeRect(11,y+57,w-22,MAX(0,ph-65));
    _thumbnail.frame=NSMakeRect(14,y+52,w-28,MAX(0,ph-62));
    _summary.frame=NSMakeRect(13,h-24,w-60,16);
    _help.frame=NSMakeRect(w-38,h-30,28,27);
    self.needsDisplay=YES;
}
- (void)drawRect:(NSRect)dirty {
    CGFloat h=NSHeight(self.bounds)-self.transferHeight, ph=self.previewHeight;
    [_colors.panel setFill];
    NSRectFill(NSMakeRect(0,0,NSWidth(self.bounds),h-32-ph));
    NSRectFill(NSMakeRect(0,NSHeight(self.bounds)-32,NSWidth(self.bounds),32));
    [_colors.preview setFill];
    NSRectFill(NSMakeRect(0,h-32-ph,NSWidth(self.bounds),ph));
    [_colors.divider setFill];
    for (CGFloat y : {h-32-ph,h-32}) NSRectFill(NSMakeRect(0,y,NSWidth(self.bounds),1));
}

- (BOOL)containsFocus {
    NSResponder* first=self.window.firstResponder;
    return (first && first==_filter.currentEditor) ||
           ([first isKindOfClass:NSView.class] && [(NSView*)first isDescendantOf:self]);
}
- (void)focusList {
    if (_expanded) [self togglePreview:nil];
    [self.window makeFirstResponder:_table];
}
- (void)hideFiles:(id)sender { [NSApp sendAction:NSSelectorFromString(@"toggleFiles:") to:self.superview from:self]; }
- (void)help:(id)sender {
    [self focusList];
    [NSApp sendAction:NSSelectorFromString(@"showShortcuts:") to:nil from:self];
}
- (void)shutdown {
    ++_previewID;
    [_imagePanel close];
    _imagePanel=nil;
    [_store cancelReads];
    _store=nil;
    _pane=nil;
}
- (void)bindTo:(TerminalView*)pane {
    BOOL available=pane.filesAvailable;
    NSString* source=pane.fileSourceKey;
    if (_pane==pane && [_source isEqual:source] && available==(_store!=nil)) return;
    if (_filter.currentEditor) [self focusList];
    [self shutdown];
    _pane=pane;
    _host.textColor=pane.isRemote ? _colors.remote : _colors.accent;
    _source=source;
    _path=nil;
    _entries=@[];
    _filter.stringValue=@"";
    _loading=_mutating=_refreshAfterArrival=NO;
    auto profile=pane.fileProfile;
    if (pane.isRemote) _host.stringValue=[NSString stringWithFormat:@"SSH  ·  %s",profile.host.c_str()];
    [self updateHostLabels];
    _store=available ? [[FileStore alloc] initWithProfile:profile] : nil;
    [_table setDraggingSourceOperationMask:NSDragOperationCopy forLocal:NO];
    [self filterSelecting:nil];
    if (!available) return;
    NSDictionary* saved=[_saved objectForKey:pane];
    if ([saved[@"source"] isEqual:source]) [self load:saved[@"path"] select:nil];
    else [self locate:nil];
}
- (BOOL)ready { return _path && !_loading && !_mutating && [_pane acceptsFileSource:_source]; }
- (void)status:(NSString*)text error:(BOOL)error {
    _statusError=error;
    _summary.textColor=error ? _colors.error : _colors.muted;
    _summary.stringValue=text;
    _summary.toolTip=text;
}
- (void)updateControls {
    _up.enabled=self.ready && ![_path isEqual:@"/"];
    _locate.enabled=_refresh.enabled=_store && !_mutating;
    _folder.enabled=_plus.enabled=self.ready;
    _folder.title=_path.lastPathComponent ?: CubeText(@"Files",@"文件");
    _folder.toolTip=_path ?: @"";
    _empty.hidden=_expanded || _visibleEntries.count!=0;
    _empty.toolTip=nil;
    _empty.stringValue=_pane && !_store ? CubeText(@"Waiting for SSH connection…",@"正在等待 SSH 连接…") :
        _loading ? CubeText(@"Loading…",@"正在载入…") :
        _filter.stringValue.length ? CubeText(@"No matching files",@"没有匹配的文件") : CubeText(@"Empty folder",@"空文件夹");
    _filter.enabled=(_store!=nil && _path!=nil);
    _hidden.enabled=_store && !_mutating && !_loading;
    if (_loading || _mutating) [self status:_loading ? CubeText(@"Loading…",@"正在载入…") : CubeText(@"Working…",@"正在处理…") error:NO];
    else if (_table.numberOfSelectedRows>1)
        [self status:[NSString stringWithFormat:CubeText(@"%ld selected",@"已选 %ld 项"),(long)_table.numberOfSelectedRows] error:NO];
    else [self status:itemCount(_visibleEntries.count) error:NO];
    self.needsLayout=YES;
}
- (void)showError:(NSString*)message {
    [self status:message error:YES];
    if (!_visibleEntries.count) {
        _empty.stringValue=message;
        _empty.toolTip=message;
    }
}
- (void)load:(NSString*)path select:(NSString*)name {
    [self load:path select:name message:nil];
}
- (void)load:(NSString*)path select:(NSString*)name message:(NSString*)message {
    [self load:path select:name message:message offer:nil];
}
- (BOOL)offerUpload:(NSArray<NSString*>*)paths {
    if (!_pane.isRemote || !_store || _mutating || !paths.count || ![_pane acceptsFileSource:_source]) return NO;
    // A drop on a terminal targets its live shell, even if Files is elsewhere.
    (void)[_pane fileProfile];
    [self load:@"" select:nil message:nil offer:[paths copy]];
    return YES;
}
- (void)load:(NSString*)path select:(NSString*)name message:(NSString*)message offer:(NSArray*)upload {
    if (!_store || _mutating || ![_pane acceptsFileSource:_source]) return;
    [_store cancelReads];
    ++_previewID;
    _loading=YES;
    _refreshAfterArrival=NO;
    [self updateControls];
    __weak FileSidebar* weak=self;
    [_store perform:@"list" path:path sources:@[] completion:^(NSDictionary* result, NSString* error) {
        FileSidebar* view=weak;
        if (!view) return;
        view->_loading=NO;
        if (error) {
            [view updateControls];
            [view showError:error];
            return;
        }
        if (view->_refreshAfterArrival) {
            [view load:result[@"path"] select:name message:message offer:upload];
            return;
        }
        if (![view->_path isEqual:result[@"path"]]) view->_filter.stringValue=@"";
        view->_path=result[@"path"];
        view->_entries=result[@"entries"];
        [view->_saved setObject:@{@"source":view->_source,@"path":view->_path} forKey:view->_pane];
        [view filterSelecting:name];
        if (message.length) [view status:message error:NO];
        if (upload && view.window && !view.window.attachedSheet)
            [view confirmTransfer:upload from:nil to:view->_path];
    }];
}
- (void)locate:(id)sender {
    // Refresh OSC 7 fallback even when the underlying tmux session is unchanged.
    if (_pane.isRemote) (void)[_pane fileProfile];
    [self load:_pane.isRemote ? @"" : _pane.localDirectory select:nil];
}
- (void)refresh:(id)sender {
    if (_path) [self load:_path select:self.currentEntry[@"name"]];
    else [self locate:nil];
}
- (void)gotoFolder:(NSMenuItem*)item { [self load:item.representedObject select:nil]; }
- (void)ancestors:(NSButton*)sender {
    auto menu=[NSMenu new];
    for (NSString* dir=_path;dir.length;dir=dir.stringByDeletingLastPathComponent) {
        auto item=[menu addItemWithTitle:dir action:@selector(gotoFolder:) keyEquivalent:@""];
        item.representedObject=dir;
        item.target=self;
        if ([dir isEqual:@"/"]) break;
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(sender.frame),NSMaxY(sender.frame)) inView:self];
}
- (void)up:(id)sender {
    if (_up.enabled) [self load:_path.stringByDeletingLastPathComponent select:_path.lastPathComponent];
}
- (void)toggleHidden:(id)sender {
    _showHidden=!_showHidden;
    [self updateHiddenButton];
    [self filterSelecting:self.currentEntry[@"name"]];
}
- (void)updateHiddenButton {
    _hidden.contentTintColor=_showHidden ? _colors.accent : _colors.control;
    _hidden.toolTip=_showHidden ? CubeText(@"Hide hidden files  .",@"不显示隐藏文件  .") : CubeText(@"Show hidden files  .",@"显示隐藏文件  .");
    _hidden.image=symbol(_showHidden ? @"eye.slash" : @"eye",_hidden.toolTip);
    [_hidden setAccessibilityLabel:_hidden.toolTip];
}
- (void)filterSelecting:(NSString*)name {
    _updating=YES;
    if (_expanded) {
        BOOL refocus=self.window.firstResponder==_preview;
        [self setExpanded:NO];
        if (refocus) [self.window makeFirstResponder:_table];
    }
    NSString* search=_filter.stringValue;
    NSMutableArray* result=[NSMutableArray array];
    NSUInteger selected=0;
    for (NSDictionary* entry in _entries) {
        NSString* filename=entry[@"name"];
        if (!_showHidden && [filename hasPrefix:@"."]) continue;
        if (search.length && ![filename localizedCaseInsensitiveContainsString:search]) continue;
        if ([filename isEqual:name]) selected=result.count;
        [result addObject:entry];
    }
    _visibleEntries=result;
    _table.lead=-1;
    [_table reloadData];
    if (result.count) {
        [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:selected] byExtendingSelection:NO];
        [_table scrollRowToVisible:selected];
    } else [_table deselectAll:nil];
    _updating=NO;
    [self selectionChanged];
}
- (void)filterChanged:(id)sender { [self filterSelecting:nil]; }
- (void)controlTextDidChange:(NSNotification*)note { [self filterChanged:note.object]; }
- (BOOL)control:(NSControl*)control textView:(NSTextView*)textView doCommandBySelector:(SEL)action {
    if (action==@selector(cancelOperation:)) {
        _filter.stringValue=@"";
        [self filterChanged:nil];
    } else if (action!=@selector(insertNewline:) && action!=@selector(moveDown:)) return NO;
    [self focusList];
    return YES;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView { return _visibleEntries.count; }
- (NSTableRowView*)tableView:(NSTableView*)tableView rowViewForRow:(NSInteger)row {
    auto view=(FileRow*)[tableView makeViewWithIdentifier:@"row" owner:self];
    if (!view) { view=[FileRow new]; view.identifier=@"row"; }
    return view;
}
- (NSView*)tableView:(NSTableView*)tableView viewForTableColumn:(NSTableColumn*)col row:(NSInteger)row {
    auto cell=(FileCell*)[tableView makeViewWithIdentifier:@"file" owner:self] ?: [FileCell new];
    [cell configure:_visibleEntries[row] colors:_colors];
    return cell;
}
- (NSDictionary*)currentEntry {
    NSInteger row=_table.selectedRow;
    return row>=0 && row<(NSInteger)_visibleEntries.count ? _visibleEntries[row] : nil;
}
- (NSArray<NSString*>*)paths {
    NSMutableArray* paths=[NSMutableArray array];
    [_table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger i,BOOL*) {
        [paths addObject:join(self->_path,self->_visibleEntries[i][@"name"])];
    }];
    return paths;
}
- (void)tableViewSelectionDidChange:(NSNotification*)note {
    if (!_updating) [self selectionChanged];
}
- (void)setPreview:(NSString*)text {
    _hintEnglish=_hintChinese=nil;
    _thumbnail.image=nil;
    self.needsLayout=YES;
    _preview.string=text;
    [_preview scrollRangeToVisible:NSMakeRange(0,0)];
}
// Never interpret real file contents, paths or errors as UI placeholders.
- (void)previewHint:(NSString*)english chinese:(NSString*)chinese {
    [self setPreview:CubeText(english,chinese)];
    _hintEnglish=english;
    _hintChinese=chinese;
}
- (void)updateMetadata:(NSDictionary*)entry {
    auto when=[NSDate dateWithTimeIntervalSince1970:[entry[@"mtime"] doubleValue]];
    auto date=[NSDateFormatter localizedStringFromDate:when dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle];
    BOOL folder=[entry[@"dir"] boolValue], link=[entry[@"link"] boolValue];
    NSString* type=folder ? CubeText(@"Folder",@"文件夹") : link ? CubeText(@"Symbolic link",@"符号链接") : bytes(entry);
    _metadata.stringValue=[NSString stringWithFormat:@"%@  ·  %@",type,date];
}
- (void)selectionChanged {
    [self updateControls];
    NSUInteger selection=++_previewID;
    _pendingImage=_openWhenReady=NO;
    NSDictionary* entry=self.currentEntry;
    _expand.enabled=entry && _table.numberOfSelectedRows==1;
    if (!_expand.enabled) {
        _previewTitle.stringValue=entry ? _summary.stringValue : CubeText(@"Preview",@"预览");
        _metadata.stringValue=@"";
        [self setPreview:entry ? [self.paths.lastObject stringByDeletingLastPathComponent] : @""];
        return;
    }
    _previewTitle.stringValue=entry[@"name"];
    [self updateMetadata:entry];
    BOOL folder=[entry[@"dir"] boolValue], link=[entry[@"link"] boolValue];
    BOOL photo=!folder && !link && [FileStore isImageName:entry[@"name"]];
    _pendingImage=photo && self.ready;
    if (link) [self previewHint:@"Symbolic link" chinese:@"符号链接"];
    else if (photo) [self previewHint:@"Loading image…" chinese:@"正在载入图片…"];
    else [self setPreview:@""];
    if (link || !self.ready) return;
    [_store cancelReads];
    // Rapid key repeats and mouse scrubbing should not open a channel per row.
    __weak FileSidebar* weak=self;
    NSString* path=join(_path,entry[@"name"]);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(_pane.isRemote ? 160 : 45)*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        FileSidebar* view=weak;
        if (!view || selection!=view->_previewID || !view.ready) return;
        [view->_store perform:folder ? @"list" : photo ? @"image" : @"preview" path:path sources:@[]
            completion:^(NSDictionary* result,NSString* error) {
                FileSidebar* panel=weak;
                if (!panel || selection!=panel->_previewID) return;
                panel->_pendingImage=NO;
                if (photo && result[@"image"]) {
                    panel->_hintEnglish=panel->_hintChinese=nil;
                    panel->_thumbnail.image=result[@"image"];
                    panel->_metadata.stringValue=[NSString stringWithFormat:@"%@ × %@ px  ·  %@",
                        result[@"width"],result[@"height"],bytes(entry)];
                    [panel->_thumbnail setAccessibilityLabel:entry[@"name"]];
                    panel.needsLayout=YES;
                    if (panel->_openWhenReady && panel.containsFocus && panel.window.keyWindow)
                        [panel openPhoto:nil];
                    return;
                }
                NSString* text=result[@"text"];
                if (folder && !error) {
                    NSMutableArray* lines=[NSMutableArray array];
                    for (NSDictionary* row in result[@"entries"]) {
                        if (!panel->_showHidden && [row[@"name"] hasPrefix:@"."]) continue;
                        if (lines.count==100) { [lines addObject:@"…"]; break; }
                        [lines addObject:[row[@"dir"] boolValue] ? [row[@"name"] stringByAppendingString:@"/"] : row[@"name"]];
                    }
                    text=[lines componentsJoinedByString:@"\n"];
                }
                if (error || text.length) [panel setPreview:error ?: text];
                else if (!text) [panel previewHint:@"No text preview available" chinese:@"无法预览文本"];
                else if (folder) [panel previewHint:@"Empty folder" chinese:@"空文件夹"];
                else [panel previewHint:@"Empty file" chinese:@"空文件"];
            }];
    });
}
- (void)setExpanded:(BOOL)expanded {
    _expanded=expanded;
    _scroll.hidden=_expanded;
    [self updateExpandButton];
}
- (void)updateExpandButton {
    _expand.toolTip=_expanded ? CubeText(@"Back to file list  Esc",@"返回文件列表  Esc") : CubeText(@"Expand preview",@"展开预览");
    _expand.image=symbol(_expanded ? @"arrow.down.right.and.arrow.up.left" : @"arrow.up.left.and.arrow.down.right",_expand.toolTip);
    [_expand setAccessibilityLabel:_expand.toolTip];
}
- (void)openPhoto:(id)sender {
    if (!_thumbnail.image) return;
    if (!_imagePanel) _imagePanel=[ImagePanel new];
    NSString* title=[NSString stringWithFormat:@"%@   ·   %@",_previewTitle.stringValue,_metadata.stringValue];
    [_imagePanel showImage:_thumbnail.image title:title parent:self.window];
}
- (void)togglePreview:(id)sender {
    if (!_expand.enabled && !_expanded) return;
    if (!_expanded && _thumbnail.image) { [self openPhoto:sender]; return; }
    if (!_expanded && _pendingImage) { _openWhenReady=YES; return; }
    [self setExpanded:!_expanded];
    [self.window makeFirstResponder:_expanded ? (NSView*)_preview : (NSView*)_table];
    [self updateControls];
}
- (void)open:(id)sender {
    if (!self.ready || _table.numberOfSelectedRows!=1) return;
    NSDictionary* entry=self.currentEntry;
    if ([entry[@"dir"] boolValue]) [self load:join(_path,entry[@"name"]) select:nil];
    else [self togglePreview:nil];
}
- (void)escape {
    _openWhenReady=NO;
    if (_expanded) [self togglePreview:nil];
    else if (_filter.stringValue.length) { _filter.stringValue=@""; [self filterChanged:nil]; }
    else [self.window makeFirstResponder:_pane];
}

- (void)mutate:(NSString*)op path:(NSString*)dest sources:(NSArray<NSString*>*)sources {
    if (!self.ready) return;
    _mutating=YES;
    ++_previewID;
    [_store cancelReads];
    [self updateControls];
    FileStore* store=_store;
    __weak FileSidebar* weak=self;
    [store perform:op path:dest sources:sources completion:^(NSDictionary* result,NSString* error) {
        if (cutting && [op isEqual:@"move"] && sources==clipboard && !error) clipboard=nil;
        FileSidebar* view=weak;
        if (!view || view->_store!=store) return;
        view->_mutating=NO;
        if (error) {
            [view updateControls];
            [view showError:error];
            return;
        }
        NSString* name=([op isEqual:@"move"] || [op isEqual:@"copy"]) ? sources.firstObject.lastPathComponent :
                       [op isEqual:@"trash"] ? nil : dest.lastPathComponent;
        [view load:view->_path select:name message:result[@"message"]];
    }];
}
- (void)prompt:(NSString*)title op:(NSString*)op {
    if (!self.ready) return;
    BOOL rename=[op isEqual:@"rename"];
    if (rename && _table.numberOfSelectedRows!=1) return;
    auto field=[NSTextField textFieldWithString:rename ? self.currentEntry[@"name"] : @""];
    field.frame=NSMakeRect(0,0,300,24);
    field.placeholderString=CubeText(@"Name",@"名称");
    auto alert=[NSAlert new];
    alert.messageText=title;
    alert.informativeText=[NSString stringWithFormat:@"%@   ·   %@",_host.stringValue,_path];
    alert.accessoryView=field;
    alert.window.initialFirstResponder=field;
    [alert addButtonWithTitle:rename ? CubeText(@"Rename",@"重命名") : CubeText(@"Create",@"创建")];
    [alert addButtonWithTitle:CubeText(@"Cancel",@"取消")];
    NSArray* sources=rename ? self.paths : @[];
    FileStore* store=_store;
    NSString* folder=_path;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse answer) {
        if (answer!=NSAlertFirstButtonReturn || self->_store!=store || ![self->_path isEqual:folder]) return;
        NSString* name=field.stringValue;
        if (!cube::mouse::singleLine(name) || [name isEqual:@"."] || [name isEqual:@".."] || [name containsString:@"/"]) {
            [self showError:CubeText(@"Enter a single name without slashes or control characters.",@"请输入一个名称，不能包含斜杠或控制字符。")];
            return;
        }
        [self mutate:op path:join(folder,name) sources:sources];
    }];
}
- (void)newFile:(id)sender { [self prompt:CubeText(@"New File",@"新建文件") op:@"create"]; }
- (void)newFolder:(id)sender { [self prompt:CubeText(@"New Folder",@"新建文件夹") op:@"mkdir"]; }
- (void)renameFile:(id)sender { [self prompt:CubeText(@"Rename",@"重命名") op:@"rename"]; }
- (void)confirm:(NSString*)op path:(NSString*)dest sources:(NSArray<NSString*>*)paths {
    if (!self.ready || !paths.count) return;
    BOOL trash=[op isEqual:@"trash"];
    NSString* verb=[op isEqual:@"copy"] ? CubeText(@"Copy",@"复制") : CubeText(@"Move",@"移动");
    NSString* target=trash ? (_pane.isRemote ? @"~/.local/share/Cube/Trash" : CubeText(@"Trash",@"废纸篓")) : dest;
    auto alert=[NSAlert new];
    alert.messageText=[NSString stringWithFormat:CubeText(@"%@ %@?",@"确定要%@%@吗？"),verb,
        paths.count==1 ? paths.firstObject.lastPathComponent : itemCount(paths.count)];
    alert.informativeText=[NSString stringWithFormat:@"%@   →   %@",_host.stringValue,target];
    auto confirm=[alert addButtonWithTitle:trash ? CubeText(@"Move to Trash",@"移到废纸篓") : verb];
    auto cancel=[alert addButtonWithTitle:CubeText(@"Cancel",@"取消")];
    if (trash) {
        confirm.hasDestructiveAction=YES;
        confirm.keyEquivalent=@"";
        cancel.keyEquivalent=@"\r";
    }
    FileStore* store=_store;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse answer) {
        if (answer==NSAlertFirstButtonReturn && self->_store==store)
            [self mutate:op path:dest sources:paths];
    }];
}
- (void)trash:(id)sender { [self confirm:@"trash" path:_path sources:self.paths]; }
- (void)stash:(BOOL)cut {
    if (!self.ready || !_table.numberOfSelectedRows) return;
    clipboard=[self.paths copy];
    clipboardSource=_source;
    cutting=cut;
    NSString* verb=cut ? CubeText(@"move",@"移动") : CubeText(@"copy",@"复制");
    [self status:[NSString stringWithFormat:CubeText(@"%@ ready to %@  ·  P to paste",@"%@待%@  ·  按 P 粘贴"),
        itemCount(clipboard.count),verb] error:NO];
}
- (void)cut:(id)sender { [self stash:YES]; }
- (void)copy:(id)sender { [self stash:NO]; }
- (BOOL)canPaste { return self.ready && clipboard.count && [_source isEqual:clipboardSource]; }
- (void)paste:(id)sender {
    if (!self.canPaste) { [self showError:CubeText(@"Copy files from this workspace first.",@"请先从当前工作区复制文件。")]; return; }
    [self mutate:cutting ? @"move" : @"copy" path:_path sources:clipboard];
}
- (void)copyPath:(id)sender {
    auto board=NSPasteboard.generalPasteboard;
    [board clearContents];
    [board setString:[self.paths componentsJoinedByString:@"\n"] forType:NSPasteboardTypeString];
}
- (void)insertPaths:(id)sender {
    if (self.ready && [_pane insertFilePaths:self.paths]) [self.window makeFirstResponder:_pane];
    else [self showError:CubeText(@"Could not insert the selected paths.",@"无法插入所选路径。")];
}
- (void)reveal:(id)sender {
    if (!self.ready || _pane.isRemote) return;
    NSMutableArray* urls=[NSMutableArray array];
    for (NSString* path in self.paths) [urls addObject:[NSURL fileURLWithPath:path]];
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:urls];
}
// The picker is also useful when the destination is not a Finder window.
- (void)chooseTransfer:(BOOL)upload {
    if (!self.ready || !_pane.isRemote || (!upload && !_table.numberOfSelectedRows)) return;
    auto panel=[NSOpenPanel openPanel];
    panel.canChooseFiles=upload;
    panel.canChooseDirectories=YES;
    panel.allowsMultipleSelection=upload;
    panel.canCreateDirectories=!upload;
    panel.resolvesAliases=NO;
    panel.prompt=upload ? CubeText(@"Upload",@"上传") : CubeText(@"Download Here",@"下载到这里");
    panel.message=upload ? [NSString stringWithFormat:CubeText(@"Upload to %@  ·  %@",@"上传到 %@  ·  %@"),_host.stringValue,_path] :
        [NSString stringWithFormat:CubeText(@"Choose a local folder for %@ from %@",@"为来自 %2$@ 的 %1$@ 选择本机文件夹"),
            itemCount(_table.numberOfSelectedRows),_host.stringValue];
    FileStore* source=_store;
    NSString* directory=_path;
    NSArray* files=self.paths;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse answer) {
        if (answer!=NSModalResponseOK || self->_store!=source || !self.ready) return;
        NSArray* paths=upload ? [panel.URLs valueForKey:@"path"] : files;
        NSString* dest=upload ? directory : panel.URL.path;
        [TransferQueue.shared enqueueFrom:self->_pane key:self->_source upload:upload
            sources:paths destination:dest downloadName:nil completion:nil];
    }];
}
- (void)uploadFiles:(id)sender { [self chooseTransfer:YES]; }
- (void)downloadFiles:(id)sender { [self chooseTransfer:NO]; }
- (void)addNewItems:(NSMenu*)menu {
    if (_pane.isRemote) {
        if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
        auto upload=[menu addItemWithTitle:CubeText(@"Upload Files or Folders…",@"上传文件或文件夹…") action:@selector(uploadFiles:) keyEquivalent:@""];
        upload.image=symbol(@"arrow.up.circle",CubeText(@"Upload",@"上传"));
        upload.target=self;
        upload.enabled=self.ready;
        if (_table.numberOfSelectedRows) {
            auto download=[menu addItemWithTitle:CubeText(@"Download to…",@"下载到…") action:@selector(downloadFiles:) keyEquivalent:@""];
            download.image=symbol(@"arrow.down.circle",CubeText(@"Download",@"下载"));
            download.target=self;
            download.enabled=self.ready;
        }
        [menu addItem:NSMenuItem.separatorItem];
    }
    for (bool folder : {false,true}) {
        NSString* name=folder ? CubeText(@"New Folder…",@"新建文件夹…") : CubeText(@"New File…",@"新建文件…");
        SEL action=folder ? @selector(newFolder:) : @selector(newFile:);
        auto item=[menu addItemWithTitle:name action:action keyEquivalent:@""];
        item.target=self;
        item.enabled=self.ready;
    }
}
- (void)showNew:(NSButton*)sender {
    auto menu=[NSMenu new];
    [self addNewItems:menu];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(sender.frame),NSMaxY(sender.frame)) inView:self];
}
- (BOOL)validateMenuItem:(NSMenuItem*)item {
    if (item.action==@selector(paste:)) return self.canPaste;
    if (item.action==@selector(cut:) || item.action==@selector(copy:))
        return self.ready && _table.numberOfSelectedRows>0;
    return self.ready;
}
- (NSMenu*)fileMenu {
    auto menu=[NSMenu new];
    menu.autoenablesItems=NO;
    auto add=^(NSString* title, SEL action, NSString* icon, BOOL enabled) {
        auto item=[menu addItemWithTitle:title action:action keyEquivalent:@""];
        item.target=self;
        item.enabled=enabled && self.ready;
        item.image=symbol(icon,title);
    };
    NSInteger n=_table.numberOfSelectedRows;
    if (n) {
        BOOL dir=[self.currentEntry[@"dir"] boolValue];
        add(dir ? CubeText(@"Open Folder",@"打开文件夹") : CubeText(@"Preview",@"预览"),@selector(open:),dir ? @"folder" : @"eye",n==1);
        add(CubeText(@"Insert Path in Terminal",@"在终端中插入路径"),@selector(insertPaths:),@"terminal",YES);
        add(CubeText(@"Copy Path",@"复制路径"),@selector(copyPath:),@"doc.on.clipboard",YES);
        if (!_pane.isRemote) add(CubeText(@"Show in Finder",@"在访达中显示"),@selector(reveal:),@"magnifyingglass",YES);
        [menu addItem:NSMenuItem.separatorItem];
        add(CubeText(@"Copy",@"复制"),@selector(copy:),@"doc.on.doc",YES);
        add(CubeText(@"Cut",@"剪切"),@selector(cut:),@"scissors",YES);
    }
    add(CubeText(@"Paste Here",@"粘贴到这里"),@selector(paste:),@"clipboard",self.canPaste);
    if (!_pane.isRemote) [menu addItem:NSMenuItem.separatorItem];
    [self addNewItems:menu];
    if (n) {
        add(CubeText(@"Rename…",@"重命名…"),@selector(renameFile:),@"pencil",n==1);
        add(CubeText(@"Move to Trash…",@"移到废纸篓…"),@selector(trash:),@"trash",YES);
    }
    return menu;
}
- (BOOL)handleKey:(NSEvent*)event {
    auto flags=event.modifierFlags;
    NSString* key=event.charactersIgnoringModifiers;
    if (!key.length || flags&(NSEventModifierFlagControl|NSEventModifierFlagOption)) return NO;
    unichar c=[key characterAtIndex:0];
    if (flags&NSEventModifierFlagCommand) {
        if (c!=NSDeleteCharacter && c!=NSDeleteFunctionKey) return NO;
        c='d';
    }
    if (c==27) { [self escape]; return YES; }
    if (!self.ready) return NO;
    NSInteger n=_table.numberOfRows;
    switch (c) {
        case 'h': case NSLeftArrowFunctionKey: [self up:nil]; break;
        case 'l': case NSRightArrowFunctionKey: [self open:nil]; break;
        case '\r': case NSEnterCharacter:
            if (flags&NSEventModifierFlagShift) [self insertPaths:nil];
            else [self open:nil];
            break;
        case 'k': case 'j': case NSUpArrowFunctionKey: case NSDownArrowFunctionKey: case ' ': {
            if (!n) break;
            BOOL mark=_table.lead>=0;
            NSInteger row=mark ? _table.lead : MAX(0,_table.selectedRow);
            if (c==' ') {
                if (mark && [_table isRowSelected:row]) [_table deselectRow:row];
                else [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:YES];
                mark=YES;
            } else if (flags&NSEventModifierFlagShift) { _table.lead=-1; return NO; }
            NSInteger delta=(c=='k' || c==NSUpArrowFunctionKey) ? -1 : 1;
            row=std::clamp<NSInteger>(row+delta,0,n-1);
            if (mark) _table.lead=row;
            else [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
            [_table scrollRowToVisible:row];
            break;
        }
        case '/': [self.window makeFirstResponder:_filter]; break;
        case '.': [self toggleHidden:nil]; break;
        case 'A': [self newFolder:nil]; break;
        case 'a': [self newFile:nil]; break;
        case 'r': [self renameFile:nil]; break;
        case 'u': [self uploadFiles:nil]; break;
        case 's': [self downloadFiles:nil]; break;
        case 'd': if (!event.isARepeat) [self trash:nil]; break;
        case 'y': [self copy:nil]; break;
        case 'x': [self cut:nil]; break;
        case 'p': [self paste:nil]; break;
        default: return NO;
    }
    return YES;
}

// Native URLs travel from Finder or local views. A remote file promise
// supplies bytes to Finder, or just the path when dropped into a terminal.
- (id<NSPasteboardWriting>)tableView:(NSTableView*)table pasteboardWriterForRow:(NSInteger)row {
    if (!self.ready || row<0 || row>=table.numberOfRows) return nil;
    NSDictionary* entry=_visibleEntries[row];
    NSString* path=join(_path,entry[@"name"]);
    if (!_pane.isRemote) return [NSURL fileURLWithPath:path isDirectory:[entry[@"dir"] boolValue]];
    return [[DownloadPromise alloc] initWithPane:_pane path:path directory:[entry[@"dir"] boolValue]];
}
- (NSArray<NSString*>*)dragPaths:(id<NSDraggingInfo>)drag {
    if (!self.ready) return nil;
    auto board=drag.draggingPasteboard;
    NSMutableArray* paths=[NSMutableArray array];
    if ([board.types containsObject:cube::mouse::fileType]) {
        if (![drag.draggingSource isKindOfClass:FileList.class]) return nil;
        FileSidebar* origin=[(FileList*)drag.draggingSource owner];
        if (!origin || !origin.ready || !origin->_pane.isRemote) return nil;
        if (_pane.isRemote && ![_source isEqual:origin->_source]) return nil;
        for (NSPasteboardItem* item in board.pasteboardItems) {
            NSDictionary* data=[item propertyListForType:cube::mouse::fileType];
            if (![data isKindOfClass:NSDictionary.class] || ![origin->_source isEqual:data[@"source"]] ||
                ![data[@"paths"] isKindOfClass:NSArray.class] || [data[@"paths"] count]!=1) return nil;
            [paths addObject:[data[@"paths"] firstObject]];
        }
    } else {
        if (![board.types containsObject:NSPasteboardTypeFileURL]) return nil;
        NSArray* urls=[board readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
        for (NSURL* url in urls) {
            if (!url.isFileURL || (url.host.length && ![url.host.lowercaseString isEqual:@"localhost"])) return nil;
            [paths addObject:url.path];
        }
    }
    for (NSString* path in paths) if (![path isKindOfClass:NSString.class] || ![path hasPrefix:@"/"]) return nil;
    return paths.count && paths.count<=4096 ? paths : nil;
}
- (NSString*)dropTarget:(NSInteger)row {
    if (row>=0 && row<_table.numberOfRows && [_visibleEntries[row][@"dir"] boolValue])
        return join(_path,_visibleEntries[row][@"name"]);
    return _path;
}
- (BOOL)crossesSSH:(id<NSDraggingInfo>)drag {
    BOOL remoteSource=[drag.draggingPasteboard.types containsObject:cube::mouse::fileType];
    return remoteSource!=_pane.isRemote;
}
- (void)confirmTransfer:(NSArray<NSString*>*)paths from:(id<NSDraggingInfo>)drag to:(NSString*)folder {
    BOOL upload=_pane.isRemote;
    FileSidebar* server=upload ? self : [(FileList*)drag.draggingSource owner];
    TerminalView* remote=server->_pane;
    NSString* key=server->_source;
    FileStore* target=_store;
    NSString* name=paths.count==1 ? paths.firstObject.lastPathComponent : itemCount(paths.count);
    NSString* verb=upload ? CubeText(@"Upload",@"上传") : CubeText(@"Download",@"下载");
    auto alert=[NSAlert new];
    alert.messageText=[NSString stringWithFormat:CubeText(@"%@ %@?",@"确定要%@%@吗？"),verb,name];
    alert.informativeText=[NSString stringWithFormat:CubeText(@"%@  →  %@\n%@\n\nExisting files will not be replaced.",@"%@  →  %@\n%@\n\n已有文件不会被覆盖。"),
        upload ? CubeText(@"Local",@"本机") : server->_host.stringValue,upload ? server->_host.stringValue : CubeText(@"Local",@"本机"),folder];
    [alert addButtonWithTitle:verb];
    [alert addButtonWithTitle:CubeText(@"Cancel",@"取消")];
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response!=NSAlertFirstButtonReturn || self->_store!=target) return;
        if (![remote acceptsFileSource:key]) {
            [self showError:CubeText(@"SSH connection is no longer available.",@"SSH 连接已不可用。")];
            return;
        }
        [TransferQueue.shared enqueueFrom:remote key:key upload:upload sources:paths destination:folder
            downloadName:nil completion:nil];
    }];
}
- (NSDragOperation)operationFor:(id<NSDraggingInfo>)drag paths:(NSArray*)sources target:(NSString*)dest {
    if (!sources.count || !dest.length) return NSDragOperationNone;
    // Identical absolute paths on different machines are unrelated.
    if ([self crossesSSH:drag]) return drag.draggingSourceOperationMask&NSDragOperationCopy;
    for (NSString* path in sources) {
        if ([path isEqual:dest] || [path.stringByDeletingLastPathComponent isEqual:dest] ||
            [dest hasPrefix:[path stringByAppendingString:@"/"]]) return NSDragOperationNone;
    }
    BOOL internal=[drag.draggingSource isKindOfClass:FileList.class];
    auto mask=drag.draggingSourceOperationMask;
    if (internal && (mask&NSDragOperationMove) && !(NSEvent.modifierFlags&NSEventModifierFlagOption))
        return NSDragOperationMove;
    return mask&NSDragOperationCopy;
}
- (NSDragOperation)tableView:(NSTableView*)table validateDrop:(id<NSDraggingInfo>)drag
                 proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation {
    // Treat the gap between two rows as the current folder, never the next item.
    if (operation==NSTableViewDropAbove) row=-1;
    NSString* dest=[self dropTarget:row];
    auto action=[self operationFor:drag paths:[self dragPaths:drag] target:dest];
    if (action) [table setDropRow:[dest isEqual:_path] ? -1 : row dropOperation:NSTableViewDropOn];
    return action;
}
- (BOOL)tableView:(NSTableView*)table acceptDrop:(id<NSDraggingInfo>)drag
              row:(NSInteger)row dropOperation:(NSTableViewDropOperation)operation {
    NSArray* paths=[self dragPaths:drag];
    NSString* dest=[self dropTarget:operation==NSTableViewDropOn ? row : -1];
    auto action=[self operationFor:drag paths:paths target:dest];
    if (!action) return NO;
    if ([self crossesSSH:drag]) [self confirmTransfer:paths from:drag to:dest];
    else [self confirm:action==NSDragOperationMove ? @"move" : @"copy" path:dest sources:paths];
    return YES;
}
@end
