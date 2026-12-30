#include "workspace_server.hpp"
#include "RemoteShell.hpp"
#include "RemoteHistory.hpp"
#include <cube/pty.hpp>
#include <libssh/callbacks.h>
#include <libssh/server.h>

#include <algorithm>
#include <array>
#include <cerrno>
#include <csignal>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <poll.h>
#include <spawn.h>
#include <string_view>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>
#include <vector>

namespace {

bool file(const std::string& path, std::string_view data, int mode = 0600) {
    std::ofstream out(path);
    out << data;
    out.close();
    return out.good() && chmod(path.c_str(), mode) == 0;
}

// Only the exact command produced by Cube for this fixture can run. In
// particular, reject shell requests and extra commands before or after it.
bool allowed(std::string_view command, WorkspaceServer& server) {
    constexpr std::string_view separator = "' cube '";
    auto i = command.rfind(separator);
    if (i == command.npos || !command.ends_with('\'')) return false;
    auto args = command.substr(i + separator.size());
    args.remove_suffix(1);
    std::array<std::string_view, 6> fields;
    for (auto& field : fields) {
        auto n = args.find("' '");
        field = args.substr(0, n);
        if (n == args.npos) break;
        args.remove_prefix(n + 3);
    }
    auto [mode, session, parent, pid, encoded, token] = fields;
    if (!session.starts_with("cube-") || session.size() != 21 || token.size() != 32 ||
        !pid.empty()) return false;
    const auto& home = server.home;
    for (auto kind : {cube::RemoteMode::Auto, cube::RemoteMode::Tmux, cube::RemoteMode::Resume}) {
        for (auto& directory : {std::string{}, home, home + "/with spaces", home + "/tab space"}) {
            if (command == cube::remoteShell(kind, session, parent, pid, directory, token)) {
                if (server.firstSession.empty()) server.firstSession = session;
                return true;
            }
        }
    }
    return false;
}

// A -T channel has two independent byte streams. A PTY would translate
// newlines, echo the upload and turn binary control bytes into signals.
// Pump both halves from poll() without blocking the AppKit/libssh thread.
struct Command {
    pid_t child = -1;
    int fd = -1;
    bool eof = false, sentEof = false;
    std::string input;

    ~Command() {
        if (fd >= 0) close(fd);
        if (child > 0) {
            kill(child, SIGKILL);
            while (waitpid(child, nullptr, 0) < 0 && errno == EINTR) {}
        }
    }

    bool start(const char* const* argv, const std::string& home) {
        int pair[2];
        if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) return false;
        fd = pair[0];
        int yes = 1;
        posix_spawn_file_actions_t actions;
        posix_spawnattr_t attrs;
        bool actionsReady = !posix_spawn_file_actions_init(&actions);
        bool attrsReady = !posix_spawnattr_init(&attrs);
        bool ok = actionsReady && attrsReady &&
            !setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes) &&
            !fcntl(fd, F_SETFL, O_NONBLOCK) &&
            !posix_spawnattr_setflags(&attrs, POSIX_SPAWN_CLOEXEC_DEFAULT) &&
            !posix_spawn_file_actions_addchdir_np(&actions, home.c_str()) &&
            !posix_spawn_file_actions_adddup2(&actions, pair[1], STDIN_FILENO) &&
            !posix_spawn_file_actions_adddup2(&actions, pair[1], STDOUT_FILENO) &&
            !posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) &&
            !posix_spawn(&child, argv[0], &actions, &attrs, const_cast<char**>(argv), nullptr);
        if (attrsReady) posix_spawnattr_destroy(&attrs);
        if (actionsReady) posix_spawn_file_actions_destroy(&actions);
        close(pair[1]);
        if (!ok) child = -1;
        return ok;
    }

    bool pump(std::string& output, int& code) {
        if (!input.empty()) {
            ssize_t n = write(fd, input.data(), input.size());
            if (n > 0) input.erase(0, n);
            if (n < 0 && errno != EINTR && errno != EAGAIN) return false;
        }
        if (eof && !sentEof && input.empty()) {
            shutdown(fd, SHUT_WR);
            sentEof = true;
        }
        char buf[32768];
        ssize_t n = read(fd, buf, sizeof buf);
        if (n < 0) return errno == EINTR || errno == EAGAIN;
        if (n > 0) {
            output.assign(buf, n);
            return true;
        }
        int status;
        auto result = waitpid(child, &status, WNOHANG);
        if (result < 0) {
            if (errno == ECHILD) child = -1;
            return errno == EINTR;
        }
        if (result > 0) {
            close(fd);
            fd = -1;
            child = -1;
            code = WIFEXITED(status) ? WEXITSTATUS(status) : 128;
        }
        return true;
    }
};

