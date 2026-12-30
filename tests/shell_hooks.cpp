// Isolated login shells with a fake ssh and fake bundle helper. Nothing in
// this test reads the user's profiles or initiates an SSH connection.
#include <cube/pty.hpp>
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <string>
#include <unistd.h>

using namespace std::chrono_literals;
namespace {

struct Session {
    std::mutex mutex;
    std::condition_variable changed;
    std::string output;
    int status = -1;
    cube::Pty pty;

    void start(const cube::ShellHooks* hooks, const char* const* command = nullptr,
               const cube::SSHEnvironment* env = nullptr) {
        assert(pty.start(100, 30, [this](auto bytes) {
            std::lock_guard lock(mutex);
            output += bytes;
            changed.notify_all();
        }, [this](int code) {
            std::lock_guard lock(mutex);
            status = code;
            changed.notify_all();
        }, command, std::getenv("HOME"), hooks, env));
    }
    std::string wait(std::string_view needle = {}) {
        std::unique_lock lock(mutex);
        if (!changed.wait_for(lock, 5s, [&] {
            return status >= 0 || (!needle.empty() && output.contains(needle));
        }) || (!needle.empty() && !output.contains(needle))) {
            std::fprintf(stderr, "shell test failed, status %d: %s\n", status, output.c_str());
            std::abort();
        }
        return output;
    }
    void type(std::string_view bytes) { assert(pty.write(bytes)); }
    void finish() {
        wait();
        pty.stop();
        assert(status == 0);
    }
};

int fake(int argc, char** argv) {
    const char* helper = std::getenv("CUBE_SSH_HELPER");
    const char* socket = std::getenv("CUBE_SSH_SOCKET");
    if (!std::strcmp(argv[1], "--plain")) {
        assert(!helper && !socket);
        return std::puts("[PLAIN]") < 0;
    }
    std::string home = std::getenv("HOME");
    assert(helper && helper == home + "/helper 'with spaces");
    assert(socket && socket == home + "/socket 'with spaces");
    assert(std::getenv("PATH") == home + "/bin:/usr/bin:/bin");
    assert(argc == 5 && !std::strcmp(argv[1], "--fake") && !std::strcmp(argv[2], "a b") &&
           !std::strcmp(argv[3], "") && !std::strcmp(argv[4], "$value;*"));
    dprintf(1, "[HELPER %d %d READY]\n", getpid(), getsid(0));
    char line[16];
    return !std::fgets(line, sizeof line, stdin) || std::strcmp(line, "continue\n");
}

void login(const cube::ShellHooks& hooks, const std::string& home, const char* shell,
           std::string_view custom = {}) {
    assert(!setenv("SHELL", shell, 1));
    unsetenv("ZDOTDIR");
    std::string profile;
    if (!std::strcmp(shell, "/bin/zsh")) {
        // The user's .zshenv can itself redirect all subsequent startup files.
        auto dots = home + "/dots";
        if (!custom.empty()) assert(!setenv("ZDOTDIR", dots.c_str(), 1));
        std::ofstream(custom.empty() ? home + "/.zshenv" : dots + "/.zshenv")
            << (custom.empty() ? "[[ -z ${ZDOTDIR+x} ]]" : "[[ $ZDOTDIR = \"$HOME/dots\" ]]")
            << " || exit 31\nZDOTDIR=$HOME/custom\norder=e\n";
        std::ofstream(home + "/custom/.zprofile") << "[[ -o login ]] || exit 32\norder+=p\n";
        std::ofstream(home + "/custom/.zshrc") << "order+=r\n";
        std::ofstream(home + "/custom/.zlogout") << "echo '[LOGOUT]'\n";
        profile = home + "/custom/.zlogin";
        std::ofstream(profile) << "[[ $order = epr ]] || exit 33\n";
    } else {
        profile = home + "/.bash_profile";
        std::ofstream(profile) << "shopt -q login_shell || exit 34\n"
                               << "[[ $HISTFILE = \"$HOME/.bash_history\" ]] || exit 36\n"
                               << "printf '%s' \"${BASH_SOURCE[1]}\" >\"$HOME/wrapper\"\n";
        std::ofstream(home + "/.bash_login") << "exit 35\n";
        std::ofstream(home + "/.bash_logout") << "echo '[LOGOUT]'\n";
    }
    std::ofstream(profile, std::ios::app) << "export PATH=\"$HOME/bin:/usr/bin:/bin\"\n"
        << custom << "\nPS1='HOOK-PROMPT>'\n";
    Session session;
    session.start(&hooks);
    session.wait("HOOK-PROMPT>");
    if (custom.empty()) {
        session.type("ssh --fake 'a b' '' '$value;*'\r");
        const auto output = session.wait(" READY]");
        const auto start = output.find("[HELPER ");
        assert(start != output.npos);
        int pid, shellPid;
        assert(std::sscanf(output.c_str() + start, "[HELPER %d %d", &pid, &shellPid) == 2);
        assert(pid > 0 && session.pty.foreground(pid));
        assert(shellPid > 0 && !session.pty.foreground(shellPid));
        assert(!session.pty.foreground(getpid()) && !session.pty.foreground(-1));
        session.type("continue\r");
    } else {
        session.type("ssh\r");
        session.wait("[CUSTOM]");
    }
    session.type("command ssh --plain\r");
    session.wait("[PLAIN]");
    session.type("exit 0\r");
    session.finish();
    assert(session.output.contains("[LOGOUT]"));
    assert(!session.pty.foreground(getpid()));
    if (!std::strcmp(shell, "/bin/bash")) {
        std::string wrapper;
        std::getline(std::ifstream(home + "/wrapper"), wrapper);
        assert(!wrapper.empty() && access(wrapper.c_str(), F_OK) < 0);
        assert(!std::filesystem::exists(std::filesystem::path(wrapper).parent_path()));
    }
}

} // namespace

