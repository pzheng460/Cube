#pragma once

#include <memory>
#include <string>

// A single private OpenSSH transport with multiple independent PTY channels.
// poll() and all counters belong to the AppKit thread.
class WorkspaceServer {
public:
    WorkspaceServer();
    ~WorkspaceServer();

    int prepare(const char* tmux); // 0 ready, 77 sandbox denied the Unix socket
    bool poll();
    void drop();

    std::string home, config, firstSession, historyTarget;
    // One exact command for the current fixture paths, consumed on first use.
    std::string expectedFileCommand;
    int fileRequests = 0;
    std::size_t fileInputBytes = 0, fileOutputBytes = 0;
    int captures = 0;
    int authenticated = 0, commands = 0, ready = 0, exits = 0;

private:
    struct State;
    std::unique_ptr<State> state_;
};
