#import "TransferQueue.h"
#import "Language.h"
#import "CubeThemes.h"
#import "TerminalView.h"
#import "FileTransfer.h"
#import "Mouse.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <QuartzCore/QuartzCore.h>

NSNotificationName const CubeTransfersChanged=@"CubeTransfersChanged";
NSNotificationName const CubeTransferArrived=@"CubeTransferArrived";

namespace {
NSError* unavailable() {
    return [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadUnknownError
        userInfo:@{NSLocalizedDescriptionKey:CubeText(@"SSH connection is no longer available.",@"SSH 连接已不可用。")}];
}
NSString* amount(int64_t bytes) {
    return [NSByteCountFormatter stringFromByteCount:bytes countStyle:NSByteCountFormatterCountStyleFile];
}
}

// A promised file can be requested after the drag has ended, even when the
// user has already switched to a different pane. Never consult the focus here.
@implementation DownloadPromise {
    __weak TerminalView* _origin;
    NSString *_path, *_key;
}
- (instancetype)initWithPane:(TerminalView*)pane path:(NSString*)path directory:(BOOL)directory {
    UTType* type=directory ? UTTypeFolder : [UTType typeWithFilenameExtension:path.pathExtension];
    if (!directory && ![type conformsToType:UTTypeData]) type=UTTypeData;
    if ((self=[super init])) {
        _origin=pane;
        _path=[path copy];
        _key=pane.fileSourceKey;
        self.fileType=type.identifier;
        self.delegate=self;
    }
    return self;
}
- (NSArray<NSPasteboardType>*)writableTypesForPasteboard:(NSPasteboard*)board {
    return [[super writableTypesForPasteboard:board] arrayByAddingObject:cube::mouse::fileType];
}
- (NSPasteboardWritingOptions)writingOptionsForType:(NSPasteboardType)type pasteboard:(NSPasteboard*)board {
    if ([type isEqual:cube::mouse::fileType]) return 0;
    return [super writingOptionsForType:type pasteboard:board];
}
- (id)pasteboardPropertyListForType:(NSPasteboardType)type {
    if ([type isEqual:cube::mouse::fileType]) return @{@"source":_key,@"paths":@[_path]};
    return [super pasteboardPropertyListForType:type];
}
- (NSString*)filePromiseProvider:(NSFilePromiseProvider*)provider fileNameForType:(NSString*)type {
    return _path.lastPathComponent;
}
- (NSOperationQueue*)operationQueueForFilePromiseProvider:(NSFilePromiseProvider*)provider {
    return NSOperationQueue.mainQueue;
}
- (void)filePromiseProvider:(NSFilePromiseProvider*)provider writePromiseToURL:(NSURL*)url
          completionHandler:(void (^)(NSError*))completion {
    if (!url.isFileURL || !url.path.isAbsolutePath || !url.lastPathComponent.length ||
        (url.host.length && ![url.host.lowercaseString isEqual:@"localhost"])) {
        completion([NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteInvalidFileNameError userInfo:nil]);
        return;
    }
    [TransferQueue.shared enqueueFrom:_origin key:_key upload:NO sources:@[_path]
        destination:url.URLByDeletingLastPathComponent.path downloadName:url.lastPathComponent completion:completion];
}
@end

@interface TransferJob : NSObject
@property(nonatomic) FileTransfer* engine;
@property(nonatomic,copy) NSArray<NSString*>* paths;
@property(nonatomic,copy) NSString *folder, *host, *key, *name;
@property(nonatomic,copy) void (^done)(NSError*);
@property(nonatomic) BOOL upload;
@end
@implementation TransferJob @end

@interface TransferQueue ()
@property(nonatomic,readonly) TransferJob* job;
@property(nonatomic,readonly) int64_t completed, total;
@property(nonatomic,readonly) NSUInteger queued;
@property(nonatomic,readonly) double rate;
@property(nonatomic,readonly) NSString *filename, *failure;
@property(nonatomic,readonly) BOOL cancelling, cancelled;
- (void)dismiss;
@end

