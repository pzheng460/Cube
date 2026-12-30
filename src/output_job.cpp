#include "cube/output_job.hpp"

#include <atomic>
#include <cerrno>
#include <chrono>
#include <csignal>
#include <crt_externs.h>
#include <fcntl.h>
#include <pthread.h>
#include <spawn.h>
#include <sys/event.h>
#include <sys/wait.h>
#include <unistd.h>
#include <utility>
#include <vector>

namespace cube {
namespace {

int spawn(pid_t& pid, int output, const char* const* argv, const char* directory,
          const SSHEnvironment* ssh) {
    const bool changeDir = directory && *directory;
    const bool changePath = ssh && !ssh->path.empty();
    std::vector<char*> env;
    for (char** p = *_NSGetEnviron(); *p; ++p) {
        std::string_view entry(*p);
        if ((ssh && entry.starts_with("SSH_AUTH_SOCK=")) ||
            (changePath && entry.starts_with("PATH=")) ||
            (changeDir && (entry.starts_with("PWD=") || entry.starts_with("OLDPWD="))) ||
            entry.starts_with("CUBE_SSH_SOCKET=") || entry.starts_with("CUBE_SSH_HELPER=") ||
            entry.starts_with("CUBE_SHELL_DIR=")) continue;
        env.push_back(*p);
    }
    std::string agent, path;
    if (ssh && !ssh->agent.empty()) {
        agent = "SSH_AUTH_SOCK=" + ssh->agent;
        env.push_back(agent.data());
    }
    if (changePath) {
        path = "PATH=" + ssh->path;
        env.push_back(path.data());
    }
    env.push_back(nullptr);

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
    err = posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT |
                                         POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK);
    if (!err) err = posix_spawnattr_setsigdefault(&attr, &defaults);
    if (!err) err = posix_spawnattr_setsigmask(&attr, &mask);
    if (!err) err = posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO);
    if (!err) err = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    if (!err) err = posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    if (!err && changeDir) {
#if __MAC_OS_X_VERSION_MIN_REQUIRED >= 260000
        err = posix_spawn_file_actions_addchdir(&actions, directory);
#else
        err = posix_spawn_file_actions_addchdir_np(&actions, directory);
#endif
    }
    auto args = const_cast<char**>(argv);
    if (!err && changePath && !std::string_view(argv[0]).contains('/')) {
        // posix_spawnp searches the parent's PATH. Honor a shell-specific
        // override without changing any process-global environment.
        std::string_view paths = ssh->path;
        for (;;) {
            const auto end = paths.find(':');
            std::string file(paths.substr(0, end));
            if (!file.empty()) file += '/';
            file += argv[0];
            err = posix_spawn(&pid, file.c_str(), &actions, &attr, args, env.data());
            if (end == paths.npos || (err != ENOENT && err != ENOTDIR)) break;
            paths.remove_prefix(end + 1);
        }
    } else if (!err) err = posix_spawnp(&pid, argv[0], &actions, &attr, args, env.data());
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);
    return err;
}

} // namespace

struct OutputJob::Impl {
    int queue = -1, fd = -1;
    pid_t child = -1;
    bool exited = false;
    std::atomic<bool> cancelled{false};
    pthread_t worker = nullptr;
    std::function<void(std::string)> complete;

    bool change(short filter, uintptr_t id, unsigned short flags, unsigned fflags = 0) {
        struct kevent event;
        EV_SET(&event, id, filter, flags, fflags, 0, nullptr);
        int rc;
        do { rc = kevent(queue, &event, 1, nullptr, 0, nullptr); } while (rc < 0 && errno == EINTR);
        return rc == 0;
    }

