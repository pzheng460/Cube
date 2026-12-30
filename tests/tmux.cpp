#include "cube/pty.hpp"
#include "cube/terminal.hpp"
#include "../app/Input.hpp"

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <climits>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mach-o/dyld.h>
#include <mutex>
#include <poll.h>
#include <spawn.h>
#include <string>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

extern char** environ;

namespace {
using namespace std::chrono_literals;
const char* tmux;
char folder[] = "/private/tmp/cube-tmux-XXXXXX";
std::string socketPath, fixture;
constexpr std::string_view paste = "\033[200~中文\001ok\033[201~";

[[noreturn]] void fail(const char* message) {
    std::fprintf(stderr, "tmux integration failed: %s\n", message);
    std::exit(1);
}

// Never run a command against the default socket or load any user settings.
void cleanup() {
    char* args[] = {const_cast<char*>(tmux), const_cast<char*>("-S"), socketPath.data(),
                    const_cast<char*>("-f"), const_cast<char*>("/dev/null"),
                    const_cast<char*>("kill-server"), nullptr};
    pid_t pid;
    if (access(socketPath.c_str(), F_OK) == 0) {
        int status = -1;
        if (posix_spawn(&pid, tmux, nullptr, nullptr, args, environ) == 0)
            while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
        if (status != 0) {
            std::fprintf(stderr, "Could not stop private tmux server at %s\n", socketPath.c_str());
            std::_Exit(1);
        }
    }
    unlink(fixture.c_str());
    unlink(socketPath.c_str());
    if (rmdir(folder)) { perror("temporary tmux directory"); std::_Exit(1); }
}

// The same binary acts as a raw-mode TUI in each pane. Its responses prove
// where tmux delivered each key independently of local echo or shell startup.
int pane() {
    termios mode{};
    if (tcgetattr(0, &mode)) return 2;
    cfmakeraw(&mode);
    if (tcsetattr(0, TCSANOW, &mode)) return 3;
    const char* id = std::getenv("TMUX_PANE");
    if (!id) return 4;
    dprintf(1, "\033[?2004h\033[38;2;12;132;54m%s READY\033[0m\r\n", id);
    std::string pending;
    winsize previous{};
    while (true) {
        winsize ws{};
        if (ioctl(0, TIOCGWINSZ, &ws)) return 5;
        if (ws.ws_col != previous.ws_col || ws.ws_row != previous.ws_row) {
            dprintf(1, "%s SIZE %ux%u\r\n", id, ws.ws_col, ws.ws_row);
            previous = ws;
        }
        pollfd input{0, POLLIN, 0};
        int ready = poll(&input, 1, 50);
        if (ready == 0 || (ready < 0 && errno == EINTR)) continue;
        char c;
        if (ready < 0 || read(0, &c, 1) != 1) break;
        if (c == '\033' || !pending.empty()) {
            pending.push_back(c);
            if (pending.ends_with("\033[201~")) {
                dprintf(1, "%s %s\r\n", id, pending == paste ? "PASTE 中文" : "BAD PASTE");
                pending.clear();
            }
        } else {
            dprintf(1, "%s KEY %d\r\n", id, int(c));
        }
    }
    return 0;
}

struct Client {
    cube::Terminal terminal{120, 32};
    cube::Pty pty;
    std::mutex mutex;
    std::condition_variable changed;
    int status = -1;
    int replies = 0;

    void start(const char* const* args) {
        status = -1;
        terminal.reply = [&](auto response) { send(response); ++replies; };
        if (!pty.start(terminal.screen.cols(), terminal.screen.rows(), [&](auto data) {
            std::lock_guard lock(mutex);
            terminal.feed(data);
            changed.notify_one();
        }, [&](int code) {
            std::lock_guard lock(mutex);
            status = code;
            changed.notify_one();
        }, args)) {
            perror("Pty::start");
            fail("start client");
        }
    }

    void send(std::string_view bytes) {
        if (!pty.write(bytes)) fail("PTY write");
    }

    std::u32string grid() {
        auto& s = terminal.screen;
        std::u32string out;
        for (int y = 0; y < s.rows(); ++y) {
            auto row = s.row(y);
            for (int x = 0; x < s.cols(); ++x) if (row.text[x]) out += row.text[x];
            out += U'\n';
        }
        return out;
    }

    void wait(const char* step, auto condition) {
        std::unique_lock lock(mutex);
        changed.wait_for(lock, 5s, [&] { return status != -1 || condition(grid()); });
        auto screen = grid();
        if (!condition(screen)) {
            std::fprintf(stderr, "status=%d alt=%d mouse=%d sgr=%d paste=%d\n", status,
                         terminal.screen.alternate(), terminal.mouse_mode,
                         terminal.mouse_sgr, terminal.bracketed_paste);
            for (auto c : screen) std::fputc(c < 128 ? int(c) : '?', stderr);
            fail(step);
        }
    }

    void expect(const char* step, std::u32string_view text) {
        wait(step, [&](const auto& screen) { return screen.contains(text); });
    }

    void detach() {
        send("\002d");
        wait("detach and restore primary", [&](const auto& screen) {
            return status == 0 && !terminal.screen.alternate() && !terminal.mouse_mode &&
                   !terminal.bracketed_paste && screen.contains(U"PRIMARY");
        });
        pty.stop();
    }
};
} // namespace

