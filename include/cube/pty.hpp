#pragma once

#include <functional>
#include <memory>
#include <string>
#include <string_view>
#include <sys/types.h>

namespace cube {

struct ShellHooks {
    std::string helper, socket;
};

struct SSHEnvironment {
    std::string agent, path;
};

// start(), stop() and destruction belong to the owner thread. Both callbacks
// run serially on the I/O thread. Read's view expires on return. Exit reports
// the shell exit code (128 + signal for signal deaths) after the last read.
class Pty {
public:
    using Read = std::function<void(std::string_view)>;
    using Exit = std::function<void(int)>;

    Pty();
    ~Pty();
    Pty(const Pty&) = delete;
    Pty& operator=(const Pty&) = delete;

    // Call at the start of main(), before AppKit. Returns immediately except
    // in the short-lived PTY child, where it attaches the controlling tty.
    static void handleSpawn(int argc, char** argv);

    // argv is null-terminated. With no argv, run an interactive login shell.
    // A nonempty directory changes only the child's initial working directory.
    // Hooks apply only to supported interactive login shells. An explicit
    // SSH environment unsets SSH_AUTH_SOCK if agent is empty and leaves PATH
    // unchanged if path is empty.
    // On failure, errno describes the problem.
    bool start(int cols, int rows, Read onData, Exit onExit,
               const char* const* argv = nullptr, const char* directory = nullptr,
               const ShellHooks* hooks = nullptr, const SSHEnvironment* sshEnv = nullptr);

    // Current directory of the local child, or empty if unavailable.
    std::string workingDirectory() const;
    bool foreground(pid_t pid) const;
    bool foregroundShell() const;
    // Local foreground process group leader's name, or empty if unavailable.
    // This is a snapshot for UI hints. No command arguments are inspected.
    std::string foregroundProgram() const;

    // Thread-safe, including from Read. Small writes to an idle PTY go
    // directly to its nonblocking master. Backpressure preserves FIFO order.
    // Returns false if the PTY is unavailable or the complete request cannot
    // fit in the 4 MiB queue. No part of a rejected write is sent.
    bool write(std::string_view bytes);
    void resize(int cols, int rows);

    // Owner thread. Begin shutdown of a group before waiting on any one
    // worker. Callback captures remain live until stop() has joined it.
    void requestStop();
    // Cancel, reap the child and join the I/O thread. Safe to call again.
    void stop();

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace cube
