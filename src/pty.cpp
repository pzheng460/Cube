#include "cube/pty.hpp"
#include "shell_hooks.hpp"

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <climits>
#include <csignal>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include <crt_externs.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <pwd.h>
#include <spawn.h>
#include <sys/event.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <util.h>

namespace cube {
namespace {

winsize dimensions(int cols, int rows) {
    winsize size{};
    size.ws_col = static_cast<unsigned short>(std::clamp(cols, 1, USHRT_MAX));
    size.ws_row = static_cast<unsigned short>(std::clamp(rows, 1, USHRT_MAX));
    return size;
}

std::string loginShell() {
    if (const char* shell = std::getenv("SHELL"); shell && *shell == '/') return shell;
    passwd account{}, *found = nullptr;
    char buffer[16384];
    if (!getpwuid_r(getuid(), &account, buffer, sizeof buffer, &found)
        && found && account.pw_shell && *account.pw_shell == '/') return account.pw_shell;
    return "/bin/zsh";
}

// Darwin does not reliably make the slave a controlling tty with SETSID
// alone. Re-exec ourselves to issue TIOCSCTTY in an isolated session, without
// a shell wrapper or any post-fork user code in the multithreaded GUI.
constexpr char spawnName[] = "cube-internal-pty-exec";
constexpr int errorFd = 3;

int spawnChild(pid_t& pid, int slave, const char* const* argv, const char* directory,
               ShellStartup& startup, const ShellHooks* hooks, const SSHEnvironment* sshEnv) {
    std::string shell, login;
    std::vector<std::string> overrides;
    const char* interactive[3]{};
    if (!argv) {
        shell = loginShell();
        login = "-" + shell.substr(shell.find_last_of('/') + 1);
        if (hooks) startup.prepare(login, *hooks, overrides);
        interactive[0] = login.c_str();
        interactive[1] = "-i";
        argv = interactive;
    }
    if (!argv[0] || !*argv[0]) return EINVAL;

    char executable[PATH_MAX];
    uint32_t length = sizeof executable;
    if (_NSGetExecutablePath(executable, &length)) return ENAMETOOLONG;
    std::vector<const char*> args{spawnName, shell.empty() ? argv[0] : shell.c_str()};
    while (*argv) args.push_back(*argv++);
    args.push_back(nullptr);

    std::vector<char*> env;
    bool haveLocale = false;
    const bool changeDirectory = directory && *directory;
    for (char** p = *_NSGetEnviron(); *p; ++p) {
        std::string_view entry(*p);
        if (entry.starts_with("CUBE_SSH_HELPER=") || entry.starts_with("CUBE_SSH_SOCKET=") ||
            entry.starts_with("CUBE_SHELL_DIR=")) continue;
        if (!overrides.empty() && entry.starts_with(login == "-bash" ? "HOME=" : "ZDOTDIR=")) continue;
        if (sshEnv && (entry.starts_with("SSH_AUTH_SOCK=") ||
                       (!sshEnv->path.empty() && entry.starts_with("PATH=")))) continue;
        // Let the shell initialize PWD from its own working directory.
        if (changeDirectory && (entry.starts_with("PWD=") || entry.starts_with("OLDPWD="))) continue;
        if (entry == "LANG=" || entry == "LC_ALL=" || entry == "LC_CTYPE=") continue;
        if (entry.starts_with("LANG=") || entry.starts_with("LC_ALL=") ||
            entry.starts_with("LC_CTYPE=")) haveLocale = true;
        // A new top-level session must not inherit a stale pane from a
        // parent terminal that happened to be running inside tmux.
        if (entry.starts_with("TMUX=") || entry.starts_with("TMUX_PANE=") ||
            entry.starts_with("TERM=") || entry.starts_with("COLORTERM=") ||
            entry.starts_with("TERM_PROGRAM=") || entry.starts_with("TERM_PROGRAM_VERSION=") ||
            entry.starts_with("COLUMNS=") || entry.starts_with("LINES=")) continue;
        env.push_back(*p);
    }
    if (sshEnv) {
        if (!sshEnv->agent.empty()) overrides.emplace_back("SSH_AUTH_SOCK=" + sshEnv->agent);
        if (!sshEnv->path.empty()) overrides.emplace_back("PATH=" + sshEnv->path);
    }
    for (auto& entry : overrides) env.push_back(entry.data());
    // Finder launches may have no locale. Preserve explicit choices such as
    // LANG=C and keep all overrides local to the child.
    char locale[] = "LANG=en_US.UTF-8";
    if (!haveLocale) env.push_back(locale);
    char term[] = "TERM=xterm-256color", color[] = "COLORTERM=truecolor", program[] = "TERM_PROGRAM=Cube";
    env.insert(env.end(), {term, color, program, nullptr});

    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    int err = posix_spawn_file_actions_init(&actions);
    if (err) return err;
    if ((err = posix_spawnattr_init(&attr))) {
        posix_spawn_file_actions_destroy(&actions);
        return err;
    }
    sigset_t defaults, mask;
    sigfillset(&defaults);
    sigemptyset(&mask);
    constexpr short flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT |
                            POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK;
    err = posix_spawnattr_setflags(&attr, flags);
    if (!err) err = posix_spawnattr_setsigdefault(&attr, &defaults);
    if (!err) err = posix_spawnattr_setsigmask(&attr, &mask);
    if (!err && changeDirectory) {
#if __MAC_OS_X_VERSION_MIN_REQUIRED >= 260000
        err = posix_spawn_file_actions_addchdir(&actions, directory);
#else
        err = posix_spawn_file_actions_addchdir_np(&actions, directory);
#endif
    }
    // The write end closes on successful exec. Report failures back to
    // start() instead of treating them as a silently closed shell.
    int errors[2] = {-1, -1};
    if (!err && pipe(errors) < 0) err = errno;
    for (int fd = 0; fd < 3 && !err; ++fd)
        err = posix_spawn_file_actions_adddup2(&actions, slave, fd);
    if (!err) err = posix_spawn_file_actions_adddup2(&actions, errors[1], errorFd);
    if (!err) err = posix_spawn(&pid, executable, &actions, &attr,
                                const_cast<char**>(args.data()), env.data());
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);
    if (errors[1] >= 0) close(errors[1]);
    if (!err) {
        int result;
        ssize_t n;
        do { n = read(errors[0], &result, sizeof result); } while (n < 0 && errno == EINTR);
        if (n != 0) err = n == sizeof result ? result : EIO;
    }
    if (errors[0] >= 0) close(errors[0]);
    return err;
}

int reap(pid_t pid, bool terminate) {
    int status;
    auto wait = [&](int options) {
        pid_t rc;
        do { rc = waitpid(pid, &status, options); } while (rc < 0 && errno == EINTR);
        return rc;
    };
    if (terminate) {
        // The master is already closed. Allow a shell to handle hangup and
        // save its history, but bound shutdown if a child ignores the signal.
        if (wait(WNOHANG) != 0) return -1;
        kill(pid, SIGHUP);
        for (int i = 0; i < 20; ++i) {
            if (wait(WNOHANG) != 0) return -1;
            usleep(5000);
        }
        kill(pid, SIGKILL);
    }
    if (wait(0) < 0) return -1;
    return WIFEXITED(status) ? WEXITSTATUS(status) :
           WIFSIGNALED(status) ? 128 + WTERMSIG(status) : -1;
}

} // namespace

