// Isolated integration fixture. No listener on the network, user ssh configs,
// agents or persistent keys. Only the fixed script below runs on the far PTY.
#include <cube/pty.hpp>
#include <cube/terminal.hpp>
#include <libssh/callbacks.h>
#include <libssh/server.h>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <poll.h>
#include <string>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

using namespace std::chrono_literals;

namespace {

constexpr char script[] = R"SH(
set -e
stty -echo
printf '\033[H\033[2JREADY %s ' "$TERM"
stty size
IFS= read -r input
printf '\033[32mACK:%s\033[0m\n' "$input"
while [ "$(stty size)" != "39 151" ]; do sleep 0.02; done
printf 'RESIZED '
stty size
# Wait until the client inspected the primary screen before tmux replaces it.
IFS= read -r proceed
if [ -n "$1" ]; then
    "$1" -f /dev/null -S "$HOME/mux" new-session /bin/sh -c '
        stty -echo
        printf "NESTED\n"
        IFS= read -r input
        printf "REPLY:%s\n" "$input"
        IFS= read -r finish
    '
fi
printf 'FINISHED\n'
exit 37
)SH";

struct Endpoint {
    std::mutex mutex;
    std::string bytes;
    int status = -2;
    cube::Pty pty;

    bool start(int cols, int rows, const char* const* args) {
        return pty.start(cols, rows, [this](std::string_view s) {
            std::lock_guard lock(mutex);
            bytes += s;
        }, [this](int code) {
            std::lock_guard lock(mutex);
            status = code;
        }, args);
    }
    int take(std::string& output) {
        std::lock_guard lock(mutex);
        output.clear();
        output.swap(bytes);
        return status;
    }
};

struct Fixture {
    char directory[64] = "/private/tmp/ssh-test.XXXXXX";
    std::string clientKey, known, socketPath, tmux;
    int listener = -1;
    ssh_bind server = ssh_bind_new();
    ssh_key identity = nullptr;
    ssh_session session = ssh_new();
    ssh_event event = ssh_event_new();
    ssh_channel channel = nullptr;
    ssh_server_callbacks_struct serverCB{};
    ssh_channel_callbacks_struct channelCB{};
    bool authenticated = false, resized = false, socketDenied = false;
    std::string term;
    int cols = 0, rows = 0;
    Endpoint client, remote;
    cube::Terminal terminal{101, 31};

    ~Fixture() {
        client.pty.stop();
        remote.pty.stop();
        if (listener >= 0) close(listener);
        if (channel) ssh_channel_free(channel);
        ssh_event_free(event);
        ssh_free(session);
        ssh_bind_free(server);
        ssh_key_free(identity);
        if (!clientKey.empty()) {
            unlink(clientKey.c_str());
            unlink(known.c_str());
            unlink(socketPath.c_str());
            unlink((std::string(directory) + "/mux").c_str());
            rmdir(directory);
        }
    }