@implementation TransferQueue {
    NSMutableArray<TransferJob*>* _pending;
    CFTimeInterval _started;
}
+ (TransferQueue*)shared {
    static TransferQueue* shared=[TransferQueue new];
    return shared;
}
- (instancetype)init {
    if ((self=[super init])) _pending=[NSMutableArray array];
    return self;
}
- (BOOL)visible { return _job!=nil; }
- (BOOL)busy { return _job.engine!=nil; }
- (NSUInteger)queued { return _pending.count; }
- (void)notify { [NSNotificationCenter.defaultCenter postNotificationName:CubeTransfersChanged object:self]; }
- (void)enqueueFrom:(TerminalView*)remote key:(NSString*)key upload:(BOOL)upload
            sources:(NSArray<NSString*>*)paths destination:(NSString*)folder
       downloadName:(NSString*)name completion:(void (^)(NSError*))completion {
    if (_cancelling || !remote.isRemote || ![remote acceptsFileSource:key]) {
        if (completion) completion(unavailable());
        return;
    }
    auto profile=remote.fileProfile;
    auto item=[TransferJob new];
    item.paths=paths;
    item.host=[NSString stringWithUTF8String:profile.host.c_str()];
    item.folder=folder;
    item.key=upload ? key : @"local";
    item.upload=upload;
    item.name=name ?: paths.firstObject.lastPathComponent;
    item.engine=[[FileTransfer alloc] initWithProfile:profile];
    item.engine.downloadName=name;
    item.done=completion;
    [_pending addObject:item];
    if (self.busy) [self notify];
    else {
        _failure=nil;
        _cancelled=NO;
        [self advance];
    }
}
- (void)advance {
    TransferJob* item=_pending.firstObject;
    if (!item) { [self notify]; return; }
    [_pending removeObjectAtIndex:0];
    _job=item;
    _started=CACurrentMediaTime();
    _filename=item.name;
    _completed=0;
    _total=-1;
    _rate=0;
    [self notify];
    [item.engine startUpload:item.upload sources:item.paths destination:item.folder
        progress:^(int64_t completed,int64_t total,NSString* name) {
            if (self->_job!=item || !item.engine) return;
            self->_completed=completed;
            self->_total=total;
            if (name.length) self->_filename=name;
            auto elapsed=CACurrentMediaTime()-self->_started;
            if (elapsed>.25) self->_rate=completed/elapsed;
            [self notify];
        } completion:^(NSError* error) {
            if ([error.domain isEqual:NSCocoaErrorDomain] && error.code==NSUserCancelledError)
                self->_cancelled=YES;
            else if (error) self->_failure=[NSString stringWithFormat:@"%@ — %@",item.name,error.localizedDescription];
            if (!error) {
                [NSNotificationCenter.defaultCenter postNotificationName:CubeTransferArrived object:self
                    userInfo:@{@"key":item.key,@"folder":item.folder,@"name":item.name}];
            }
            if (item.done) item.done(error);
            item.done=nil;
            item.engine=nil;
            self->_cancelling=NO;
            [self advance];
        }];
}
- (void)cancelAll {
    if (_cancelling || !self.busy) return;
    _cancelling=YES;
    NSArray<TransferJob*>* rest=[_pending copy];
    [_pending removeAllObjects];
    if (rest.count) _cancelled=YES;
    for (TransferJob* item in rest) {
        if (item.done) item.done([NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]);
    }
    [_job.engine cancel];
    [self notify];
}
- (void)dismiss {
    if (self.busy) return;
    _job=nil;
    _failure=nil;
    [self notify];
}
@end

