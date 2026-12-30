#include "cube/pty.hpp"

#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <chrono>
#include <climits>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <sys/event.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

using namespace std::chrono_literals;

namespace {

struct Output {
    std::mutex mutex;
    std::condition_variable ready;
    std::string bytes;
    int status = -1;
    bool exited = false;

    void append(std::string_view data) {
        std::lock_guard lock(mutex);
        bytes.append(data);
        ready.notify_all();
    }
    void finish(int code) {
        std::lock_guard lock(mutex);
        assert(!exited);
        exited = true;
        status = code;
        ready.notify_all();
    }
    void wait(std::string_view needle = {}) {
        std::unique_lock lock(mutex);
        const bool complete = ready.wait_for(lock, 8s, [&] {
            return exited || (!needle.empty() && bytes.contains(needle));
        });
        if (!complete || (!needle.empty() && !bytes.contains(needle))) {
            std::fprintf(stderr, "PTY status %d after %zu bytes: %.128s\n",
                         status, bytes.size(), bytes.c_str());
            std::abort();
        }
    }
    void start(cube::Pty& pty, const char* const* argv, const char* directory = nullptr) {
        if (!pty.start(101, 31, [&](auto data) { append(data); },
                       [&](int s) { finish(s); }, argv, directory)) {
            perror("Pty::start");
            std::abort();
        }
    }
};

// Run as a separate foreground job, exercising the actual controlling tty and
// kernel buffers. Raw mode allows arbitrary bytes, including NUL and Ctrl-C.
int rawChild() {
    if (tcgetpgrp(0) != getpgrp() || getpgrp() != getpid()) {
        std::fprintf(stderr, "foreground=%d pgrp=%d pid=%d sid=%d errno=%s\n",
                     tcgetpgrp(0), getpgrp(), getpid(), getsid(0), std::strerror(errno));
        return 10;
    }
    termios mode{};
    if (tcgetattr(0, &mode) != 0) return 11;
    cfmakeraw(&mode);
    if (tcsetattr(0, TCSANOW, &mode) != 0) return 12;
    if (write(1, "go", 2) != 2) return 13;
    size_t remaining = 5 * 1024 * 1024;
    char data[65536];
    while (remaining) {
        auto count = read(0, data, sizeof data);
        if (count <= 0) return 14;
        for (ssize_t n = 0; n < count;) {
            auto written = write(1, data + n, count - n);
            if (written <= 0) return 15;
            n += written;
        }
        remaining -= count;
    }
    return 0;
}

// Exit as soon as a single key arrives. The owner can independently observe
// NOTE_EXIT without reaping the child or waiting for a second PTY read.
int keyChild() {
    termios mode{};
    if (tcgetattr(0, &mode)) return 17;
    cfmakeraw(&mode);
    if (tcsetattr(0, TCSANOW, &mode)) return 18;
    dprintf(1, "%d\n", getpid());
    char key;
    return read(0, &key, 1) == 1 && key == 'K' ? 0 : 19;
}

void inputDuringReadTest(const char* executable) {
    Output result;
    cube::Pty pty;
    const char* command[] = {executable, "--key-child", nullptr};
    bool release = false;
    assert(pty.start(80, 24, [&](auto data) {
        std::unique_lock lock(result.mutex);
        result.bytes.append(data);
        if (!result.bytes.ends_with('\n')) return;
        result.ready.notify_all();
        // Simulate a busy parser. The I/O thread cannot drain queued writes
        // until the owner releases this callback.
        result.ready.wait(lock, [&] { return release; });
    }, [&](int status) { result.finish(status); }, command));
    result.wait("\n");
    const pid_t pid = std::atoi(result.bytes.c_str());
    assert(pid > 0);
    int queue = kqueue();
    assert(queue >= 0);
    struct kevent event;
    EV_SET(&event, pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, nullptr);
    assert(kevent(queue, &event, 1, nullptr, 0, nullptr) == 0);
    assert(pty.write("K"));
    timespec timeout{2, 0};
    int count = kevent(queue, nullptr, 0, &event, 1, &timeout);
    close(queue);
    {
        std::lock_guard lock(result.mutex);
        release = true;
        result.ready.notify_all();
    }
    result.wait();
    pty.stop();
    assert(count == 1 && (event.fflags & NOTE_EXIT));
    assert(result.status == 0);
}

void shellTest() {
    cube::Pty pty;
    Output result;
    const char* command[] = {"/bin/sh", "-c",
        "printf '%s %s ' \"$TERM\" \"$COLORTERM\"; stty size; "
        "printf 'READY\\n'; read -r x; printf '<%s> ' \"$x\"; stty size; exit 37", nullptr};
    result.start(pty, command);
    result.wait("READY");
    pty.resize(150, 42);
    assert(pty.write("hello world界\x7f\r"));
    result.wait();
    pty.stop();
    assert(result.status == 37);
    assert(result.bytes.contains("xterm-256color truecolor 31 101"));
    assert(result.bytes.contains("<hello world> 42 150"));
    assert(!pty.write("late"));
}

void foregroundProgramTest() {
    cube::Pty pty;
    Output result;
    assert(pty.foregroundProgram().empty());
    // Job control gives Vim its own foreground process group. Neither Bash
    // nor Vim should load a user configuration or write history or swap.
    const char* command[] = {"/usr/bin/env", "-i", "HOME=/var/empty", "TERM=xterm-256color",
        "PATH=/usr/bin:/bin", "HISTFILE=/dev/null", "/bin/bash", "--noprofile", "--norc", "-i", "-c",
        R"(/usr/bin/vim -Nu NONE -i NONE -n --noplugin -c 'echo "VIM_READY"' &&
           printf 'SHELL_RESUMED\n' && read -r line)", nullptr};
    result.start(pty, command);
    result.wait("VIM_READY");
    assert(!pty.foregroundShell() && pty.foregroundProgram() == "vim");
    assert(pty.write(":qa!\r"));
    result.wait("SHELL_RESUMED");
    assert(pty.foregroundShell() && pty.foregroundProgram() == "bash");
    assert(pty.write("done\r"));
    result.wait();
    assert(result.status == 0 && pty.foregroundProgram().empty());
    pty.stop();
    assert(pty.foregroundProgram().empty());
}

void splitDirectoryTest(const char* executable) {
    char before[PATH_MAX], after[PATH_MAX], shell[PATH_MAX];
    assert(getcwd(before, sizeof before));
    assert(realpath(executable, shell));
    char directory[] = "/private/tmp/cube split.XXXXXX";
    assert(mkdtemp(directory));

    // The active shell moved after launch. Ignore conflicting OSC 7 output.
    cube::Pty source, split;
    Output first, second;
    assert(source.workingDirectory().empty());
    const char* command[] = {"/bin/sh", "-c",
        "cd \"$1\" && printf '\\033]7;file://localhost/tmp\\007READY\\n' && read -r line",
        "fixture", directory, nullptr};
    first.start(source, command);
    first.wait("READY");
    const auto cwd = source.workingDirectory();
    assert(cwd == directory);

    const auto missing = cwd + "/missing";
    assert(!split.start(80, 24, {}, {}, command, missing.c_str()));
    assert(errno == ENOENT);
    // Use this test binary as the login shell to avoid loading user profiles.
    const char* previous = std::getenv("SHELL");
    const bool hadShell = previous != nullptr;
    const std::string saved = hadShell ? previous : "";
    assert(setenv("SHELL", shell, 1) == 0);
    second.start(split, nullptr, cwd.c_str());
    assert((hadShell ? setenv("SHELL", saved.c_str(), 1) : unsetenv("SHELL")) == 0);
    second.wait();
    split.stop();
    assert(second.status == 0 && second.bytes == cwd);
    assert(getcwd(after, sizeof after) && !std::strcmp(before, after));
    assert(source.write("done\r"));
    first.wait();
    assert(first.status == 0 && source.workingDirectory().empty());
    source.stop();
    assert(rmdir(directory) == 0);
}

void streamTest(const char* executable) {
    cube::Pty pty;
    Output result;
    const char* command[] = {executable, "--raw-child", nullptr};
    result.start(pty, command);
    result.wait("go");
    std::string payload(5 * 1024 * 1024, '\0');
    for (size_t i = 0; i < payload.size(); ++i) payload[i] = static_cast<char>((i * 31) % 256);
    assert(!pty.write(payload));
    const auto start = std::chrono::steady_clock::now();
    // Force a partial write, followed by a wrap at the end of the queue.
    const auto part = std::string_view(payload).substr(0, payload.size() / 2);
    // A small key following a queued paste must not bypass its tail. The
    // first 4 KiB are also large enough to hit partial nonblocking writes.
    assert(pty.write(part.substr(0, 4096)));
    assert(pty.write(part.substr(4096, part.size() - 4097)));
    assert(pty.write(part.substr(part.size() - 1)));
    {
        std::unique_lock lock(result.mutex);
        assert(result.ready.wait_for(lock, 8s, [&] { return result.bytes.size() >= 2 + part.size(); }));
    }
    assert(pty.write(std::string_view(payload).substr(part.size())));
    result.wait();
    pty.stop();
    const auto elapsed = std::chrono::duration<double>(std::chrono::steady_clock::now() - start);
    std::printf("5 MiB raw PTY round trip in %.3f s\n", elapsed.count());
    assert(result.status == 0);
    assert(std::string_view(result.bytes).substr(2) == payload);
}

void interruptTest(const char* executable) {
    cube::Pty pty;
    Output result;
    const char* command[] = {executable, "--wait-interrupt", nullptr};
    result.start(pty, command);
    result.wait("live");
    assert(pty.write("\003"));
    result.wait();
    pty.stop();
    assert(result.status == 128 + SIGINT);
}

void lifecycleTest(const char* executable) {
    cube::Pty pty;
    const char* missing[] = {"/invalid/cube-test-path", nullptr};
    assert(!pty.start(80, 24, {}, {}, missing));
    assert(errno == ENOENT);
    const char* quick[] = {"/bin/sh", "-c", "printf 'done'", nullptr};
    for (int i = 0; i < 20; ++i) {
        Output result;
        result.start(pty, quick);
        result.wait();
        pty.stop();
        assert(result.status == 0);
        assert(result.bytes == "done");
    }
    const char* longRunning[] = {executable, "--ignore-hangup", nullptr};
    Output result;
    result.start(pty, longRunning);
    result.wait("live");
    pty.requestStop();
    assert(!pty.write("x"));
    assert(pty.foregroundProgram().empty());
    pty.requestStop();
    pty.stop();
    pty.stop();
    assert(!result.exited);
    int status;
    assert(waitpid(-1, &status, WNOHANG) == -1 && errno == ECHILD);
}

} // namespace

int main(int argc, char** argv) {
    cube::Pty::handleSpawn(argc, argv);
    if (argc == 2 && argv[0][0] == '-' && !std::strcmp(argv[1], "-i")) {
        char cwd[PATH_MAX];
        assert(getcwd(cwd, sizeof cwd));
        const char* pwd = std::getenv("PWD");
        assert(!pwd || !std::strcmp(pwd, cwd));
        std::fputs(cwd, stdout);
        return 0;
    }
    if (argc == 2 && !std::strcmp(argv[1], "--key-child")) return keyChild();
    if (argc == 2 && !std::strcmp(argv[1], "--raw-child")) return rawChild();
    if (argc == 2 && (!std::strcmp(argv[1], "--wait-interrupt") ||
                      !std::strcmp(argv[1], "--ignore-hangup"))) {
        if (!std::strcmp(argv[1], "--ignore-hangup")) signal(SIGHUP, SIG_IGN);
        if (write(1, "live", 4) != 4) return 16;
        for (;;) pause();
    }
    inputDuringReadTest(argv[0]);
    shellTest();
    foregroundProgramTest();
    splitDirectoryTest(argv[0]);
    interruptTest(argv[0]);
    streamTest(argv[0]);
    lifecycleTest(argv[0]);
}