int main(int argc, char** argv) {
    cube::Pty::handleSpawn(argc, argv);
    if (argc >= 2) return fake(argc, argv);
    char directory[] = "/private/tmp/cube shell.XXXXXX";
    assert(mkdtemp(directory));
    std::string home = directory;
    assert(!setenv("HOME", directory, 1));
    assert(!setenv("CUBE_SSH_HELPER", "stale", 1));
    assert(!setenv("CUBE_SSH_SOCKET", "stale", 1));
    for (auto name : {"HISTFILE", "BASH_ENV", "ENV", "PROMPT_COMMAND", "ZDOTDIR"}) unsetenv(name);
    for (auto name : {"/bin", "/dots", "/custom"}) assert(std::filesystem::create_directory(home + name));
    cube::ShellHooks hooks{home + "/helper 'with spaces", home + "/socket 'with spaces"};
    auto binary = std::filesystem::canonical(argv[0]);
    std::filesystem::create_symlink(binary, hooks.helper);
    std::filesystem::create_symlink(binary, home + "/bin/ssh");
    for (auto shell : {"/bin/zsh", "/bin/bash"}) {
        login(hooks, home, shell);
        login(hooks, home, shell, "alias ssh=\"echo '[CUSTOM]'\"");
        login(hooks, home, shell, "ssh() { echo '[CUSTOM]'; }");
    }
    for (auto shell : {"/bin/sh", "/bin/bash"}) {
        // Unsupported shells and startup with no hooks run unmodified.
        assert(!setenv("SHELL", shell, 1));
        std::ofstream(home + (!std::strcmp(shell, "/bin/sh") ? "/.profile" : "/.bash_profile"))
            << "test -z \"${CUBE_SSH_SOCKET+x}${CUBE_SSH_HELPER+x}\" || exit 38\n"
            << "export PATH=\"$HOME/bin:/usr/bin:/bin\"\nPS1='PLAIN-PROMPT>'\n";
        Session ordinary;
        ordinary.start(!std::strcmp(shell, "/bin/sh") ? &hooks : nullptr);
        ordinary.wait("PLAIN-PROMPT>");
        ordinary.type("ssh --plain\r");
        ordinary.wait("[PLAIN]");
        ordinary.type("exit 0\r");
        ordinary.finish();
    }
    const char* command[] = {"/bin/sh", "-c",
        "test -z \"${CUBE_SSH_SOCKET+x}${CUBE_SSH_HELPER+x}\" || exit 37; "
        "printf '[%s][%s]' \"${SSH_AUTH_SOCK-absent}\" \"$PATH\"", nullptr};
    assert(!setenv("SSH_AUTH_SOCK", "/fixture/original", 1));
    assert(!setenv("PATH", "/usr/bin:/bin", 1));
    cube::SSHEnvironment overrides{"/fixture/my agent", "/fixture/tools:/usr/bin"};
    Session remote;
    remote.start(&hooks, command, &overrides);
    remote.finish();
    assert(remote.output == "[/fixture/my agent][/fixture/tools:/usr/bin]");
    overrides = {};
    Session noAgent;
    noAgent.start(nullptr, command, &overrides);
    noAgent.finish();
    assert(noAgent.output == "[absent][/usr/bin:/bin]");
    Session original;
    original.start(nullptr, command);
    original.finish();
    assert(original.output == "[/fixture/original][/usr/bin:/bin]");
    std::filesystem::remove_all(home);
}
