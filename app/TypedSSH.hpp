#pragma once

#include "Launch.hpp"
#include <utility>

namespace cube {

namespace typed_detail {
inline bool user(std::string_view s) {
    return !s.empty() && s.front()!='-' && s.size()<=255 &&
        s.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.+-")==s.npos;
}

// Accept ordinary ProxyJump names, IPv4 and bracketed IPv6, with optional
// users and numeric ports. Leave unfamiliar forms to the real ssh binary.
inline bool jumpHosts(std::string_view list) {
    for (;;) {
        const auto comma=list.find(',');
        auto item=list.substr(0,comma);
        if (auto at=item.find('@'); at!=item.npos) {
            if (!user(item.substr(0,at))) return false;
            item.remove_prefix(at+1);
        }
        if (item.starts_with('[')) {
            auto close=item.find(']');
            if (close==item.npos || close<3 || !item.substr(1,close-1).contains(':') ||
                item.substr(1,close-1).find_first_not_of("0123456789abcdefABCDEF:.")!=item.npos) return false;
            item.remove_prefix(close+1);
        } else {
            auto name=item.substr(0,item.find(':'));
            if (!user(name)) return false;
            item.remove_prefix(name.size());
        }
        if (!item.empty()) {
            if (item.front()!=':') return false;
            unsigned port=0;
            auto end=item.data()+item.size();
            auto result=std::from_chars(item.data()+1,end,port);
            if (result.ec!=std::errc{} || result.ptr!=end || !port || port>65535) return false;
        }
        if (comma==list.npos) return true;
        list.remove_prefix(comma+1);
    }
}
} // namespace typed_detail

// The shell has already expanded and separated these arguments. Claim only
// interactive logins with one final destination. Returning false must leave
// the caller free to exec the original argv, including any remote command.
inline bool typedSSH(Launch& result, const std::vector<std::string>& args,
                     const std::string& cwd, const std::string& agent={}, const std::string& path={}) {
    if (args.empty() || !cwd.starts_with('/')) return false;
    Launch next;
    next.sshDirectory=cwd;
    next.sshAgent=agent;
    next.sshPath=path;
    std::string_view login;
    unsigned tty=0;
    bool family=false, forwarding=false, jump=false;
    const size_t last=args.size()-1;
    for (size_t i=0;i<last;++i) {
        std::string_view flags=args[i];
        if (flags=="--") {
            if (i+1!=last) return false;
            break;
        }
        if (flags.size()<2 || flags.front()!='-') return false;
        flags.remove_prefix(1);
        while (!flags.empty()) {
            char opt=flags.front();
            flags.remove_prefix(1);
            if (opt=='t') {
                if (++tty>2) return false;
                continue; // Cube always requests a PTY on the interactive channel.
            }
            if (opt=='4' || opt=='6' || opt=='A' || opt=='a' || opt=='C') {
                if ((opt=='4' || opt=='6') && std::exchange(family,true)) return false;
                if ((opt=='A' || opt=='a') && std::exchange(forwarding,true)) return false;
                next.sshOptions.push_back(std::string("-")+opt);
                continue;
            }
            if (opt!='p' && opt!='l' && opt!='F' && opt!='i' && opt!='J') return false;
            if (flags.empty()) {
                if (++i>=last) return false;
                flags=args[i];
            }
            const auto value=flags;
            flags={};
            if (value.empty() || value.front()=='-' || std::any_of(value.begin(),value.end(),
                [](unsigned char c) { return c<32 || c==127; })) return false;
            if (opt=='p') {
                if (!next.port.empty()) return false;
                next.port=value;
            } else if (opt=='l') {
                if (!login.empty() || !typed_detail::user(value)) return false;
                login=value;
            } else if (opt=='F') {
                if (!next.sshConfig.empty() || value.front()=='~') return false;
                if (value!="none" && value.front()!='/') {
                    next.sshConfig=cwd;
                    if (!cwd.ends_with('/')) next.sshConfig+='/';
                }
                next.sshConfig+=value;
            } else {
                if (opt=='J' && (std::exchange(jump,true) || !typed_detail::jumpHosts(value))) return false;
                next.sshOptions.push_back(std::string("-")+opt);
                next.sshOptions.emplace_back(value);
            }
        }
    }
    const auto& dest=args.back();
    if (dest.empty() || dest.starts_with('-') || dest.contains("@-")) return false;
    if (!login.empty()) {
        if (dest.contains('@')) return false;
        next.host=std::string(login)+'@';
    }
    next.host+=dest;
    if (!next.build()) return false;
    result=std::move(next);
    return true;
}

} // namespace cube
