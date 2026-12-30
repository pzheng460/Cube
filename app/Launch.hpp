#pragma once

#include "RemoteShell.hpp"
#include "SSHWorkspace.hpp"
#include <algorithm>
#include <charconv>
#include <string>
#include <string_view>
#include <vector>
#include <unistd.h>

namespace cube {

// A location describes one remote PTY. The workspace can be shared, but a
// new tab or split must not become a second client of the same tmux session.
struct RemoteLocation {
    std::string name, pid, directory;
    RemoteMode mode=RemoteMode::Auto;
};

struct Launch {
    std::string host, port, session;
    std::vector<std::string> command, master;
    // Empty means use the saved global preference. Only consumed at startup.
    std::string performanceMode;
    bool noTmux = false;
    std::string sshConfig;
    std::string sshDirectory, sshAgent, sshPath;
    std::vector<std::string> sshOptions; // Normalized options from typedSSH.
    std::shared_ptr<SSHWorkspace> workspace;
    std::shared_ptr<RemoteLocation> location, source;
    std::string token;

    Launch sibling() const {
        Launch next;
        if (!workspace) return next; // Never replay a local -e command.
        next.host=host;
        next.port=port;
        next.sshConfig=sshConfig;
        next.sshDirectory=sshDirectory;
        next.sshAgent=sshAgent;
        next.sshPath=sshPath;
        next.sshOptions=sshOptions;
        next.noTmux=noTmux;
        next.source=location;
        next.build();
        return next;
    }

    // Prepare at actual spawn time, so panes queued during authentication
    // can still observe the parent's selected mode and shell PID.
    bool prepare(bool automatic) {
        command.clear();
        master.clear();
        if (!workspace || !location) return false;
        RemoteMode mode=location->mode;
        if (mode==RemoteMode::Tmux) mode=RemoteMode::Resume;
        else if (mode==RemoteMode::Auto) {
            if (noTmux) mode=RemoteMode::Plain;
            else if (!session.empty())
                mode=managedSession(session) ? RemoteMode::Resume : RemoteMode::Tmux;
            else if (source) mode=source->mode;
        }
        const bool fromTmux=source && source->mode!=RemoteMode::Plain;
        token=sshID();
        auto script=remoteShell(mode,location->name,fromTmux ? source->name : "",
            source && !fromTmux ? source->pid : "",
            source ? source->directory : location->directory,token);
        if (script.empty()) return false;
        std::vector<std::string> base{"/usr/bin/ssh","-S",workspace->socket,"-o","ControlPersist=no"};
        if (!sshConfig.empty()) base.insert(base.end(),{"-F",sshConfig});
        if (!port.empty()) base.insert(base.end(),{"-p",port});
        master=base;
        master.insert(master.end(),sshOptions.begin(),sshOptions.end());
        master.insert(master.end(),{"-N","-o","ControlMaster=yes",
            "-o","ServerAliveInterval=10","-o","ServerAliveCountMax=3"});
        if (automatic) master.insert(master.end(),{"-o","BatchMode=yes","-o","ConnectTimeout=10",
                                                   "-o","ConnectionAttempts=1"});
        master.insert(master.end(),{"--",host});
        // A multiplex client normally falls back to opening its own TCP
        // connection if the socket disappears. Fail closed during that race.
        command=std::move(base);
        // ProxyJump applies to transport setup only. Passing it to the mux
        // client conflicts with the no-fallback ProxyCommand below.
        for (size_t i=0;i<sshOptions.size();++i) {
            if (sshOptions[i]=="-J") ++i;
            else command.push_back(sshOptions[i]);
        }
        command.insert(command.end(),{"-tt","-o","ControlMaster=no","-o","BatchMode=yes",
            "-o","ProxyCommand=/usr/bin/false","-o","PermitLocalCommand=no",
            "--",host,std::move(script)});
        return true;
    }

    bool build() {
        command.clear();
        master.clear();
        workspace.reset();
        location.reset();
        if (noTmux && (host.empty() || !session.empty())) return false;
        if (host.empty() && (session.empty() || !port.empty())) return false;
        auto safe = [](std::string_view s, std::string_view extra) {
            return !s.empty() && s[0]!='-' && s.size()<=255 &&
                std::all_of(s.begin(),s.end(),[&](unsigned char c) {
                    return (c>='A' && c<='Z') || (c>='a' && c<='z') ||
                           (c>='0' && c<='9') || c=='-' || c=='_' || extra.find(char(c)) != std::string_view::npos;
                });
        };
        if (!session.empty() && !safe(session,"")) return false;
        if (host.empty()) {
            const char* tmux = "tmux";
            for (auto path : {"/opt/homebrew/bin/tmux","/usr/local/bin/tmux","/opt/local/bin/tmux"})
                if (!access(path,X_OK)) { tmux = path; break; }
            command = {tmux,"-u","-T","RGB","new-session","-A","-s",session};
            return true;
        }
        if (!safe(host,".@:+%") || host.starts_with('@') || host.ends_with('@') ||
            std::count(host.begin(),host.end(),'@')>1) return false;
        if (!port.empty()) {
            unsigned n = 0;
            auto result = std::from_chars(port.data(),port.data()+port.size(),n);
            if (result.ec!=std::errc{} || result.ptr!=port.data()+port.size() || n<1 || n>65535)
                return false;
        }
        if (!sshConfig.empty() && sshConfig!="none" &&
            (sshConfig[0]!='/' || sshConfig.contains('\0'))) return false;
        if ((!sshDirectory.empty() && sshDirectory[0]!='/') || sshDirectory.contains('\0') ||
            sshAgent.contains('\0') || sshPath.contains('\0')) return false;
        workspace=SSHWorkspace::get(host,port,sshConfig,{sshDirectory,sshAgent,sshPath,sshOptions});
        if (!workspace) return false;
        location=std::make_shared<RemoteLocation>();
        location->name=session.empty() ? "cube-"+sshID().substr(0,16) : session;
        return prepare(false);
    }

    bool parse(int argc, const char* const* argv) {
        if (argc>1 && std::string_view(argv[1])=="--low-latency") {
            performanceMode = "performance";
            --argc;
            ++argv;
        } else if (argc>1 && std::string_view(argv[1])=="--mode") {
            if (argc<3) return false;
            performanceMode=argv[2];
            if (performanceMode!="auto" && performanceMode!="performance" && performanceMode!="efficiency")
                return false;
            argc-=2;
            argv+=2;
        }
        if (argc==1) return true;
        if (std::string_view(argv[1])=="-e" || std::string_view(argv[1])=="--") {
            if (argc<3) return false;
            command.assign(argv+2,argv+argc);
            return !command.front().empty();
        }
        for (int i=1;i<argc;) {
            std::string_view opt(argv[i++]);
            if (opt.starts_with("-psn_")) continue;
            if (opt=="--no-tmux" && !noTmux) { noTmux=true; continue; }
            if (i>=argc || !*argv[i]) return false;
            if (opt=="--ssh" && host.empty()) host = argv[i++];
            else if (opt=="--tmux" && session.empty()) session = argv[i++];
            else if (opt=="--port" && port.empty()) port = argv[i++];
            else return false;
        }
        return (host.empty() && port.empty() && session.empty() && !noTmux) || build();
    }
    std::vector<const char*> args(bool transport=false) const {
        std::vector<const char*> result;
        for (auto& s : (transport ? master : command)) result.push_back(s.c_str());
        result.push_back(nullptr);
        return result;
    }
};

} // namespace cube
