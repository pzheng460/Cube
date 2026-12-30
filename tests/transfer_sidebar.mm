#import "FileSidebar.h"
#import "TerminalView.h"
#import "TransferQueue.h"
#import "ImagePanel.h"
#include <cassert>
#include <sys/stat.h>

@interface SidebarPane : NSView {
@public cube::Launch profile;
}
@property(copy) NSString* localDirectory;
@end
@implementation SidebarPane
- (BOOL)isRemote { return profile.workspace!=nullptr; }
- (BOOL)filesAvailable { return YES; }
- (NSString*)fileSourceKey { return self.isRemote ? @(profile.workspace->fileSource.c_str()) : @"local"; }
- (BOOL)acceptsFileSource:(NSString*)key { return [self.fileSourceKey isEqual:key]; }
- (cube::Launch)fileProfile { return profile; }
@end

@interface DragInput : NSObject
@property(nonatomic,strong) NSPasteboard* draggingPasteboard;
@property(nonatomic,weak) id draggingSource;
@end
@implementation DragInput
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy|NSDragOperationMove; }
@end

namespace {
void waitFor(BOOL (^done)(), int line) {
    auto until=[NSDate dateWithTimeIntervalSinceNow:10];
    while (!done() && until.timeIntervalSinceNow>0) @autoreleasepool {
        auto e=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:.01]
                                    inMode:NSDefaultRunLoopMode dequeue:YES];
        if (e) [NSApp sendEvent:e];
        [NSApp updateWindows];
    }
    if (!done()) { fprintf(stderr,"Timeout at %d\n",line); abort(); }
}
#define WAIT(...) waitFor(^BOOL{ return (__VA_ARGS__); },__LINE__)
NSButton* button(NSView* root,NSString* name) {
    if ([root isKindOfClass:NSButton.class] && [[(NSButton*)root title] isEqual:name]) return (NSButton*)root;
    for (NSView* view in root.subviews)
        if (auto b=button(view,name)) return b;
    return nil;
}
NSInteger row(FileSidebar* sidebar,NSString* name) {
    return (NSInteger)[[[sidebar valueForKey:@"visibleEntries"] valueForKey:@"name"] indexOfObject:name];
}
void selectName(FileSidebar* side,NSString* name) {
    auto index=row(side,name);
    assert(index!=NSNotFound);
    [(NSTableView*)[side valueForKey:@"table"] selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
}
void capture(FileSidebar* side,NSString* output) {
    [side layoutSubtreeIfNeeded];
    auto rep=[side bitmapImageRepForCachingDisplayInRect:side.bounds];
    [side cacheDisplayInRect:side.bounds toBitmapImageRep:rep];
    assert([[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:output atomically:YES]);
}
NSString* child(NSString* root, NSString* name) { return [root stringByAppendingPathComponent:name]; }

void exercise(NSString* base,NSString* output) {
    auto local=child(base,@"Local"), remote=child(base,@"Projects"), mux=child(base,@"test-ssh");
    auto fm=NSFileManager.defaultManager;
    for (NSString* path in @[local,remote,child(remote,@"assets"),child(remote,@"src"),child(local,@"Downloads")])
        assert(!mkdir(path.fileSystemRepresentation,0700));
    assert([@"#!/bin/sh\nset -eu\nexport PATH=/usr/bin:/bin\nfor command do :; done\nexec /bin/sh -c \"$command\"\n"
        writeToFile:mux atomically:NO encoding:NSUTF8StringEncoding error:nil]);
    assert(!chmod(mux.fileSystemRepresentation,0700));
    auto source=[[NSImage alloc] initWithContentsOfFile:child(@(CUBE_RESOURCES),@"Cube.icns")];
    assert(source);
    auto rep=[NSBitmapImageRep imageRepWithData:source.TIFFRepresentation];
    auto png=[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    for (NSString* path in @[local,remote]) assert([png writeToFile:child(path,@"Cube.png") atomically:NO]);
    assert([@"notes" writeToFile:child(remote,@"README.md") atomically:NO encoding:NSUTF8StringEncoding error:nil]);
    auto bytes=[NSMutableData dataWithLength:5*1024*1024+424];
    arc4random_buf(bytes.mutableBytes,bytes.length);
    NSString* filename=@"Design 方案.bin";
    assert([bytes writeToFile:child(local,filename) atomically:NO]);
    auto a=[SidebarPane new], b=[SidebarPane new];
    a.localDirectory=local;
    b->profile.host="dev";
    b->profile.sshDirectory=base.fileSystemRepresentation;
    assert(b->profile.build());
    b->profile.command.front()=mux.fileSystemRepresentation;
    b->profile.location->mode=cube::RemoteMode::Plain;
    b->profile.location->directory=remote.fileSystemRepresentation;
    auto window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,700,685) styleMask:NSWindowStyleMaskTitled
                                             backing:NSBackingStoreBuffered defer:NO];
    window.ignoresMouseEvents=YES;
    window.alphaValue=0;
    window.releasedWhenClosed=NO;
    auto left=[[FileSidebar alloc] initWithFrame:NSMakeRect(0,0,350,685)];
    auto right=[[FileSidebar alloc] initWithFrame:NSMakeRect(350,0,350,685)];
    [window.contentView addSubview:left];
    [window.contentView addSubview:right];
    [left bindTo:(TerminalView*)a];
    [right bindTo:(TerminalView*)b];
    [window orderFront:nil];
    NSTableView* localList=[left valueForKey:@"table"];
    NSTableView* remoteList=[right valueForKey:@"table"];
    NSButton* small=[left valueForKey:@"thumbnail"];
    NSButton* thumb=[right valueForKey:@"thumbnail"];
    WAIT(localList.numberOfRows==3 && remoteList.numberOfRows==4);
    selectName(left,@"Cube.png");
    selectName(right,@"Cube.png");
    WAIT(thumb.image && small.image && !thumb.hidden);
    assert([[(NSTextField*)[right valueForKey:@"metadata"] stringValue] containsString:@"px"]);
    // Keep the child invisible even when testing the native zoom controls.
    auto panel=[ImagePanel new];
    panel.alphaValue=0;
    panel.ignoresMouseEvents=YES;
    [right setValue:panel forKey:@"imagePanel"];
    [thumb performClick:nil];
    assert(panel.visible && [panel.title containsString:@"Cube.png"]);
    [NSApp sendAction:NSSelectorFromString(@"larger:") to:panel.contentView from:nil];
    assert([[panel.contentView valueForKey:@"zoom"] doubleValue]>1);
    [panel.contentView cancelOperation:nil];
    assert(!panel.visible);
    selectName(right,@"README.md");
    WAIT([[(NSTextView*)[right valueForKey:@"preview"] string] isEqual:@"notes"] && thumb.hidden && !thumb.image);
    selectName(right,@"Cube.png");
    WAIT(thumb.image && !thumb.hidden);
    if (output) capture(right,child(output,@"Cube-Images.png"));
    auto info=[DragInput new];
    auto pasteboard=info.draggingPasteboard=[NSPasteboard pasteboardWithUniqueName];
    auto drag=(id<NSDraggingInfo>)info;
    auto beginDrag=^(FileSidebar* source,NSString* name,BOOL finder) {
        NSTableView* list=[source valueForKey:@"table"];
        id provider=[list.dataSource tableView:list pasteboardWriterForRow:row(source,name)];
        assert(provider);
        [pasteboard clearContents];
        assert([pasteboard writeObjects:@[provider]]);
        info.draggingSource=finder ? nil : list;
    };
    auto drop=^(NSTableView* list,NSInteger target,NSString* verb) {
        id<NSTableViewDataSource> d=list.dataSource;
        assert([d tableView:list validateDrop:drag proposedRow:target proposedDropOperation:NSTableViewDropOn]==NSDragOperationCopy);
        assert([d tableView:list acceptDrop:drag row:target dropOperation:NSTableViewDropOn]);
        WAIT(window.attachedSheet);
        auto confirm=button(window.attachedSheet.contentView,verb);
        assert(confirm);
        [confirm performClick:nil];
        WAIT(!window.attachedSheet && !TransferQueue.shared.busy);
    };
    __block BOOL captured=NO;
    auto center=NSNotificationCenter.defaultCenter;
    auto observer=[center addObserverForName:CubeTransfersChanged object:nil queue:nil usingBlock:^(NSNotification*) {
        if (captured || !output || !TransferQueue.shared.busy) return;
        TransferStrip* strip=[right valueForKey:@"transfer"];
        NSInteger percent=[(NSTextField*)[strip valueForKey:@"percent"] intValue];
        if (percent<=0 || percent>=100) return;
        captured=YES;
        capture(right,child(output,@"Cube-Transfer.png"));
    }];
    beginDrag(left,filename,YES);
    drop(remoteList,-1,@"Cancel");
    assert(![fm fileExistsAtPath:child(remote,filename)]);
    drop(remoteList,-1,@"Upload");
    WAIT(row(right,filename)!=NSNotFound);
    assert([[NSData dataWithContentsOfFile:child(remote,filename)] isEqual:bytes]);
    assert([fm fileExistsAtPath:child(local,filename)]);
    [center removeObserver:observer];
    beginDrag(left,@"Cube.png",NO);
    drop(remoteList,row(right,@"assets"),@"Upload");
    assert([[NSData dataWithContentsOfFile:child(remote,@"assets/Cube.png")] isEqual:png]);
    beginDrag(right,filename,NO);
    drop(localList,row(left,@"Downloads"),@"Download");
    assert([[NSData dataWithContentsOfFile:child(local,child(@"Downloads",filename))] isEqual:bytes]);
    assert([fm fileExistsAtPath:child(remote,filename)]);
    beginDrag(right,@"README.md",NO);
    drop(localList,-1,@"Download");
    WAIT(row(left,@"README.md")!=NSNotFound);
    assert([[(NSView*)[left valueForKey:@"transfer"] identifier] isEqual:@"transfers"]);
    // Dropping onto a terminal must resolve the live remote CWD before
    // asking permission, independent of the folder being browsed.
    selectName(right,@"src");
    [remoteList sendAction:remoteList.doubleAction to:remoteList.target];
    WAIT(remoteList.numberOfRows==0);
    auto dropped=child(local,@"terminal.txt");
    assert([@"shell target" writeToFile:dropped atomically:NO encoding:NSUTF8StringEncoding error:nil]);
    assert([right offerUpload:@[dropped]]);
    WAIT(window.attachedSheet);
    assert([[right valueForKey:@"path"] isEqual:remote]);
    [button(window.attachedSheet.contentView,@"Upload") performClick:nil];
    WAIT(!window.attachedSheet && !TransferQueue.shared.busy && row(right,@"terminal.txt")!=NSNotFound);
    assert([fm fileExistsAtPath:child(remote,@"terminal.txt")] && ![fm fileExistsAtPath:child(remote,@"src/terminal.txt")]);
    [pasteboard releaseGlobally];
    [left shutdown]; [right shutdown]; [window close];
}
}
int main(int argc,char** argv) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!NSScreen.mainScreen) return 77;
        [NSApp finishLaunching];
        char base[]="/private/tmp/cube-sidebar-XXXXXX";
        assert(mkdtemp(base));
        exercise(@(base),argc==2 ? @(argv[1]) : nil);
        assert([NSFileManager.defaultManager removeItemAtPath:@(base) error:nil]);
    }
    puts("File sidebar Finder upload, cross-pane copies, thumbnail and image zoom passed");
}
