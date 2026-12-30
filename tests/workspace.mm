// Exercise the actual AppKit pane host, OpenSSH multiplexing and remote tmux
// shells. All input goes through TerminalView, including the exit commands.
#import "PaneView.h"
#import <Metal/Metal.h>
#include "workspace_server.hpp"
#include <cube/pty.hpp>
#include <chrono>
#include <cstdio>
#include <fstream>
#include <sys/stat.h>

namespace {
using namespace std::chrono_literals;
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
bool until(WorkspaceServer& server, Predicate done, bool serviceSSH = true) {
    auto deadline = Clock::now() + 8s;
    while (Clock::now() < deadline) @autoreleasepool {
        if (serviceSSH && !server.poll()) return false;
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
        return !pane.hidden && [pane.paneTitle containsString:@"SSH fixture"] &&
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

bool run(WorkspaceServer& server) {
    Tab primary{}, tab{};
    auto failure = [&](const char* reason, int line) {
        std::fprintf(stderr, "Workspace line %d failed (%s), auth=%d exec=%d ready=%d exits=%d\n",
            line, reason, server.authenticated, server.commands, server.ready, server.exits);
        for (PaneView* host : {primary.host, tab.host}) {
            if (host) std::fprintf(stderr, "panes=%zu title=%s\n",
                size_t(host.paneCount), host.activePane.paneTitle.UTF8String);
        }
        return false;
    };
#define CHECK(expr) do { if (!(expr)) return failure(#expr, __LINE__); } while (false)

    cube::Launch profile;
    profile.host = "fixture";
    profile.sshConfig = server.config;
    CHECK(profile.build() && primary.start(profile, true));
    auto host = primary.host;
    TerminalView* a = host.activePane;
    auto asked = server.home + "/asked";
    CHECK(until(server, [&] { return access(asked.c_str(), F_OK) == 0; }));
    type(a, @"reply\r");
    Shell first, inherited, second, third, resumed;
    CHECK(probe(server, a, @"first", first, @"cd 'with spaces' && "));
    CHECK(first.cwd == server.home + "/with spaces");

    [host splitRight:nil];
    TerminalView* b = host.activePane;
    CHECK(b && b != a && host.paneCount == 2);
    CHECK(probe(server, b, @"split", inherited));
    CHECK(inherited.cwd == first.cwd && inherited.pid != first.pid && inherited.session != first.session);
    CHECK(probe(server, b, @"second", second, @"cd ../'tab space' && "));
    CHECK(second.cwd == server.home + "/tab space" && second.pid == inherited.pid);

    cube::Launch sibling = [host.activePane tabProfile];
    CHECK(sibling.host == profile.host && sibling.sshConfig == server.config);
    CHECK(sibling.workspace && sibling.workspace == profile.workspace);
    std::weak_ptr workspace = sibling.workspace;
    const auto socket = sibling.workspace->socket;
    CHECK(tab.start(sibling, false));
    // The test must not keep the master alive once the last pane closes.
    profile = {};
    sibling = {};
    TerminalView* c = tab.host.activePane;
    CHECK(probe(server, c, @"third", third));
    CHECK(third.cwd == second.cwd && third.pid != first.pid && third.pid != second.pid);
    CHECK(third.session != first.session && third.session != second.session);
    CHECK(server.authenticated == 1 && server.commands == 3 && !server.exits);
    CHECK(access(socket.c_str(), F_OK) == 0);

    server.drop();
    // No reconnect action is sent here. Cube must recover all three panes.
    CHECK(until(server, [&] { return server.ready == 6; }));
    CHECK(server.authenticated == 2 && server.commands == 6 && !server.exits);
    CHECK(host.paneCount == 2 && host.activePane == b && tab.host.activePane == c);
    CHECK(probe(server, a, @"resumeA", resumed) && resumed == first);
    CHECK(probe(server, b, @"resumeB", resumed) && resumed == second);
    CHECK(probe(server, c, @"resumeC", resumed) && resumed == third);

    // Hold the new connection at the listener. The first pane starts an
    // OpenSSH handshake while the others wait on the shared workspace.
    server.drop();
    TerminalView* paused = nil;
    CHECK(until(server, [&] {
        for (TerminalView* pane : {a, b, c}) {
            if ([pane.paneTitle containsString:@"Waiting for SSH connection"]) {
                paused = pane;
                break;
            }
        }
        return paused != nil;
    }, false));
    NSMenu* menu = [NSMenu new];
    auto stop = [menu addItemWithTitle:@"Stop" action:@selector(stopReconnect:) keyEquivalent:@""];
    auto retry = [menu addItemWithTitle:@"Reconnect" action:@selector(reconnect:) keyEquivalent:@"r"];
    stop.target = retry.target = paused;
    CHECK([paused validateMenuItem:stop] && ![paused validateMenuItem:retry]);
    [paused stopReconnect:stop];
    CHECK(![paused validateMenuItem:stop] && [paused validateMenuItem:retry]);
    CHECK(until(server, [&] { return server.ready == 8; }));
    auto pastQueueTimer = Clock::now() + 350ms;
    CHECK(until(server, [&] { return Clock::now() >= pastQueueTimer; }));
    CHECK(server.authenticated == 3 && server.commands == 8);
    CHECK([paused.paneTitle containsString:@"Reconnect paused"]);
    auto key = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
        modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:paused.window.windowNumber
        context:nil characters:@"r" charactersIgnoringModifiers:@"r" isARepeat:NO keyCode:15];
    CHECK([menu performKeyEquivalent:key]);
    CHECK(until(server, [&] { return server.ready == 9; }));
    CHECK(server.authenticated == 3 && server.commands == 9);
    CHECK(probe(server, a, @"retryA", resumed) && resumed == first);
    CHECK(probe(server, b, @"retryB", resumed) && resumed == second);
    CHECK(probe(server, c, @"retryC", resumed) && resumed == third);

    // The first channel may belong to any of the panes after a reconnect.
    // Its PTY must not own the shared ProxyCommand's controlling terminal.
    TerminalView* leaving = server.firstSession == first.session ? a :
                            server.firstSession == second.session ? b :
                            server.firstSession == third.session ? c : nil;
    CHECK(leaving);
    type(leaving, @"exit\r");
    CHECK(until(server, [&] {
        return server.exits == 1 && (leaving == c ? !tab.window.isVisible : host.paneCount == 1);
    }));
    CHECK(host.activePane == (leaving == b ? a : b) && primary.window.isVisible);
    if (leaving != a) CHECK(probe(server, a, @"survivorA", resumed) && resumed == first);
    if (leaving != b) CHECK(probe(server, b, @"survivorB", resumed) && resumed == second);
    if (leaving != c) CHECK(probe(server, c, @"survivorC", resumed) && resumed == third);
    CHECK(server.authenticated == 3 && server.commands == 9 && server.exits == 1);
    for (TerminalView* pane : {a, b, c})
        if (pane != leaving) type(pane, @"exit\r");
    CHECK(until(server, [&] {
        return server.exits == 3 && !primary.window.isVisible && !tab.window.isVisible;
    }));
    auto afterRetry = Clock::now() + 1500ms;
    CHECK(until(server, [&] { return Clock::now() >= afterRetry; }));
    CHECK(server.authenticated == 3 && server.commands == 9);
    CHECK(workspace.expired() && access(socket.c_str(), F_OK) != 0);
#undef CHECK
    return true;
}
} // namespace

int main(int argc, char** argv) {
    cube::Pty::handleSpawn(argc, argv);
    if (argc != 2 || argv[1][0] != '/' || access(argv[1], X_OK) != 0) return 1;
    umask(0077);
    WorkspaceServer server;
    if (int result = server.prepare(argv[1])) {
        std::fprintf(stderr, "Workspace setup %s\n", result == 77 ? "denied local Unix socket" : "failed");
        return result;
    }
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!MTLCreateSystemDefaultDevice() || !NSScreen.mainScreen) return 77;
        [NSApp finishLaunching];
        if (!run(server)) return 1;
    }
    std::puts("OpenSSH workspace passed: three tmux sessions, one transport per connection, "
              "split/tab directories, automatic recovery, cancellation, manual retry and clean exit");
}
