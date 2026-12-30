#include "ShellRequest.hpp"
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <limits.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

namespace {
using cube::ShellRequest;

int runSSH(char** argv) {
    char name[]="ssh";
    argv[0]=name;
    unsetenv("CUBE_SSH_HELPER");
    unsetenv("CUBE_SSH_SOCKET");
    execvp(name,argv);
    int code=errno==ENOENT ? 127 : 126;
    perror("ssh");
    return code;
}

bool receive(int fd, uint8_t& byte) {
    ssize_t n;
    do { n=read(fd,&byte,1); } while (n<0 && errno==EINTR);
    return n==1;
}

std::string variable(const char* name) {
    auto value=getenv(name);
    return value ? value : "";
}
}

// This foreground job keeps the original shell, its history and its exit
// status alive while Cube runs the managed OpenSSH PTY in the same pane.
int main(int argc, char** argv) {
    auto endpoint=variable("CUBE_SSH_SOCKET");
    sockaddr_un address{};
    char cwd[PATH_MAX];
    if (argc<2 || argc>129 || variable("CUBE_SSH_INTEGRATION")=="0" ||
        endpoint.empty() || endpoint.size()>=sizeof address.sun_path ||
        !isatty(0) || !isatty(1) || !isatty(2) ||
        tcgetpgrp(0)!=getpgrp() || !getcwd(cwd,sizeof cwd)) return runSSH(argv);
    ShellRequest request{cwd,variable("SSH_AUTH_SOCK"),variable("PATH"),{}};
    request.args.assign(argv+1,argv+argc);
    auto wire=request.pack();
    if (wire.empty()) return runSSH(argv);
    int fd=socket(AF_UNIX,SOCK_STREAM,0);
    if (fd<0) return runSSH(argv);
    address.sun_family=AF_UNIX;
    std::memcpy(address.sun_path,endpoint.c_str(),endpoint.size()+1);
    if (connect(fd,reinterpret_cast<sockaddr*>(&address),sizeof address)<0) {
        close(fd);
        return runSSH(argv);
    }
    int yes=1;
    setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof yes);
    for (size_t sent=0;sent<wire.size();) {
        ssize_t n=write(fd,wire.data()+sent,wire.size()-sent);
        if (n<0 && errno==EINTR) continue;
        if (n<=0) return 255;
        sent+=size_t(n);
    }
    // Only an explicit refusal permits fallback after sending the request.
    // An interrupted connection must never cause a second login.
    uint8_t result;
    if (!receive(fd,result)) return 255;
    if (result==ShellRequest::passthrough) {
        close(fd);
        return runSSH(argv);
    }
    if (result!=ShellRequest::accepted || !receive(fd,result)) return 255;
    return result;
}
