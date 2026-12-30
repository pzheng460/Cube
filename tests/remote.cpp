#include "SSHWorkspace.hpp"
#include <cube/terminal.hpp>
#include <cassert>
#include <sys/stat.h>

using namespace cube;
int main() {
    std::string path;
    {
        auto a=SSHWorkspace::get("test@dev","2200","/tmp/config");
        auto b=SSHWorkspace::get("test@dev","2200","/tmp/config");
        auto c=SSHWorkspace::get("test@dev","2201","/tmp/config");
        assert(a && a==b && c && a!=c && a->socket!=c->socket);
        assert(a!=SSHWorkspace::get("dev","2200","/tmp/config"));
        assert(a!=SSHWorkspace::get("test@dev","2200",""));
        struct stat dir{};
        path=a->socket.substr(0,a->socket.rfind('/'));
        assert(!stat(path.c_str(),&dir) && S_ISDIR(dir.st_mode) && (dir.st_mode&0777)==0700);
        // Only one pane can be establishing the connection at a time.
        int view, second;
        assert(a->acquire(&view));
        assert(!b->acquire(&second));
        b->release(&second);
        assert(!b->acquire(&second));
        a->release(&view);
        assert(b->acquire(&second));
    }
    assert(access(path.c_str(),F_OK)!=0);
    RetryPolicy retry;
    assert(!retry.next(255)); // authentication failure, never logged in
    retry.connected();
    assert(!retry.next(0) && !retry.next(1) && !retry.next(73));
    for (auto seconds:{1,2,4,8,16,30}) assert(retry.next(255)==seconds);
    assert(!retry.next(255));
    retry.connected();
    assert(retry.next(255)==1);

    assert(oscDirectory("file://server/a%20b/%E4%B8%AD%23") == "/a b/中#");
    for (auto bad:{"file:///bad%00name","file:///bad%2","file://h/a%0Ab","https://h/","file://h",
                   "file:///foo%XX","file:relative","file://h/a?b","file:///a#z"})
        assert(oscDirectory(bad).empty());
    assert(oscDirectory("file:///")=="/");

    // A reconnect forces a new protocol stream and a full tmux redraw,
    // without deleting prior scrollback or invalidating its style IDs.
    Terminal restart(12,2);
    restart.feed("\033[31mfirst\r\nsecond\r\nthird");
    assert(restart.screen.history()==1);
    auto red=restart.screen.style(restart.screen.row(-1).styles[0]);
    restart.feed("\033[?1049h\033[?1003h\033[?2004h\033]2;partial");
    restart.resetForReconnect();
    assert(!restart.screen.alternate() && !restart.mouse_mode && !restart.bracketed_paste);
    assert(restart.screen.history()==1 && restart.screen.row(-1).text[0]=='f');
    assert(red.fg!=Style{}.fg && restart.screen.style(restart.screen.row(-1).styles[0])==red);
    restart.feed("attached");
    assert(restart.screen.row(0).text[0]=='a' && restart.title.empty());
    restart.feed("\033c");
    assert(restart.screen.history()==0);

    // Import cells, not controls or alternate-screen contents, when a
    // typed SSH command returns to the original shell.
    Terminal local(12,4), remote(12,2);
    local.feed("\033[32mlocal\033[0m\r\n");
    remote.feed("\033[31m中a\xcc\x81\033[0m\r\nbeta\r\nlast\033[?1049hprivate");
    local.screen.appendTranscript(remote.screen);
    assert(local.screen.history()==1 && local.screen.row(-1).text[0]=='l');
    assert(local.screen.row(0).text[0]==U'中' && local.screen.row(0).text[1]==0);
    assert(local.screen.combining(2,0)==U"\u0301");
    assert(local.screen.style(local.screen.row(0).styles[0])==red);
    assert(local.screen.row(1).text[0]=='b' && local.screen.row(2).text[0]=='l');
    assert(local.screen.x()==0 && local.screen.y()==3 && !local.screen.alternate());
    local.feed("prompt");
    assert(local.screen.row(3).text[0]=='p');
    Terminal full(10,2,3), small(10,2,1);
    full.feed("line1\r\nline2\r\nline3\r\nline4\r\nline5");
    small.screen.appendTranscript(full.screen);
    assert(small.screen.history()==1 && small.screen.row(-1).text[4]=='4');
    assert(small.screen.row(0).text[4]=='5' && small.screen.row(1).text[0]==' ');

    Terminal term(80,10);
    std::string nonce=sshID();
    assert(nonce.size()==32 && nonce!=sshID());
    RemoteHandshake handshake(nonce);
    int signals=0;
    std::string cwd;
    term.remote_info=[&](std::string_view key, std::string_view body) {
        if (key=="7") cwd=oscDirectory(body);
        else if (handshake.accept(body)) ++signals;
    };
    term.feed("\033]777;cube;unrelated;tmux\007\033]7;file://host/a%20b\033\\");
    assert(signals==0 && cwd=="/a b");
    std::string head="\033]777;cube;"+nonce+";";
    term.feed(head+"plain;0\007"+head+"plain;12x\007"+head+"plain;-1\007");
    assert(!signals);
    for (char ch:head+"plain;420\007") term.feed(std::string_view(&ch,1));
    assert(signals==1 && !handshake.tmux && handshake.pid=="420");
    term.feed(head+"tmux\007");
    assert(signals==1 && !handshake.tmux);
    RemoteHandshake second(nonce);
    assert(second.accept("cube;"+nonce+";tmux") && second.tmux && second.pid.empty());
}
