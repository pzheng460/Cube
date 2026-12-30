#import "FileStore.h"
#import "Language.h"
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#include "FileRemote.hpp"

#include <atomic>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>

namespace {
constexpr NSUInteger previewLimit = 128*1024;
constexpr NSUInteger imageLimit = 24*1024*1024;
constexpr NSUInteger thumbnailSide = 1600;
constexpr NSUInteger listLimit = 12000;

NSDictionary* failure(NSString* error) {
    return @{@"error":error.length ? error : CubeText(@"File operation failed.",@"文件操作失败。")};
}
NSDictionary* textPreview(NSString* text) {
    if (!text) return @{};
    for (NSUInteger i=0;i<text.length;++i) {
        unichar c=[text characterAtIndex:i];
        if ((c<32 && c!='\n' && c!='\r' && c!='\t') || (c>=127 && c<=159)) return @{};
    }
    return @{@"text":text};
}
NSDictionary* ioError(NSString* path, int code=errno) {
    return failure([NSString stringWithFormat:@"%@ — %s", path, strerror(code)]);
}
bool safeName(NSString* name) {
    return [name isKindOfClass:NSString.class] && name.length && ![name isEqual:@"."] &&
        ![name isEqual:@".."] && ![name containsString:@"/"] && ![name containsString:@"\0"];
}
bool absolutePath(NSString* path) {
    if (![path isKindOfClass:NSString.class] || ![path hasPrefix:@"/"]) return false;
    if ([path isEqual:@"/"]) return true;
    for (NSString* part in [[path substringFromIndex:1] componentsSeparatedByString:@"/"])
        if (!safeName(part)) return false;
    return true;
}

bool valid(NSString* op, NSString* path, NSArray* sources, bool remote) {
    if ([op isEqual:@"list"]) return !sources.count && (absolutePath(path) || (remote && !path.length));
    if (![op isEqual:@"trash"] && !absolutePath(path)) return false;
    if ([op isEqual:@"preview"] || [op isEqual:@"image"] ||
        [op isEqual:@"create"] || [op isEqual:@"mkdir"]) return !sources.count;
    if ([op isEqual:@"rename"]) {
        if (sources.count!=1) return false;
    } else if (![op isEqual:@"copy"] && ![op isEqual:@"move"] && ![op isEqual:@"trash"]) return false;
    for (NSString* source in sources)
        if (!absolutePath(source) || [source isEqual:@"/"]) return false;
    return sources.count && sources.count==[NSSet setWithArray:sources].count;
}

NSDictionary* list(NSString* path) {
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_DIRECTORY|O_NOFOLLOW);
    if (fd<0) return ioError(path);
    std::unique_ptr<DIR,decltype(&closedir)> dir(fdopendir(fd),closedir);
    if (!dir) {
        auto error=ioError(path);
        close(fd);
        return error;
    }
    NSMutableArray* entries=[NSMutableArray array];
    for (;;) {
        errno=0;
        dirent* entry=readdir(dir.get());
        if (!entry) {
            if (errno) return ioError(path);
            break;
        }
        if (!strcmp(entry->d_name,".") || !strcmp(entry->d_name,"..")) continue;
        if (entries.count>=listLimit) return failure(CubeText(@"More than 12000 items in directory.",@"文件夹内的项目超过 12000 个。"));
        struct stat s{};
        if (fstatat(fd,entry->d_name,&s,AT_SYMLINK_NOFOLLOW)) {
            if (errno==ENOENT) continue;
            return ioError(path);
        }
        NSString* name=[NSString stringWithUTF8String:entry->d_name];
        if (!name) return failure(CubeText(@"A filename is not valid UTF-8.",@"文件名不是有效的 UTF-8 文本。"));
        [entries addObject:@{@"name":name,@"dir":@(S_ISDIR(s.st_mode)),@"link":@(S_ISLNK(s.st_mode)),
                             @"size":@(s.st_size),@"mtime":@(s.st_mtime)}];
    }
    return @{@"entries":entries,@"path":path};
}