    bool collect(std::string& output) {
        using namespace std::chrono;
        const auto deadline = steady_clock::now() + seconds(10);
        constexpr size_t limit = 16 * 1024 * 1024;
        char bytes[32768];
        // EOF can precede exit, and a grandchild can hold the pipe open
        // after exit. Neither condition alone permits a blocking waitpid.
        while (!cancelled && (!exited || fd >= 0)) {
            const auto left = duration_cast<nanoseconds>(deadline - steady_clock::now()).count();
            if (left <= 0) return false;
            timespec timeout{left / 1000000000, long(left % 1000000000)};
            struct kevent event;
            int rc = kevent(queue, nullptr, 0, &event, 1, &timeout);
            if (rc < 0 && errno == EINTR) continue;
            if (rc <= 0 || (event.flags & EV_ERROR)) return false;
            if (event.filter == EVFILT_PROC) exited = true;
            if (event.filter != EVFILT_READ) continue;
            auto n = read(fd, bytes, sizeof bytes);
            if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
            if (n < 0 || size_t(n) > limit - output.size()) return false;
            if (!n) close(std::exchange(fd, -1));
            else output.append(bytes, size_t(n));
        }
        return !cancelled;
    }

    bool reap(bool success) {
        // The worker owns the unreaped PID until this point. No delayed
        // cancellation signal can reach a recycled process group.
        if (!success) kill(-child, SIGKILL);
        int status;
        pid_t result;
        do { result = waitpid(child, &status, 0); } while (result < 0 && errno == EINTR);
        child = -1;
        return success && result > 0 && WIFEXITED(status) && WEXITSTATUS(status) == 0;
    }

    int start(const char* const* argv, const char* directory, const SSHEnvironment* env) {
        queue = kqueue();
        if (queue < 0 || fcntl(queue, F_SETFD, FD_CLOEXEC) < 0 ||
            !change(EVFILT_USER, 1, EV_ADD | EV_CLEAR)) return errno;
        int pipefd[2];
        if (pipe(pipefd)) return errno;
        fd = pipefd[0];
        pid_t pid;
        int err = 0;
        if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || fcntl(pipefd[1], F_SETFD, FD_CLOEXEC) < 0 ||
            fcntl(fd, F_SETFL, O_NONBLOCK) < 0 || !change(EVFILT_READ, fd, EV_ADD)) err = errno;
        else err = spawn(pid, pipefd[1], argv, directory, env);
        close(pipefd[1]);
        if (err) return err;
        child = pid;
        exited = !change(EVFILT_PROC, child, EV_ADD | EV_ONESHOT, NOTE_EXIT);
        if (exited && errno != ESRCH) return errno;
        pthread_t thread;
        err = pthread_create(&thread, nullptr, [](void* argument) -> void* {
            pthread_setname_np("Cube output job");
            auto& job = *static_cast<Impl*>(argument);
            std::string output;
            const bool ok = job.reap(job.collect(output));
            if (job.fd >= 0) close(std::exchange(job.fd, -1));
            if (!job.cancelled) job.complete(ok ? std::move(output) : std::string{});
            return nullptr;
        }, this);
        if (!err) worker = thread;
        return err;
    }

    ~Impl() {
        if (worker) {
            cancelled = true;
            change(EVFILT_USER, 1, 0, NOTE_TRIGGER);
            pthread_join(worker, nullptr);
        }
        if (child > 0) reap(false);
        if (fd >= 0) close(fd);
        if (queue >= 0) close(queue);
    }
};

OutputJob::OutputJob() = default;
OutputJob::~OutputJob() = default;

bool OutputJob::start(const char* const* argv, const char* directory, const SSHEnvironment* env,
                      std::function<void(std::string)> completion) {
    if (impl_) { errno = EALREADY; return false; }
    if (!argv || !argv[0] || !*argv[0] || !completion) { errno = EINVAL; return false; }
    impl_ = std::make_unique<Impl>();
    impl_->complete = std::move(completion);
    if (int err = impl_->start(argv, directory, env)) {
        impl_.reset();
        errno = err;
        return false;
    }
    return true;
}

void OutputJob::stop() { impl_.reset(); }

} // namespace cube
