#include "TypedSSH.hpp"
#include <algorithm>
#include <cassert>

using namespace cube;
using Args = std::vector<std::string>;

static bool has(const Args& args, const Args& part) {
    return std::search(args.begin(),args.end(),part.begin(),part.end())!=args.end();
}

int main() {
    const std::string cwd = "/private/tmp/cube typed";
    Launch profile;
    assert(typedSSH(profile,{"alias"},cwd));
    assert(profile.host=="alias" && profile.workspace && profile.location);
    assert(typedSSH(profile,{"-p2222","-l","dev","-tt","box"},cwd));
    assert(profile.host=="dev@box" && profile.port=="2222");
    auto shared=profile.workspace;
    assert(typedSSH(profile,{"-t","-p","2222","--","dev@box"},cwd));
    assert(profile.workspace==shared);
    assert(typedSSH(profile,{"-F","ssh settings","-i","identity 1","-iidentity2",
                             "-4AC","-J","jump@host:2200,gw","-p","22","lab"},cwd));
    assert(profile.sshConfig==cwd+"/ssh settings");
    assert(has(profile.master,{"-J","jump@host:2200,gw"}));
    assert(!has(profile.command,{"-J"}));
    assert(has(profile.command,{"ProxyCommand=/usr/bin/false"}));
    for (auto* argv : {&profile.master,&profile.command}) {
        assert(has(*argv,{"-F",cwd+"/ssh settings"}));
        assert(has(*argv,{"-p","22"}));
        assert(has(*argv,{"-i","identity 1","-i","identity2"}));
        assert(has(*argv,{"-4","-A","-C"}));
        assert(has(*argv,{"--","lab"}));
    }
    auto sibling=profile.sibling();
    assert(sibling.workspace==profile.workspace && sibling.master==profile.master);
    assert(sibling.prepare(true) && has(sibling.master,{"BatchMode=yes"}));
    assert(has(sibling.master,{"-J","jump@host:2200,gw"}));

    // An input that cannot be managed must leave the caller's launch intact.
    auto saved=profile.workspace;
    const auto command=profile.command;
    for (const Args& args : std::vector<Args>{
        {},{""},{"-"},{"--"},{"-p"},{"-l"},{"-i"},{"-J"},{"-F"},{"--","-forward"},
        {"lab","uname"},{"-tt","lab","sh","-l"},{"lab","-p22"},{"lab",""},
        {"-o","Port=22","lab"},{"-oProxyCommand=other","lab"},{"-ttN","lab"},
        {"-L1234:host:80","lab"},{"-D","1080","lab"},{"-R","9000","lab"},
        {"-T","lab"},{"-V"},{"-f","lab"},{"-s","lab"},{"-W","host:22","lab"},
        {"-S","/tmp/mux","lab"},{"-O","check","lab"},{"-X","lab"},{"-vv","lab"},
        {"-p0","lab"},{"-p65536","lab"},{"-p22x","lab"},{"-p22","-p23","lab"},
        {"-l","x","u@lab"},{"-l","x@y","lab"},{"-l","-bad","lab"},
        {"-F","-T","lab"},{"-i","","lab"},{"-4","-6","lab"},{"-A","-a","lab"},
        {"-J","jump:0","lab"},{"-J","jump,,two","lab"},{"-J","x; y","lab"},
        {"-J","-A","lab"},{"-J","x","-Jy","lab"},{"u@-bad"},{"@lab"},
        {"x@a@lab"},{"bad host"},{"ssh://lab"},{"user@bad;host"},{"$HOST"},
        {"-F","a\nb","lab"},{"-i",std::string("x\0y",3),"lab"},
    }) assert(!typedSSH(profile,args,cwd));
    assert(!typedSSH(profile,{"lab"},"relative"));
    assert(!typedSSH(profile,{"lab"},std::string("/dir\0other",10)));
    assert(profile.workspace==saved && profile.command==command);

    // A direct SSH command gets a clean launch, including on record reuse.
    Launch typed;
    typed.noTmux=true;
    typed.session="stale";
    const std::string agent="/tmp/test agent";
    const std::string path="/test/bin:/bin";
    Args args{"-F/fixture/config","-6","-a","-i","keys/id","-Jgateway","-lalice","fe80::1%en0"};
    assert(typedSSH(typed,args,cwd,agent,path));
    assert(typed.host=="alice@fe80::1%en0" && typed.sshConfig=="/fixture/config");
    assert(!typed.noTmux && typed.session.empty() && typed.sshDirectory==cwd);
    assert(typed.sshAgent==agent && typed.sshPath==path);
    auto tab=typed.sibling();
    assert(tab.workspace==typed.workspace && tab.master==typed.master);
    assert(tab.sshAgent==agent && tab.sshPath==path && tab.sshDirectory==cwd);
    Launch another;
    assert(typedSSH(another,args,cwd,agent,path) && another.workspace==typed.workspace);
    auto distinct = [&] { assert(another.workspace!=typed.workspace); };
    assert(typedSSH(another,args,cwd+"/different",agent,path));
    distinct();
    assert(typedSSH(another,args,cwd,"",path));
    distinct();
    assert(typedSSH(another,args,cwd,agent,"/other/bin"));
    distinct();
    for (auto [index,other] : std::vector<std::pair<size_t,std::string>>{
         {0,"-F/fixture/other"},{1,"-4"},{2,"-A"},{4,"keys/other"},{5,"-Jproxy"},{6,"-lbob"}}) {
        auto changed=args;
        changed[index]=other;
        assert(typedSSH(another,changed,cwd,agent,path));
        distinct();
    }
    assert(!typedSSH(another,args,cwd,std::string("x\0y",3),path));
    assert(!typedSSH(another,args,cwd,agent,std::string("x\0y",3)));
    assert(typedSSH(another,{"-F","none","host"},"/"));
    assert(has(another.master,{"-F","none"}));
    assert(typedSSH(another,{"-Ffoo","-Jops@[::1]:2222","dev"},"/"));
    assert(has(another.master,{"-F","/foo"}));
}
