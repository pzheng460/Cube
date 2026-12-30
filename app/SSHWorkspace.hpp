#pragma once

#include <algorithm>
#include <charconv>
#include <cstdlib>
#include <memory>
#include <string>
#include <string_view>
#include <unistd.h>
#include <vector>

namespace cube {

inline std::string sshID() {
    unsigned char bytes[16];
    arc4random_buf(bytes,sizeof bytes);
    constexpr char digits[]="0123456789abcdef";
    std::string id;
    id.reserve(32);
    for (auto c : bytes) {
        id.push_back(digits[c>>4]);
        id.push_back(digits[c&15]);
    }
    return id;
}

class SSHMaster;

// Relative identities, config helpers and agent sockets are interpreted in
// the invoking shell's environment, not necessarily the GUI application's.
struct SSHContext {
    std::string directory, agent, path;
    std::vector<std::string> options;
    bool operator==(const SSHContext&) const = default;
};

// Owned on the UI thread. OpenSSH owns transport, host-key checks, user
// authentication and channels. Only views of this exact destination share
// the private control socket. Never take over an existing user master.
class SSHWorkspace {
    const std::string host_, port_, config_, folder_;
    const SSHContext context_;
    const void* opening_ = nullptr;
    SSHWorkspace(std::string host, std::string port, std::string config, const char* folder,
                 const SSHContext& context)
        : host_(std::move(host)), port_(std::move(port)), config_(std::move(config)),
          folder_(folder), context_(context), socket(folder_+"/mux") {}
public:
    const std::string socket;
    // Identify compatible drag sources without putting the control socket on the pasteboard.
    const std::string fileSource=sshID();
    std::shared_ptr<SSHMaster> master;
    SSHWorkspace(const SSHWorkspace&)=delete;
    ~SSHWorkspace() {
        master.reset();
        unlink(socket.c_str());
        rmdir(folder_.c_str());
    }
    static std::shared_ptr<SSHWorkspace> get(const std::string& host,
                                             const std::string& port,
                                             const std::string& config,
                                             const SSHContext& context = {}) {
        static std::vector<std::weak_ptr<SSHWorkspace>> pool;
        std::erase_if(pool,[](auto& item) { return item.expired(); });
        for (const auto& item:pool) {
            auto p=item.lock();
            if (p && p->host_==host && p->port_==port && p->config_==config &&
                p->context_==context) return p;
        }
        char folder[]="/tmp/cube-mux.XXXXXXXXXXXX";
        if (!mkdtemp(folder)) return {};
        auto p=std::shared_ptr<SSHWorkspace>(new SSHWorkspace(host,port,config,folder,context));
        pool.push_back(p);
        return p;
    }
    // One pane displays the login prompt. Others wait for its control socket.
    bool acquire(const void* owner) {
        if (opening_ && opening_!=owner) return false;
        opening_=owner;
        return true;
    }
    void release(const void* owner) {
        if (owner==opening_) opening_=nullptr;
    }
};

struct RetryPolicy {
    bool established=false;
    unsigned attempts=0;
    void connected() { established=true; attempts=0; }
    int next(int status) {
        constexpr int delays[]{1,2,4,8,16,30};
        if (!established || status!=255 || attempts==std::size(delays)) return 0;
        return delays[attempts++];
    }
};

// Bootstrap markers report capabilities only. They cannot change destination,
// credentials, the tmux session name, command or local working directory.
struct RemoteHandshake {
    std::string prefix, pid;
    bool tmux=false, received=false;
    explicit RemoteHandshake(const std::string& token) : prefix("cube;"+token+";") {}
    bool accept(std::string_view value) {
        if (received || !value.starts_with(prefix)) return false;
        value.remove_prefix(prefix.size());
        if (value=="tmux") tmux=true;
        else {
            if (!value.starts_with("plain;")) return false;
            value.remove_prefix(6);
            int n=0;
            auto [end,err]=std::from_chars(value.data(),value.data()+value.size(),n);
            if (err!=std::errc{} || end!=value.data()+value.size() || n<1) return false;
            pid=std::to_string(n);
        }
        received=true;
        return true;
    }
};

// OSC 7 is untrusted. Only a remote shell may use this path, and only as
// data. Never interpret it as a local path, authority or shell command.
inline std::string oscDirectory(std::string_view uri) {
    if (!uri.starts_with("file://") || uri.find_first_of("?#")!=uri.npos) return {};
    uri.remove_prefix(7);
    auto slash=uri.find('/');
    if (slash==uri.npos) return {};
    uri.remove_prefix(slash);
    std::string path;
    for (size_t i=0;i<uri.size();++i) {
        unsigned c=static_cast<unsigned char>(uri[i]);
        if (c=='%') {
            if (i+2>=uri.size()) return {};
            auto first=uri.data()+i+1;
            auto [end,err]=std::from_chars(first,first+2,c,16);
            if (err!=std::errc{} || end!=first+2) return {};
            i+=2;
        }
        if (c<32 || c==127) return {};
        path.push_back(char(c));
    }
    return path;
}
} // namespace cube
