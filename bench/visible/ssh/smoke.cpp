// No AppKit. Observe a real terminal's response at both ends of the SSH PTY.
#include <cube/pty.hpp>
#include <cube/terminal.hpp>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

namespace {
int child(bool mux) {
    winsize size{};
    termios term;
    if (ioctl(0,TIOCGWINSZ,&size) || size.ws_col!=108 || size.ws_row!=32 ||
        !isatty(1) || !isatty(2) || tcgetattr(0,&term)) return 3;
    if (std::getenv("SSH_AUTH_SOCK") || !std::getenv("HOME") ||
        !std::string_view(std::getenv("HOME")).starts_with("/private/tmp/cube-tcp.")) return 4;
    if (!std::getenv("TERM") || std::strcmp(std::getenv("TERM"),mux?"screen-256color":"xterm-256color"))
        return 5;
    cfmakeraw(&term);
    if (tcsetattr(0,TCSANOW,&term)) return 6;
    // tmux may start the pane before its first client has attached. Its
    // normal grid is replayed on attach, but a passthrough query is not.
    // Wait for the outer terminal to see this pane before sending the
    // single cursor-position probe. This helper is never used for timing.
    if (mux) {
        constexpr char ready[]="\033[HMUX-READY";
        char ack;
        if (write(1,ready,sizeof ready-1)!=sizeof ready-1 || read(0,&ack,1)!=1 || ack!='!') return 9;
    }
    // In tmux, explicitly request a response from the outer terminal.
    const char* probe=mux ? "\033Ptmux;\033\033[7;11H\033\033[6n\033\\" : "\033[7;11H\033[6n";
    if (write(1,probe,std::strlen(probe))<0) return 7;
    for (char c:std::string_view("\033[7;11R")) {
        char b;
        if (read(0,&b,1)!=1 || b!=c) return 8;
    }
    std::printf("\033[H\033[32mROUNDTRIP-OK\033[0m");
    std::fflush(stdout);
    usleep(130000);
    return mux ? 0 : 37;
}

bool check(const char* self,const char* loopback,bool mux,const char* interval) {
    char dir[]="/private/tmp/cube-loopback-check.XXXXXX";
    if (!mkdtemp(dir)) return false;
    std::string trace=std::string(dir)+"/trace";
    std::vector<const char*> args{loopback,"--trace",trace.c_str()};
    if (mux) args.push_back("--tmux");
    if (interval) args.insert(args.end(),{"--interval-ms",interval});
    args.insert(args.end(),{"--",self,"payload",mux?"tmux":"direct","space ' test",nullptr});
    cube::Terminal term(108,32);
    cube::Pty pty;
    std::atomic<int> status{-2};
    bool saw=false,answered=false,ready=false;
    std::string raw;
    term.reply=[&](std::string_view bytes) {
        if (bytes=="\033[7;11R") answered=true;
        pty.write(bytes);
    };
    if (!pty.start(108,32,[&](auto bytes) {
        raw+=bytes;
        term.feed(bytes);
        const auto row=term.screen.row(0);
        if (mux && !ready && std::u32string_view(row.text,9)==U"MUX-READY") {
            ready=true;
            pty.write("!");
        }
        if (std::u32string_view(row.text,12)==U"ROUNDTRIP-OK") saw=true;
    },[&](int code){status=code;},args.data())) { rmdir(dir); return false; }
    for (int i=0;i<1000 && status==-2;++i) usleep(10000);
    pty.stop();
    std::ifstream file(trace);
    std::string handshake,exit;
    std::getline(file,handshake);
    std::getline(file,exit);
    unlink(trace.c_str());
    rmdir(dir);
    if (interval && std::strcmp(interval,"5")) return handshake.empty() && !answered && status==2;
    std::printf("%s outer-CPR=%d marker=%d exit=%d\n",handshake.c_str(),answered,saw,int(status));
    if (saw && answered && status==(mux ? 0 : 37) && exit=="exit="+std::to_string(status.load()) &&
        handshake.ends_with(interval ? "interval_ms=5" : "interval_ms=default")) return true;
    for (unsigned char c:raw) std::fputc(c>=32 && c<127 ? c : '.',stderr);
    std::fputc('\n',stderr);
    return false;
}
}

int main(int argc,char** argv) {
    cube::Pty::handleSpawn(argc,argv);
    if (argc==4 && !std::strcmp(argv[1],"payload") && !std::strcmp(argv[3],"space ' test"))
        return child(!std::strcmp(argv[2],"tmux"));
    if (argc!=2 || argv[0][0]!='/' || argv[1][0]!='/') return 2;
    for (auto mux:{false,true})
        if (!check(argv[0],argv[1],mux,nullptr) || !check(argv[0],argv[1],mux,"5")) return 1;
    return check(argv[0],argv[1],false,"6") ? 0 : 1;
}
