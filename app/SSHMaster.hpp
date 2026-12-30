#pragma once

#include <cube/pty.hpp>
#include <atomic>
#include <mutex>
#include <string>
#include <sys/stat.h>

namespace cube {

// Give the transport and any ProxyJump/ProxyCommand children their own
// controlling terminal. Closing the first pane must never hang up a proxy.
class SSHMaster {
    std::mutex mutex_;
    std::string pending_;
    std::atomic<int> status_{-1};
    bool ready_ = false;
    Pty pty_; // Joins its worker before destroying the callback state.
public:
    bool start(int cols, int rows, const char* const* args, const char* cwd, const SSHEnvironment* env) {
        return pty_.start(cols,rows,[this](std::string_view data) {
            std::lock_guard lock(mutex_);
            if (ready_) return;
            pending_.append(data);
            constexpr size_t limit = 64*1024;
            if (pending_.size()>limit) pending_.erase(0,pending_.size()-limit);
        },[this](int code) { status_.store(code<0 ? 255 : code); },args,cwd,nullptr,env);
    }
    bool write(std::string_view bytes) { return pty_.write(bytes); }
    std::string takePrompt() {
        std::string text;
        std::lock_guard lock(mutex_);
        text.swap(pending_);
        return text;
    }
    int status() const { return status_.load(); }
    bool ready(const std::string& path) {
        struct stat st{};
        if (status()!=-1 || lstat(path.c_str(),&st) || !S_ISSOCK(st.st_mode)) return false;
        std::lock_guard lock(mutex_);
        ready_=true;
        return true;
    }
};

} // namespace cube
