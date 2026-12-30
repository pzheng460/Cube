#import "SSHBridge.h"
#include "ShellRequest.hpp"
#include "TypedSSH.hpp"
#include <fcntl.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

using namespace cube;
namespace {
std::string bundledHelper() {
    char executable[PATH_MAX], resolved[PATH_MAX];
    uint32_t size=sizeof executable;
    if (_NSGetExecutablePath(executable,&size) || !realpath(executable,resolved)) return {};
    std::string path=resolved;
    path.replace(path.rfind('/')+1,std::string::npos,"CubeSSH");
    return access(path.c_str(),X_OK)==0 ? path : "";
}

bool configure(int fd) {
    int flags=fcntl(fd,F_GETFL);
    int yes=1;
    return flags>=0 && fcntl(fd,F_SETFL,flags|O_NONBLOCK)==0 &&
        fcntl(fd,F_SETFD,FD_CLOEXEC)==0 && !setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof yes);
}

pid_t helperPID(int client, const std::string& helper) {
    uid_t uid;
    gid_t gid;
    pid_t pid=0;
    socklen_t len=sizeof pid;
    if (getpeereid(client,&uid,&gid) || uid!=geteuid() ||
        getsockopt(client,SOL_LOCAL,LOCAL_PEERPID,&pid,&len) || pid<=0) return 0;
    char path[PROC_PIDPATHINFO_MAXSIZE];
    struct stat actual{}, expected{};
    if (proc_pidpath(pid,path,sizeof path)<=0 || stat(path,&actual) || stat(helper.c_str(),&expected) ||
        actual.st_dev!=expected.st_dev || actual.st_ino!=expected.st_ino) return 0;
    return pid;
}

bool sendByte(int fd, uint8_t byte) {
    ssize_t n;
    do { n=write(fd,&byte,1); } while (n<0 && errno==EINTR);
    return n==1;
}

// A dispatch source must close the descriptor in its cancel handler so
// pending kernel events cannot target an unrelated reused descriptor.
dispatch_source_t watch(int fd, dispatch_block_t readBlock) {
    auto source=dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,fd,0,dispatch_get_main_queue());
    dispatch_source_set_event_handler(source,readBlock);
    dispatch_source_set_cancel_handler(source,^{ close(fd); });
    dispatch_activate(source);
    return source;
}
}

@implementation SSHBridge {
    ShellHooks _hooks;
    std::string _folder, _data;
    dispatch_source_t _listener, _reader;
    int _client;
    uint64_t _serial;
    bool _managed;
    BOOL (^_foreground)(pid_t);
    void (^_login)(const Launch&);
    void (^_interrupt)(void);
}

- (instancetype)initWithForeground:(BOOL (^)(pid_t))foreground
                              login:(void (^)(const Launch&))login
                          interrupt:(void (^)(void))interrupt {
    if (!(self=[super init])) return nil;
    _client=-1;
    _hooks.helper=bundledHelper();
    if (_hooks.helper.empty()) return nil;
    char folder[]="/tmp/cube-shell.XXXXXXXXXXXX";
    if (!mkdtemp(folder)) return nil;
    _folder=folder;
    _hooks.socket=_folder+"/login";
    sockaddr_un addr{};
    addr.sun_family=AF_UNIX;
    strlcpy(addr.sun_path,_hooks.socket.c_str(),sizeof addr.sun_path);
    int fd=socket(AF_UNIX,SOCK_STREAM,0);
    if (fd<0) return nil;
    if (!configure(fd) || bind(fd,reinterpret_cast<sockaddr*>(&addr),sizeof addr) || listen(fd,4)) {
        close(fd);
        return nil;
    }
    _foreground=[foreground copy];
    _login=[login copy];
    _interrupt=[interrupt copy];
    __weak SSHBridge* weakSelf=self;
    _listener=watch(fd,^{ [weakSelf acceptJob:fd]; });
    return self;
}

- (const ShellHooks*)hooks { return &_hooks; }

- (void)acceptJob:(int)fd {
    if (!_listener) return;
    int client=accept(fd,nullptr,nullptr);
    if (client<0) return;
    if (!configure(client)) { close(client); return; }
    pid_t pid=helperPID(client,_hooks.helper);
    if (_reader || !pid || !_foreground(pid)) {
        sendByte(client,ShellRequest::passthrough);
        close(client);
        return;
    }
    _client=client;
    uint64_t serial=++_serial;
    __weak SSHBridge* weakSelf=self;
    _reader=watch(client,^{ [weakSelf readJob:pid serial:serial]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC),dispatch_get_main_queue(), ^{
        SSHBridge* bridge=weakSelf;
        if (bridge && bridge->_serial==serial && !bridge->_managed) [bridge closeJob];
    });
}

- (void)readJob:(pid_t)pid serial:(uint64_t)serial {
    if (serial!=_serial || !_reader) return;
    char bytes[4096];
    ssize_t n=read(_client,bytes,sizeof bytes);
    if (n<0 && (errno==EAGAIN || errno==EINTR)) return;
    if (_managed || n<=0) {
        bool notify=_managed;
        [self closeJob];
        if (notify) _interrupt();
        return;
    }
    _data.append(bytes,size_t(n));
    if (_data.size()<sizeof(uint32_t)) return;
    auto expected=ShellRequest::length(_data);
    if (expected<=ShellRequest::limit && _data.size()<expected) return;
    ShellRequest request;
    Launch profile;
    if (!request.unpack(_data) || !_foreground(pid) ||
        !typedSSH(profile,request.args,request.cwd,request.agent,request.path)) {
        sendByte(_client,ShellRequest::passthrough);
        [self closeJob];
        return;
    }
    _data.clear();
    if (!sendByte(_client,ShellRequest::accepted)) { [self closeJob]; return; }
    _managed=true;
    _login(profile);
}

- (void)closeJob {
    if (!_reader) return;
    ++_serial;
    dispatch_source_cancel(_reader);
    _reader=nil;
    _client=-1;
    _managed=false;
    _data.clear();
}

- (void)finish:(int)status {
    if (!_managed) return;
    sendByte(_client,status>=0 && status<256 ? uint8_t(status) : 255);
    [self closeJob];
}

- (void)invalidate {
    [self closeJob];
    if (_listener) { dispatch_source_cancel(_listener); _listener=nil; }
    if (!_folder.empty()) {
        unlink(_hooks.socket.c_str());
        rmdir(_folder.c_str());
        _folder.clear();
    }
}

- (void)dealloc { [self invalidate]; }
@end
