#import "TransferQueue.h"
#import "Language.h"
#import "TerminalView.h"
#import "Mouse.hpp"
#include <cassert>
#include <cstdio>
#include <sys/stat.h>

// Only the pane's identity and SSH profile are fixtures. Exercise the actual
// promise provider, progress strip, serial queue and binary transfer protocol.
@interface QueuePane : NSObject {
@public cube::Launch profile;
}
@property(copy) NSString* fileSourceKey;
@end

@implementation QueuePane
- (BOOL)isRemote { return YES; }
- (BOOL)acceptsFileSource:(NSString*)key { return [key isEqual:_fileSourceKey]; }
- (cube::Launch)fileProfile { return profile; }
@end

static NSString* child(NSString* dir,NSString* name) { return [dir stringByAppendingPathComponent:name]; }
static void writeText(NSString* path,NSString* text) {
    assert([text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil]);
}
static NSString* readText(NSString* path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}
static void until(BOOL (^ready)(void)) {
    NSDate* limit=[NSDate dateWithTimeIntervalSinceNow:8];
    while (!ready() && limit.timeIntervalSinceNow>0) @autoreleasepool {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    }
    assert(ready());
}
static void promise(DownloadPromise* p,NSString* destination,void (^done)(NSError*)) {
    assert([p.delegate operationQueueForFilePromiseProvider:p]==NSOperationQueue.mainQueue);
    [p.delegate filePromiseProvider:p writePromiseToURL:[NSURL fileURLWithPath:destination] completionHandler:done];
}

