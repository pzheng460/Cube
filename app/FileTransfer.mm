#import "FileTransfer.h"
#import "Language.h"
#import "TransferRemote.hpp"
#include <arpa/inet.h>
#include <atomic>
#include <chrono>
#include <dirent.h>
#include <fcntl.h>
#include <poll.h>
#include <set>
#include <sys/stat.h>
#include <utility>

namespace {
using Clock=std::chrono::steady_clock;
using Progress=void (^)(int64_t,int64_t,NSString*);
enum Phase { Streaming, Cancelled, Committing };
constexpr size_t chunk=128*1024, maxManifest=4*1024*1024;

NSError* error(NSString* message) {
    return [NSError errorWithDomain:@"dev.cube.transfer" code:1
                           userInfo:@{NSLocalizedDescriptionKey:message ?: CubeText(@"Transfer failed.",@"传输失败。")}];
}
NSString* text(const std::string& s) { return [NSString stringWithUTF8String:s.c_str()]; }
bool safe(NSString* name) {
    return [name isKindOfClass:NSString.class] && name.length && ![name isEqual:@"."] &&
        ![name isEqual:@".."] && ![name containsString:@"/"] && ![name containsString:@"\0"] &&
        [name canBeConvertedToEncoding:NSUTF8StringEncoding];
}
bool pathOK(NSString* path, bool absolute) {
    if (![path isKindOfClass:NSString.class] || [path hasPrefix:@"/"]!=absolute) return false;
    if (absolute && [path isEqual:@"/"]) return true;
    NSArray* parts=[[path substringFromIndex:absolute ? 1 : 0] componentsSeparatedByString:@"/"];
    if (parts.count>96) return false;
    for (NSString* part in parts) if (!safe(part)) return false;
    return true;
}
struct Descriptor {
    int fd;
    ~Descriptor() { if (fd>=0) close(fd); }
};
struct Entry {
    std::string name;
    int64_t bytes;
    std::string path;
    dev_t device;
    ino_t inode;
};

struct Transfer {
    std::atomic<Phase>& phase;
    Progress progress;
    NSTask* task=nil;
    NSPipe* input=nil;
    NSPipe* output=nil;
    NSString* problem=nil;
    NSString* current=nil;
    NSString* stage=nil;
    int64_t total=0, completed=0;
    size_t nameBytes=0;
    std::vector<Entry> items;
    std::set<std::string> roots;
    Clock::time_point lastUpdate{};