int main(int argc, char** argv) {
    cube::Pty::handleSpawn(argc, argv);
    if (argc == 2 && !std::strcmp(argv[1], "--pane")) return pane();
    tmux = argc == 2 ? argv[1] : "/opt/homebrew/bin/tmux";
    if (access(tmux, X_OK)) { std::fprintf(stderr, "tmux unavailable\n"); return 77; }
    if (!mkdtemp(folder)) fail("mkdtemp");
    socketPath = std::string(folder) + "/sock";
    fixture = std::string(folder) + "/fixture";
    std::atexit(cleanup);
    // Detect a sandbox without Unix-domain sockets before launching tmux.
    sockaddr_un probe{};
    probe.sun_family = AF_UNIX;
    std::strcpy(probe.sun_path,(std::string(folder)+"/probe").c_str());
    int fd = socket(AF_UNIX,SOCK_STREAM,0);
    if (fd<0 || bind(fd,reinterpret_cast<sockaddr*>(&probe),sizeof probe)) {
        const int code = errno;
        if (fd>=0) close(fd);
        if (code==EPERM || code==EACCES) {
            std::fprintf(stderr,"tmux test requires local Unix sockets\n");
            return 77;
        }
        fail("socket probe");
    }
    close(fd);
    unlink(probe.sun_path);
    char executable[PATH_MAX];
    uint32_t length = sizeof executable;
    if (_NSGetExecutablePath(executable, &length) || symlink(executable, fixture.c_str()))
        fail("private fixture");
    for (auto name : {"TMUX", "TMUX_PANE", "ENV", "BASH_ENV", "ZDOTDIR"}) unsetenv(name);
    setenv("HOME", folder, 1);
    setenv("SHELL", "/bin/sh", 1);
    setenv("LC_ALL", "en_US.UTF-8", 1);
    const std::string command = "exec " + fixture + " --pane";
    const char* create[] = {tmux, "-u", "-T", "RGB", "-S", socketPath.c_str(), "-f", "/dev/null",
        "new-session", "-s", "integration", "-c", folder, fixture.c_str(), "--pane",
        ";", "set-option", "-g", "default-command", command.c_str(),
        ";", "set-option", "-g", "mouse", "on",
        ";", "set-option", "-g", "assume-paste-time", "0",
        ";", "set-option", "-g", "status-right", "#{window_width}x#{window_height}", nullptr};
    const char* attach[] = {tmux, "-u", "-T", "RGB", "-S", socketPath.c_str(), "-f", "/dev/null",
                            "attach-session", "-t", "integration", nullptr};

    Client c;
    c.terminal.feed("PRIMARY\r\n");
    c.start(create);
    c.wait("initial alternate screen", [&](const auto& grid) {
        return c.terminal.screen.alternate() && c.terminal.mouse_sgr &&
               c.terminal.mouse_mode && c.terminal.bracketed_paste && grid.contains(U"%0 READY");
    });
    {
        std::lock_guard lock(c.mutex);
        auto& s = c.terminal.screen;
        if (s.style(s.row(0).styles[0]).fg != 0x0c8436) fail("RGB pane foreground");
    }
    c.send(paste);
    c.expect("bracketed paste", U"%0 PASTE 中文");
    c.send("\002%");
    c.wait("split", [](const auto& g) { return g.contains(U"%0 READY") && g.contains(U"%1 READY"); });
    c.send("\002o");
    c.send("\003");
    c.expect("switch pane and Ctrl-C", U"%0 KEY 3");
    c.send("\033[<0;95;3M\033[<0;95;3m");
    c.send("x");
    c.expect("SGR mouse pane selection", U"%1 KEY 120");
    c.send("\002z");
    c.wait("zoom", [](const auto& g) { return !g.contains(U"%0 READY") && g.contains(U"%1 READY"); });
    {
        std::lock_guard lock(c.mutex);
        c.terminal.screen.resize(140, 36);
        c.pty.resize(140, 36);
    }
    c.expect("resize window", U"140x35");
    c.expect("resize PTY", U"%1 SIZE 140x35");
    c.send("\002z");
    c.expect("unzoom", U"%0 PASTE 中文");
    c.detach();
    c.start(attach);
    c.wait("restore panes", [&](const auto& g) {
        return c.terminal.screen.alternate() && g.contains(U"%0 PASTE 中文") &&
               g.contains(U"%1 SIZE 140x35");
    });
    c.send("y");
    c.expect("reattached active pane", U"%1 KEY 121");

    // Start on the real divider and drag to column 79 of this 140x36 client.
    // Both child PTYs must see the resize, leaving one column for the divider.
    int divider = -1;
    cube::Modes mode{};
    c.wait("mouse tracking and split border", [&](const auto&) {
        const auto& s = c.terminal.screen;
        const auto* line = s.row(2).text;
        divider = int(std::find(line,line+s.cols(),U'│') - line);
        mode.mouse = c.terminal.mouse_mode;
        mode.sgr = c.terminal.mouse_sgr;
        return divider<s.cols() && mode.mouse>=1002 && mode.sgr;
    });
    cube::MouseGesture gesture;
    auto sendMouse = [&](int button, int x, bool up, unsigned mods) {
        if (!gesture.report(button,x,2,up,mods,mode,[&](auto bytes) { return c.pty.write(bytes); }))
            fail("SGR drag routing");
    };
    sendMouse(0,divider,false,0);
    sendMouse(32,78,false,cube::MouseGesture::Shift);
    sendMouse(0,78,true,cube::MouseGesture::Shift);
    c.wait("dragging the divider resizes both pane PTYs", [&](const auto& grid) {
        return c.terminal.screen.row(2).text[78]==U'│' &&
               grid.contains(U"%0 SIZE 78x35") && grid.contains(U"%1 SIZE 61x35");
    });
    c.detach();
    if (!c.replies) fail("no terminal replies");
    std::printf("tmux integration passed (%d terminal replies)\n", c.replies);
}
