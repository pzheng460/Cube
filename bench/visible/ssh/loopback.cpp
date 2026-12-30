// One system OpenSSH client and one disposable libssh server. Only the
// locally supplied argv may run; SSH peers cannot supply commands or paths.
#include <cube/pty.hpp>
#include <libssh/callbacks.h>
#include <libssh/server.h>
#include <arpa/inet.h>
#include <cerrno>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <crt_externs.h>
#include <fcntl.h>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <netinet/tcp.h>
#include <poll.h>
#include <spawn.h>
#include <string>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <vector>

using namespace std::chrono_literals;
namespace {
volatile sig_atomic_t interrupted=0;

struct Endpoint {
    std::mutex mutex;
    std::string pending;
    int status=-2;
    int wake[2]{-1,-1};
    cube::Pty pty;
    ~Endpoint() {
        pty.stop();
        for (auto fd : wake) if (fd>=0) close(fd);
    }
    void notify() {
        while (write(wake[1],"x",1)<0 && errno==EINTR) {}
    }
    bool start(const char* const* command, const char* directory) {
        return pty.start(108,32,[this](std::string_view bytes) {
            std::lock_guard lock(mutex);
            if (pending.empty()) notify();
            pending.append(bytes);
        },[this](int code) {
            std::lock_guard lock(mutex);
            status=code;
            notify();
        },command,directory);
    }
    int take(std::string& output) {
        std::lock_guard lock(mutex);
        output.clear();
        output.swap(pending);
        return status;
    }
};

struct Fixture {
    std::string root, key, known, port;
    std::vector<const char*> command;
    std::string tmuxSocket,tmuxConfig;
    int listener=-1;
    pid_t client=-1;
    FILE* trace=nullptr;
    ssh_bind binding=ssh_bind_new();
    ssh_key identity=nullptr;
    ssh_session session=ssh_new();
    ssh_event event=ssh_event_new();
    ssh_channel channel=nullptr;
    ssh_server_callbacks_struct serverCB{};
    ssh_channel_callbacks_struct channelCB{};
    bool authenticated=false,ptyRequested=false,started=false;
    bool interval5=false;
    Endpoint remote;

    ~Fixture() {
        remote.pty.stop();
        if (listener>=0) close(listener);
        if (channel) ssh_channel_free(channel);
        if (event) ssh_event_free(event);
        if (session) ssh_free(session);
        if (binding) ssh_bind_free(binding);
        if (identity) ssh_key_free(identity);
        if (client>0) {
            kill(client,SIGTERM);
            while (waitpid(client,nullptr,0)<0 && errno==EINTR) {}
        }
        if (trace) std::fclose(trace);
        if (!root.empty()) {
            std::error_code error;
            std::filesystem::remove_all(root,error);
            if (error) std::fprintf(stderr,"SSH fixture cleanup failed: %s\n",error.message().c_str());
        }
    }