NSDictionary* thumbnail(NSData* data,NSUInteger maxSide=thumbnailSide) {
    auto invalid=failure(CubeText(@"Invalid or unsupported image.",@"图片无效或格式不受支持。"));
    if (!data.length || data.length>imageLimit) return invalid;
    NSDictionary* options=@{(__bridge NSString*)kCGImageSourceShouldCache:@NO};
    std::unique_ptr<CGImageSource,decltype(&CFRelease)> source(
        CGImageSourceCreateWithData((__bridge CFDataRef)data,(__bridge CFDictionaryRef)options),CFRelease);
    auto src=source.get();
    if (!src || CGImageSourceGetStatus(src)!=kCGImageStatusComplete) return invalid;
    static NSArray* const types=@[@"public.png",@"public.jpeg",@"public.heic",@"public.heif",@"public.avif",
        @"org.webmproject.webp",@"com.compuserve.gif",@"public.tiff",@"com.microsoft.bmp"];
    if (![types containsObject:(__bridge NSString*)CGImageSourceGetType(src)]) return invalid;
    size_t index=CGImageSourceGetPrimaryImageIndex(src);
    NSDictionary* info=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src,index,nullptr));
    NSUInteger w=[info[(__bridge NSString*)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    NSUInteger h=[info[(__bridge NSString*)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    if (!w || !h) return invalid;
    // Bound source dimensions before any decoder can allocate a full bitmap.
    if (w>16384 || h>16384 || w*h>48*1024*1024)
        return failure(CubeText(@"Image dimensions are too large to preview.",@"图片尺寸过大，无法预览。"));
    NSInteger orientation=[info[(__bridge NSString*)kCGImagePropertyOrientation] integerValue];
    if (orientation>=5 && orientation<=8) std::swap(w,h);
    NSDictionary* opts=@{(__bridge NSString*)kCGImageSourceThumbnailMaxPixelSize:@(maxSide),
        (__bridge NSString*)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (__bridge NSString*)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (__bridge NSString*)kCGImageSourceShouldCacheImmediately:@YES,
        (__bridge NSString*)kCGImageSourceDecodeRequest:(__bridge NSString*)kCGImageSourceDecodeToSDR};
    auto cg=CGImageSourceCreateThumbnailAtIndex(src,index,(__bridge CFDictionaryRef)opts);
    if (!cg) return invalid;
    NSSize size=NSMakeSize(CGImageGetWidth(cg),CGImageGetHeight(cg));
    NSImage* image=nil;
    if (size.width<=maxSide && size.height<=maxSide &&
        CGImageSourceGetStatusAtIndex(src,index)==kCGImageStatusComplete)
        image=[[NSImage alloc] initWithCGImage:cg size:size];
    CGImageRelease(cg);
    return image ? @{@"image":image,@"width":@(w),@"height":@(h)} : invalid;
}

NSDictionary* preview(NSString* path, bool image,NSUInteger maxSide=thumbnailSide) {
    auto allowed=[image](const struct stat& s) {
        return S_ISREG(s.st_mode) && s.st_size>=0 && s.st_size<=off_t(image ? imageLimit : previewLimit);
    };
    auto skip=image ? failure(CubeText(@"Image must be a regular file up to 24 MiB.",@"图片必须是大小不超过 24 MiB 的普通文件。")) : @{};
    struct stat s{};
    if (lstat(path.fileSystemRepresentation,&s)) return ioError(path);
    if (!allowed(s)) return skip;
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NONBLOCK|O_NOFOLLOW);
    if (fd<0) return ioError(path);
    NSFileHandle* file=[[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    if (fstat(fd,&s) || !allowed(s)) return skip;
    NSError* error=nil;
    NSData* data=[file readDataUpToLength:(image ? NSUInteger(s.st_size) : previewLimit)+1 error:&error];
    [file closeAndReturnError:nil];
    if (error) return failure(error.localizedDescription);
    if (image) return data.length==NSUInteger(s.st_size) ? thumbnail(data,maxSide) : failure(CubeText(@"Image changed during preview.",@"预览期间图片已被修改。"));
    if (data.length>previewLimit || (data.length && memchr(data.bytes,0,data.length))) return @{};
    NSString* text=[[NSString alloc] initWithData:data ?: NSData.data encoding:NSUTF8StringEncoding];
    return textPreview(text);
}

NSDictionary* local(NSFileManager* fm, NSString* op, NSString* path, NSArray<NSString*>* sources) {
    if ([op isEqual:@"list"]) return list(path);
    if ([op isEqual:@"preview"] || [op isEqual:@"image"]) return preview(path,[op isEqual:@"image"]);
    NSError* error=nil;
    if ([op isEqual:@"create"]) {
        int fd=open(path.fileSystemRepresentation,O_CREAT|O_EXCL|O_WRONLY|O_CLOEXEC,0666);
        if (fd<0 || close(fd)) return ioError(path);
        return @{};
    }
    if ([op isEqual:@"mkdir"]) {
        if (![fm createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:&error])
            return failure(error.localizedDescription);
        return @{};
    }
    if ([op isEqual:@"trash"]) {
        for (NSString* item in sources) {
            if (![fm trashItemAtURL:[NSURL fileURLWithPath:item] resultingItemURL:nil error:&error])
                return failure(error.localizedDescription);
        }
        return @{@"message":CubeText(@"Moved to Trash",@"已移到废纸篓")};
    }

    const bool rename=[op isEqual:@"rename"];
    NSString* parent=rename ? path.stringByDeletingLastPathComponent : path;
    struct stat s{};
    if (lstat(parent.fileSystemRepresentation,&s) || !S_ISDIR(s.st_mode))
        return failure(CubeText(@"Destination must be a directory.",@"目标必须是文件夹。"));
    NSMutableSet* destinations=[NSMutableSet set];
    for (NSString* item in sources) {
        NSString* dest=rename ? path : [parent stringByAppendingPathComponent:item.lastPathComponent];
        if ([destinations containsObject:dest] || !lstat(dest.fileSystemRepresentation,&s))
            return ioError(dest,EEXIST);
        if (errno!=ENOENT) return ioError(dest);
        [destinations addObject:dest];
        if (lstat(item.fileSystemRepresentation,&s)) return ioError(item);
        if (S_ISDIR(s.st_mode)) {
            // Compare inodes so aliases through symlinks or case-insensitive
            // volumes cannot make a recursive copy descend into its output.
            for (NSString* p=parent.stringByResolvingSymlinksInPath; p.length>1;
                 p=p.stringByDeletingLastPathComponent) {
                struct stat ancestor{};
                if (stat(p.fileSystemRepresentation,&ancestor)) return ioError(p);
                if (ancestor.st_dev==s.st_dev && ancestor.st_ino==s.st_ino)
                    return failure(CubeText(@"Cannot place a directory inside itself.",@"不能将文件夹放入其自身或其子文件夹。"));
            }
        }
    }
    for (NSString* item in sources) {
        NSString* dest=rename ? path : [parent stringByAppendingPathComponent:item.lastPathComponent];
        if ([op isEqual:@"copy"]) {
            // Publish via an exclusive rename. Even a race with another app
            // creating the same destination cannot merge or overwrite it.
            NSString* stage=[parent stringByAppendingPathComponent:
                [@".cube-" stringByAppendingString:NSUUID.UUID.UUIDString]];
            if (![fm createDirectoryAtPath:stage withIntermediateDirectories:NO
                                 attributes:@{NSFilePosixPermissions:@0700} error:&error])
                return failure(error.localizedDescription);
            NSString* copy=[stage stringByAppendingPathComponent:@"item"];
            NSDictionary* problem=nil;
            if (![fm copyItemAtPath:item toPath:copy error:&error]) problem=failure(error.localizedDescription);
            else if (renamex_np(copy.fileSystemRepresentation,dest.fileSystemRepresentation,RENAME_EXCL))
                problem=ioError(dest);
            [fm removeItemAtPath:stage error:nil];
            if (problem) return problem;
        } else if (renamex_np(item.fileSystemRepresentation,dest.fileSystemRepresentation,RENAME_EXCL))
            return ioError(dest);
    }
    return @{};
}

NSString* stringOf(const std::string& s) { return [NSString stringWithUTF8String:s.c_str()]; }

// A remote host can return arbitrary data. Only pass the expected fields and
// types to AppKit, and never accept a filename which changes the parent path.
NSDictionary* decoded(NSData* data, NSString* op, NSString* path) {
    id response=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    auto malformed=failure(CubeText(@"Invalid file response from the SSH host.",@"SSH 主机返回了无效的文件信息。"));
    if (![response isKindOfClass:NSDictionary.class]) return malformed;
    if ([response[@"error"] isKindOfClass:NSString.class]) return failure(response[@"error"]);
    if ([op isEqual:@"image"]) return malformed;
    if ([op isEqual:@"list"]) {
        NSArray* entries=response[@"entries"];
        if (![entries isKindOfClass:NSArray.class] || entries.count>listLimit ||
            !absolutePath(response[@"path"]) || (path.length && ![path isEqual:response[@"path"]]))
            return malformed;
        for (NSDictionary* entry in entries) {
            if (![entry isKindOfClass:NSDictionary.class] || !safeName(entry[@"name"])) return malformed;
            for (NSString* key in @[@"dir",@"link",@"size",@"mtime"])
                if (![entry[key] isKindOfClass:NSNumber.class]) return malformed;
            if ([entry[@"dir"] boolValue] && [entry[@"link"] boolValue]) return malformed;
        }
        return @{@"entries":entries,@"path":response[@"path"]};
    }
    if ([op isEqual:@"preview"]) {
        NSString* text=response[@"text"];
        if (!text) return @{};
        if (![text isKindOfClass:NSString.class] || [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding]>previewLimit)
            return malformed;
        return textPreview(text);
    }
    NSString* message=response[@"message"];
    return [message isKindOfClass:NSString.class] ? @{@"message":message} : @{};
}

NSDictionary* remote(const cube::Launch& profile, NSDictionary* request, BOOL (^cancelled)(void)) {
    auto args=profile.command;
    if (!profile.workspace || !profile.location || args.size()<4 || args[1]!="-S" ||
        args[2]!=profile.workspace->socket || args[args.size()-2]!=profile.host)
        return failure(CubeText(@"No shared SSH connection for this pane.",@"当前窗格没有共享的 SSH 连接。"));
    auto tty=std::find(args.begin(),args.end()-1,"-tt");
    if (tty==args.end()-1 ||
        std::find(tty,args.end(),"ProxyCommand=/usr/bin/false")==args.end() ||
        std::find(tty,args.end(),"BatchMode=yes")==args.end())
        return failure(CubeText(@"This SSH session cannot share its connection.",@"此 SSH 会话无法共享连接。"));
    *tty="-T";
    NSString* command=cube::fileCommand(request);
    if (!command) return failure(CubeText(@"Too many paths. Select fewer items.",@"路径过多，请减少所选项目。"));
    NSTask* task=[NSTask new];
    task.executableURL=[NSURL fileURLWithPath:stringOf(args.front()) isDirectory:NO];
    NSMutableArray* arguments=[NSMutableArray array];
    for (size_t i=1; i+1<args.size(); ++i) {
        NSString* value=stringOf(args[i]);
        if (!value) return failure(CubeText(@"Invalid SSH argument.",@"SSH 参数无效。"));
        [arguments addObject:value];
    }
    [arguments addObject:command];
    task.arguments=arguments;
    NSMutableDictionary* env=[NSProcessInfo.processInfo.environment mutableCopy];
    [env removeObjectsForKeys:@[@"CUBE_SSH_SOCKET",@"CUBE_SSH_HELPER",@"CUBE_SHELL_DIR"]];
    if (!profile.sshDirectory.empty()) {
        NSString* directory=stringOf(profile.sshDirectory);
        if (!directory) return failure(CubeText(@"Invalid SSH working directory.",@"SSH 工作目录无效。"));
        task.currentDirectoryURL=[NSURL fileURLWithPath:directory isDirectory:YES];
        [env removeObjectsForKeys:@[@"PWD",@"OLDPWD",@"SSH_AUTH_SOCK"]];
        if (!profile.sshAgent.empty()) env[@"SSH_AUTH_SOCK"]=stringOf(profile.sshAgent);
        if (!profile.sshPath.empty()) env[@"PATH"]=stringOf(profile.sshPath);
    }
    task.environment=env;
    task.standardInput=NSFileHandle.fileHandleWithNullDevice;
    task.standardError=NSFileHandle.fileHandleWithNullDevice;
    NSPipe* pipe=[NSPipe pipe];
    task.standardOutput=pipe;
    NSError* error=nil;
    if (![task launchAndReturnError:&error]) return failure(error.localizedDescription);
    if (cancelled) {
        __weak NSTask* pending=task;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
            NSTask* child=pending;
            if (child.running) [child terminate];
        });
    }
    const bool image=[request[@"op"] isEqual:@"image"];
    bool binary=false, first=true;
    NSMutableData* data=[NSMutableData data];
    for (;;) @autoreleasepool {
        NSData* chunk=[pipe.fileHandleForReading readDataUpToLength:65536 error:&error];
        if (!chunk.length) break;
        const auto* bytes=static_cast<const uint8_t*>(chunk.bytes);
        NSUInteger offset=0;
        if (first && image && bytes[0]==0) { binary=true; offset=1; }
        first=false;
        // Failed image requests return only a short JSON error. Never parse
        // the larger binary payload as a potentially unbounded object graph.
        NSUInteger limit=binary ? imageLimit : image ? 16384 : 6*1024*1024;
        // A new selection should not wait for a large stale preview to finish.
        bool stale=cancelled && cancelled();
        if (stale || data.length+chunk.length-offset > limit) {
            [pipe.fileHandleForReading closeAndReturnError:nil];
            if (task.running) [task terminate];
            [task waitUntilExit];
            if (stale) return nil;
            return failure(image ? CubeText(@"Invalid or oversized remote image.",@"远程图片无效或过大。") : CubeText(@"Remote listing is too large.",@"远程文件列表过大。"));
        }
        [data appendBytes:bytes+offset length:chunk.length-offset];
    }
    [task waitUntilExit];
    if (task.terminationStatus==127) return failure(CubeText(@"File browsing requires Python 3 on the SSH host.",@"浏览文件需要在 SSH 主机上安装 Python 3。"));
    if (error || task.terminationStatus) return failure(CubeText(@"Remote file request failed. Check the SSH connection.",@"远程文件请求失败，请检查 SSH 连接。"));
    return binary ? thumbnail(data) : decoded(data,request[@"op"],request[@"path"]);
}
} // namespace

@implementation FileStore {
    cube::Launch _profile;
    dispatch_queue_t _worker;
    std::atomic_uint64_t _generation;
}
+ (CGImageRef)copyWallpaper:(NSString*)path {
    NSImage* image=preview(path,true,4096)[@"image"];
    return CGImageRetain([image CGImageForProposedRect:nullptr context:nil hints:nil]);
}
+ (BOOL)isImageName:(NSString*)name {
    static NSSet* const extensions=[NSSet setWithArray:@[@"png",@"jpg",@"jpeg",@"jpe",@"heic",@"heif",
        @"avif",@"webp",@"gif",@"tif",@"tiff",@"bmp"]];
    return [extensions containsObject:name.pathExtension.lowercaseString];
}
- (instancetype)initWithProfile:(const cube::Launch&)profile {
    if ((self=[super init])) {
        _profile=profile;
        _worker=dispatch_queue_create("dev.cube.files",DISPATCH_QUEUE_SERIAL);
    }
    return self;
}
- (NSFileManager*)fileManager { return NSFileManager.defaultManager; }
- (void)cancelReads { ++_generation; }
- (void)perform:(NSString*)op path:(NSString*)path sources:(NSArray<NSString*>*)sources
     completion:(void (^)(NSDictionary*,NSString*))completion {
    const bool read=[op isEqual:@"list"] || [op isEqual:@"preview"] || [op isEqual:@"image"];
    const auto generation=_generation.load();
    const bool isRemote=!_profile.host.empty() || _profile.workspace || _profile.location;
    path=[path copy] ?: @"";
    op=[op copy] ?: @"";
    sources=[sources copy] ?: @[];
    // The PTY can publish a new directory or PID on the main thread at
    // any time. Capture this request's location before the worker runs.
    NSMutableDictionary* request=[@{@"op":op,@"path":path,@"sources":sources} mutableCopy];
    if (isRemote && !path.length && [op isEqual:@"list"] && _profile.location) {
        auto& loc=*_profile.location;
        const bool plain=loc.mode==cube::RemoteMode::Plain;
        request[@"session"]=plain ? @"" : stringOf(loc.name);
        request[@"managed"]=@(cube::managedSession(loc.name));
        request[@"pid"]=plain ? stringOf(loc.pid) : @"";
        request[@"directory"]=stringOf(loc.directory) ?: @"";
    }
    dispatch_async(_worker,^{
        @autoreleasepool {
            NSDictionary* result=nil;
            if (!read || self->_generation.load()==generation) {
                if (!valid(op,path,sources,isRemote)) result=failure(CubeText(@"Invalid file operation or path.",@"文件操作或路径无效。"));
                else if (isRemote) {
                    BOOL (^cancelled)(void)=nil;
                    if (read) cancelled=^BOOL{ return self->_generation.load()!=generation; };
                    result=remote(self->_profile,request,cancelled);
                }
                else result=local(self.fileManager,op,path,sources);
                if (result[@"entries"]) {
                    NSArray* entries=[result[@"entries"] sortedArrayUsingComparator:
                        ^NSComparisonResult(NSDictionary* a,NSDictionary* b) {
                        BOOL left=[a[@"dir"] boolValue], right=[b[@"dir"] boolValue];
                        if (left!=right) return left ? NSOrderedAscending : NSOrderedDescending;
                        return [a[@"name"] localizedStandardCompare:b[@"name"]];
                    }];
                    result=@{@"path":result[@"path"],@"entries":entries};
                }
            }
            dispatch_async(dispatch_get_main_queue(),^{
                if (read && self->_generation.load()!=generation) return;
                NSString* error=result[@"error"];
                completion(error ? nil : result,error);
            });
        }
    });
}
@end