@implementation TransferStrip {
    NSImageView* _icon;
    NSTextField *_title, *_percent, *_detail;
    NSButton* _stop;
    CGFloat _fraction;
    NSColor *_accent, *_success, *_failure, *_background, *_track;
    NSProgressIndicator* _spinner;
}
- (BOOL)isFlipped { return YES; }
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    self.identifier=@"transfers";
    _icon=[NSImageView new];
    [self addSubview:_icon];
    auto field=^(CGFloat size,CGFloat weight) {
        auto label=[NSTextField labelWithString:@""];
        label.font=[NSFont systemFontOfSize:size weight:weight];
        label.lineBreakMode=NSLineBreakByTruncatingMiddle;
        label.maximumNumberOfLines=1;
        [self addSubview:label];
        return label;
    };
    _title=field(12,NSFontWeightSemibold);
    _detail=field(11,NSFontWeightRegular);
    _detail.lineBreakMode=NSLineBreakByTruncatingTail;
    _percent=field(11,NSFontWeightSemibold);
    _percent.identifier=@"percent";
    _percent.alignment=NSTextAlignmentRight;
    _spinner=[NSProgressIndicator new];
    _spinner.style=NSProgressIndicatorStyleSpinning;
    _spinner.controlSize=NSControlSizeSmall;
    _spinner.displayedWhenStopped=NO;
    [self addSubview:_spinner];
    _stop=[NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark.circle" accessibilityDescription:nil]
                            target:self action:@selector(stop:)];
    _stop.identifier=@"stopTransfer";
    _stop.bordered=NO;
    [self addSubview:_stop];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(languageChanged:) name:CubeLanguageChanged object:nil];
    [self applyTheme:[CubeThemes resolve:@"Ink" settings:@{}]];
    return self;
}
- (void)languageChanged:(NSNotification*)note { [self update]; }
- (void)applyTheme:(NSDictionary*)theme {
    self.appearance=cube::themeAppearance(theme);
    NSColor* panel=cube::themeColor(theme[@"panel"]);
    NSColor* fg=cube::themeColor(theme[@"fg"]);
    _background=[cube::themeMix(panel,fg,.04) colorWithAlphaComponent:[theme[@"panelTint"] doubleValue]/100.];
    _track=[fg colorWithAlphaComponent:.15];
    _success=cube::themeColor(theme[@"accent"]);
    _failure=cube::themeColor(theme[@"ansi"][1]);
    _title.textColor=fg;
    _stop.contentTintColor=_detail.textColor=cube::themeMix(panel,fg,.72);
    [self update];
}
- (void)layout {
    [super layout];
    CGFloat w=NSWidth(self.bounds);
    _icon.frame=NSMakeRect(13,10,16,16);
    _title.frame=NSMakeRect(33,10,w-117,17);
    _percent.frame=NSMakeRect(w-83,10,44,17);
    _spinner.frame=NSMakeRect(w-58,10,15,15);
    _stop.frame=NSMakeRect(w-37,6,27,24);
    _detail.frame=NSMakeRect(12,46,w-24,17);
}
- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth(self.bounds);
    [_background setFill];
    NSRectFill(self.bounds);
    NSRect track=NSMakeRect(14,33,w-28,4);
    [_track setFill];
    [[NSBezierPath bezierPathWithRoundedRect:track xRadius:2 yRadius:2] fill];
    if (_fraction>0) {
        [_accent setFill];
        track.size.width=MAX(4,track.size.width*_fraction);
        [[NSBezierPath bezierPathWithRoundedRect:track xRadius:2 yRadius:2] fill];
    }
}
- (void)stop:(id)sender {
    TransferQueue* q=TransferQueue.shared;
    if (q.busy) [q cancelAll];
    else [q dismiss];
}
- (void)update {
    TransferQueue* q=TransferQueue.shared;
    self.hidden=!q.visible;
    if (!q.visible) { [_spinner stopAnimation:nil]; return; }
    BOOL upload=q.job.upload, active=q.busy, failed=!active && q.failure.length;
    BOOL finished=!active && !failed && !q.cancelled;
    NSString* verb=upload ? CubeText(@"Uploading",@"正在上传") : CubeText(@"Downloading",@"正在下载");
    if (q.cancelling) verb=CubeText(@"Cancelling…",@"正在取消…");
    else if (failed) verb=CubeText(@"Transfer failed",@"传输失败");
    else if (!active) verb=q.cancelled ? CubeText(@"Cancelled",@"已取消") : upload ? CubeText(@"Uploaded",@"已上传") : CubeText(@"Downloaded",@"已下载");
    _fraction=finished ? 1. : q.total>0 ? std::clamp(double(q.completed)/q.total,0.,1.) : 0.;
    _accent=failed ? _failure : _success;
    _icon.contentTintColor=_percent.textColor=_accent;
    NSString* symbol=failed ? @"exclamationmark.triangle" : finished ? @"checkmark.circle.fill" :
        upload ? @"arrow.up.circle" : @"arrow.down.circle";
    _icon.image=[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:verb];
    _title.stringValue=[NSString stringWithFormat:@"%@  %@",verb,failed ? @"" : active ? q.filename : q.job.name];
    _title.toolTip=[NSString stringWithFormat:@"%@  ·  %@  →  %@",verb,q.job.host,q.job.folder];
    if (active && q.total<0) [_spinner startAnimation:nil]; else [_spinner stopAnimation:nil];
    _percent.stringValue=active && q.total<0 ? @"" : [NSString stringWithFormat:@"%d%%",int(_fraction*100)];
    NSString* info;
    if (failed) info=q.failure;
    else if (!active) info=[NSString stringWithFormat:@"%@  ·  %@",amount(q.completed),q.job.folder];
    else if (q.total<0) info=[NSString stringWithFormat:CubeText(@"Preparing  ·  %@",@"正在准备  ·  %@"),q.job.host];
    else {
        info=[NSString stringWithFormat:@"%@ / %@",amount(q.completed),amount(q.total)];
        if (q.rate>0) info=[info stringByAppendingFormat:@"  ·  %@/s",amount(q.rate)];
    }
    if (q.queued) info=[NSString stringWithFormat:CubeText(@"%lu queued  ·  %@",@"%lu 项排队中  ·  %@"),(unsigned long)q.queued,info];
    _detail.stringValue=info;
    _detail.toolTip=info;
    _stop.enabled=!q.cancelling;
    _stop.toolTip=active ? (q.queued ? CubeText(@"Cancel all transfers",@"取消所有传输") : CubeText(@"Cancel transfer",@"取消传输")) : CubeText(@"Dismiss",@"关闭");
    [_stop setAccessibilityLabel:_stop.toolTip];
    self.needsDisplay=YES;
}
@end