    Transfer(std::atomic<Phase>& p, Progress block):phase(p),progress(block) {}
    ~Transfer() {
        if (stage) [NSFileManager.defaultManager removeItemAtPath:stage error:nil];
    }
    bool fail(NSString* reason) {
        if (!problem) problem=reason;
        return false;
    }
    bool ioError(const std::string& path) {
        int code=errno;
        return fail([NSString stringWithFormat:@"%@ — %s",text(path),strerror(code)]);
    }
    bool cancelled() const { return phase.load()==Cancelled; }
    bool commit() {
        Phase expected=Streaming;
        return phase.compare_exchange_strong(expected,Committing);
    }
    void update(int64_t size) {
        if (!progress) return;
        auto callback=progress;
        NSString* name=current;
        int64_t n=completed;
        dispatch_async(dispatch_get_main_queue(),^{ callback(n,size,name); });
    }
    void advance(size_t amount) {
        completed+=amount;
        auto now=Clock::now();
        if (completed<total && now-lastUpdate>=std::chrono::milliseconds(50)) {
            lastUpdate=now;
            update(total);
        }
    }
    bool start(const cube::Launch& profile,NSString* command) {
        const auto& args=profile.command;
        if (!command) return fail(CubeText(@"Too many paths. Select fewer items.",@"路径过多，请减少所选项目。"));
        // Reuse the pane's mux client, never its transport/master argv.
        if (!profile.workspace || !profile.location || args.size()<4 || args[1]!="-S" ||
            args[2]!=profile.workspace->socket || args[args.size()-2]!=profile.host)
            return fail(CubeText(@"An established SSH connection is required.",@"请先建立 SSH 连接。"));
        NSMutableArray* argv=[NSMutableArray array];
        for (size_t i=1;i+1<args.size();++i) {
            NSString* arg=text(args[i]);
            if (!arg) return fail(CubeText(@"Invalid SSH argument.",@"SSH 参数无效。"));
            [argv addObject:[arg isEqual:@"-tt"] ? @"-T" : arg];
        }
        for (NSString* arg in @[@"-T",@"ControlMaster=no",@"BatchMode=yes",@"ProxyCommand=/usr/bin/false"])
            if (![argv containsObject:arg]) return fail(CubeText(@"Cannot reuse this SSH connection.",@"无法复用此 SSH 连接。"));
        [argv addObject:command];
        task=[NSTask new];
        task.executableURL=[NSURL fileURLWithPath:text(args.front()) isDirectory:NO];
        task.arguments=argv;
        NSMutableDictionary* env=[NSProcessInfo.processInfo.environment mutableCopy];
        [env removeObjectsForKeys:@[@"CUBE_SSH_SOCKET",@"CUBE_SSH_HELPER",@"CUBE_SHELL_DIR"]];
        if (!profile.sshDirectory.empty()) {
            NSString* directory=text(profile.sshDirectory);
            if (!directory) return fail(CubeText(@"Invalid SSH working directory.",@"SSH 工作目录无效。"));
            task.currentDirectoryURL=[NSURL fileURLWithPath:directory isDirectory:YES];
            [env removeObjectsForKeys:@[@"PWD",@"OLDPWD",@"SSH_AUTH_SOCK"]];
            if (!profile.sshAgent.empty()) env[@"SSH_AUTH_SOCK"]=text(profile.sshAgent);
            if (!profile.sshPath.empty()) env[@"PATH"]=text(profile.sshPath);
        }
        task.environment=env;
        input=[NSPipe pipe];
        output=[NSPipe pipe];
        task.standardInput=input;
        task.standardOutput=output;
        task.standardError=NSFileHandle.fileHandleWithNullDevice;
        // Only change the parent ends. The OpenSSH master receives ordinary
        // blocking handles, and a closed remote channel cannot SIGPIPE Cube.
        int writer=input.fileHandleForWriting.fileDescriptor;
        if (fcntl(writer,F_SETNOSIGPIPE,1)<0) return fail(CubeText(@"Cannot configure transfer pipe.",@"无法配置传输管道。"));
        for (int fd : {writer,output.fileHandleForReading.fileDescriptor})
            if (fcntl(fd,F_SETFL,fcntl(fd,F_GETFL)|O_NONBLOCK)<0) return fail(CubeText(@"Cannot configure transfer pipe.",@"无法配置传输管道。"));
        NSError* reason=nil;
        if (![task launchAndReturnError:&reason]) return fail(reason.localizedDescription);
        return true;
    }

    // Never block a cancelled job on a peer that has stopped reading.
    bool wire(bool send,void* buffer,size_t length) {
        int fd=send ? input.fileHandleForWriting.fileDescriptor : output.fileHandleForReading.fileDescriptor;
        auto* p=static_cast<char*>(buffer);
        auto deadline=Clock::now()+std::chrono::seconds(60);
        while (length) {
            if (cancelled()) return false;
            ssize_t n=send ? write(fd,p,length) : read(fd,p,length);
            if (n>0) {
                p+=n;
                length-=n;
                deadline=Clock::now()+std::chrono::seconds(60);
                continue;
            }
            if (n<0 && errno==EINTR) continue;
            if (n<0 && (errno==EAGAIN || errno==EWOULDBLOCK)) {
                pollfd event{fd,short(send ? POLLOUT : POLLIN),0};
                if (Clock::now()>=deadline) return fail(CubeText(@"SSH transfer timed out.",@"SSH 传输超时。"));
                if (poll(&event,1,75)>=0 || errno==EINTR) continue;
            }
            return fail(CubeText(@"SSH transfer interrupted.",@"SSH 传输中断。"));
        }
        return true;
    }
    bool status() {
        uint32_t size;
        if (!wire(false,&size,sizeof size)) return false;
        if (!(size=ntohl(size))) return true;
        if (size>4096) return fail(CubeText(@"Invalid transfer response.",@"传输响应无效。"));
        std::string reason(size,'\0');
        if (!wire(false,reason.data(),size)) return false;
        return fail(text(reason) ?: CubeText(@"Remote file error.",@"远程文件出错。"));
    }

