#include <cube/output_job.hpp>
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <chrono>
#include <condition_variable>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <fcntl.h>
#include <filesystem>
#include <mutex>
#include <sys/wait.h>
#include <thread>
#include <unistd.h>

using namespace std::chrono_literals;
namespace {
using Clock = std::chrono::steady_clock;
constexpr size_t limit = 16 * 1024 * 1024;

int child(std::string_view mode) {
    if (mode == "inspect") {
        assert(getsid(0) == getpid() && getpgrp() == getpid());
        assert(open("/dev/tty", O_RDONLY | O_NOCTTY) < 0);
        assert(fcntl(100, F_GETFD) < 0 && errno == EBADF);
        char byte;
        assert(read(0, &byte, 1) == 0 && write(2, "ignored", 7) == 7);
        assert(!isatty(1) && !std::getenv("CUBE_SSH_SOCKET"));
        auto agent = std::getenv("SSH_AUTH_SOCK");
        dprintf(1, "%s|%s|%s", std::filesystem::current_path().c_str(),
                std::getenv("PATH"), agent ? agent : "unset");
        return 0;
    }
    if (mode == "limit" || mode == "overflow") {
        char data[16384]{};
        for (size_t i = 0; i < limit; i += sizeof data)
            if (write(1, data, sizeof data) != sizeof data) return 3;
        if (mode == "overflow") write(1, "!", 1);
        return 0;
    }
    assert(write(1, "partial", 7) == 7);
    if (mode == "failure") return 8;
    assert(mode == "cancel" || mode == "deadline");
    signal(SIGTERM, SIG_IGN);
    signal(SIGHUP, SIG_IGN);
    if (mode == "cancel") {
        close(1);
        int marker = open("ready", O_WRONLY | O_CREAT | O_EXCL, 0600);
        assert(marker >= 0);
        close(marker);
    }
    for (;;) pause();
}

struct Result {
    std::thread::id owner = std::this_thread::get_id();
    std::mutex mutex;
    std::condition_variable ready;
    bool done = false;
    std::string bytes;

    void finish(std::string value) {
        std::lock_guard lock(mutex);
        assert(std::this_thread::get_id() != owner && !done);
        done = true;
        bytes = std::move(value);
        ready.notify_one();
    }
    void wait() {
        std::unique_lock lock(mutex);
        assert(ready.wait_for(lock, 14s, [&] { return done; }));
    }
};
} // namespace

int main(int argc, char** argv) {
    if (argc == 2) return child(argv[1]);
    char root[] = "/private/tmp/cube output.XXXXXX";
    assert(mkdtemp(root));
    const auto executable = std::filesystem::canonical(argv[0]);
    const auto path = std::string(root) + "/fixture";
    assert(!symlink(executable.c_str(), path.c_str()));
    const int fd = open("/dev/null", O_RDONLY);
    assert(fd >= 0 && dup2(fd, 100) == 100);
    if (fd != 100) close(fd);
    assert(!setenv("SSH_AUTH_SOCK", "original", 1));
    assert(!setenv("PATH", "/bin:/usr/bin", 1));
    assert(!setenv("CUBE_SSH_SOCKET", "stale", 1));
    cube::OutputJob job;
    const char* invalid[] = {"/invalid/output-job-command", nullptr};
    assert(!job.start(invalid, nullptr, nullptr, [](auto) { std::abort(); }) && errno == ENOENT);
    auto run = [&](const char* mode, const cube::SSHEnvironment* env = nullptr) {
        Result result;
        const char* cmd[] = {env && !env->path.empty() ? "fixture" : executable.c_str(), mode, nullptr};
        assert(job.start(cmd, root, env, [&](auto data) { result.finish(std::move(data)); }));
        assert(!job.start(cmd, root, env, [](auto) {}) && errno == EALREADY);
        result.wait();
        job.stop();
        return std::move(result.bytes);
    };
    cube::SSHEnvironment env{"/fixture/agent socket", root};
    assert(run("inspect", &env) == std::string(root) + "|" + root + "|/fixture/agent socket");
    env = {};
    assert(run("inspect", &env) == std::string(root) + "|/bin:/usr/bin|unset");
    assert(run("inspect") == std::string(root) + "|/bin:/usr/bin|original");
    close(100);
    assert(run("limit") == std::string(limit, '\0'));
    assert(run("overflow").empty());
    assert(run("failure").empty());

    const char* blocked[] = {executable.c_str(), "cancel", nullptr};
    assert(job.start(blocked, root, nullptr, [](auto) { std::abort(); }));
    const auto marker = std::string(root) + "/ready";
    const auto bound = Clock::now() + 3s;
    while (access(marker.c_str(), F_OK) && Clock::now() < bound) usleep(1000);
    assert(!access(marker.c_str(), F_OK));
    auto started = Clock::now();
    job.stop();
    auto elapsed = Clock::now() - started;
    std::printf("OutputJob cancellation %.2f ms\n", std::chrono::duration<double, std::milli>(elapsed).count());
    assert(elapsed < 150ms);
    job.stop();
    started = Clock::now();
    assert(run("deadline").empty());
    assert(Clock::now() - started >= 10s && Clock::now() - started < 13s);
    int status;
    assert(waitpid(-1, &status, WNOHANG) < 0 && errno == ECHILD);
    std::filesystem::remove_all(root);
}
