#pragma once

#include "RemoteShell.hpp"

namespace cube {

// Capture physical rows, including blank lines, up to but excluding the visible grid.
inline std::string remoteHistory(std::string_view session, int lines) {
    if (!managedSession(session) || lines<=0) return {};
    const auto target = "=" + std::string(session) + ":";
    // When history is empty, tmux clamps -E -1 to the first visible row.
    // Check inside the same server command, without a second SSH trip.
    return "exec tmux -L cube -f /dev/null -u if-shell -F -t '" + target +
        "' '#{history_size}' 'capture-pane -e -p -S -" +
        std::to_string(std::min(lines,10000)) + " -E -1 -t " + target + "'";
}

// Treat even a successful SSH response as untrusted. Accept only text and
// numeric SGR attributes from capture-pane -e. Normalize LF for a VT grid.
inline std::string historyText(std::string_view raw) {
    std::string result;
    result.reserve(raw.size());
    for (std::size_t i=0; i<raw.size();) {
        const unsigned char c = raw[i++];
        if (c=='\n') {
            result += "\r\n";
        } else if (c>=32 && c!=127) {
            result += char(c);
        } else if (c==27 && i<raw.size()) {
            if (raw[i]=='[') {
                const auto start = i-1;
                ++i;
                bool numeric = true;
                while (i<raw.size() && raw[i]>=' ' && raw[i]<='?') {
                    numeric &= raw[i]>='0' && raw[i]<=';';
                    ++i;
                }
                if (i<raw.size() && raw[i]>='@' && raw[i]<='~') {
                    if (numeric && raw[i]=='m' && i-start<128)
                        result.append(raw.substr(start,i-start+1));
                    ++i;
                }
            } else if (std::string_view("]P_X^").contains(raw[i])) {
                auto kind = raw[i++];
                while (i<raw.size() && raw[i]!='\n') {
                    if (raw[i++]=='\a' && kind==']') break;
                    if (raw[i-1]==27 && i<raw.size() && raw[i]=='\\') { ++i; break; }
                }
            } else if (raw[i]>=' ' && raw[i]<='~') {
                ++i;
            }
        }
    }
    return result;
}

} // namespace cube