void Pty::handleSpawn(int argc, char** argv) {
    if (argc < 3 || std::strcmp(argv[0], spawnName) != 0) return;
    if (fcntl(errorFd, F_SETFD, FD_CLOEXEC) == 0 && ioctl(0, TIOCSCTTY, 0) == 0)
        execvp(argv[1], argv + 2);
    const int err = errno;
    while (::write(errorFd, &err, sizeof err) < 0 && errno == EINTR) {}
    _exit(err == ENOENT ? 127 : 126);
}

struct Pty::Impl {
    int master = -1, queue = -1;
    pid_t pid = -1;
    pthread_t worker = nullptr;
    Read onData;
    Exit onExit;
    std::atomic<bool> stopping{false};
    ShellStartup startup;

    // Producers never wait for the child to read. EVFILT_USER wakes the
    // consumer only on an empty-to-nonempty transition or a pending resize.
    static constexpr size_t capacity = 4 * 1024 * 1024;
    std::unique_ptr<char[]> buffer = std::make_unique_for_overwrite<char[]>(capacity);
    std::mutex mutex;
    size_t head = 0, used = 0;
    winsize pendingSize{};
    bool active = false, childAlreadyExited = false;

    bool change(short filter, uintptr_t ident, unsigned short flags, unsigned fflags = 0) {
        struct kevent ev;
        EV_SET(&ev, ident, filter, flags, fflags, 0, nullptr);
        int rc;
        do { rc = kevent(queue, &ev, 1, nullptr, 0, nullptr); } while (rc < 0 && errno == EINTR);
        return rc == 0;
    }

    void wake() { change(EVFILT_USER, 1, 0, NOTE_TRIGGER); }