static void exercise(NSString* root) {
    auto remote=child(root,@"remote"), local=child(root,@"local"), mux=child(root,@"mux");
    assert(!mkdir(remote.fileSystemRepresentation,0700) && !mkdir(local.fileSystemRepresentation,0700));
    writeText(mux,@(R"SH(#!/bin/sh
set -eu
case " $* " in
    *" -S "*" -T "*"ControlMaster=no"*"BatchMode=yes"*"ProxyCommand=/usr/bin/false"*" -- queue.invalid "*) ;;
    *) exit 94 ;;
esac
export HOME="$PWD" PATH=/usr/bin:/bin
if [ -f block ]; then
    : > entered
    /bin/cat >/dev/null
    exit 1
fi
for command do :; done
exec /bin/sh -c "$command"
)SH"));
    assert(!chmod(mux.fileSystemRepresentation,0700));
    auto origin=[QueuePane new];
    origin.fileSourceKey=@"workspace";
    origin->profile.host="queue.invalid";
    origin->profile.sshDirectory=root.fileSystemRepresentation;
    assert(origin->profile.build());
    origin->profile.command.front()=mux.fileSystemRepresentation;
    auto pane=(TerminalView*)origin;
    auto queue=TransferQueue.shared;
    assert(!queue.busy && !queue.visible);

    auto bytes=[NSMutableData dataWithLength:1024*1024+37];
    arc4random_buf(bytes.mutableBytes,bytes.length);
    assert([bytes writeToFile:child(remote,@"plain") atomically:NO]);
    writeText(child(remote,@"文.txt"),@"example");
    assert(!mkdir(child(remote,@"folder").fileSystemRepresentation,0700));
    writeText(child(remote,@"folder/readme"),@"in a folder");
    NSArray* names=@[@"plain",@"文.txt",@"folder"];
    auto providers=[NSMutableArray<DownloadPromise*> array];
    for (NSString* name in names) {
        auto p=[[DownloadPromise alloc] initWithPane:pane path:child(remote,name) directory:[name isEqual:@"folder"]];
        assert([[p.delegate filePromiseProvider:p fileNameForType:p.fileType] isEqual:name]);
        [providers addObject:p];
    }

    // A private pasteboard can verify AppKit recognition without a real drag.
    // Fulfilment is tested through the delegate directly, without Finder.
    auto board=[NSPasteboard pasteboardWithUniqueName];
    assert([board writeObjects:providers]);
    auto receivers=[board readObjectsForClasses:@[NSFilePromiseReceiver.class] options:nil];
    assert(receivers.count==names.count && board.pasteboardItems.count==names.count);
    for (NSUInteger i=0;i<names.count;++i) {
        NSDictionary* payload=[board.pasteboardItems[i] propertyListForType:cube::mouse::fileType];
        assert([payload[@"source"] isEqual:origin.fileSourceKey]);
        assert([payload[@"paths"] isEqual:@[child(remote,names[i])]]);
    }
    [board releaseGlobally];
    assert(!queue.busy && !queue.visible);

    auto strip=[[TransferStrip alloc] initWithFrame:NSMakeRect(0,0,310,70)];
    NSTextField* percent=nil;
    NSButton* stop=nil;
    for (NSView* v in strip.subviews) {
        if ([v.identifier isEqual:@"percent"]) percent=(NSTextField*)v;
        if ([v.identifier isEqual:@"stopTransfer"]) stop=(NSButton*)v;
    }
    assert(percent && stop && strip.hidden);
    auto center=NSNotificationCenter.defaultCenter;
    __block BOOL partial=NO;
    id progress=[center addObserverForName:CubeTransfersChanged object:queue queue:nil usingBlock:^(NSNotification*) {
        assert(NSThread.isMainThread);
        [strip update];
        assert(strip.hidden!=queue.visible);
        int n=percent.stringValue.intValue;
        if (queue.busy && n>0 && n<100) partial=YES;
    }];
    auto arrived=[NSMutableArray<NSDictionary*> array];
    id observer=[center addObserverForName:CubeTransferArrived object:queue queue:nil usingBlock:^(NSNotification* n) {
        assert(NSThread.isMainThread);
        [arrived addObject:n.userInfo];
    }];

    // Finder may supply a different filename. Accepted jobs must not consult
    // the active pane or retarget to another workspace after the drop.
    NSArray* targets=@[@"renamed",@"文.txt",@"folder"];
    __block NSUInteger done=0;
    for (NSUInteger i=0;i<providers.count;++i) {
        promise(providers[i],child(local,targets[i]),^(NSError* error) {
            assert(NSThread.isMainThread && !error && done==i);
            ++done;
        });
    }
    assert(queue.busy && queue.visible && !done);
    origin.fileSourceKey=@"other";
    __block NSUInteger rejected=0;
    promise(providers[0],child(local,@"stale"),^(NSError* e) { assert(e); ++rejected; });
    until(^BOOL{ return !queue.busy && rejected==1; });
    assert(done==3 && partial && [percent.stringValue isEqual:@"100%"]);
    assert([[arrived valueForKey:@"name"] isEqual:targets]);
    for (NSDictionary* n in arrived) assert([n[@"key"] isEqual:@"local"] && [n[@"folder"] isEqual:local]);
    assert([bytes isEqual:[NSData dataWithContentsOfFile:child(local,@"renamed")]]);
    assert([readText(child(local,@"文.txt")) isEqual:@"example"]);
    assert([readText(child(local,@"folder/readme")) isEqual:@"in a folder"]);
    origin.fileSourceKey=@"workspace";

    // Invalid URLs and collisions both fail without an arrival notification.
    auto invalid=[NSURL URLWithString:[@"file://queue.invalid" stringByAppendingString:child(local,@"bad")]];
    [providers[0].delegate filePromiseProvider:providers[0] writePromiseToURL:invalid
        completionHandler:^(NSError* e) { assert(e); ++rejected; }];
    promise(providers[1],child(local,@"renamed"),^(NSError* e) { assert(e); ++rejected; });
    until(^BOOL{ return !queue.busy && rejected==3; });
    assert(arrived.count==3 && [bytes isEqual:[NSData dataWithContentsOfFile:child(local,@"renamed")]]);

    // Hold the first channel open until cancellation closes stdin. No timing
    // assumptions about how quickly small files normally finish.
    auto block=child(root,@"block");
    writeText(block,@"");
    auto cancelled=[NSMutableIndexSet indexSet];
    for (NSUInteger i=0;i<providers.count;++i) {
        auto target=child(local,[@"cancelled-" stringByAppendingString:names[i]]);
        promise(providers[i],target,^(NSError* e) {
            assert(NSThread.isMainThread && [e.domain isEqual:NSCocoaErrorDomain] && e.code==NSUserCancelledError);
            assert(![cancelled containsIndex:i]);
            [cancelled addIndex:i];
        });
    }
    until(^BOOL{ return [NSFileManager.defaultManager fileExistsAtPath:child(root,@"entered")]; });
    assert(queue.busy && stop.enabled);
    [CubeLanguage setPreference:@"zh-Hans"];
    assert(queue.busy && [stop.toolTip isEqual:@"取消所有传输"] && !cancelled.count);
    [CubeLanguage setPreference:@"en"];
    assert([stop.toolTip isEqual:@"Cancel all transfers"]);
    assert([NSApp sendAction:stop.action to:stop.target from:stop]);
    until(^BOOL{ return !queue.busy; });
    assert(cancelled.count==3 && arrived.count==3);
    assert([NSFileManager.defaultManager contentsOfDirectoryAtPath:local error:nil].count==3);
    assert(!unlink(block.fileSystemRepresentation));

    // After cancellation a new upload must notify the remote workspace.
    auto file=child(local,@"upload.txt");
    writeText(file,@"sent");
    [queue enqueueFrom:pane key:origin.fileSourceKey upload:YES sources:@[file] destination:remote
          downloadName:nil completion:^(NSError* e) { assert(!e); ++done; }];
    until(^BOOL{ return !queue.busy; });
    assert(done==4 && arrived.count==4 && [arrived.lastObject[@"key"] isEqual:origin.fileSourceKey]);
    assert([arrived.lastObject[@"folder"] isEqual:remote] && [readText(child(remote,@"upload.txt")) isEqual:@"sent"]);
    assert(queue.visible && stop.enabled);
    [CubeLanguage setPreference:@"zh-Hans"];
    assert([stop.toolTip isEqual:@"关闭"] && [percent.stringValue isEqual:@"100%"]);
    assert(queue.visible && !queue.busy && done==4);
    [CubeLanguage setPreference:@"en"];
    assert([stop.toolTip isEqual:@"Dismiss"]);
    assert([NSApp sendAction:stop.action to:stop.target from:stop]);
    assert(!queue.visible && strip.hidden);
    [center removeObserver:observer];
    [center removeObserver:progress];
}

int main() {
    setenv("CUBE_LANGUAGE","en",1);
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!NSScreen.mainScreen) return 77;
        [NSApp finishLaunching];
        char temp[]="/private/tmp/cube-queue-XXXXXX";
        assert(mkdtemp(temp));
        auto root=[NSString stringWithUTF8String:temp];
        exercise(root);
        assert([NSFileManager.defaultManager removeItemAtPath:root error:nil]);
        puts("Private file promises, queue progress, cancellation and recovery passed");
    }
}
