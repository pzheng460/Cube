#pragma once
#import <AppKit/AppKit.h>
@class TerminalView;

extern NSNotificationName const CubeTransfersChanged;
extern NSNotificationName const CubeTransferArrived;

// The queue lives outside a tab. Switching panes or hiding Files must never
// retarget or interrupt an accepted drop. All calls are on the main thread.
@interface TransferQueue : NSObject
@property(class,nonatomic,readonly) TransferQueue* shared;
@property(nonatomic,readonly) BOOL busy;
@property(nonatomic,readonly) BOOL visible;
- (void)enqueueFrom:(TerminalView*)remote key:(NSString*)key upload:(BOOL)upload
            sources:(NSArray<NSString*>*)paths destination:(NSString*)folder
       downloadName:(NSString*)name completion:(void (^)(NSError*))completion;
- (void)cancelAll;
@end

@interface TransferStrip : NSView
- (void)applyTheme:(NSDictionary*)theme;
- (void)update;
@end

// The private pasteboard representation is for Cube. Other applications
// receive a native deferred file promise, fulfilled only on actual drop.
@interface DownloadPromise : NSFilePromiseProvider <NSFilePromiseProviderDelegate>
- (instancetype)initWithPane:(TerminalView*)pane path:(NSString*)path directory:(BOOL)directory;
@end
