// Raw, local PTY workload. No physical input events or shell startup files.
#include <array>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <string>
#include <string_view>
#include <sys/ioctl.h>
#include <termios.h>
#include <thread>
#include <time.h>
#include <unistd.h>

using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
constexpr unsigned blockBytes=32768, lineBytes=128;
constexpr unsigned blocksPerSecond=24*1024*1024/blockBytes;

static void send(std::string_view bytes) {
    while (!bytes.empty()) {
        auto n=write(1,bytes.data(),bytes.size());
        if (n<0 && errno==EINTR) continue;
        if (n<=0) _exit(11);
        bytes.remove_prefix(n);
    }
}

static void number(char* field, unsigned n) {
    for (int i=5;i>=0;--i) { field[i]='0'+n%10; n/=10; }
}

int main(int argc,char** argv) {
    termios term;
    if (argc!=2 || tcgetattr(0,&term)) return 1;
    cfmakeraw(&term);
    if (tcsetattr(0,TCSANOW,&term)) return 2;
    FILE* log=std::fopen(argv[1],"w");
    if (!log) return 3;
    auto stamp=[&](const char* kind,unsigned id=0) {
        std::fprintf(log,"%s,%u,%llu\n",kind,id,
                     (unsigned long long)clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
    };
    // Every line begins with a unique sequence number. Color escapes leave
    // room for the complete 128-byte record in the 108-column viewport.
    std::array<char,blockBytes> block;
    for (unsigned j=0;j<blockBytes;j+=lineBytes) {
        std::string line="000000 \x1b[32mINFO\x1b[0m \x1b[1;38;5;81mGET\x1b[0m /v1 "
                         "\x1b[38;2;120;220;170m200\x1b[0m id=";
        line.resize(lineBytes-2,'x');
        line+="\r\n";
        std::memcpy(block.data()+j,line.data(),line.size());
    }
    send({block.data(),24*lineBytes});
    send("\033[H900000");
    for (int i=1;i<=40;i++) {
        char c;
        if (read(0,&c,1)!=1 || c!='x') return 4;
        stamp("receive",i);
        char answer[]="\033[H900000";
        number(answer+3,900000+i);
        send(answer);
    }
    std::this_thread::sleep_for(400ms);
    winsize size{};
    if (ioctl(0,TIOCGWINSZ,&size) || size.ws_col<92 || !size.ws_row) return 5;
    std::fprintf(log,"grid,%d,%d\n",size.ws_col,size.ws_row);
    send("\033[2J\033[H");
    unsigned line=0;
    auto begin=Clock::now();
    stamp("start");
    for (unsigned i=1;i<=3*blocksPerSecond;++i) {
        for (unsigned j=0;j<blockBytes;j+=lineBytes) number(block.data()+j,++line);
        send({block.data(),block.size()});
        std::this_thread::sleep_until(begin+std::chrono::nanoseconds(1000000000ull*i/blocksPerSecond));
    }
    stamp("end",line);
    send("\033[6n");
    std::string expected="\033["+std::to_string(size.ws_row)+";1R";
    for (char c : expected) {
        char result;
        if (read(0,&result,1)!=1 || result!=c) return 6;
    }
    stamp("drained");
    std::this_thread::sleep_for(250ms);
    stamp("ok");
    std::fclose(log);
}
