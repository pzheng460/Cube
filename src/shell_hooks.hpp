#pragma once

#include "cube/pty.hpp"
#include <cerrno>
#include <cstdlib>
#include <fcntl.h>
#include <string>
#include <string_view>
#include <unistd.h>
#include <vector>

namespace cube {

// Temporary login files are private to one PTY. No path or socket supplied
// by the caller is ever substituted into shell source.
class ShellStartup {
    // Zsh will read the real .zprofile, .zshrc and .zlogin itself, including
    // any ZDOTDIR change made by the user's .zshenv. Defer installation until
    // the first prompt so profile commands and existing ssh overrides win.
    static constexpr std::string_view zsh = R"SH(typeset +x CUBE_SSH_HELPER CUBE_SSH_SOCKET
if [[ -n ${CUBE_SHELL_DIR+x} ]]; then
    export ZDOTDIR="$CUBE_SHELL_DIR"
    unset CUBE_SHELL_DIR
else
    unset ZDOTDIR
fi
if [[ -r "${ZDOTDIR-$HOME}/.zshenv" ]]; then
    builtin source "${ZDOTDIR-$HOME}/.zshenv"
fi
function __cube_install_ssh {
    emulate -L zsh
    precmd_functions=( "${(@)precmd_functions:#__cube_install_ssh}" )
    unfunction __cube_install_ssh
    if (( ! $+aliases[ssh] && ! $+functions[ssh] )); then
        function ssh {
            if [[ -x "$CUBE_SSH_HELPER" ]]; then
                CUBE_SSH_HELPER="$CUBE_SSH_HELPER" CUBE_SSH_SOCKET="$CUBE_SSH_SOCKET" "$CUBE_SSH_HELPER" "$@"
            else
                command ssh "$@"
            fi
        }
    fi
}
precmd_functions+=(__cube_install_ssh)
)SH";

    // Bash ignores --rcfile for login shells. Keep login mode and the
    // normal /etc/profile, then restore HOME before reading a user profile.
    // Bash initializes the default history path before it reads this file.
    static constexpr std::string_view bash = R"SH(if [[ ${HISTFILE-} = "$HOME/.bash_history" ]]; then
    HISTFILE="$CUBE_SHELL_DIR/.bash_history"
fi
export HOME="$CUBE_SHELL_DIR"
unset CUBE_SHELL_DIR
export -n CUBE_SSH_HELPER CUBE_SSH_SOCKET
if [[ -r "$HOME/.bash_profile" ]]; then
    . "$HOME/.bash_profile"
elif [[ -r "$HOME/.bash_login" ]]; then
    . "$HOME/.bash_login"
elif [[ -r "$HOME/.profile" ]]; then
    . "$HOME/.profile"
fi
if ! builtin alias ssh >/dev/null 2>&1 && ! builtin declare -F ssh >/dev/null; then
    function ssh {
        if [[ -x "$CUBE_SSH_HELPER" ]]; then
            CUBE_SSH_HELPER="$CUBE_SSH_HELPER" CUBE_SSH_SOCKET="$CUBE_SSH_SOCKET" "$CUBE_SSH_HELPER" "$@"
        else
            command ssh "$@"
        fi
    }
fi
)SH";

    std::string directory_, file_;

    bool create(bool isZsh) {
        char folder[] = "/private/tmp/cube-hooks.XXXXXX";
        if (!mkdtemp(folder)) return false;
        directory_ = folder;
        file_ = directory_ + (isZsh ? "/.zshenv" : "/.bash_profile");
        auto script = isZsh ? zsh : bash;
        int fd = open(file_.c_str(), O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
        if (fd < 0) return false;
        while (!script.empty()) {
            ssize_t n = write(fd, script.data(), script.size());
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) break;
            script.remove_prefix(size_t(n));
        }
        return close(fd) == 0 && script.empty();
    }

public:
    ~ShellStartup() { clear(); }
    void clear() {
        if (directory_.empty()) return;
        unlink(file_.c_str());
        rmdir(directory_.c_str());
        directory_.clear();
        file_.clear();
    }

    // Failure to install an optional hook must not prevent a normal login.
    void prepare(std::string_view login, const ShellHooks& hooks, std::vector<std::string>& env) {
        if ((login != "-zsh" && login != "-bash") || !hooks.helper.starts_with('/') ||
            !hooks.socket.starts_with('/') || access(hooks.helper.c_str(), X_OK)) return;
        const bool isZsh = login == "-zsh";
        const char* original = std::getenv(isZsh ? "ZDOTDIR" : "HOME");
        if (!isZsh && (!original || !*original)) return;
        if (!create(isZsh)) return clear();
        if (original) env.emplace_back(std::string("CUBE_SHELL_DIR=") + original);
        env.emplace_back((isZsh ? "ZDOTDIR=" : "HOME=") + directory_);
        env.emplace_back("CUBE_SSH_HELPER=" + hooks.helper);
        env.emplace_back("CUBE_SSH_SOCKET=" + hooks.socket);
    }
};

} // namespace cube
