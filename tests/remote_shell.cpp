#include "Launch.hpp"
#include "RemoteHistory.hpp"
#include "cube/pty.hpp"
#include "cube/terminal.hpp"

#include <chrono>
#include <cerrno>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <mutex>
#include <spawn.h>
#include <string>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

extern char** environ;

using namespace std::chrono_literals;
using cube::RemoteMode;
using cube::remoteShell;
using cube::remoteHistory;
using cube::historyText;
namespace {
constexpr std::string_view token = "0123456789abcdef0123456789abcdef";
const std::string marker = "\033]777;cube;" + std::string(token) + ";";
std::string home, tmux;
bool serverStarted = false;

void cleanup() {
    for (auto name : {"/mux","/cube"}) {
        auto socket = home+name;
        if (!serverStarted || access(socket.c_str(),F_OK)) continue;
        char* argv[] = {tmux.data(),const_cast<char*>("-S"),socket.data(),
                        const_cast<char*>("kill-server"),nullptr};
        pid_t pid;
        if (!posix_spawn(&pid,tmux.c_str(),nullptr,nullptr,argv,environ))
            while (waitpid(pid,nullptr,0)<0 && errno==EINTR) {}
    }
    std::error_code ignored;
    std::filesystem::remove_all(home,ignored);
}

[[noreturn]] void fail(const char* message, const std::string& bytes = {}) {
    std::fprintf(stderr,"remote shell test failed: %s\n%s\n",message,bytes.c_str());
    std::exit(1);
}

struct Client {
    std::mutex mutex;
    std::condition_variable cv;
    std::string output;
    int status = -1;
    cube::Terminal terminal{160,32,128};
    cube::Pty pty;

    Client(const std::string& command, bool enableTmux, const char* outer = "/bin/sh",
           const char* login = "/bin/sh") {
        if (command.empty()) fail("empty bootstrap command");
        const std::string path = "PATH=" + (enableTmux ? home : home+"/empty");
        const std::string root = "HOME=" + home;
        const std::string binary = "TEST_TMUX=" + tmux;
        const std::string tmp = "TMUX_TMPDIR=" + home;
        const std::string shell = std::string("SHELL=") + login;
        const char* args[] = {"/usr/bin/env","-i",root.c_str(),path.c_str(),binary.c_str(),tmp.c_str(),
            "HISTFILE=/dev/null","TERM=xterm-256color","LANG=en_US.UTF-8",shell.c_str(),
            outer,"-c",command.c_str(),nullptr};
        terminal.reply = [&](std::string_view data) { pty.write(data); };
        if (!pty.start(160,32,[&](auto bytes) {
            std::lock_guard lock(mutex);
            output.append(bytes);
            terminal.feed(bytes);
            cv.notify_one();
        },[&](int code) {
            std::lock_guard lock(mutex);
            status = code;
            cv.notify_one();
        },args,home.c_str())) fail("start PTY");
    }
    void send(std::string_view bytes) {
        if (!pty.write(bytes)) fail("PTY write");
    }
    std::string wait(std::string_view text) {
        std::unique_lock lock(mutex);
        cv.wait_for(lock,5s,[&] { return status>=0 || output.contains(text); });
        if (!output.contains(text)) fail(std::string(text).c_str(),output);
        return output;
    }
    std::string plainPid() {
        auto result = wait("\007");
        auto at = result.find(marker+"plain;");
        if (at==std::string::npos) fail("no plain shell marker",result);
        at += marker.size()+6;
        auto pid = result.substr(at,result.find('\007',at)-at);
        send("printf '\\nPID<%s>\\n' \"$$\"\r");
        wait("PID<"+pid+">");
        return pid;
    }
    void expectDir(const std::string& dir) {
        // A tmux redraw can insert cursor positioning and erase sequences
        // within this text, especially around double-width characters.
        cube::Terminal expected(160,1,0);
        expected.feed("DIR<"+dir+">");
        auto cells = std::u32string_view(expected.screen.row(0).text,expected.screen.x());
        send("printf '\\nDIR<%s>\\n' \"$PWD\"\r");
        checkGrid("login directory",[&](auto contains,const auto&) { return contains(cells); });
    }
    void checkGrid(const char* message, auto condition) {
        std::unique_lock lock(mutex);
        const auto& screen = terminal.screen;
        auto contains = [&](std::u32string_view text, bool history=false) {
            for (int y=history ? -screen.history() : 0; y<(history ? 0 : screen.rows()); ++y)
                if (std::u32string_view(screen.row(y).text,screen.cols()).contains(text)) return true;
            return false;
        };
        cv.wait_for(lock,4s,[&] { return status>=0 || condition(contains,screen); });
        if (!condition(contains,screen)) fail(message,output);
    }
    void finish(int expected=0) {
        std::unique_lock lock(mutex);
        cv.wait_for(lock,5s,[&] { return status>=0; });
        if (status != expected) fail("unexpected exit status",output);
    }
};

void validate() {
    constexpr auto name = "cube-0123456789abcdef";
    if (!remoteHistory(name,0).empty() || !remoteHistory(name,-1).empty() ||
        !remoteHistory("parent",20).empty() || !remoteHistory("cube-0123456789abcd;'",4).empty() ||
        remoteHistory(name,11000)!=remoteHistory(name,10000)) fail("unsafe history arguments");
    if (historyText("\033[38:2::19:101:219m红\033[0m\r\n\033]52;c;YQ==\a\033]777;cube;test\033\\"
                    "\033Ptmux;\033\033[31mBAD\033\\\033[?1049h\033[6n\033[2J\033[>2m\aOK\n\n") !=
        "\033[38:2::19:101:219m红\033[0m\r\nOK\r\n\r\n") fail("history control filtering");
    for (auto name : {"", "-opt", "x y", "a:b", "a.b", "x;ls", "a'b", "$x"})
        if (!remoteShell(RemoteMode::Auto,name,{},{},{},token).empty()) fail("unsafe session");
    if (!remoteShell(RemoteMode::Resume,"abc","a b",{},{},token).empty() ||
        !remoteShell(RemoteMode::Auto,"abc",{},"0",{},token).empty() ||
        !remoteShell(RemoteMode::Plain,"abc",{},"12;id",{},token).empty() ||
        !remoteShell(RemoteMode::Plain,"abc",{},{},"relative",token).empty() ||
        !remoteShell(RemoteMode::Plain,"abc",{},{},"/bad\n",token).empty() ||
        !remoteShell(RemoteMode::Plain,"abc",{},{},"/",token.substr(1)).empty() ||
        !remoteShell(RemoteMode::Plain,"abc",{},{},"/","0123456789abcdef0123456789abcdeF").empty())
        fail("unsafe bootstrap parameters");
}
} // namespace