    bool prepare(bool mux,char** argv) {
        char temp[]="/private/tmp/cube-tcp.XXXXXX";
        if (!mkdtemp(temp)) return false;
        root=temp;
        key=root+"/client";
        known=root+"/known_hosts";
        // Restrict both peers and the payload to the private benchmark
        // environment. No inherited login shell, SSH agent or credential.
        std::vector<std::string> names;
        for (char** p=*_NSGetEnviron();*p;++p) {
            std::string name(*p,std::strcspn(*p,"="));
            if (!name.starts_with("CUBE_BENCH_") && !name.starts_with("CUBE_PROBE_"))
                names.push_back(name);
        }
        for (auto& n:names) unsetenv(n.c_str());
        if (setenv("HOME",temp,1) || setenv("TMPDIR",temp,1) || setenv("SHELL","/bin/sh",1) ||
            setenv("TERM","xterm-256color",1) || setenv("LANG","en_US.UTF-8",1) ||
            setenv("PATH","/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",1))
            return false;
        if (mux) {
            const char* tmux=nullptr;
            for (const char* path:{"/opt/homebrew/bin/tmux","/usr/local/bin/tmux","/usr/bin/tmux"})
                if (!access(path,X_OK)) { tmux=path; break; }
            if (!tmux) return false;
            tmuxSocket=root+"/mux";
            tmuxConfig=root+"/tmux.conf";
            std::ofstream out(tmuxConfig);
            out<<"set -g status off\nset -g history-limit 10000\nset -s escape-time 0\n"
                  "set -g exit-unattached on\nset -g allow-passthrough on\n"
                  "set -g default-shell /bin/sh\nset -g default-terminal screen-256color\n"
                  "set -as terminal-overrides ',xterm-256color:Tc'\n";
            out.close();
            if (!out.good()) return false;
            // Two or more argv entries make tmux use direct exec, including
            // when the payload is a single executable path with spaces.
            command={tmux,"-S",tmuxSocket.c_str(),"-f",tmuxConfig.c_str(),"-u",
                     "new-session","--","/usr/bin/env"};
        }
        while (*argv) command.push_back(*argv++);
        command.push_back(nullptr);
        if (pipe(remote.wake)<0 || fcntl(remote.wake[1],F_SETFL,O_NONBLOCK)) return false;

        sockaddr_in addr{};
        addr.sin_family=AF_INET;
        addr.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
        socklen_t length=sizeof addr;
        listener=socket(AF_INET,SOCK_STREAM,IPPROTO_TCP);
        if (listener<0 || bind(listener,reinterpret_cast<sockaddr*>(&addr),length) ||
            getsockname(listener,reinterpret_cast<sockaddr*>(&addr),&length) || listen(listener,1))
            return false;
        port=std::to_string(ntohs(addr.sin_port));
        ssh_key host=nullptr;
        int no=0;
        if (!binding || !event || !session ||
            ssh_bind_options_set(binding,SSH_BIND_OPTIONS_PROCESS_CONFIG,&no)!=SSH_OK ||
            ssh_options_set(session,SSH_OPTIONS_PROCESS_CONFIG,&no)!=SSH_OK ||
            ssh_pki_generate(SSH_KEYTYPE_ED25519,0,&host)!=SSH_OK) return false;
        if (ssh_bind_options_set(binding,SSH_BIND_OPTIONS_IMPORT_KEY,host)!=SSH_OK) {
            ssh_key_free(host);
            return false;
        }
        if (ssh_pki_generate(SSH_KEYTYPE_ED25519,0,&identity)!=SSH_OK ||
            ssh_pki_export_privkey_file_format(identity,nullptr,nullptr,nullptr,key.c_str(),
                                              SSH_FILE_FORMAT_OPENSSH)!=SSH_OK) return false;
        char* base64=nullptr;
        if (ssh_pki_export_pubkey_base64(host,&base64)!=SSH_OK) return false;
        std::ofstream out(known);
        out<<"[127.0.0.1]:"<<port<<" ssh-ed25519 "<<base64<<"\n";
        ssh_string_free_char(base64);
        out.close();
        return out.good();
    }

