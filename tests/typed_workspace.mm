// Enter SSH at real zsh and Bash prompts with private startup files and a Unix-socket server.
#import "PaneView.h"
#import "CubeThemes.h"
#import "FileStore.h"
#import "FileRemote.hpp"
#import "FileTransfer.h"
#import "TransferRemote.hpp"
#import <Metal/Metal.h>
#include "workspace_server.hpp"
#include <cube/pty.hpp>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <sys/stat.h>

@interface TerminalView (HistoryTest)
- (void)scrollRows:(int)count;
@end

namespace {
using namespace std::chrono_literals;
namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;

struct Tab {
    NSWindow* window;
    PaneView* host;

    bool start(const cube::Launch& profile, bool right) {
        auto rect = NSMakeRect(0, 0, 940, 630);
        window = [[NSWindow alloc] initWithContentRect:rect styleMask:NSWindowStyleMaskBorderless
                                               backing:NSBackingStoreBuffered defer:NO];
        window.releasedWhenClosed = NO;
        window.ignoresMouseEvents = YES;
        window.hasShadow = NO;
        window.level = NSFloatingWindowLevel;
        window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
            NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
        host = [[PaneView alloc] initWithFrame:rect];
        window.contentView = host;
        if (![host start:&profile]) return false;
        // Keep a small corner visible for occlusion-aware title updates,
        // without activating the app or accepting the user's input.
        auto screen = NSScreen.mainScreen.frame;
        CGFloat x = right ? NSMaxX(screen) - 64 : NSMinX(screen) + 64 - NSWidth(rect);
        NSPoint corner = NSMakePoint(x, NSMinY(screen) + 72 - NSHeight(rect));
        [window setFrameOrigin:corner];
        [window orderFrontRegardless];
        [window setFrameOrigin:corner];
        [host requestFrame];
        return true;
    }
    ~Tab() {
        [host shutdown];
        [window close];
    }
};

template<class Predicate>
bool until(WorkspaceServer& server, Predicate done) {
    auto deadline = Clock::now() + 9s;
    while (Clock::now() < deadline) @autoreleasepool {
        if (!server.poll()) return false;
        if (done()) return true;
        NSEvent* event = [NSApp nextEventMatchingMask:NSEventMaskAny
            untilDate:[NSDate dateWithTimeIntervalSinceNow:0.004]
            inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
        [NSApp updateWindows];
    }
    return false;
}

void type(TerminalView* pane, NSString* text) {
    [pane insertText:text replacementRange:NSMakeRange(NSNotFound, 0)];
}

struct Shell {
    std::string pid, cwd, session;
    bool operator==(const Shell&) const = default;
};

bool probe(WorkspaceServer& server, TerminalView* pane, NSString* label, Shell& result,
           NSString* setup = @"") {
    if (!until(server, [&] {
        return !pane.hidden && [pane.paneTitle hasPrefix:@"SSH "] &&
               [pane.paneTitle containsString:@"CubeShell-"];
    })) return false;

    type(pane, [NSString stringWithFormat:@"%@cube-probe %@ $$\r", setup, label]);
    // Wait for a response from this specific shell, not input echo or a
    // title cached before a transport loss. The script renames atomically.
    auto path = server.home + "/" + label.UTF8String;
    if (!until(server, [&] {
        return [pane.paneTitle hasSuffix:[@"-" stringByAppendingString:label]] &&
               access(path.c_str(), F_OK) == 0;
    })) return false;
    std::ifstream input(path);
    if (!std::getline(input, result.pid) || !std::getline(input, result.cwd) ||
        !std::getline(input, result.session)) return false;
    return !result.pid.empty() && result.session.starts_with("cube-") &&
        [pane.paneTitle containsString:[NSString stringWithFormat:@"CubeShell-%s-", result.pid.c_str()]];
}

bool prepareShell(const fs::path& home, bool bash) {
    for (const char* key : {"BASH_ENV","ENV","SSH_AUTH_SOCK","SSH_ASKPASS","SSH_CLIENT",
             "SSH_TTY","SSH_CONNECTION","TMUX","TMUX_PANE","HISTFILE","CUBE_LOCAL_MARK",
             "CUBE_SSH_SOCKET","CUBE_SSH_HELPER","CUBE_SSH_INTEGRATION","ZSH","ZSH_CUSTOM",
             "BASH_FUNC_ssh%%","PROMPT_COMMAND","INPUTRC","TERM_SESSION_ID"})
        unsetenv(key);
    if (setenv("HOME",home.c_str(),1) || setenv("ZDOTDIR",home.c_str(),1) ||
        setenv("SHELL",bash ? "/bin/bash" : "/bin/zsh",1) ||
        setenv("PATH","/usr/bin:/bin:/usr/sbin:/sbin",1) || setenv("INPUTRC","/dev/null",1) ||
        setenv("LANG","en_US.UTF-8",1) || mkdir((home/"local cwd").c_str(),0700))
        return false;
    std::ofstream init(home/(bash ? ".bash_profile" : ".zshrc"));
    init << R"SH(unset HISTFILE
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
PS1='fixture$ '
cube_label=ready
cube_count=0
cube_local() {
    [[ -t 0 && -t 1 && -t 2 ]] || return 1
    cube_label=$1
    {
        printf '%s\n' "$$" "$PWD" "$CUBE_LOCAL_MARK"
        /usr/bin/tty
        if [[ -n "$BASH_VERSION" ]]; then type -t ssh; else whence -w ssh; fi
    } > "$HOME/local-$1"
}
precmd() {
    cube_status=$?
    cube_count=$((cube_count + 1))
    printf '%s %s\n' "$$" "$cube_label" >> "$HOME/prompts"
    printf '\033]2;LocalShell-%s-%s-%s-%s\007' "$$" "$cube_count" "$cube_status" "$cube_label"
}
if [[ -n "$BASH_VERSION" ]]; then PROMPT_COMMAND=precmd; fi
)SH";
    init.close();
    return init.good();
}

struct Local {
    std::string pid, cwd, marker, tty;
    bool operator==(const Local&) const = default;
};

bool localProbe(WorkspaceServer& server, TerminalView* pane, NSString* label,
                Local& result, NSString* setup = @"") {
    if (!until(server,[&] { return [pane.paneTitle hasPrefix:@"LocalShell-"]; })) return false;
    type(pane,[NSString stringWithFormat:@"%@cube_local %@\r",setup,label]);
    if (!until(server,[&] {
        return [pane.paneTitle hasSuffix:[@"-" stringByAppendingString:label]];
    })) return false;
    auto path = fs::path(server.config).parent_path()/("local-" + std::string(label.UTF8String));
    std::ifstream file(path);
    std::string kind;
    if (!std::getline(file,result.pid) || !std::getline(file,result.cwd) ||
        !std::getline(file,result.marker) || !std::getline(file,result.tty) ||
        !std::getline(file,kind) || !result.tty.starts_with("/dev/tty")) return false;
    if (kind != "ssh: function" && kind != "function") {
        std::fprintf(stderr,"Expected ssh hook, got %s\n",kind.c_str());
        return false;
    }
    auto next = [pane tabProfile];
    return !next.workspace && next.host.empty() && !result.pid.empty() &&
        [pane.paneTitle hasPrefix:[NSString stringWithFormat:@"LocalShell-%s-",result.pid.c_str()]] &&
        [pane.paneTitle hasSuffix:[@"-0-" stringByAppendingString:label]];
}

bool checkFiles(WorkspaceServer& server, TerminalView* pane, const Shell& shell) {
    auto profile = [pane fileProfile];
    if (!pane.filesAvailable || !profile.workspace || !profile.location ||
        profile.location->name!=shell.session || profile.location->mode!=cube::RemoteMode::Tmux)
        return false;
    // Discover the pane's directory and list its child. Compare the whole
    // command before spawning, including program, arguments and sources.
    auto dir = fs::path(server.home)/"with spaces";
    if (!fs::create_directory(dir/"child")) return false;
    std::ofstream(dir/"child"/"file.txt") << "remote only";
    NSString* expected = [NSString stringWithUTF8String:dir.c_str()];
    NSString* session = [NSString stringWithUTF8String:shell.session.c_str()];
    FileStore* store = [[FileStore alloc] initWithProfile:profile];
    for (bool discover : {true,false}) {
        NSString* path = discover ? @"" : [expected stringByAppendingPathComponent:@"child"];
        NSMutableDictionary* request = [@{@"path":path,@"op":@"list",@"sources":@[]} mutableCopy];
        if (discover) [request addEntriesFromDictionary:@{@"session":session,@"managed":@YES,
                                                          @"pid":@"",@"directory":@""}];
        server.expectedFileCommand = cube::fileCommand(request).UTF8String;
        __block BOOL done=NO;
        __block NSDictionary* reply;
        [store perform:@"list" path:path sources:@[] completion:^(NSDictionary* value, NSString* error) {
            if (error) NSLog(@"Remote list failed: %@",error);
            reply=value;
            done=YES;
        }];
        if (!until(server,^bool { return done; }) || !reply || !server.expectedFileCommand.empty() ||
            ![reply[@"path"] isEqual:(discover ? expected : path)] || [reply[@"entries"] count]!=1)
            return false;
        NSDictionary* entry = reply[@"entries"][0];
        if (![entry[@"name"] isEqual:(discover ? @"child" : @"file.txt")] ||
            [entry[@"dir"] boolValue]!=discover) return false;
    }
    return server.fileRequests==2 && server.authenticated==1 && server.commands==1 && !server.exits;
}

bool checkTransfers(WorkspaceServer& server, TerminalView* pane) {
    auto profile = [pane fileProfile];
    if (!profile.workspace || !profile.location) return false;
    auto root = fs::path(server.config).parent_path();
    NSString* local = [NSString stringWithUTF8String:(root/"local cwd").c_str()];
    NSString* remote = [NSString stringWithUTF8String:(server.home+"/with spaces/child").c_str()];
    NSString* download = [local stringByAppendingPathComponent:@"download"];
    if (mkdir(download.fileSystemRepresentation,0700)) return false;

    // Exercise all byte values, multiple chunks, a partial final chunk and
    // paths that would break shell interpolation. Both ends are private.
    auto data = [NSMutableData dataWithLength:2*131072+29];
    auto payload = static_cast<uint8_t*>(data.mutableBytes);
    const auto length = data.length;
    for (NSUInteger i=0; i<length; ++i) payload[i] = i ^ (i>>8) ^ (i>>17);
    auto png = [[NSData alloc] initWithBase64EncodedString:
        @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        options:0];
    NSString* binary = @"字 'sample'.bin";
    NSString* image = @"tiny image.png";
    auto paths = [&](NSString* folder) {
        return @[[folder stringByAppendingPathComponent:binary],[folder stringByAppendingPathComponent:image]];
    };
    if (![data writeToFile:paths(local)[0] atomically:NO] ||
        ![png writeToFile:paths(local)[1] atomically:NO]) return false;
    const int64_t size = data.length+png.length;
    for (bool upload : {true,false}) {
        auto source = paths(upload ? local : remote);
        NSString* target = upload ? remote : download;
        // Do not permit any extra arguments, local paths or a second
        // invocation. Count the payload on the wire as well as on disk.
        auto expected = cube::transferCommand(upload,upload ? @[] : source,upload ? remote : @"");
        if (!expected.length) return false;
        server.expectedFileCommand = expected.UTF8String;
        auto& bytes = upload ? server.fileInputBytes : server.fileOutputBytes;
        auto before = bytes;
        auto job = [[FileTransfer alloc] initWithProfile:profile];
        __block BOOL done=NO, success=NO, reachedTotal=NO;
        [job startUpload:upload sources:source destination:target
                progress:^(int64_t transferred,int64_t total,NSString*) {
            reachedTotal = transferred==size && total==size;
        } completion:^(NSError* error) {
            if (error) NSLog(@"Transfer failed: %@",error);
            success = !error && reachedTotal;
            done = YES;
        }];
        if (!until(server,^bool { return done; })) {
            [job cancel];
            std::fprintf(stderr,"%s timed out or SSH channel failed\n", upload ? "Upload" : "Download");
            return false;
        }
        if (!success || !server.expectedFileCommand.empty() || bytes-before < size_t(size) ||
            ![data isEqualToData:[NSData dataWithContentsOfFile:paths(target)[0]]] ||
            ![png isEqualToData:[NSData dataWithContentsOfFile:paths(target)[1]]]) {
            std::fprintf(stderr,"%s failed verification (%zu bytes)\n",upload ? "Upload" : "Download",bytes-before);
            return false;
        }
    }

    NSString* path = paths(remote)[1];
    server.expectedFileCommand = cube::fileCommand(@{@"op":@"image",@"path":path,@"sources":@[]}).UTF8String;
    FileStore* store = [[FileStore alloc] initWithProfile:profile];
    __block BOOL done = NO;
    __block NSDictionary* result;
    [store perform:@"image" path:path sources:@[] completion:^(NSDictionary* value, NSString* error) {
        if (error) NSLog(@"Remote image failed: %@",error);
        result=value;
        done=YES;
    }];
    return until(server,^bool { return done; }) && [result[@"image"] isKindOfClass:NSImage.class] &&
        [result[@"width"] intValue]==1 && [result[@"height"] intValue]==1 &&
        server.expectedFileCommand.empty() && server.fileRequests==5 &&
        server.authenticated==1 && server.commands==1 && !server.exits;
}

bool run(WorkspaceServer& server, bool bash) {
    Tab primary{}, tab{};
    auto home = fs::path(server.config).parent_path();
    auto failure = [&](const char* reason, int line) {
        std::fprintf(stderr,"%s typed workspace line %d failed (%s), auth=%d exec=%d ready=%d exits=%d\n",
            bash ? "bash" : "zsh",line,reason,server.authenticated,server.commands,server.ready,server.exits);
        for (PaneView* host : {primary.host,tab.host}) {
            if (host) std::fprintf(stderr,"panes=%zu title=%s\n",
                size_t(host.paneCount),host.activePane.paneTitle.UTF8String);
        }
        return false;
    };
#define CHECK(expr) do { if (!(expr)) return failure(#expr,__LINE__); } while (false)
    auto helper = [NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent
                   stringByAppendingPathComponent:@"CubeSSH"];
    CHECK(access(helper.fileSystemRepresentation,X_OK)==0);
    // A different host palette and font must follow the intercepted ssh
    // and its siblings. A parked local shell keeps its own settings.
    [CubeThemes preview:@{@"version":@1,@"default":@"Ink",@"hosts":@{@"fixture":@"Paper"},
        @"themes":@{@"Paper":@{@"size":@15}}}];
    auto localTheme=[CubeThemes themeForHost:@"" port:@""];
    auto remoteTheme=[CubeThemes themeForHost:@"fixture" port:@""];
    CHECK(![localTheme isEqual:remoteTheme]);
    CHECK(primary.start(cube::Launch{},true));
    auto host = primary.host;
    TerminalView* a = host.activePane;
    CHECK(!a.themeHost.length && [a.theme isEqual:localTheme]);
    Local local, returned, splitLocal;
    CHECK(localProbe(server,a,@"before",local,
          @"export CUBE_LOCAL_MARK=kept; cd \"$HOME/local cwd\" && "));
    CHECK(local.cwd == home/"local cwd" && local.marker == "kept");
    // The unsupported version flag must stay with the system client. It
    // prints its version and exits without opening a session.
    CHECK(localProbe(server,a,@"version",returned,@"ssh -V && ssh -V >\"$HOME/version\" 2>&1 && "));
    std::string version;
    CHECK(std::getline(std::ifstream(home/"version"),version) && version.starts_with("OpenSSH_"));
    CHECK(returned==local && !server.authenticated && !server.commands);
    struct stat prompts{};
    CHECK(!stat((home/"prompts").c_str(),&prompts));

    // prepare() supplies a generated, space-free path, pinned key, and
    // ProxyCommand over a private Unix socket. No external hostname is used.
    CHECK(server.config.starts_with("/private/tmp/cube-work.") && server.config.ends_with("/config"));
    auto destination = bash ? "test@fixture" : "fixture";
    auto ssh = [NSString stringWithFormat:@"ssh %s-F %s fixture\r",
                bash ? "-tt -l test " : "",server.config.c_str()];
    // Restoring the parked grid also restores its cached title. Wait for the
    // next real prompt, with a new sequence number and the helper's exit code.
    NSString* prior = a.paneTitle;
    auto resumedLocal = [&](NSString* label) {
        return ![a.paneTitle isEqual:prior] && [a.paneTitle hasPrefix:@"LocalShell-"] &&
            [a.paneTitle hasSuffix:[@"-0-" stringByAppendingString:label]];
    };
    type(a,ssh);
    CHECK(until(server,[&] { return access((server.home+"/asked").c_str(),F_OK)==0; }));
    CHECK(!server.authenticated);
    type(a,@"reply\r");
    Shell first, second, third, resumed;
    CHECK(probe(server,a,@"first",first,@"cd 'with spaces' && "));
    CHECK(first.cwd==server.home+"/with spaces");
    CHECK([a.themeHost isEqual:[NSString stringWithUTF8String:destination]]);
    CHECK([a.theme isEqual:remoteTheme] && [primary.window.appearance.name isEqual:NSAppearanceNameAqua]);
    CHECK(checkFiles(server,a,first));
    CHECK(checkTransfers(server,a));
    auto initial = [a tabProfile];
    CHECK(initial.host==destination && initial.sshConfig==server.config && initial.workspace);
    CHECK(initial.sshDirectory==local.cwd && initial.sshPath=="/usr/bin:/bin:/usr/sbin:/sbin");
    std::weak_ptr workspace = initial.workspace;
    auto socket = initial.workspace->socket;
    initial = {};

    CHECK([host trySplit:YES before:NO]);
    auto b = host.activePane;
    CHECK(b && b!=a && host.paneCount==2);
    CHECK(probe(server,b,@"split",second));
    CHECK(second.cwd==first.cwd && second.pid!=first.pid && second.session!=first.session);
    CHECK(probe(server,b,@"moved",second,@"cd ../'tab space' && "));
    auto sibling = [b tabProfile];
    CHECK(sibling.host==destination && sibling.sshConfig==server.config &&
          sibling.workspace && sibling.workspace==workspace.lock());
    CHECK(tab.start(sibling,false));
    sibling = {};
    auto c = tab.host.activePane;
    CHECK(probe(server,c,@"tab",third));
    CHECK([b.theme isEqual:remoteTheme] && [c.theme isEqual:remoteTheme]);
    CHECK(third.cwd==second.cwd && third.cwd==server.home+"/tab space");
    CHECK(third.pid!=first.pid && third.pid!=second.pid &&
          third.session!=first.session && third.session!=second.session);
    CHECK(server.authenticated==1 && server.commands==3 && !server.exits);

    // The disconnected client cannot see these lines. Fetching history
    // on demand must use the same transport, without touching the live PTY.
    server.historyTarget=first.session;
    type(a,@"touch \"$HOME/armed\"; while [ ! -f \"$HOME/go\" ]; do sleep 0.05; done; "
            "i=0; while [ \"$i\" -lt 180 ]; do printf 'background-%s\\n' \"$i\"; i=$((i+1)); done; "
            "touch \"$HOME/finished\"\r");
    CHECK(until(server,[&] { return access((server.home+"/armed").c_str(),F_OK)==0; }));
    server.drop();
    std::ofstream(server.home+"/go")<<"go";
    CHECK(until(server,[&] { return access((server.home+"/finished").c_str(),F_OK)==0; }));
    CHECK(until(server,[&] { return server.ready==6; }));
    CHECK(server.authenticated==2 && server.commands==6 && !server.exits);
    CHECK(probe(server,a,@"resumeA",resumed) && resumed==first);
    CHECK(probe(server,b,@"resumeB",resumed) && resumed==second);
    CHECK(probe(server,c,@"resumeC",resumed) && resumed==third);
    CHECK(server.captures==0);
    [a scrollRows:160];
    CHECK(until(server,[&] {
        return server.captures==1 && [[a valueForKey:@"offset"] intValue]>=140;
    }));
    [a scrollRows:-10000];
    CHECK(server.authenticated==2 && server.commands==6);
    CHECK([a.theme isEqual:remoteTheme] && [b.theme isEqual:remoteTheme] && [c.theme isEqual:remoteTheme]);
    // Reconnecting and remote input must not wake the parked local prompt.
    struct stat during{};
    CHECK(!stat((home/"prompts").c_str(),&during) && during.st_size==prompts.st_size);

    CHECK([primary.window makeFirstResponder:a]);
    type(a,@"exit\r");
    CHECK(until(server,[&] { return server.exits==1 && resumedLocal(@"version"); }));
    CHECK(host.activePane==a && host.paneCount==2 && primary.window.isVisible);
    CHECK([a.theme isEqual:localTheme] && [primary.window.appearance.name isEqual:NSAppearanceNameDarkAqua]);
    CHECK([b.theme isEqual:remoteTheme] && [c.theme isEqual:remoteTheme]);
    CHECK([primary.window makeFirstResponder:b] && [primary.window.appearance.name isEqual:NSAppearanceNameAqua]);
    CHECK([primary.window makeFirstResponder:a] && [primary.window.appearance.name isEqual:NSAppearanceNameDarkAqua]);
    CHECK(localProbe(server,a,@"returned",returned) && returned==local);
    CHECK(probe(server,b,@"survivorB",resumed) && resumed==second);
    CHECK(probe(server,c,@"survivorC",resumed) && resumed==third);
    type(b,@"exit\r");
    type(c,@"exit\r");
    CHECK(until(server,[&] {
        return server.exits==3 && host.paneCount==1 && !tab.window.isVisible &&
               workspace.expired() && access(socket.c_str(),F_OK)!=0;
    }));
    CHECK(host.activePane==a && primary.window.isVisible);
    server.drop();

    CHECK([host trySplit:YES before:NO]);
    auto d = host.activePane;
    CHECK(d!=a && localProbe(server,d,@"splitLocal",splitLocal));
    CHECK(splitLocal.pid!=local.pid && splitLocal.tty!=local.tty &&
          splitLocal.cwd==local.cwd && splitLocal.marker.empty());
    type(d,@"exit\r");
    CHECK(until(server,[&] { return host.paneCount==1 && host.activePane==a; }));

    prior = a.paneTitle;
    type(a,ssh);
    Shell again;
    CHECK(probe(server,a,@"again",again));
    CHECK(again.pid!=first.pid && again.session!=first.session);
    CHECK(server.authenticated==3 && server.commands==7);
    type(a,@"exit\r");
    CHECK(until(server,[&] { return server.exits==4 && resumedLocal(@"returned"); }));
    CHECK(localProbe(server,a,@"final",returned) && returned==local);

    // Failure before login must return the actual exit code to the shell.
    // The fixture forces /usr/bin/false as the proxy for all other names.
    type(a,[NSString stringWithFormat:@"ssh -F %s unavailable.invalid\r",server.config.c_str()]);
    CHECK(until(server,[&] {
        return [a.paneTitle hasPrefix:@"LocalShell-"] && [a.paneTitle hasSuffix:@"-255-final"];
    }));
    CHECK(localProbe(server,a,@"failed",returned) && returned==local);

    // Ctrl+C during an interactive login cancels only this request. No
    // credential or queued input should be replayed at the local prompt.
    CHECK(unlink((server.home+"/asked").c_str())==0 && unlink((home/"answered").c_str())==0);
    type(a,ssh);
    CHECK(until(server,[&] { return access((server.home+"/asked").c_str(),F_OK)==0; }));
    type(a,@"\003");
    CHECK(until(server,[&] {
        return [a.paneTitle hasPrefix:@"LocalShell-"] && [a.paneTitle hasSuffix:@"-130-failed"];
    }));
    CHECK(localProbe(server,a,@"cancelled",returned) && returned==local);
    CHECK(!a.themeHost.length && [a.theme isEqual:localTheme]);
    [CubeThemes preview:nil];
    CHECK(server.authenticated==3 && server.commands==7);
    type(a,@"exit\r");
    CHECK(until(server,[&] { return !primary.window.isVisible; }));
#undef CHECK
    return true;
}
} // namespace

int main(int argc, char** argv) {
    cube::Pty::handleSpawn(argc,argv);
    if (argc!=2 || argv[1][0]!='/' || access(argv[1],X_OK)) return 1;
    umask(0077);
    for (bool bash : {false,true}) @autoreleasepool {
        WorkspaceServer server;
        if (int status=server.prepare(argv[1])) return status;
        if (!prepareShell(fs::path(server.config).parent_path(),bash)) return 1;
        if (!bash) {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
            if (!MTLCreateSystemDefaultDevice() || !NSScreen.mainScreen) return 77;
            [NSApp finishLaunching];
        }
        if (!run(server,bash)) return 1;
    }
    std::puts("Typed SSH passed with isolated zsh and Bash, version fallback, private transport, "
              "binary upload/download and remote image preview on a single login, "
              "split/tab recovery, original local shell, fresh split and second login");
}
