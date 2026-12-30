#pragma once

#include <algorithm>
#include <charconv>
#include <string>
#include <string_view>

namespace cube {

enum class RemoteMode { Auto, Tmux, Plain, Resume };

inline bool managedSession(std::string_view name) {
    return name.size()==21 && name.starts_with("cube-") &&
        name.find_first_not_of("0123456789abcdef",5)==name.npos;
}

// OpenSSH passes a single command through the account's login shell. Keep
// that layer to one line with single-quoted arguments. Only /bin/sh parses
// the static script, and the directory travels as printf octal data.
inline std::string remoteShell(RemoteMode mode, std::string_view session,
                               std::string_view parentSession, std::string_view parentPid,
                               std::string_view directory, std::string_view token) {
    auto validName = [](std::string_view s) {
        return !s.empty() && s.front()!='-' && s.size()<=255 &&
            std::all_of(s.begin(),s.end(),[](unsigned char c) {
                return (c>='A' && c<='Z') || (c>='a' && c<='z') ||
                       (c>='0' && c<='9') || c=='-' || c=='_';
            });
    };
    if ((mode!=RemoteMode::Plain || !session.empty()) && !validName(session)) return {};
    if (!parentSession.empty() && !validName(parentSession)) return {};
    if (!parentPid.empty()) {
        int pid = 0;
        auto end = parentPid.data()+parentPid.size();
        auto result = std::from_chars(parentPid.data(),end,pid);
        if (result.ec!=std::errc{} || result.ptr!=end || pid<=0 || parentPid.front()=='0') return {};
    }
    if (!directory.empty() && (directory.front()!='/' || directory.size()>4096 ||
        std::any_of(directory.begin(),directory.end(),[](unsigned char c) { return c<32 || c==127; })))
        return {};
    if (token.size()!=32 || token.find_first_not_of("0123456789abcdef")!=std::string_view::npos)
        return {};
    std::string_view kind;
    switch (mode) {
        case RemoteMode::Auto: kind="auto"; break;
        case RemoteMode::Tmux: kind="tmux"; break;
        case RemoteMode::Plain: kind="plain"; break;
        case RemoteMode::Resume: kind="resume"; break;
        default: return {};
    }

    // A session target starts with '=' to forbid prefix/glob matching.
    // Start the client in the inherited directory. Passing a path to tmux
    // -c would subject it to another round of format and job expansion.
    std::string command = "exec /bin/sh -c '";
    command += managedSession(session) ? "managed=1;" : "managed=0;";
    command += managedSession(parentSession) ? "fromcube=1;" : "fromcube=0;";
    command += R"cmd(
mode=$1; session=$2; parent=$3; pid=$4; fallback=$5; token=$6;
shell=$SHELL; case "$shell" in /*) [ -x "$shell" ] || shell=/bin/sh ;; *) shell=/bin/sh ;; esac;
if [ "$mode" != plain ] && command -v tmux >/dev/null 2>&1; then
  if [ "$managed" = 1 ]; then set -- tmux -L cube -f /dev/null -u; else set -- tmux -u; fi;
  if [ "$mode" = resume ]; then
    "$@" has-session -t "=$session" 2>/dev/null || {
      printf "Cube could not resume tmux session %s. It no longer exists.\n" "$session" >&2; exit 73;
    };
    printf "\033]777;cube;%s;tmux\007" "$token";
    exec "$@" attach-session -t "=$session";
  fi;
  mode=tmux;
elif [ "$mode" = auto ]; then
  printf "Cube could not find tmux. Starting a plain shell without session recovery.\n" >&2;
  mode=plain;
elif [ "$mode" != plain ]; then
  printf "Cube requires tmux for this session. Install tmux on the remote host.\n" >&2; exit 73;
fi;
enter() { case "$1" in /*) CDPATH= cd -P "$1" 2>/dev/null ;; *) return 1 ;; esac; };
cwd=;
if [ -n "$parent" ] && [ "$mode" = tmux ]; then
  if [ "$fromcube" = 1 ]; then
    cwd=$(tmux -L cube -f /dev/null -u display-message -p -t "=$parent:" "#{pane_current_path}" 2>/dev/null);
  else
    cwd=$(tmux -u display-message -p -t "=$parent:" "#{pane_current_path}" 2>/dev/null);
  fi;
fi;
if [ -z "$cwd" ] && [ -n "$pid" ]; then
  if [ -d "/proc/$pid/cwd" ]; then
    cwd=$(readlink "/proc/$pid/cwd" 2>/dev/null);
  elif [ -x /usr/sbin/lsof ]; then
    cwd=$(/usr/sbin/lsof -a -p "$pid" -d cwd -Fn 2>/dev/null |
      while IFS= read -r line; do if [ "${line#n}" != "$line" ]; then printf "%s" "${line#n}"; break; fi; done);
  fi;
fi;
if [ -n "$parent$pid$fallback" ]; then
  enter "$cwd" || enter "$(printf "%b" "$fallback")" ||
    printf "Cube could not inherit the working directory. Using the login directory.\n" >&2;
fi;
if [ "$mode" = tmux ]; then
  if [ "$managed" = 1 ]; then
    "$@" has-session -t "=$session" 2>/dev/null ||
    "$@" start-server ";"
      set-option -s terminal-overrides "*:smcup@:rmcup@:Tc" ";"
      set-option -s escape-time 0 ";" set-option -s focus-events on ";"
      set-option -g status off ";" set-option -g prefix None ";" set-option -g mouse off ";"
      set-option -g history-limit 10000 ";"
      set-option -g set-titles-string "#{pane_title}" ";" set-option -g set-titles on ";"
      set-option -g default-terminal screen-256color ";" set-environment -g COLORTERM truecolor ";"
      new-session -d -s "$session" -x - -y -
      /usr/bin/env -u TMUX -u TMUX_PANE -u TERM_PROGRAM -u TERM_PROGRAM_VERSION "$shell" -l ||
      { printf "Cube could not start the remote tmux session.\n" >&2; exit 73; };
    printf "\033]777;cube;%s;tmux\007" "$token";
    exec "$@" attach-session -t "=$session";
  fi;
  printf "\033]777;cube;%s;tmux\007" "$token";
  exec tmux -u new-session -A -s "$session";
fi;
printf "\033]777;cube;%s;plain;%s\007" "$token" "$$";
exec "$shell" -l' cube)cmd";
    std::replace(command.begin(),command.end(),'\n',' ');
    auto argument = [&](std::string_view value) {
        command += " '";
        command += value;
        command += '\'';
    };
    argument(kind);
    argument(session);
    argument(parentSession);
    argument(parentPid);
    command += " '";
    for (unsigned char byte : directory) {
        command += "\\0";
        command += char('0'+(byte>>6));
        command += char('0'+((byte>>3)&7));
        command += char('0'+(byte&7));
    }
    command += '\'';
    argument(token);
    return command;
}

} // namespace cube