    bool add(Entry item) {
        nameBytes+=item.name.size();
        if (nameBytes>2097152 || items.size()>=32768 || item.bytes>INT64_MAX-total)
            return fail(CubeText(@"Too many files or paths are too long.",@"文件过多或路径过长。"));
        if (item.bytes>=0) total+=item.bytes;
        items.emplace_back(std::move(item));
        return true;
    }
    bool visit(const std::string& path,const std::string& name,int depth=1) {
        if (cancelled()) return false;
        if (depth>96) return fail(CubeText(@"Folder tree is too deep.",@"文件夹层级过深。"));
        struct stat s{};
        if (lstat(path.c_str(),&s)) return ioError(path);
        if (S_ISREG(s.st_mode)) return add({name,s.st_size,path,s.st_dev,s.st_ino});
        if (!S_ISDIR(s.st_mode)) return fail(CubeText(@"Symbolic links and special files cannot be transferred.",@"无法传输符号链接和特殊文件。"));
        if (!add({name,-1,path,0,0})) return false;
        int fd=open(path.c_str(),O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW|O_RDONLY);
        if (fd<0) return ioError(path);
        std::unique_ptr<DIR,decltype(&closedir)> dir(fdopendir(fd),closedir);
        if (!dir) { ioError(path); close(fd); return false; }
        for (;;) {
            errno=0;
            dirent* child=readdir(dir.get());
            if (!child) return !errno || ioError(path);
            if (!strcmp(child->d_name,".") || !strcmp(child->d_name,"..")) continue;
            if (!visit(path+"/"+child->d_name,name+"/"+child->d_name,depth+1)) return false;
        }
    }
    bool sendManifest() {
        NSMutableArray* rows=[NSMutableArray arrayWithCapacity:items.size()];
        for (const auto& item : items) {
            if (cancelled()) return false;
            NSString* name=text(item.name);
            if (!name) return fail(CubeText(@"A filename is not valid UTF-8.",@"文件名不是有效的 UTF-8 文本。"));
            [rows addObject:@[name,@(item.bytes)]];
        }
        NSData* data=[NSJSONSerialization dataWithJSONObject:rows options:0 error:nil];
        if (!data || data.length>maxManifest) return fail(CubeText(@"Transfer manifest is too large.",@"传输清单过大。"));
        uint32_t size=htonl(data.length);
        return wire(true,&size,sizeof size) && wire(true,const_cast<void*>(data.bytes),data.length) && status();
    }
    bool receiveManifest() {
        uint32_t size;
        if (!wire(false,&size,sizeof size)) return false;
        if (!size || ntohl(size)>maxManifest) return fail(CubeText(@"Invalid transfer manifest size.",@"传输清单大小无效。"));
        NSMutableData* data=[NSMutableData dataWithLength:ntohl(size)];
        if (!wire(false,data.mutableBytes,data.length)) return false;
        NSArray* rows=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![rows isKindOfClass:NSArray.class] || !rows.count || rows.count>32768)
            return fail(CubeText(@"Invalid transfer manifest.",@"传输清单无效。"));
        std::set<std::string> seen,folders;
        for (NSArray* row in rows) @autoreleasepool {
            if (cancelled()) return false;
            if (![row isKindOfClass:NSArray.class] || row.count!=2 || !pathOK(row[0],false) ||
                ![row[1] isKindOfClass:NSNumber.class] || !strchr("ilq",[row[1] objCType][0]))
                return fail(CubeText(@"Invalid remote filename or file size.",@"远程文件名或文件大小无效。"));
            int64_t length=[row[1] longLongValue];
            std::string name=[row[0] UTF8String];
            auto parent=name.rfind('/');
            if (length < -1 || !seen.insert(name).second ||
                (parent==name.npos ? !roots.contains(name) : !folders.contains(name.substr(0,parent))))
                return fail(CubeText(@"Unexpected file or missing parent directory.",@"存在未请求的文件或缺少上级目录。"));
            if (length==-1) folders.insert(name);
            if (!add({name,length,{},0,0})) return false;
        }
        for (auto& root : roots) if (!seen.contains(root)) return fail(CubeText(@"Missing requested source.",@"找不到请求的源文件或文件夹。"));
        return true;
    }