int main(int argc, char** argv) {
    cube::Pty::handleSpawn(argc,argv);
    validate();
    char dir[] = "/private/tmp/cube-remote-XXXXXX";
    if (!mkdtemp(dir)) fail("temporary HOME");
    home = dir;
    tmux = argc>1 ? argv[1] : "/opt/homebrew/bin/tmux";
    std::atexit(cleanup);
    const auto special = home + "/中文 space ' #() #(printf BAD) #{pane_id} $(printf BAD) !";
    std::filesystem::create_directory(special);
    std::filesystem::create_directory(home+"/empty");
    auto command = [&](RemoteMode mode, std::string_view session, std::string_view parent = {},
                       std::string_view pid = {}, std::string_view cwd = {}) {
        return remoteShell(mode,session,parent,pid,cwd,token);
    };
    for (auto outer : {"/bin/sh","/bin/zsh","/bin/bash","/bin/csh","/opt/homebrew/bin/fish"}) {
        if (access(outer,X_OK)) continue;
        auto cmd = command(RemoteMode::Auto,"first",{},{},special);
        if (cmd.contains("printf BAD")) fail("raw path in SSH command");
        Client c(cmd,false,outer);
        c.wait("without session recovery");
        c.plainPid();
        c.expectDir(special);
        c.send("exit\r");
        c.finish();
    }
    {
        Client c(command(RemoteMode::Tmux,"required"),false);
        c.wait("tmux");
        c.finish(73);
    }
    {
        Client c(command(RemoteMode::Plain,"plain",{},"2147483647"),false);
        c.wait("could not inherit");
        c.expectDir(home);
        c.send("exit\r");
        c.finish();
    }
    if (access(tmux.c_str(),X_OK)) return 77;
    sockaddr_un address{};
    address.sun_family = AF_UNIX;
    std::snprintf(address.sun_path,sizeof address.sun_path,"%s/probe",dir);
    int fd = socket(AF_UNIX,SOCK_STREAM,0);
    if (fd<0 || bind(fd,reinterpret_cast<sockaddr*>(&address),sizeof address)<0) {
        if (errno==EACCES || errno==EPERM) return 77;
        fail("temporary socket");
    }
    close(fd);
    // Only this executable is on PATH. It cannot reach a default server
    // or a user's configuration, even if the test is launched inside tmux.
    auto wrapper = home+"/tmux";
    auto* file = std::fopen(wrapper.c_str(),"w");
    if (!file) fail("wrapper");
    std::fputs(R"SH(#!/bin/sh
socket="$HOME/mux"
if [ "$1" = -L ]; then
    [ "$2" = cube ] && [ "$3" = -f ] && [ "$4" = /dev/null ] || exit 88
    shift 4
    socket="$HOME/cube"
fi
exec "$TEST_TMUX" -S "$socket" -f /dev/null "$@"
)SH",file);
    if (std::fclose(file) || chmod(wrapper.c_str(),0700)) fail("wrapper permissions");
    {
        Client c(command(RemoteMode::Plain,"plain"),true,"/bin/zsh","/bin/zsh");
        auto pid = c.plainPid();
        c.expectDir(home);
        c.send("cd *space*\r");
        c.expectDir(special);
        Client sibling(command(RemoteMode::Plain,"second",{},pid,home),true);
        sibling.plainPid();
        sibling.expectDir(special);
        sibling.send("exit\r");
        sibling.finish();
        c.send("exit\r");
        c.finish();
    }
    serverStarted = true;
    Client parent(command(RemoteMode::Tmux,"parent"),true);
    parent.wait(marker+"tmux\007");
    parent.expectDir(home);
    parent.send("cd *space*\r");
    parent.expectDir(special);
    const std::string generated="cube-0123456789abcdef";
    {
        Client c(command(RemoteMode::Auto,generated,"parent"),true);
        c.wait(marker+"tmux\007");
        c.expectDir(special);
        if (access((home+"/cube").c_str(),F_OK)) fail("managed tmux needs its own socket");
        {
            Client limit("exec tmux -L cube -f /dev/null -u display-message -p -t '="+
                         generated+":' '#{history_limit}'",true);
            limit.finish();
            if (!limit.output.starts_with("10000\r\n")) fail("managed history size",limit.output);
            Client empty(remoteHistory(generated,10000),true);
            empty.finish();
            if (!empty.output.empty()) fail("empty history duplicated first row",empty.output);
        }
        c.send("[ -z \"$TMUX$TMUX_PANE\" ] && [ \"$TERM_PROGRAM\" != tmux ] && "
               "shopt -q login_shell && printf 'LOGIN%s\\n' OK; /bin/stty size\r");
        c.wait("LOGINOK");
        c.checkGrid("full height shell on primary screen",[&](auto contains,const auto& screen) {
            return !screen.alternate() && contains(U"32 160") &&
                   c.terminal.focus_events && !c.terminal.mouse_mode;
        });
        c.send("printf '\\033[38;2;19;101;219mCUBE%s\\033[0m\\n' RGB\r");
        c.checkGrid("truecolor",[](auto,const auto& screen) {
            for (int y=0;y<screen.rows();++y) {
                auto line=screen.row(y);
                auto x=std::u32string_view(line.text,screen.cols()).find(U"CUBERGB");
                if (x!=std::u32string_view::npos) return screen.style(line.styles[x]).fg==0x1365db;
            }
            return false;
        });
        c.send("\"$HOME/tmux\" -u has-session -t '=parent' && printf 'NORMAL%s\\n' TMUX\r");
        c.wait("NORMALTMUX");
        for (auto shell : {"/bin/zsh","/bin/bash"}) {
            Client tab(command(RemoteMode::Auto,"cube-abcdef0123456789",generated,{},home),true,shell,shell);
            tab.wait(marker+"tmux\007");
            tab.expectDir(special);
            if (std::string_view(shell)=="/bin/zsh")
                tab.send("[[ -o login && -n $ZSH_VERSION ]] && printf 'ZSH%s\\n' READY\r");
            else
                tab.send("shopt -q login_shell && printf 'BASH%s\\n' READY\r");
            tab.wait(std::string_view(shell)=="/bin/zsh" ? "ZSHREADY" : "BASHREADY");
            tab.send("exit\r");
            tab.finish();
        }
        c.send("printf 'READY%s\\n' RAW; IFS= read -r key; "
               "[ \"$key\" = \"$(printf '\\002')\" ] && printf 'GOT%s\\n' CTRLB\r");
        c.wait("READYRAW");
        c.send("\002\r");
        c.wait("GOTCTRLB");
        // Synchronize a painted row before the burst. tmux may later emit a
        // single scroll and redraw, omitting intermediate lines on the wire.
        c.send("printf 'NATIVE%s\\n' READY\r");
        c.checkGrid("row before burst",[](auto contains,const auto&) {
            return contains(U"NATIVEREADY");
        });
        c.send("i=0; while [ \"$i\" -lt 60 ]; do printf 'line<%d>\\n' \"$i\"; i=$((i+1)); done; "
               "printf 'END%s\\n' BURST\r");
        c.checkGrid("native scrollback",[](auto contains,const auto& screen) {
            return !screen.alternate() && contains(U"NATIVEREADY",true) &&
                contains(U"line<59>") && contains(U"ENDBURST");
        });
        {
            Client cap(remoteHistory(generated,10000),true);
            cap.finish();
            if (!cap.output.ends_with('\n')) fail("capture lacks trailing LF",cap.output);
            cube::Terminal history(160,1,128);
            history.feed(historyText(cap.output));
            int next=0;
            bool rgb=false;
            auto inspect = [&](const auto& screen, int from, int to) {
                for (int y=from; y<to; ++y) {
                    const auto row = screen.row(y);
                    auto text = std::u32string_view(row.text,screen.cols());
                    if (text.starts_with(U"CUBERGB")) rgb=screen.style(row.styles[0]).fg==0x1365db;
                    if (!text.starts_with(U"line<")) continue;
                    auto label = "line<"+std::to_string(next++)+">";
                    if (!text.starts_with(std::u32string(label.begin(),label.end())))
                        fail(("expected "+label+" in sequence").c_str(),cap.output);
                }
            };
            inspect(history.screen,-history.screen.history(),0);
            if (!rgb || next==0 || next>=60) fail("styled history before viewport",cap.output);
            {
                std::lock_guard lock(c.mutex);
                inspect(c.terminal.screen,0,c.terminal.screen.rows());
                if (next!=60) fail("incomplete history plus viewport",c.output);
            }
            Client tail(remoteHistory(generated,3),true,"/bin/zsh");
            tail.finish();
            if (std::count(tail.output.begin(),tail.output.end(),'\n')!=3)
                fail("capture requested row count",tail.output);
        }
        if (!access("/usr/bin/vim",X_OK)) {
            c.send("/usr/bin/vim -Nu NONE -i NONE -n -c 'call setline(1,\"CUBE_\" . \"EDITOR\")'; "
                   "printf 'VIM%s\\n' DONE\r");
            c.checkGrid("Vim entered",[](auto contains,const auto&) { return contains(U"CUBE_EDITOR"); });
            c.send("\033:q!\r");
            c.checkGrid("Vim restored the shell",[](auto contains,const auto& screen) {
                return !screen.alternate() && !contains(U"CUBE_EDITOR") &&
                    contains(U"line<59>") && contains(U"VIMDONE");
            });
        }
        c.pty.stop();
    }
    // The Advanced dialog supplies this as a session name. Its generated
    // bootstrap must reopen the private session and never replace a lost one.
    cube::Launch advanced;
    advanced.host="fixture.invalid";
    advanced.session=generated;
    if (!advanced.build()) fail("advanced reopen");
    {
        Client c(advanced.command.back(),true);
        c.wait("\033]777;cube;"+advanced.token+";tmux\007");
        c.expectDir(special);
        c.send("exit\r");
        c.finish();
    }
    {
        Client lost(advanced.command.back(),true);
        lost.finish(73);
        if (lost.output.contains(advanced.token) || !lost.output.contains("no longer exists"))
            fail("advanced recreated a lost private session",lost.output);
    }
    parent.checkGrid("named session keeps default alternate screen",
        [](auto,const auto& screen) { return screen.alternate(); });
    {
        Client c(command(RemoteMode::Tmux,"fallback","par",{},home),true);
        c.wait(marker+"tmux\007");
        c.expectDir(home);
        c.send("exit\r");
        c.finish();
    }
    {
        Client c(command(RemoteMode::Tmux,"child","parent",{},home),true);
        c.wait(marker+"tmux\007");
        c.expectDir(special);
        // Drop the client PTY itself. A timed prefix sequence can race
        // tmux's input negotiation and does not simulate a lost transport.
        c.pty.stop();
    }
    {
        Client c(command(RemoteMode::Resume,"chi"),true);
        c.finish(73);
        if (c.output.contains(marker) || !c.output.contains("chi")) fail("inexact resume",c.output);
    }
    {
        Client c(command(RemoteMode::Resume,"child"),true);
        c.wait(marker+"tmux\007");
        c.expectDir(special);
        Client mirror(command(RemoteMode::Resume,"child"),true);
        mirror.wait(marker+"tmux\007");
        mirror.send("printf '\\nSTILL%s\\n' HERE\r");
        c.wait("STILLHERE");
        mirror.wait("STILLHERE");
        mirror.pty.stop();
        c.send("printf '\\nSURVIVED%s\\n' DROP\r");
        c.wait("SURVIVEDDROP");
        c.send("exit\r");
        c.finish();
    }
    parent.send("exit\r");
    parent.finish();
    serverStarted = false;
    std::puts("remote login, exact resume and independent tmux directories passed");
}
