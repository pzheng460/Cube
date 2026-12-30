#import "PaneView.h"
#import "FileSidebar.h"
#import "Language.h"
#import "CubeThemes.h"
#import <Metal/Metal.h>
#include <cube/pty.hpp>
#include <cassert>
#include <unistd.h>

// Keep the application in the background but give the table normal key-window behavior.
@interface FileWindow : NSWindow @end
@implementation FileWindow
- (BOOL)isKeyWindow { return YES; }
@end

@interface FileDropFixture : NSObject
@property(nonatomic,strong) NSPasteboard* draggingPasteboard;
@property(nonatomic,weak) id draggingSource;
@end
@implementation FileDropFixture
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy|NSDragOperationMove; }
@end

namespace {
void waitFor(BOOL (^done)(), int line) {
    auto until = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!done() && until.timeIntervalSinceNow>0) @autoreleasepool {
        auto e=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]
                                     inMode:NSDefaultRunLoopMode dequeue:YES];
        if (e) [NSApp sendEvent:e];
        [NSApp updateWindows];
    }
    if (!done()) { fprintf(stderr,"File sidebar timed out at %d\n",line); abort(); }
}
#define WAIT(...) waitFor(^BOOL{ return (__VA_ARGS__); },__LINE__)
NSView* findView(NSView* view, NSString* name) {
    if ([view.identifier isEqualToString:name]) return view;
    for (NSView* sub in view.subviews)
        if (auto found=findView(sub,name)) return found;
    return nil;
}
NSButton* findButton(NSView* view,NSString* title) {
    if ([view isKindOfClass:NSButton.class] && [[(NSButton*)view title] isEqual:title]) return (NSButton*)view;
    for (NSView* child in view.subviews)
        if (auto result=findButton(child,title)) return result;
    return nil;
}
NSEvent* mouse(NSView* view, NSEventType type, NSPoint point, int count=1) {
    return [NSEvent mouseEventWithType:type location:[view convertPoint:point toView:nil] modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber context:nil
        eventNumber:0 clickCount:count pressure:1];
}
void key(NSView* view, NSString* key) {
    [view keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:0 windowNumber:view.window.windowNumber context:nil characters:key
        charactersIgnoringModifiers:key isARepeat:NO keyCode:0]];
}
void run(NSString* root, NSString* png) {
    auto fm = NSFileManager.defaultManager;
    auto path = ^NSString*(NSString* suffix) { return [root stringByAppendingPathComponent:suffix]; };
    for (NSString* name in @[@"app",@"include",@"src",@"tests"])
        assert([fm createDirectoryAtPath:path(name) withIntermediateDirectories:NO attributes:nil error:nil]);
    for (NSString* file in @[@"README.md",@"CMakeLists.txt",@".gitignore",@"main.cpp",@"设计笔记.txt",@"build.sh"])
        assert([@"# Cube\n\nA native terminal for macOS.\n\n## Getting started\n\n  cmake --build build\n" writeToFile:path(file)
                  atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    assert([fm changeCurrentDirectoryPath:root]);
    auto frame = NSMakeRect(0,0,982,660);
    auto window = [[FileWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskTitled
                                               backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed=NO;
    window.appearance=[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    window.ignoresMouseEvents=YES;
    window.alphaValue=0;
    auto host = [[PaneView alloc] initWithFrame:frame];
    window.contentView=host;
    cube::Launch launch;
    launch.command={"/bin/cat"};
    assert([host start:&launch]);
    [window orderFront:nil];
    auto terminal=host.activePane;
    [host toggleFiles:nil];
    [window.contentView layoutSubtreeIfNeeded];
    auto side=(FileSidebar*)findView(host,@"files");
    auto table=(NSTableView*)findView(side,@"fileList");
    auto filter=(NSSearchField*)findView(side,@"filter");
    auto preview=(NSTextView*)findView(side,@"preview");
    assert(table && filter && preview && NSMaxX(side.frame)==NSMinX(terminal.frame));
    assert([host.shortcutContext isEqualToString:@"Files"]);
    WAIT(table.numberOfRows==9);
    auto row = ^NSInteger(NSString* name) {
        NSArray* items = [side valueForKey:@"visibleEntries"];
        return (NSInteger)[[items valueForKey:@"name"] indexOfObject:name];
    };
    auto select = ^(NSString* name) {
        NSInteger i = row(name);
        assert(i>=0 && i<table.numberOfRows);
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
    };
    auto menu = ^NSMenu*(NSString* name) {
        NSRect r=[table rectOfRow:row(name)];
        return [table menuForEvent:mouse(table,NSEventTypeRightMouseDown,NSMakePoint(20,NSMidY(r)))];
    };
    assert(row(@"app")==0);
    select(@"tests");
    WAIT([preview.string isEqual:@"Empty folder"]);
    [CubeLanguage setPreference:@"zh-Hans"];
    assert([preview.string isEqual:@"空文件夹"] && table.selectedRow==row(@"tests"));
    [CubeLanguage setPreference:@"en"];
    assert([preview.string isEqual:@"Empty folder"]);
    auto click = ^(NSString* name,int count) {
        auto p=NSMakePoint(36,NSMidY([table rectOfRow:row(name)]));
        auto down=mouse(table,NSEventTypeLeftMouseDown,p,count);
        [NSApp postEvent:mouse(table,NSEventTypeLeftMouseUp,p,count) atStart:YES];
        [window sendEvent:down];
    };
    click(@"README.md",1);
    WAIT([preview.string hasPrefix:@"# Cube"]);
    auto paper=[CubeThemes resolve:@"Paper" settings:@{}];
    auto ink=[CubeThemes resolve:@"Ink" settings:@{}];
    auto folder=(NSTableCellView*)[table viewAtColumn:0 row:row(@"app") makeIfNecessary:YES];
    [side applyTheme:paper];
    assert([side.appearance.name isEqual:NSAppearanceNameAqua]);
    assert([findView(side,@"transfers").appearance.name isEqual:NSAppearanceNameAqua]);
    assert([folder.textField.textColor isEqual:cube::themeColor(paper[@"fg"])]);
    assert([folder.imageView.contentTintColor isEqual:cube::themeColor(paper[@"ansi"][4])]);
    assert(table.selectedRow==row(@"README.md") && [preview.string hasPrefix:@"# Cube"]);
    [side applyTheme:ink];
    assert([side.appearance.name isEqual:NSAppearanceNameDarkAqua]);
    assert([folder.textField.textColor isEqual:cube::themeColor(ink[@"fg"])]);
    if (png) {
        [side layoutSubtreeIfNeeded];
        auto rep=[side bitmapImageRepForCachingDisplayInRect:side.bounds];
        [side cacheDisplayInRect:side.bounds toBitmapImageRep:rep];
        assert([[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:png atomically:YES]);
    }
    click(@"README.md",2);
    WAIT(window.firstResponder==preview && table.enclosingScrollView.hidden);
    [preview cancelOperation:nil];
    WAIT(window.firstResponder==table && !table.enclosingScrollView.hidden);
    select(@"README.md");
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:row(@"src")] byExtendingSelection:YES];
    assert([menu(@"README.md") itemWithTitle:@"Copy"] && table.numberOfSelectedRows==2);
    auto context=menu(@"设计笔记.txt");
    assert(table.numberOfSelectedRows==1 && table.selectedRow==row(@"设计笔记.txt"));
    [context performActionForItemAtIndex:[context indexOfItemWithTitle:@"Copy"]];
    click(@"app",1);
    click(@"app",2);
    WAIT(table.numberOfRows==0);
    key(table,@"p");
    WAIT([fm fileExistsAtPath:path(@"app/设计笔记.txt")] && table.numberOfRows==1);
    [(NSButton*)findView(side,@"up") performClick:nil];
    WAIT(table.numberOfRows==9);
    auto drag=[FileDropFixture new];
    auto info=(id<NSDraggingInfo>)drag;
    auto board=drag.draggingPasteboard=[NSPasteboard pasteboardWithUniqueName];
    auto delegate=(id<NSTableViewDataSource>)side;
    id writer=[delegate tableView:table pasteboardWriterForRow:row(@"main.cpp")];
    assert([writer isKindOfClass:NSURL.class] && [board writeObjects:@[writer]]);
    assert([terminal draggingEntered:info]==NSDragOperationCopy);
    auto action = ^NSDragOperation(NSInteger i) {
        return [delegate tableView:table validateDrop:info proposedRow:i proposedDropOperation:NSTableViewDropOn];
    };
    assert(action(row(@"README.md"))==NSDragOperationNone);
    assert(action(row(@"src"))==NSDragOperationCopy);
    drag.draggingSource=table;
    assert(action(row(@"src"))==NSDragOperationMove);
    auto drop = ^(NSModalResponse response) {
        assert([delegate tableView:table acceptDrop:info row:row(@"src") dropOperation:NSTableViewDropOn]);
        WAIT(window.attachedSheet!=nil);
        NSButton* button=findButton(window.attachedSheet.contentView,response==NSAlertFirstButtonReturn ? @"Move" : @"Cancel");
        assert(button);
        [button performClick:nil];
        WAIT(window.attachedSheet==nil);
    };
    drop(NSAlertSecondButtonReturn);
    assert([fm fileExistsAtPath:path(@"main.cpp")] && ![fm fileExistsAtPath:path(@"src/main.cpp")]);
    drop(NSAlertFirstButtonReturn);
    WAIT([fm fileExistsAtPath:path(@"src/main.cpp")] && ![fm fileExistsAtPath:path(@"main.cpp")] && table.numberOfRows==8);
    [table setDropRow:-1 dropOperation:NSTableViewDropAbove];
    [board releaseGlobally];
    // The drag destination highlight is cleared when AppKit ends a real drag.
    click(@"README.md",1);
    assert(table.selectedRow==row(@"README.md"));
    select(@"app");
    key(table,@" ");
    key(table,@" ");
    assert(table.numberOfSelectedRows==2);
    key(table,@"k");
    key(table,@" ");
    assert(table.numberOfSelectedRows==1);
    click(@"README.md",1);
    [(NSButton*)findView(side,@"hidden") performClick:nil];
    WAIT(table.numberOfRows==9);
    filter.stringValue=@"readme";
    [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:filter];
    WAIT(table.numberOfRows==1 && row(@"README.md")==0);
    WAIT([preview.string hasPrefix:@"# Cube"]);
    NSNumber* previewID=[side valueForKey:@"previewID"];
    NSString* directory=[side valueForKey:@"path"];
    [CubeLanguage setPreference:@"zh-Hans"];
    assert([filter.placeholderString containsString:@"筛选文件"]);
    assert([filter.stringValue isEqual:@"readme"] && table.selectedRow==0);
    assert([[side valueForKey:@"path"] isEqual:directory] && row(@"README.md")==0);
    assert([[side valueForKey:@"previewID"] isEqual:previewID] && [preview.string hasPrefix:@"# Cube"]);
    assert([menu(@"README.md") itemWithTitle:@"复制路径"].action==@selector(copyPath:));
    [CubeLanguage setPreference:@"en"];
    assert([filter.placeholderString containsString:@"Filter files"]);
    assert([menu(@"README.md") itemWithTitle:@"Copy Path"]);
    [side applyTheme:paper];
    assert([filter.stringValue isEqual:@"readme"] && table.numberOfRows==1 && table.selectedRow==0);
    [side applyTheme:ink];
    key(table,@"\033");
    WAIT(table.numberOfRows==9);
    key(table,@"\033");
    assert(window.firstResponder==terminal && [host.shortcutContext isEqual:@"Terminal"]);
    [host focusFiles:nil];
    assert(window.firstResponder==table);
    CGFloat old=NSWidth(side.frame);
    auto grip=[host hitTest:NSMakePoint(old,200)];
    assert([grip.toolTip containsString:@"resize Files"]);
    [grip mouseDown:mouse(host,NSEventTypeLeftMouseDown,NSMakePoint(old,200))];
    [grip mouseDragged:mouse(host,NSEventTypeLeftMouseDragged,NSMakePoint(old+44,200))];
    [grip mouseUp:mouse(host,NSEventTypeLeftMouseUp,NSMakePoint(old+44,200))];
    assert(NSMinX(terminal.frame)==old+44);
    [grip mouseDown:mouse(host,NSEventTypeLeftMouseDown,NSMakePoint(old+44,200),2)];
    assert(NSMinX(terminal.frame)==old);
    assert([host trySplit:YES before:NO]);
    assert(NSMinX(terminal.frame)==old && NSMinX(host.activePane.frame)>old+180);
    [host togglePaneZoom:nil];
    assert(NSMinX(host.activePane.frame)==old);
    [host focusFiles:nil];
    WAIT(table.numberOfRows==9);
    key(table,@"/");
    assert(filter.currentEditor!=nil);
    [host closePane:nil];
    assert(host.activePane==terminal && [host.shortcutContext isEqual:@"Files"]);
    WAIT(table.numberOfRows==9);
    assert([host.shortcutContext isEqual:@"Files"]);
    assert([host trySplit:YES before:YES]);
    assert([host hitTest:NSMakePoint(old+2,200)]==grip);
    [host togglePaneZoom:nil];
    [host toggleFiles:nil];
    assert(NSEqualRects(host.activePane.frame,host.bounds) && window.firstResponder==host.activePane);
    [window close];
    [host shutdown];
}
}
int main(int argc,char** argv) {
    setenv("CUBE_LANGUAGE","en",1);
    cube::Pty::handleSpawn(argc,argv);
    if (argc==2 && !strcmp(argv[1],"-i")) return execl("/bin/cat","cat",nullptr);
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!MTLCreateSystemDefaultDevice() || !NSScreen.mainScreen) return 77;
        [NSApp finishLaunching];
        setenv("SHELL",NSBundle.mainBundle.executablePath.fileSystemRepresentation,1);
        auto fm = NSFileManager.defaultManager;
        auto base = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        auto root = [base stringByAppendingPathComponent:@"Cube"];
        assert([fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil]);
        auto before=fm.currentDirectoryPath;
        run(root,argc==2 ? [NSString stringWithUTF8String:argv[1]] : nil);
        assert([fm changeCurrentDirectoryPath:before]);
        assert([fm removeItemAtPath:base error:nil]);
    }
    puts("Cube file sidebar, focus, navigation, clipboard, selection and split geometry passed");
}