    bool contents(bool upload) {
        std::vector<char> storage(chunk);
        for (auto& item : items) @autoreleasepool {
            if (cancelled()) return false;
            current=text(item.name);
            if (item.bytes==-1) {
                if (!upload && mkdir(item.path.c_str(),0700)) return ioError(item.path);
                continue;
            }
            int mode=upload ? O_RDONLY|O_NONBLOCK : O_WRONLY|O_CREAT|O_EXCL;
            Descriptor file{open(item.path.c_str(),mode|O_CLOEXEC|O_NOFOLLOW,0600)};
            if (file.fd<0) return ioError(item.path);
            if (upload) {
                struct stat s{};
                if (fstat(file.fd,&s) || !S_ISREG(s.st_mode) || s.st_dev!=item.device ||
                    s.st_ino!=item.inode || s.st_size!=item.bytes)
                    return fail(CubeText(@"Source changed during transfer.",@"传输期间源文件已被修改。"));
            }
            int64_t left=item.bytes;
            while (left) {
                size_t count=std::min<int64_t>(chunk,left);
                char* p=storage.data();
                if (!upload && !wire(false,p,count)) return false;
                for (size_t used=0;used<count;) {
                    if (cancelled()) return false;
                    ssize_t n=upload ? read(file.fd,p+used,count-used) : write(file.fd,p+used,count-used);
                    if (n<0 && errno==EINTR) continue;
                    if (n<0) return ioError(item.path);
                    if (!n) return fail(CubeText(@"Source was truncated.",@"源文件已被截断。"));
                    used+=n;
                }
                if (upload && !wire(true,p,count)) return false;
                advance(count);
                left-=count;
            }
            if (close(std::exchange(file.fd,-1))) return ioError(item.path);
        }
        return true;
    }

    bool transfer(bool upload) {
        if (!status()) return false;
        if (upload) {
            char done[]="DONE";
            if (!sendManifest()) return false;
            update(total);
            if (!contents(true) || !commit() || !wire(true,done,4)) return false;
        } else {
            if (!receiveManifest()) return false;
            for (auto& item : items) item.path=std::string(stage.UTF8String)+"/"+item.name;
            update(total);
            if (!contents(false)) return false;
        }
        return status();
    }

    bool available(NSString* directory,NSString* rename) {
        struct stat s{};
        if (lstat(directory.UTF8String,&s) || !S_ISDIR(s.st_mode))
            return fail(CubeText(@"Choose a directory for this download.",@"请选择下载目标文件夹。"));
        for (const auto& name : roots) {
            if (cancelled()) return false;
            auto dest=std::string(directory.UTF8String)+"/"+(rename ? rename.UTF8String : name);
            if (!lstat(dest.c_str(),&s)) return fail([NSString stringWithFormat:CubeText(@"Already exists: %@",@"已存在同名项目 %@"),text(dest)]);
            if (errno!=ENOENT) return ioError(dest);
        }
        return true;
    }