struct Channel {
    WorkspaceServer& server;
    ssh_channel handle;
    ssh_channel_callbacks_struct callbacks{};
    int cols = 0, rows = 0, status = -1;
    bool started = false, ready = false, closed = false, capture = false;
    std::mutex mutex;
    std::string pending, tail;
    cube::Pty pty;
    Command stream;

    Channel(WorkspaceServer& owner, ssh_session session)
        : server(owner), handle(ssh_channel_new(session)) {
        ssh_callbacks_init(&callbacks);
        callbacks.userdata = this;
        callbacks.channel_pty_request_function = [](ssh_session, ssh_channel, const char* term,
                                                    int w, int h, int, int, void* data) {
            auto& c = *static_cast<Channel*>(data);
            if (c.started || std::strcmp(term, "xterm-256color") || w < 1 || h < 1) return -1;
            c.cols = w;
            c.rows = h;
            return 0;
        };
        callbacks.channel_exec_request_function = [](ssh_session, ssh_channel, const char* command,
                                                      void* data) {
            return static_cast<Channel*>(data)->start(command) ? 0 : 1;
        };
        callbacks.channel_data_function = [](ssh_session, ssh_channel, void* bytes,
                                             uint32_t n, int, void* data) {
            auto& c = *static_cast<Channel*>(data);
            if (!c.started || c.closed) return 0;
            if (!c.cols) {
                c.stream.input.append(static_cast<const char*>(bytes), n);
                if (!c.capture) c.server.fileInputBytes += n;
                return int(n);
            }
            return c.pty.write({static_cast<const char*>(bytes), n}) ? int(n) : 0;
        };
        callbacks.channel_eof_function = [](ssh_session, ssh_channel, void* data) {
            static_cast<Channel*>(data)->stream.eof = true;
        };
        callbacks.channel_pty_window_change_function = [](ssh_session, ssh_channel,
                                                         int w, int h, int, int, void* data) {
            static_cast<Channel*>(data)->pty.resize(w, h);
            return 0;
        };
    }

    ~Channel() {
        pty.stop();
        if (handle) ssh_channel_free(handle);
    }

    bool start(const char* command) {
        if (started) return false;
        capture = !cols && !server.historyTarget.empty() &&
            cube::remoteHistory(server.historyTarget,10000)==command;
        bool fileRequest = !cols && !server.expectedFileCommand.empty() &&
            server.expectedFileCommand == command;
        if (!capture && !fileRequest && (!cols || !allowed(command, server))) {
            std::fprintf(stderr, "Rejected unexpected workspace command or missing PTY\n");
            return false;
        }
        if (fileRequest) server.expectedFileCommand.clear();
        auto home = "HOME=" + server.home;
        auto path = "PATH=" + server.home + "/bin:/usr/bin:/bin:/usr/sbin:/sbin";
        auto tmp = "TMUX_TMPDIR=" + server.home;
        auto env = "ENV=" + server.home + "/env";
        const char* argv[] = {"/usr/bin/env", "-i", "SHELL=/bin/sh", "TERM=xterm-256color",
            "LANG=en_US.UTF-8", home.c_str(), path.c_str(), tmp.c_str(), env.c_str(),
            "/bin/sh", "-c", command, nullptr};
        if (!cols) {
            started = stream.start(argv, server.home);
            return started;
        }
        started = pty.start(cols, rows, [this](std::string_view bytes) {
            std::lock_guard lock(mutex);
            pending += bytes;
        }, [this](int code) {
            std::lock_guard lock(mutex);
            status = code;
        }, argv, server.home.c_str());
        if (started) ++server.commands;
        return started;
    }