    bool connectClient() {
        std::string hosts="UserKnownHostsFile="+known;
        std::vector<const char*> args={"/usr/bin/ssh","-4","-F","/dev/null","-tt","-p",port.c_str(),
            "-oBatchMode=yes","-oIdentityAgent=none","-oIdentitiesOnly=yes","-i",key.c_str(),
            "-oStrictHostKeyChecking=yes","-oGlobalKnownHostsFile=/dev/null","-oUpdateHostKeys=no",
            "-o",hosts.c_str()};
        // Separate local experiment. The default path supplies no timing option.
        if (interval5) args.push_back("-oObscureKeystrokeTiming=interval:5");
        args.insert(args.end(),{"test@127.0.0.1",nullptr});
        posix_spawnattr_t attr;
        posix_spawn_file_actions_t actions;
        if (posix_spawnattr_init(&attr) || posix_spawn_file_actions_init(&actions)) return false;
        int error=posix_spawnattr_setflags(&attr,POSIX_SPAWN_CLOEXEC_DEFAULT);
        for (int fd=0;fd<=2 && !error;++fd)
            error=posix_spawn_file_actions_addinherit_np(&actions,fd);
        if (!error) error=posix_spawn(&client,args[0],&actions,&attr,
                                     const_cast<char**>(args.data()),*_NSGetEnviron());
        posix_spawn_file_actions_destroy(&actions);
        posix_spawnattr_destroy(&attr);
        if (error) { client=-1; errno=error; return false; }
        pollfd request{listener,POLLIN,0};
        if (poll(&request,1,5000)<1 || interrupted) return false;
        sockaddr_in peer{};
        socklen_t size=sizeof peer;
        int fd=accept(listener,reinterpret_cast<sockaddr*>(&peer),&size);
        close(listener);
        listener=-1;
        int yes=1;
        if (fd<0) return false;
        if (peer.sin_addr.s_addr!=htonl(INADDR_LOOPBACK) ||
            setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&yes,sizeof yes) ||
            setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof yes)) { close(fd); return false; }
        long timeout=5;
        return ssh_bind_accept_fd(binding,session,fd)==SSH_OK &&
               ssh_options_set(session,SSH_OPTIONS_TIMEOUT,&timeout)==SSH_OK;
    }

    bool handshake() {
        ssh_callbacks_init(&channelCB);
        channelCB.userdata=this;
        channelCB.channel_pty_request_function=[](ssh_session,ssh_channel,const char* term,
                                                  int w,int h,int,int,void* data) {
            auto& s=*static_cast<Fixture*>(data);
            if (s.ptyRequested || std::strcmp(term,"xterm-256color") || w!=108 || h!=32) return -1;
            s.ptyRequested=true;
            return 0;
        };
        channelCB.channel_shell_request_function=[](ssh_session,ssh_channel,void* data) {
            auto& s=*static_cast<Fixture*>(data);
            if (!s.ptyRequested || s.started) return 1;
            s.started=s.remote.start(s.command.data(),s.root.c_str());
            if (s.started && s.trace) {
                std::fprintf(s.trace,"host=127.0.0.1 port=%s transport=tcp user=test auth=ed25519 "
                    "kex=%s cipher_in=%s cipher_out=%s pty=108x32 tmux=%d interval_ms=%s\n",
                    s.port.c_str(),ssh_get_kex_algo(s.session),ssh_get_cipher_in(s.session),
                    ssh_get_cipher_out(s.session),!s.tmuxSocket.empty(),s.interval5 ? "5" : "default");
                std::fflush(s.trace);
            }
            return s.started ? 0 : 1;
        };
        channelCB.channel_data_function=[](ssh_session,ssh_channel,void* data,uint32_t n,int,void* ctx) {
            auto& s=*static_cast<Fixture*>(ctx);
            return s.remote.pty.write({static_cast<const char*>(data),n}) ? int(n) : 0;
        };
        channelCB.channel_pty_window_change_function=[](ssh_session,ssh_channel,int w,int h,int,int,void* ctx) {
            static_cast<Fixture*>(ctx)->remote.pty.resize(w,h);
            return 0;
        };
        ssh_callbacks_init(&serverCB);
        serverCB.userdata=this;
        serverCB.auth_pubkey_function=[](ssh_session,const char* user,ssh_key key,char state,void* data)->int {
            auto& s=*static_cast<Fixture*>(data);
            if (s.authenticated || std::strcmp(user,"test") || ssh_key_cmp(key,s.identity,SSH_KEY_CMP_PUBLIC))
                return SSH_AUTH_DENIED;
            if (state==SSH_PUBLICKEY_STATE_NONE) return SSH_AUTH_SUCCESS;
            if (state!=SSH_PUBLICKEY_STATE_VALID) return SSH_AUTH_DENIED;
            s.authenticated=true;
            return SSH_AUTH_SUCCESS;
        };
        serverCB.channel_open_request_session_function=[](ssh_session session,void* data)->ssh_channel {
            auto& s=*static_cast<Fixture*>(data);
            if (!s.authenticated || s.channel) return nullptr;
            s.channel=ssh_channel_new(session);
            if (!s.channel || ssh_set_channel_callbacks(s.channel,&s.channelCB)!=SSH_OK) return nullptr;
            return s.channel;
        };
        ssh_set_auth_methods(session,SSH_AUTH_METHOD_PUBLICKEY);
        if (ssh_set_server_callbacks(session,&serverCB)!=SSH_OK ||
            ssh_handle_key_exchange(session)!=SSH_OK || ssh_event_add_session(event,session)!=SSH_OK)
            return false;
        for (auto cipher:{ssh_get_cipher_in(session),ssh_get_cipher_out(session)})
            if (!cipher || !*cipher || !std::strcmp(cipher,"none")) return false;
        return true;
    }

    int run() {
        auto wake=[](int fd,int,void*) {
            char buffer[256];
            while (read(fd,buffer,sizeof buffer)<0 && errno==EINTR) {}
            return 0;
        };
        if (ssh_event_add_fd(event,remote.wake[0],POLLIN,wake,nullptr)!=SSH_OK) return -1;
        std::string bytes;
        auto deadline=std::chrono::steady_clock::now()+120s;
        while (!interrupted && std::chrono::steady_clock::now()<deadline) {
            if (ssh_event_dopoll(event,200)==SSH_ERROR) break;
            auto status=remote.take(bytes);
            for (size_t offset=0;offset<bytes.size();) {
                int n=ssh_channel_write(channel,bytes.data()+offset,bytes.size()-offset);
                if (n<=0) return -1;
                offset+=n;
            }
            if (status==-2) continue;
            if (status<0 || ssh_channel_request_send_exit_status(channel,status)!=SSH_OK ||
                ssh_channel_send_eof(channel)!=SSH_OK || ssh_channel_close(channel)!=SSH_OK) return -1;
            for (int i=0;i<10 && ssh_is_connected(session);++i) ssh_event_dopoll(event,15);
            int result=0;
            pid_t reaped;
            do { reaped=waitpid(client,&result,0); } while (reaped<0 && errno==EINTR);
            if (reaped!=client) return -1;
            client=-1;
            if (!WIFEXITED(result) || WEXITSTATUS(result)!=status) return -1;
            if (trace) std::fprintf(trace,"exit=%d\n",status);
            return status;
        }
        return -1;
    }
};
} // namespace