    bool flush(bool& watchingWrite) {
        std::lock_guard lock(mutex);
        if (pendingSize.ws_col) {
            while (ioctl(master, TIOCSWINSZ, &pendingSize) < 0 && errno == EINTR) {}
            pendingSize = {};
        }
        if (!used) return true;
        const size_t chunk = std::min({used, capacity - head, size_t{65536}});
        const auto n = ::write(master, buffer.get() + head, chunk);
        if (n > 0) {
            head = (head + n) % capacity;
            used -= n;
        } else if (n < 0 && errno != EAGAIN && errno != EINTR) {
            return false;
        }
        // Keep the level-triggered filter installed for the entire backlog.
        // Re-arming one-shot events for each partial paste costs an extra
        // kevent call per small kernel buffer. Never watch an idle master.
        if (watchingWrite != (used != 0)) {
            if (!change(EVFILT_WRITE, master, used ? EV_ADD : EV_DELETE)) return false;
            watchingWrite = used != 0;
        }
        return true;
    }

    // A Darwin PTY commonly delivers a 1 KiB read per wake. Dispatch a
    // short read immediately instead of issuing another syscall to obtain
    // EAGAIN. The level-triggered filter will report any remaining data.
    // On EOF or child exit, drain the tail before removing the filter.
    void drain(bool closing) {
        char bytes[16384];
        size_t budget = closing ? 262144 : sizeof bytes;
        while (!stopping && budget) {
            const auto n = read(master, bytes, std::min(budget, sizeof bytes));
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            if (onData) onData({bytes, static_cast<size_t>(n)});
            if (!closing) break;
            budget -= static_cast<size_t>(n);
        }
    }

    void run() {
        pthread_setname_np("Cube PTY");
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
        bool exited = childAlreadyExited, watchingWrite = false;
        if (exited) drain(true);
        while (!stopping && !exited) {
            struct kevent events[4];
            int count = kevent(queue, nullptr, 0, events, 4, nullptr);
            if (count < 0) {
                if (errno == EINTR) continue;
                break;
            }
            bool readable = false, writable = false, eof = false;
            for (int i = 0; i < count; ++i) {
                auto& event = events[i];
                if (event.filter == EVFILT_PROC) exited = true;
                if (event.filter == EVFILT_READ) {
                    readable = true;
                    eof = event.flags & EV_EOF;
                }
                if (event.filter == EVFILT_WRITE || event.filter == EVFILT_USER) writable = true;
            }
            if (readable || exited) drain(exited || eof);
            if (eof) change(EVFILT_READ, master, EV_DELETE);
            if (writable && !stopping && !exited && !flush(watchingWrite)) break;
        }
        {
            std::lock_guard lock(mutex);
            active = false;
        }
        close(master);
        master = -1;
        int status = reap(pid, !exited);
        pid = -1;
        startup.clear();
        if (!stopping && onExit) onExit(status);
    }
};

Pty::Pty() : impl_(std::make_unique<Impl>()) {}
Pty::~Pty() { stop(); }

bool Pty::start(int cols, int rows, Read onData, Exit onExit, const char* const* argv,
                const char* directory, const ShellHooks* hooks, const SSHEnvironment* sshEnv) {
    auto& io = *impl_;
    if (io.worker) { errno = EALREADY; return false; }
    int slave = -1;
    auto size = dimensions(cols, rows);
    if (openpty(&io.master, &slave, nullptr, nullptr, &size) < 0) return false;
    auto fail = [&](int error) {
        close(slave);
        close(std::exchange(io.master, -1));
        if (io.pid > 0) reap(std::exchange(io.pid, -1), true);
        if (io.queue >= 0) close(std::exchange(io.queue, -1));
        io.startup.clear();
        errno = error;
        return false;
    };
    // Canonical-mode programs should erase a UTF-8 scalar, not one byte.
    termios mode{};
    if (tcgetattr(slave, &mode) < 0) return fail(errno);
    mode.c_iflag |= IUTF8;
    mode.c_cc[VERASE] = 0x7f;
    if (tcsetattr(slave, TCSANOW, &mode) < 0) return fail(errno);
    io.queue = kqueue();
    if (io.queue < 0 || fcntl(io.master, F_SETFL, O_NONBLOCK) < 0 ||
        !io.change(EVFILT_USER, 1, EV_ADD | EV_CLEAR) ||
        !io.change(EVFILT_READ, io.master, EV_ADD)) return fail(errno);
    if (int err = spawnChild(io.pid, slave, argv, directory, io.startup, hooks, sshEnv)) return fail(err);
    // A fast command can exit before kevent attaches its process filter.
    io.childAlreadyExited = !io.change(EVFILT_PROC, io.pid, EV_ADD | EV_ONESHOT, NOTE_EXIT);
    if (io.childAlreadyExited && errno != ESRCH) return fail(errno);
    io.stopping = false;
    io.onData = std::move(onData);
    io.onExit = std::move(onExit);
    std::lock_guard lock(io.mutex);
    io.pendingSize = {};
    io.head = io.used = 0;
    pthread_t worker;
    int err = pthread_create(&worker, nullptr, [](void* arg) -> void* {
        static_cast<Impl*>(arg)->run();
        return nullptr;
    }, &io);
    if (err) return fail(err);
    io.worker = worker;
    io.active = true;
    close(slave);
    return true;
}