    bool flush() {
        if (!started || closed) return true;
        std::string output;
        int code = -1;
        if (cols) {
            std::lock_guard lock(mutex);
            output.swap(pending);
            code = status;
        } else {
            if (!stream.pump(output, code)) return false;
            if (!capture) server.fileOutputBytes += output.size();
        }
        for (size_t i = 0; i < output.size();) {
            int n = ssh_channel_write(handle, output.data() + i, output.size() - i);
            if (n <= 0) return false;
            i += n;
        }
        if (!ready && cols) {
            tail += output;
            if (tail.contains("CubeShell-")) {
                ready = true;
                ++server.ready;
            }
            if (tail.size() > 512) tail.erase(0, tail.size() - 512);
        }
        if (code == -1) return true;
        if (code != 0 || ssh_channel_request_send_exit_status(handle, code) != SSH_OK ||
            ssh_channel_send_eof(handle) != SSH_OK || ssh_channel_close(handle) != SSH_OK) {
            std::fprintf(stderr, "Workspace shell exit %d\n", code);
            return false;
        }
        closed = true;
        if (capture) ++server.captures;
        else if (!cols) ++server.fileRequests;
        else ++server.exits;
        return true;
    }
};

} // namespace

struct WorkspaceServer::State {
    WorkspaceServer& server;
    std::string root, tmux;
    int listener = -1;
    ssh_bind binding = ssh_bind_new();
    ssh_key identity = nullptr;
    ssh_session session = nullptr;
    ssh_event event = ssh_event_new();
    ssh_server_callbacks_struct callbacks{};
    bool verified = false, unexpectedChannel = false;
    std::vector<std::unique_ptr<Channel>> channels;

    explicit State(WorkspaceServer& owner) : server(owner) {}

    ~State() {
        if (listener >= 0) close(listener);
        disconnect();
        ssh_event_free(event);
        ssh_bind_free(binding);
        ssh_key_free(identity);
        if (root.empty()) return;
        // An early failure may leave a detached fixture shell. Never address
        // a tmux server without this run's explicit, private socket path.
        auto socket = server.home + "/mux";
        if (access(socket.c_str(), F_OK) == 0) {
            const char* argv[] = {tmux.c_str(), "-S", socket.c_str(), "-f", "/dev/null",
                                  "kill-server", nullptr};
            // The last shell may already have stopped tmux, leaving a stale socket.
            posix_spawn_file_actions_t actions;
            posix_spawn_file_actions_init(&actions);
            posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
            pid_t child;
            if (!posix_spawn(&child, tmux.c_str(), &actions, nullptr,
                             const_cast<char**>(argv), nullptr)) {
                while (waitpid(child, nullptr, 0) < 0 && errno == EINTR) {}
            }
            posix_spawn_file_actions_destroy(&actions);
        }
        std::error_code error;
        std::filesystem::remove_all(root, error);
        if (error) std::fprintf(stderr, "Workspace cleanup failed: %s\n", error.message().c_str());
    }

    bool keys() {
        ssh_key host = nullptr;
        int no = 0;
        if (!binding || !event ||
            ssh_bind_options_set(binding, SSH_BIND_OPTIONS_PROCESS_CONFIG, &no) != SSH_OK ||
            ssh_pki_generate(SSH_KEYTYPE_ED25519, 0, &host) != SSH_OK) return false;
        if (ssh_bind_options_set(binding, SSH_BIND_OPTIONS_IMPORT_KEY, host) != SSH_OK) {
            ssh_key_free(host);
            return false;
        }
        if (ssh_pki_generate(SSH_KEYTYPE_ED25519, 0, &identity) != SSH_OK ||
            ssh_pki_export_privkey_file_format(identity, nullptr, nullptr, nullptr,
                (root + "/id").c_str(), SSH_FILE_FORMAT_OPENSSH) != SSH_OK) return false;
        char* publicKey = nullptr;
        if (ssh_pki_export_pubkey_base64(host, &publicKey) != SSH_OK) return false;
        std::string known = std::string("fixture.invalid ssh-ed25519 ") + publicKey + "\n";
        ssh_string_free_char(publicKey);
        return file(root + "/known", known);
    }

