#include "Launch.hpp"
#include <cassert>
using namespace cube;

int main() {
    const char* fastArgs[]{"Cube","--low-latency","-e","/bin/echo","--low-latency"};
    const char* fastRemote[]{"Cube","--low-latency","--ssh","lab","--tmux","work"};
    Launch fast, ssh;
    assert(fast.parse(5,fastArgs));
    assert((fast.command == std::vector<std::string>{"/bin/echo","--low-latency"}));
    assert(ssh.parse(6,fastRemote));
    assert(fast.performanceMode=="performance" && ssh.performanceMode=="performance");
    for (const char* mode : {"auto","performance","efficiency"}) {
        const char* args[]={"Cube","--mode",mode,"-e","echo","--mode"};
        Launch configured;
        assert(configured.parse(6,args) && configured.performanceMode==mode);
        assert((configured.command==std::vector<std::string>{"echo","--mode"}));
    }
    const char* bad[]={"Cube","--mode","maybe"};
    assert(!Launch{}.parse(3,bad) && !Launch{}.parse(2,bad));
    const char* dup[]={"Cube","--mode","efficiency","--low-latency"};
    assert(!Launch{}.parse(4,dup));
    assert(ssh.workspace && ssh.location->name=="work");
    assert(ssh.command.back().find("work")!=std::string::npos);
    Launch local;
    local.session = "work-dev";
    assert(local.build() && local.performanceMode.empty());
    assert(local.command.back()=="work-dev" && local.command[0].ends_with("tmux"));
    const char* argv[]{"Cube","--ssh","alice@build-box","--port","2222","--tmux","work_1"};
    Launch remote;
    assert(remote.parse(7,argv));
    auto has=[&](std::string_view arg) {
        return std::find(remote.command.begin(),remote.command.end(),arg)!=remote.command.end();
    };
    auto masterHas=[&](std::string_view arg) {
        return std::find(remote.master.begin(),remote.master.end(),arg)!=remote.master.end();
    };
    assert(masterHas("-N") && masterHas("ControlMaster=yes") && masterHas("ControlPersist=no"));
    assert(masterHas(remote.workspace->socket) && masterHas("2222") && masterHas("alice@build-box"));
    assert(has("ControlMaster=no") && has(remote.workspace->socket) && has("2222"));
    assert(has("ProxyCommand=/usr/bin/false")); // never bypass the authenticated transport
    assert(has("--") && has("alice@build-box") && has("-tt"));
    assert(!masterHas("BatchMode=yes"));
    auto split=remote.sibling();
    assert(split.workspace==remote.workspace && split.location!=remote.location);
    assert(split.location->name!=remote.location->name && split.session.empty());
    assert(split.source==remote.location && split.command.back().find("work_1")!=std::string::npos);
    const auto name=remote.location->name;
    remote.location->mode=RemoteMode::Tmux;
    assert(remote.prepare(true) && masterHas("BatchMode=yes") && remote.location->name==name);
    assert(remote.prepare(false) && !masterHas("BatchMode=yes") && remote.location->name==name);
    Launch plain;
    const char* args[]{"Cube","--ssh","dev","--no-tmux"};
    assert(plain.parse(4,args) && plain.noTmux);
    plain.location->mode=RemoteMode::Plain;
    plain.location->pid="123";
    auto tab=plain.sibling();
    assert(tab.workspace==plain.workspace && tab.noTmux && tab.source->pid=="123");
    const char* conflict[]{"Cube","--ssh","dev","--no-tmux","--tmux","abc"};
    assert(!Launch{}.parse(6,conflict));
    assert(!Launch{}.parse(2,args+2));
    assert(Launch{}.sibling().command.empty());
    auto original=remote.workspace;
    remote.host = "dev@::1";
    assert(remote.build() && remote.workspace!=original);
    for (std::string host : {"-bad", "@server", "host name", "host\nmore", "$(id)", "host;echo"}) {
        remote.host = host;
        assert(!remote.build() && remote.command.empty());
    }
    remote.host = "lab";
    for (std::string session : {"-v", "a b", "aa;bb", "a\nb", "a'b", "a:b", "$(id)"}) {
        remote.session = session;
        assert(!remote.build());
    }
    remote.session.clear();
    for (std::string port : {"0","65536","-1","xx","23a"}) {
        remote.port = port;
        assert(!remote.build());
    }
    const char* execArgs[]{"Cube","-e","/bin/echo","a b"};
    Launch direct;
    assert(direct.parse(4,execArgs) && direct.args()[2]==nullptr && direct.command[1]=="a b");
}