    bool run(const cube::Launch& profile,bool upload,NSArray<NSString*>* sources,
             NSString* directory,NSString* rename) {
        if (!sources.count || sources.count>32768 || !pathOK(directory,true) ||
            (rename && (upload || sources.count!=1 || !safe(rename)))) return fail(CubeText(@"Invalid transfer destination.",@"传输目标无效。"));
        for (NSString* source in sources) {
            if (cancelled()) return false;
            if (!pathOK(source,true) || [source isEqual:@"/"] ||
                !roots.insert(source.lastPathComponent.UTF8String).second)
                return fail(CubeText(@"Invalid or duplicate transfer source.",@"传输来源无效或重复。"));
        }
        current=sources.firstObject.lastPathComponent;
        update(-1);
        if (upload) {
            for (NSString* source in sources)
                if (!visit(source.UTF8String,source.lastPathComponent.UTF8String)) return false;
        } else {
            if (!available(directory,rename)) return false;
            auto temp=std::string(directory.UTF8String)+"/.cube-transfer-XXXXXX";
            if (!mkdtemp(temp.data())) return ioError(temp);
            stage=text(temp);
        }
        if (cancelled() || !start(profile,cube::transferCommand(upload,sources,directory))) return false;
        bool ok=transfer(upload);
        // Closing stdin lets the remote undo its private stage on EOF. Allow
        // it to finish before stopping a client which has become unresponsive.
        [input.fileHandleForWriting closeAndReturnError:nil];
        [output.fileHandleForReading closeAndReturnError:nil];
        auto deadline=Clock::now()+std::chrono::seconds(ok ? 10 : 2);
        while (task.running && Clock::now()<deadline) usleep(10000);
        if (task.running) [task terminate];
        [task waitUntilExit];
        if (task.terminationStatus==127) problem=CubeText(@"File transfers require Python 3 on the SSH host.",@"传输文件需要在 SSH 主机上安装 Python 3。");
        if (!ok || task.terminationStatus) return fail(CubeText(@"SSH file transfer failed.",@"SSH 文件传输失败。"));
        if (!upload) {
            if (!available(directory,rename) || !commit()) return false;
            for (const auto& name : roots) {
                auto src=std::string(stage.UTF8String)+"/"+name;
                auto dest=std::string(directory.UTF8String)+"/"+(rename ? rename.UTF8String : name);
                if (renamex_np(src.c_str(),dest.c_str(),RENAME_EXCL)) return ioError(dest);
            }
        }
        update(total);
        return true;
    }
};
} // namespace

@implementation FileTransfer {
    cube::Launch _profile;
    std::atomic<Phase> _phase;
    BOOL _started;
}
- (instancetype)initWithProfile:(const cube::Launch&)profile {
    if ((self=[super init])) _profile=profile;
    return self;
}
- (void)cancel {
    Phase expected=Streaming;
    _phase.compare_exchange_strong(expected,Cancelled);
}
- (void)startUpload:(BOOL)upload sources:(NSArray<NSString*>*)sources
       destination:(NSString*)directory progress:(Progress)progress
        completion:(void (^)(NSError*))completion {
    if (_started) {
        dispatch_async(dispatch_get_main_queue(),^{ completion(error(CubeText(@"This transfer has already started.",@"此传输已开始。"))); });
        return;
    }
    _started=YES;
    sources=[sources copy];
    directory=[directory copy];
    NSString* rename=self.downloadName;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        @autoreleasepool {
            NSError* result=nil;
            {
                Transfer job(self->_phase,progress);
                if (!job.run(self->_profile,upload,sources,directory,rename)) {
                    result=job.cancelled() ? [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]
                                           : error(job.problem);
                }
            }
            dispatch_async(dispatch_get_main_queue(),^{
                (void)self;
                completion(result);
            });
        }
    });
}
@end