    bool acceptClient() {
        int fd = accept(listener, nullptr, nullptr);
        if (fd < 0) return false;
        if (session) {
            std::fprintf(stderr, "Unexpected second SSH transport\n");
            close(fd);
            return false;
        }
        int yes = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes);
        session = ssh_new();
        server.firstSession.clear();
        if (!session) { close(fd); return false; }
        long timeout = 5;
        if (ssh_bind_accept_fd(binding, session, fd) != SSH_OK ||
            ssh_options_set(session, SSH_OPTIONS_TIMEOUT, &timeout) != SSH_OK) return false;
        ssh_callbacks_init(&callbacks);
        callbacks.userdata = this;
        callbacks.auth_pubkey_function = [](ssh_session, const char* user, ssh_key key,
                                            char state, void* data) -> int {
            auto& s = *static_cast<State*>(data);
            if (std::strcmp(user, "test") || ssh_key_cmp(key, s.identity, SSH_KEY_CMP_PUBLIC))
                return SSH_AUTH_DENIED;
            if (state == SSH_PUBLICKEY_STATE_NONE) return SSH_AUTH_SUCCESS;
            if (state != SSH_PUBLICKEY_STATE_VALID || s.verified) return SSH_AUTH_DENIED;
            s.verified = true;
            ++s.server.authenticated;
            return SSH_AUTH_SUCCESS;
        };
        callbacks.channel_open_request_session_function = [](ssh_session session, void* data) -> ssh_channel {
            auto& s = *static_cast<State*>(data);
            auto open = std::count_if(s.channels.begin(),s.channels.end(),
                [](auto& c) { return !c->closed; });
            auto max = 3 + !s.server.historyTarget.empty() + !s.server.expectedFileCommand.empty();
            if (!s.verified || open>=max) {
                s.unexpectedChannel = true;
                return nullptr;
            }
            auto& c = *s.channels.emplace_back(std::make_unique<Channel>(s.server, session));
            if (!c.handle || ssh_set_channel_callbacks(c.handle, &c.callbacks) != SSH_OK) return nullptr;
            return c.handle;
        };
        ssh_set_auth_methods(session, SSH_AUTH_METHOD_PUBLICKEY);
        return ssh_set_server_callbacks(session, &callbacks) == SSH_OK &&
               ssh_handle_key_exchange(session) == SSH_OK &&
               ssh_event_add_session(event, session) == SSH_OK;
    }

    void disconnect() {
        if (!session) return;
        // Lose the underlying connection before closing any channels. The
        // client must see a transport failure, not an ordinary shell exit.
        shutdown(ssh_get_fd(session), SHUT_RDWR);
        ssh_event_remove_session(event, session);
        for (auto& c : channels) c->pty.requestStop();
        channels.clear();
        ssh_free(session);
        session = nullptr;
        verified = false;
    }
};

WorkspaceServer::WorkspaceServer() : state_(std::make_unique<State>(*this)) {}
WorkspaceServer::~WorkspaceServer() = default;