    bool prepare() {
        if (!mkdtemp(directory)) return false;
        clientKey = std::string(directory) + "/client";
        known = std::string(directory) + "/known_hosts";
        socketPath = std::string(directory) + "/server";
        for (const char* path : {"/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"})
            if (!access(path, X_OK)) { tmux = path; break; }
        ssh_key host = nullptr;
        int no = 0;
        if (ssh_bind_options_set(server, SSH_BIND_OPTIONS_PROCESS_CONFIG, &no) != SSH_OK ||
            ssh_pki_generate(SSH_KEYTYPE_ED25519, 0, &host) != SSH_OK ||
            ssh_bind_options_set(server, SSH_BIND_OPTIONS_IMPORT_KEY, host) != SSH_OK ||
            ssh_pki_generate(SSH_KEYTYPE_ED25519, 0, &identity) != SSH_OK ||
            ssh_pki_export_privkey_file_format(identity, nullptr, nullptr, nullptr,
                clientKey.c_str(), SSH_FILE_FORMAT_OPENSSH) != SSH_OK) return false;
        char* base64 = nullptr;
        if (ssh_pki_export_pubkey_base64(host, &base64) != SSH_OK) return false;
        auto* file = std::fopen(known.c_str(), "w");
        if (!file) return false;
        std::fprintf(file, "fixture.invalid ssh-ed25519 %s\n", base64);
        ssh_string_free_char(base64);
        std::fclose(file);

        sockaddr_un address{};
        address.sun_family = AF_UNIX;
        std::strcpy(address.sun_path, socketPath.c_str());
        listener = socket(AF_UNIX, SOCK_STREAM, 0);
        if (listener < 0 || bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof address)
            || listen(listener, 1)) {
            socketDenied = errno == EPERM || errno == EACCES;
            return false;
        }
        const std::string proxy = "ProxyCommand=/usr/bin/nc -U " + socketPath;
        const std::string hosts = "UserKnownHostsFile=" + known;
        // Preserve the TERM supplied by Pty, while isolating the SSH process
        // from any user shell configuration, authentication agents and hooks.
        const char* args[] = {"/bin/sh", "-c",
            R"(exec /usr/bin/env -i SHELL=/bin/sh PATH=/bin:/usr/bin TERM="$TERM" LANG=en_US.UTF-8 /usr/bin/ssh "$@")",
            "fixture-ssh", "-tt", "-F", "/dev/null",
            "-oBatchMode=yes", "-oIdentitiesOnly=yes", "-oIdentityAgent=none", "-i", clientKey.c_str(),
            "-oStrictHostKeyChecking=yes", "-oGlobalKnownHostsFile=/dev/null", "-oUpdateHostKeys=no",
            "-o", hosts.c_str(), "-o", proxy.c_str(), "test@fixture.invalid", nullptr};
        if (!client.start(101, 31, args)) return false;
        pollfd request{listener, POLLIN, 0};
        if (poll(&request, 1, 5000) < 1) return false;
        int connection = accept(listener, nullptr, nullptr);
        close(listener);
        listener = -1;
        return connection >= 0 && ssh_bind_accept_fd(server, session, connection) == SSH_OK;
    }

    bool startServer() {
        ssh_callbacks_init(&channelCB);
        channelCB.userdata = this;
        channelCB.channel_pty_request_function = [](ssh_session, ssh_channel, const char* type,
                                                     int w, int h, int, int, void* data) {
            auto& s = *static_cast<Fixture*>(data);
            s.term = type;
            s.cols = w;
            s.rows = h;
            return s.term == "xterm-256color" && w == 101 && h == 31 ? 0 : -1;
        };
        channelCB.channel_shell_request_function = [](ssh_session, ssh_channel, void* data) {
            auto& s = *static_cast<Fixture*>(data);
            if (s.term.empty()) return 1;
            const std::string home = std::string("HOME=") + s.directory;
            const std::string termEnv = "TERM=" + s.term;
            const char* args[] = {"/usr/bin/env", "-i", "PATH=/bin:/usr/bin", "SHELL=/bin/sh",
                "LANG=en_US.UTF-8", home.c_str(), termEnv.c_str(), "/bin/sh", "-c",
                script, "fixture", s.tmux.c_str(), nullptr};
            return s.remote.start(s.cols, s.rows, args) ? 0 : 1;
        };
        channelCB.channel_data_function = [](ssh_session, ssh_channel, void* bytes, uint32_t n,
                                            int, void* data) {
            auto& s = *static_cast<Fixture*>(data);
            return s.remote.pty.write({static_cast<const char*>(bytes), n}) ? int(n) : 0;
        };
        channelCB.channel_pty_window_change_function = [](ssh_session, ssh_channel,
                                                         int w, int h, int, int, void* data) {
            auto& s = *static_cast<Fixture*>(data);
            s.remote.pty.resize(w, h);
            s.resized = w == 151 && h == 39;
            return 0;
        };
        ssh_callbacks_init(&serverCB);
        serverCB.userdata = this;
        serverCB.auth_pubkey_function = [](ssh_session, const char* user, ssh_key key,
                                         char state, void* data) -> int {
            auto& s = *static_cast<Fixture*>(data);
            if (std::strcmp(user, "test") || ssh_key_cmp(key, s.identity, SSH_KEY_CMP_PUBLIC))
                return SSH_AUTH_DENIED;
            if (state == SSH_PUBLICKEY_STATE_NONE) return SSH_AUTH_SUCCESS; // unsigned key probe
            if (state != SSH_PUBLICKEY_STATE_VALID) return SSH_AUTH_DENIED;
            s.authenticated = true;
            return SSH_AUTH_SUCCESS;
        };
        serverCB.channel_open_request_session_function = [](ssh_session session, void* data) -> ssh_channel {
            auto& s = *static_cast<Fixture*>(data);
            if (!s.authenticated || s.channel) return nullptr;
            s.channel = ssh_channel_new(session);
            ssh_set_channel_callbacks(s.channel, &s.channelCB);
            return s.channel;
        };
        ssh_set_auth_methods(session, SSH_AUTH_METHOD_PUBLICKEY);
        return ssh_set_server_callbacks(session, &serverCB) == SSH_OK &&
               ssh_handle_key_exchange(session) == SSH_OK &&
               ssh_event_add_session(event, session) == SSH_OK;
    }

    // Match the live terminal cells, including double-width continuation slots.
    bool visible(std::u32string_view needle, bool green = false) {
        auto& screen = terminal.screen;
        for (int y = 0; y < screen.rows(); ++y) {
            auto row = screen.row(y);
            auto line = std::u32string_view(row.text, screen.cols());
            auto start = line.find(needle);
            if (start != line.npos && (!green || screen.style(row.styles[start]).fg == cube::ansi_color(2)))
                return true;
        }
        return false;
    }

    bool run() {
        using namespace std::literals;
        unsigned stage = 0;
        bool sentExit = false;
        std::string bytes;
        terminal.reply = [this](auto reply) { client.pty.write(reply); };
        auto deadline = std::chrono::steady_clock::now() + 12s;
        while (std::chrono::steady_clock::now() < deadline) {
            if (ssh_event_dopoll(event, 5) == SSH_ERROR && !sentExit) break;
            int status = remote.take(bytes);
            if (!bytes.empty() && ssh_channel_write(channel, bytes.data(), bytes.size()) != int(bytes.size()))
                break;
            if (status != -2 && !sentExit) {
                if (ssh_channel_request_send_exit_status(channel, status) != SSH_OK ||
                    ssh_channel_send_eof(channel) != SSH_OK || ssh_channel_close(channel) != SSH_OK) break;
                sentExit = true;
            }
            status = client.take(bytes);
            terminal.feed(bytes);
            if (!stage && visible(U"READY xterm-256color 31 101")) {
                client.pty.write("终端\r");
                stage = 1;
            }
            if (stage == 1 && visible(U"ACK:终\0端\0"sv, true)) {
                terminal.screen.resize(151, 39);
                client.pty.resize(151, 39);
                stage = 2;
            }
            if (stage == 2 && resized && visible(U"RESIZED 39 151")) {
                client.pty.write("continue\r");
                stage = tmux.empty() ? 5 : 3;
            }
            if (stage == 3 && terminal.screen.alternate() && visible(U"NESTED")) {
                client.pty.write("中文\r");
                stage = 4;
            }
            if (stage == 4 && visible(U"REPLY:中\0文\0"sv)) {
                client.pty.write("done\r");
                stage = 5;
            }
            if (status != -2) {
                if (stage == 5 && status == 37 && sentExit && !terminal.screen.alternate() &&
                    visible(U"FINISHED")) return true;
                std::fprintf(stderr, "SSH exit %d\n", status);
                break;
            }
        }
        std::fprintf(stderr, "SSH stage %u, remote TERM=%s, resized=%d\n", stage, term.c_str(), resized);
        return false;
    }
};
} // namespace

int main(int argc, char** argv) {
    cube::Pty::handleSpawn(argc, argv);
    umask(0077);
    Fixture test;
    if (!test.prepare() || !test.startServer() || !test.run()) {
        if (test.socketDenied) {
            std::fprintf(stderr, "SSH loopback skipped: local Unix sockets denied by the sandbox\n");
            return 77;
        }
        std::string output;
        test.client.take(output);
        std::fprintf(stderr, "Local SSH failed: %s %s %.256s\n",
                     ssh_get_error(test.server), ssh_get_error(test.session), output.c_str());
        return 1;
    }
    std::printf("OpenSSH PTY + CJK + ANSI + resize + exit status passed. tmux %s\n",
                test.tmux.empty() ? "unavailable" : "passed");
}
