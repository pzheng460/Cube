#import "FileStore.h"
#import "Language.h"
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#include <cassert>
#include <cstdio>
#include <sys/stat.h>

// Keep even a successful local trash operation inside this test's directory.
static NSString* root;
@interface FixtureManager : NSFileManager @end
@implementation FixtureManager
- (BOOL)trashItemAtURL:(NSURL*)url resultingItemURL:(NSURL**)result error:(NSError**)error {
    NSURL* dst=[NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"fixture-trash"]];
    if (![self moveItemAtURL:url toURL:dst error:error]) return NO;
    if (result) *result=dst;
    return YES;
}
@end
@interface FixtureStore : FileStore @end
@implementation FixtureStore
- (NSFileManager*)fileManager { return [FixtureManager new]; }
@end

static NSDictionary* run(FileStore* store, NSString* op, NSString* path,
                         NSArray* sources=@[], bool success=true, NSString* expectedError=nil) {
    __block BOOL done=NO;
    __block NSDictionary* result;
    [store perform:op path:path sources:sources completion:^(NSDictionary* data, NSString* error) {
        assert(NSThread.isMainThread && !done);
        if (expectedError) assert([error isEqual:expectedError]);
        if (success!=!!data || success==!!error.length) {
            NSLog(@"Unexpected result for %@ %@: %@ %@",op,path,data,error);
            abort();
        }
        done=YES;
        result=data;
    }];
    assert(!done);
    NSDate* deadline=[NSDate dateWithTimeIntervalSinceNow:5];
    while (!done && deadline.timeIntervalSinceNow>0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    assert(done);
    return result;
}

static NSString* child(NSString* dir,NSString* name) { return [dir stringByAppendingPathComponent:name]; }
static void writeText(NSString* path,NSString* text) {
    assert([text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil]);
}
static void script(NSString* name,NSString* contents) {
    NSString* path=child(root,name);
    writeText(path,contents);
    assert(!chmod(path.fileSystemRepresentation,0700));
}
static void saveImage(NSString* path, CFStringRef type, size_t w, size_t h, int orientation=1) {
    auto rgb=CGColorSpaceCreateDeviceRGB();
    auto context=CGBitmapContextCreate(nullptr,w,h,8,0,rgb,kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(rgb);
    assert(context);
    CGContextSetRGBFillColor(context,1,0.25,0.5,1);
    CGContextFillRect(context,CGRectMake(0,0,w,h));
    auto image=CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    auto url=[NSURL fileURLWithPath:path];
    auto dest=CGImageDestinationCreateWithURL((__bridge CFURLRef)url,type,1,nullptr);
    assert(image && dest);
    NSDictionary* opts=@{(__bridge NSString*)kCGImagePropertyOrientation:@(orientation)};
    CGImageDestinationAddImage(dest,image,(__bridge CFDictionaryRef)opts);
    assert(CGImageDestinationFinalize(dest));
    CFRelease(dest);
    CGImageRelease(image);
}
static void images(FileStore* store, NSString* dir) {
    auto path=child(dir,@"月 ' $(touch INJECTED).JpEg");
    saveImage(path,CFSTR("public.jpeg"),3200,800,6);
    auto result=run(store,@"image",path);
    NSImage* image=result[@"image"];
    assert([image isKindOfClass:NSImage.class] && [result[@"width"] intValue]==800 &&
           [result[@"height"] intValue]==3200);
    assert(image.size.width==400 && image.size.height==1600);
    auto png=child(dir,@"tiny.png");
    saveImage(png,CFSTR("public.png"),13,7);
    result=run(store,@"image",png);
    image=result[@"image"];
    assert(image.size.width==13 && image.size.height==7);
    assert([result[@"width"] intValue]==13 && [result[@"height"] intValue]==7);
    auto alias=child(dir,@"alias.png");
    assert(!symlink(png.fileSystemRepresentation,alias.fileSystemRepresentation));
    run(store,@"image",alias,@[],false);
    run(store,@"image",dir,@[],false);
    run(store,@"image",png,@[path],false);
    auto bmp=child(dir,@"large.bmp");
    saveImage(bmp,CFSTR("com.microsoft.bmp"),3200,800);
    struct stat s{};
    assert(!stat(bmp.fileSystemRepresentation,&s) && s.st_size>6*1024*1024);
    result=run(store,@"image",bmp);
    assert([result[@"width"] intValue]==3200 && [result[@"height"] intValue]==800);
    // A decodable image with excessive trailing data must be rejected before reading.
    assert(!truncate(bmp.fileSystemRepresentation,24*1024*1024+1));
    run(store,@"image",bmp,@[],false);
    writeText(png,@"not a PNG");
    run(store,@"image",png,@[],false);
    saveImage(png,CFSTR("public.png"),18000,2);
    run(store,@"image",png,@[],false);
    [store perform:@"image" path:path sources:@[] completion:^(NSDictionary*,NSString*) { abort(); }];
    [store cancelReads];
    run(store,@"list",dir);
}
static void exercise(FileStore* store, bool remote) {
    auto fm=NSFileManager.defaultManager;
    NSString* dir=child(root,remote ? @"remote" : @"local");
    run(store,@"mkdir",dir);
    run(store,@"mkdir",dir,@[],false);
    auto file=child(dir,@".a ' \n$(touch INJECTED); # 中文");
    run(store,@"create",file);
    writeText(file,@"Hello\n世界");
    run(store,@"create",file,@[],false);
    run(store,@"create",child(dir,@"../escape"),@[],false);
    run(store,@"create",@"relative",@[],false,@"Invalid file operation or path.");
    [CubeLanguage setPreference:@"zh-Hans"];
    run(store,@"create",@"relative",@[],false,@"文件操作或路径无效。");
    assert([run(store,@"preview",file)[@"text"] isEqual:@"Hello\n世界"]);
    [CubeLanguage setPreference:@"en"];
    auto link=child(dir,@"link");
    assert(!symlink(dir.fileSystemRepresentation,link.fileSystemRepresentation));
    assert(!run(store,@"preview",link)[@"text"]);
    run(store,@"list",link,@[],false);
    auto listing=run(store,@"list",dir);
    assert([listing[@"path"] isEqual:dir] && [listing[@"entries"] count]==2);
    for (NSDictionary* entry in listing[@"entries"]) {
        bool isLink=[entry[@"name"] isEqual:@"link"];
        assert(isLink || [entry[@"name"] isEqual:[file lastPathComponent]]);
        assert(![entry[@"dir"] boolValue] && [entry[@"link"] boolValue]==isLink);
        assert([entry[@"mtime"] doubleValue]>0 && [entry[@"size"] longLongValue]>0);
    }
    auto binary=child(dir,@"binary");
    writeText(binary,@"one\0two");
    assert(!run(store,@"preview",binary)[@"text"]);
    writeText(binary,@"\001\002\003\004");
    assert(!run(store,@"preview",binary)[@"text"]);
    assert([[NSMutableData dataWithLength:200000] writeToFile:binary atomically:NO]);
    assert(!run(store,@"preview",binary)[@"text"]);
    auto renamed=child(dir,@"renamed");
    run(store,@"rename",link,@[file],false);
    run(store,@"rename",renamed,@[file]);
    assert(![fm fileExistsAtPath:file] && [fm fileExistsAtPath:renamed]);
    auto folder=child(dir,@"folder");
    run(store,@"mkdir",folder);
    run(store,@"copy",folder,@[dir],false);
    run(store,@"move",folder,@[dir],false);
    run(store,@"copy",folder,@[renamed,link]);
    run(store,@"copy",folder,@[renamed],false);
    run(store,@"move",folder,@[binary,renamed],false);
    assert([fm fileExistsAtPath:binary]);
    auto copied=child(folder,@"renamed");
    assert([[fm destinationOfSymbolicLinkAtPath:child(folder,@"link") error:nil] isEqual:dir]);
    assert([run(store,@"preview",copied)[@"text"] isEqual:@"Hello\n世界"]);
    run(store,@"move",folder,@[binary]);
    assert(![fm fileExistsAtPath:binary] && [fm fileExistsAtPath:child(folder,@"binary")]);
    auto sorted=child(dir,@"z-last");
    run(store,@"mkdir",sorted);
    run(store,@"create",child(dir,@"a10"));
    run(store,@"create",child(dir,@"a2"));
    NSArray* names=[run(store,@"list",dir)[@"entries"] valueForKey:@"name"];
    assert([names[0] isEqual:@"folder"] && [names[1] isEqual:@"z-last"] &&
           [names indexOfObject:@"a2"] < [names indexOfObject:@"a10"]);
    run(store,@"trash",@"",@[copied]);
    assert(![fm fileExistsAtPath:copied]);
    auto trash=remote ? child(root,@".local/share/Cube/Trash") : root;
    bool recovered=false;
    for (NSString* item in [fm enumeratorAtPath:trash]) {
        if (!remote && ![item isEqual:@"fixture-trash"]) continue;
        if ([[NSString stringWithContentsOfFile:child(trash,item) encoding:NSUTF8StringEncoding error:nil]
                isEqual:@"Hello\n世界"]) recovered=true;
    }
    assert(recovered);
    [store perform:@"list" path:dir sources:@[] completion:^(NSDictionary*,NSString*) { abort(); }];
    [store perform:@"create" path:file sources:@[] completion:^(NSDictionary*,NSString* error) { assert(!error); }];
    [store cancelReads];
    run(store,@"list",dir);
    assert([fm fileExistsAtPath:file] && ![fm fileExistsAtPath:child(root,@"INJECTED")]);
    run(store,@"copy",sorted,@[folder]);
    assert([fm fileExistsAtPath:child(sorted,@"folder/binary")]);
    assert([[fm destinationOfSymbolicLinkAtPath:child(sorted,@"folder/link") error:nil] isEqual:dir]);
    images(store,dir);
    assert(![fm fileExistsAtPath:child(root,@"INJECTED")]);
}

int main() {
    setenv("CUBE_LANGUAGE","en",1);
    @autoreleasepool {
        char temp[]="/private/tmp/cube-files-XXXXXX";
        assert(mkdtemp(temp));
        root=[NSString stringWithUTF8String:temp];
        assert([FileStore isImageName:@"photo.JpEg"] && [FileStore isImageName:@"nested/图.PNG"]);
        assert(![FileStore isImageName:@"photo.png.txt"] && ![FileStore isImageName:@"README"]);
        cube::Launch local;
        exercise([[FixtureStore alloc] initWithProfile:local],false);
        auto fake=child(root,@"fake-ssh");
        script(@"fake-ssh",@(R"SH(#!/bin/sh
set -eu
case " $* " in
    *" -S "*" -T "*"ControlMaster=no"*"BatchMode=yes"*"ProxyCommand=/usr/bin/false"*" -- files.invalid "*) ;;
    *) exit 94 ;;
esac
export HOME="$PWD" PATH="$PWD"
for script do :; done
exec /bin/sh -c "$script"
)SH"));
        script(@"tmux",@(R"SH(#!/bin/sh
case "$*" in
    "-L cube -f /dev/null -u display-message -p -t =cube-"*": #{pane_current_path}") echo "$PWD/remote" ;;
    "-u display-message -p -t =work: #{pane_current_path}") echo "$PWD/local" ;;
    *) exit 1 ;;
esac
)SH"));
        assert(!symlink("/usr/bin/python3",child(root,@"python3").fileSystemRepresentation));
        cube::Launch remote;
        remote.host="files.invalid";
        remote.sshDirectory=root.fileSystemRepresentation;
        assert(remote.build());
        remote.command.front()=fake.fileSystemRepresentation;
        remote.location->mode=cube::RemoteMode::Tmux;
        auto store=[[FileStore alloc] initWithProfile:remote];
        exercise(store,true);
        assert([run(store,@"list",@"")[@"path"] isEqual:child(root,@"remote")]);
        remote.location->name="work";
        assert([run(store,@"list",@"")[@"path"] isEqual:child(root,@"local")]);
        remote.location->mode=cube::RemoteMode::Plain;
        remote.location->directory=child(root,@"remote").fileSystemRepresentation;
        assert([run(store,@"list",@"")[@"path"] isEqual:child(root,@"remote")]);
        assert(!unlink(child(root,@"python3").fileSystemRepresentation));
        run(store,@"create",child(root,@"unexpected"),@[],false);
        assert(![NSFileManager.defaultManager fileExistsAtPath:child(root,@"unexpected")]);
        script(@"fake-ssh",@"#!/bin/sh\nprintf '%s' '{\"path\":\"/\",\"entries\":[{\"name\":\"../bad\","
              "\"dir\":false,\"link\":false,\"size\":0,\"mtime\":0}]}'\n");
        run(store,@"list",@"/",@[],false);
        run(store,@"image",@"/fixture.png",@[],false);
        script(@"fake-ssh",@"#!/bin/sh\nprintf '\\000junk'\n");
        run(store,@"image",@"/fixture.png",@[],false);
        // A host can ignore the Python-side limit and send an otherwise
        // valid JPEG padded beyond the cap. The reader must reject it too.
        saveImage(child(root,@"pad.jpg"),CFSTR("public.jpeg"),16,8);
        script(@"fake-ssh",@"#!/bin/sh\nprintf '\\000'\n/bin/cat pad.jpg\n"
            "exec /bin/dd if=/dev/zero bs=1048576 count=24\n");
        run(store,@"image",@"/fixture.png",@[],false);
        assert([NSFileManager.defaultManager removeItemAtPath:root error:nil]);
        puts("Local and private SSH fixture file operations passed");
    }
}