int WorkspaceServer::prepare(const char* tmux) {
    auto& s = *state_;
    char path[] = "/private/tmp/cube-work.XXXXXX";
    if (!mkdtemp(path)) return 1;
    s.root = path;
    s.tmux = tmux;
    home = s.root + "/remote";
    config = s.root + "/config";
    sockaddr_un address{};
    address.sun_family = AF_UNIX;
    std::strcpy(address.sun_path, (s.root + "/server").c_str());
    s.listener = socket(AF_UNIX, SOCK_STREAM, 0);
    if (s.listener < 0 || bind(s.listener, reinterpret_cast<sockaddr*>(&address), sizeof address)
        || listen(s.listener, 4)) return errno == EPERM || errno == EACCES ? 77 : 1;
    if (!s.keys() || mkdir(home.c_str(), 0700) || mkdir((home + "/bin").c_str(), 0700) ||
        mkdir((home + "/with spaces").c_str(), 0700) || mkdir((home + "/tab space").c_str(), 0700) ||
        symlink(tmux, (home + "/bin/real-tmux").c_str()) ||
        // Exercise a prompt on the transport's controlling tty only at
        // first login. The final nc proxy must survive the first pane.
        !file(s.root + "/challenge", R"SH(#!/bin/sh
if [ ! -e "$HOME/answered" ]; then
  printf 'Cube test prompt\n' >/dev/tty
  touch "$HOME/remote/asked"
  IFS= read -r answer </dev/tty
  [ "$answer" = reply ] || exit 1
  touch "$HOME/answered"
fi
exec /usr/bin/nc -U "$1"
)SH", 0700) ||
        !file(config, "Host fixture\n ProxyCommand " + s.root + "/challenge " +
            std::string(address.sun_path) + "\nHost *\n ProxyCommand /usr/bin/false\n"
            " HostName fixture.invalid\n User test\n BatchMode yes\n IdentitiesOnly yes\n"
            " IdentityAgent none\n PreferredAuthentications publickey\n StrictHostKeyChecking yes\n"
            " UpdateHostKeys no\n GlobalKnownHostsFile /dev/null\n IdentityFile " + s.root + "/id\n"
            " UserKnownHostsFile " + s.root + "/known\n") ||
        !file(home + "/bin/tmux", R"SH(#!/bin/sh
# Route even the app's dedicated server to this test's private socket.
if [ "$1" = -L ] && [ "$2" = cube ] && [ "$3" = -f ] && [ "$4" = /dev/null ]; then shift 4; fi
exec "$HOME/bin/real-tmux" -f "$HOME/.tmux.conf" -S "$HOME/mux" "$@"
)SH", 0700) ||
        !file(home + "/.tmux.conf", R"TMUX(set -g default-shell /bin/sh
set -g default-command 'exec /bin/sh -i'
set -g set-titles on
set -g set-titles-string '#{pane_title}'
set -g status off
)TMUX") ||
        !file(home + "/env", R"SH(export PATH="$HOME/bin:/usr/bin:/bin:/usr/sbin:/sbin"
PS1='workspace$ '
printf '\033]2;CubeShell-%s\007' "$$"
)SH") ||
        !file(home + "/bin/cube-probe", R"SH(#!/bin/sh
set -eu
{
    printf '%s\n' "$2"
    pwd -P
    "$HOME/bin/tmux" list-panes -a -F '#{pane_pid} #{session_name}' |
        /usr/bin/awk -v pid="$2" '$1 == pid {print $2}'
} >"$HOME/$1.tmp"
mv "$HOME/$1.tmp" "$HOME/$1"
printf '\033]2;CubeShell-%s-%s\007' "$2" "$1"
)SH", 0700)) return 1;
    // The local proxy must never consult a user's shell startup files.
    setenv("HOME", s.root.c_str(), 1);
    setenv("SHELL", "/bin/sh", 1);
    for (const char* name : {"BASH_ENV", "ENV", "SSH_AUTH_SOCK", "SSH_ASKPASS", "TMUX", "TMUX_PANE"})
        unsetenv(name);
    return 0;
}

bool WorkspaceServer::poll() {
    auto& s = *state_;
    pollfd request{s.listener, POLLIN, 0};
    if (::poll(&request, 1, 0) > 0 && !s.acceptClient()) return false;
    if (s.unexpectedChannel) return false;
    if (!s.session) return true;
    if (ssh_event_dopoll(s.event, 0) == SSH_ERROR) {
        if (!s.channels.empty() && std::all_of(s.channels.begin(), s.channels.end(),
            [](auto& c) { return c->closed; })) {
            s.disconnect();
            return true;
        }
        std::fprintf(stderr, "SSH event failed: %s\n", ssh_get_error(s.session));
        return false;
    }
    for (auto& channel : s.channels)
        if (!channel->flush()) return false;
    return true;
}

void WorkspaceServer::drop() { state_->disconnect(); }