std::string Pty::workingDirectory() const {
    auto& io = *impl_;
    // The worker clears active under this lock before reaping the child.
    // Keep its PID pinned throughout the kernel lookup.
    std::lock_guard lock(io.mutex);
    if (!io.active || io.stopping) return {};
    proc_vnodepathinfo info{};
    if (proc_pidinfo(io.pid, PROC_PIDVNODEPATHINFO, 0, &info, sizeof info) != sizeof info) return {};
    const auto& path = info.pvi_cdir.vip_path;
    const size_t length = strnlen(path, sizeof path);
    if (path[0] != '/' || length == sizeof path) return {};
    return {path, length};
}

bool Pty::foreground(pid_t pid) const {
    auto& io = *impl_;
    std::lock_guard lock(io.mutex);
    if (!io.active || io.stopping || pid <= 0) return false;
    const pid_t group = tcgetpgrp(io.master);
    return group > 0 && getpgid(pid) == group && getsid(pid) == io.pid;
}

bool Pty::foregroundShell() const {
    auto& io = *impl_;
    std::lock_guard lock(io.mutex);
    return io.active && !io.stopping && tcgetpgrp(io.master) == io.pid;
}

std::string Pty::foregroundProgram() const {
    auto& io = *impl_;
    std::lock_guard lock(io.mutex);
    if (!io.active || io.stopping) return {};
    const pid_t leader = tcgetpgrp(io.master);
    if (leader <= 0 || getsid(leader) != io.pid || getpgid(leader) != leader) return {};
    char name[sizeof(proc_bsdinfo::pbi_name) + 1]{};
    const int length = proc_name(leader, name, sizeof name);
    // A foreground job may hand the tty back to the shell during the lookup.
    if (length <= 0 || length >= int(sizeof name) || tcgetpgrp(io.master) != leader) return {};
    return name;
}

bool Pty::write(std::string_view bytes) {
    auto& io = *impl_;
    std::lock_guard lock(io.mutex);
    if (!io.active || io.stopping || bytes.size() > io.capacity - io.used) return false;
    if (bytes.empty()) return true;
    // A key or terminal reply should not sit behind an in-flight parser
    // callback. The master is nonblocking. The same mutex protects direct
    // writes, queued writes, resize ordering and the transition to inactive
    // before close. Keep large pastes on the worker.
    if (!io.used && !io.pendingSize.ws_col && bytes.size() <= 4096) {
        const auto n = ::write(io.master, bytes.data(), bytes.size());
        if (n == static_cast<ssize_t>(bytes.size())) return true;
        if (n > 0) bytes.remove_prefix(static_cast<size_t>(n));
        else if (n < 0 && errno != EAGAIN && errno != EINTR) return false;
        // The capacity check above reserved space for the entire write.
        // Queue only the unaccepted suffix before releasing the mutex.
    }
    const auto tail = (io.head + io.used) % io.capacity;
    const size_t first = std::min(bytes.size(), io.capacity - tail);
    std::memcpy(io.buffer.get() + tail, bytes.data(), first);
    if (bytes.size() > first) std::memcpy(io.buffer.get(), bytes.data() + first, bytes.size() - first);
    if (!io.used) io.wake();
    io.used += bytes.size();
    return true;
}

void Pty::resize(int cols, int rows) {
    auto& io = *impl_;
    std::lock_guard lock(io.mutex);
    if (!io.active || io.stopping) return;
    if (!io.pendingSize.ws_col) io.wake();
    io.pendingSize = dimensions(cols, rows);
}

void Pty::requestStop() {
    auto& io = *impl_;
    if (io.worker && !io.stopping.exchange(true)) io.wake();
}

void Pty::stop() {
    auto& io = *impl_;
    if (!io.worker) return;
    requestStop();
    pthread_join(io.worker, nullptr);
    io.worker = nullptr;
    close(std::exchange(io.queue, -1));
    io.onData = {};
    io.onExit = {};
}

} // namespace cube