int main(int argc,char** argv) {
    cube::Pty::handleSpawn(argc,argv);
    umask(0077);
    bool mux=false,interval5=false;
    const char* path=nullptr;
    int index=1;
    while (index<argc && std::strcmp(argv[index],"--")) {
        if (!std::strcmp(argv[index],"--tmux")) mux=true;
        else if (!std::strcmp(argv[index],"--interval-ms")) {
            if (interval5 || index+1>=argc || std::strcmp(argv[++index],"5")) {
                std::fprintf(stderr,"Only the optional benchmark interval 5 is supported.\n");
                return 2;
            }
            interval5=true;
        }
        else if (!std::strcmp(argv[index],"--trace") && index+1<argc) path=argv[++index];
        else break;
        ++index;
    }
    winsize size{};
    if (index+1>=argc || std::strcmp(argv[index],"--") || argv[index+1][0]!='/' ||
        ioctl(0,TIOCGWINSZ,&size) || size.ws_col!=108 || size.ws_row!=32) {
        std::fprintf(stderr,"Requires 108x32 PTY: loopback [--tmux] [--trace new.log] [--interval-ms 5] -- /absolute/program [args...]\n");
        return 2;
    }
    for (auto sig:{SIGTERM,SIGHUP,SIGINT}) signal(sig,[](int){ interrupted=1; });
    Fixture s;
    s.interval5=interval5;
    if (path && !(s.trace=std::fopen(path,"wx"))) { std::perror("trace"); return 2; }
    if (s.prepare(mux,argv+index+1) && s.connectClient() && s.handshake()) {
        auto status=s.run();
        if (status>=0) return status;
    }
    std::fprintf(stderr,"SSH benchmark failed: %s (%s)\n",ssh_get_error(s.session),std::strerror(errno));
    return 125;
}
