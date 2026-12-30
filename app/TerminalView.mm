#import "Language.h"
#import <QuartzCore/QuartzCore.h>
#import "TerminalView.h"
#import "Battery.h"
#import "CommandHints.h"
#import "CubeThemes.h"
#import "CommandPalette.h"
#import "SSHBridge.h"
#import "Renderer.hpp"
#import "Input.hpp"
#import "Mouse.hpp"
#include <cube/pty.hpp>
#include "SSHMaster.hpp"
#include "RemoteHistory.hpp"
#include <cube/output_job.hpp>
#include <cmath>
#include <mutex>

using namespace cube;
namespace {
enum class RemoteStatus { None, Waiting, Connecting, Reconnecting, Paused, Countdown, Disconnected };
struct Session {
    Terminal terminal{108,32};
    std::mutex mutex;
    Pty pty;
    FrameDemand demand;
    uint64_t revision = 0;
    std::string pendingCopy, remoteDirectory;
    Session() {
        terminal.reply = [this](std::string_view data) { pty.write(data); };
    }
    Modes modes() {
        std::lock_guard lock(mutex);
        auto& t = terminal;
        return {t.application_cursor,t.application_keypad,t.auto_newline,t.bracketed_paste,
                t.mouse_sgr,t.focus_events,t.screen.alternate(),t.mouse_mode};
    }
};
NSString* plainString(id obj) {
    return [obj isKindOfClass:NSAttributedString.class] ? [obj string] : obj;
}
std::string_view utf8(NSString* s) {
    const char* data = s.UTF8String;
    return data ? std::string_view(data,[s lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) : std::string_view{};
}
}

@interface TerminalView () <NSDraggingSource>
@end

@implementation TerminalView {
    std::unique_ptr<Session> _session, _localSession;
    SSHBridge* _bridge;
    std::unique_ptr<OutputJob> _historyJob;
    uint64_t _historyTicket, _historyRevision;
    int _desiredOffset;
    bool _historyCleared;
    std::unique_ptr<Renderer> _gpu;
    CAMetalLayer* _surface;
    CADisplayLink* _link;
    FramePacing _pacing;
    bool _acquiring, _interactive;
    dispatch_source_t _notifications, _pulse;
    id<CAMetalDrawable> _ready;
    Frame _frame;
    NSDictionary* _theme;
    CALayer* _remoteMarker;
    double _zoomDelta, _fontSize, _scale, _cw, _ch, _wheel, _wheelX;
    int _cols, _rows, _offset, _history;
    uint64_t _scrollCount;
    bool _closed, _selected, _dragging, _lastAlt, _pointerHidden;
    int _anchor, _extent;
    CFTimeInterval _lastDraw, _syncStart;
    CALayer* _thumb;
    NSTextField* _preedit;
    CommandHints* _hints;
    BOOL _suggestions;
    CFTimeInterval _hintUntil;
    NSInteger _hintExpected;
    NSRange _markedSelection;
    NSTrackingArea* _tracking;
    std::string _title;
    Launch _profile;
    RetryPolicy _retry;
    // Only the main thread transitions the connection, even for hidden tabs.
    uint64_t _generation;
    bool _queued, _scheduled, _automatic, _authenticating;
    RemoteStatus _remoteStatus;
    int _reconnectDelay;
    bool _disconnected, _allowClipboard, _optionMeta, _focused;
    MouseGesture _mouseGesture;
    bool _dragSelection, _dragThumb, _hoverLink;
    NSPoint _pressPoint;
    CGFloat _thumbGrab;
    NSURL* _pressedLink;
    std::string _directory;
}

- (instancetype)initWithFrame:(NSRect)bounds {
    return [self initWithFrame:bounds sharing:nil];
}

- (instancetype)initWithFrame:(NSRect)bounds sharing:(TerminalView*)peer {
    if (!(self = [super initWithFrame:bounds])) return nil;
    auto device = MTLCreateSystemDefaultDevice();
    _gpu = std::make_unique<Renderer>(device,peer ? peer->_gpu.get() : nullptr);
    if (!_gpu->ready()) return nil;
    _session = std::make_unique<Session>();
    _cols = 108;
    _rows = 32;
    _fontSize = 14;
    _surface = [CAMetalLayer layer];
    _surface.device = device;
    _surface.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _surface.opaque = YES;
    _surface.framebufferOnly = YES;
    _surface.maximumDrawableCount = 3;
    _surface.backgroundColor = [NSColor colorWithSRGBRed:16./255 green:20./255 blue:25./255 alpha:1].CGColor;
    self.layer = _surface;
    self.wantsLayer = YES;
    _thumb = [CALayer layer];
    _thumb.cornerRadius = 2;
    _thumb.backgroundColor = [NSColor colorWithWhite:0.8 alpha:0.4].CGColor;
    _thumb.hidden = YES;
    [_surface addSublayer:_thumb];
    _preedit = [NSTextField labelWithString:@""];
    _preedit.backgroundColor = [NSColor colorWithSRGBRed:0.15 green:0.24 blue:0.30 alpha:1];
    _preedit.drawsBackground = YES;
    _preedit.textColor = NSColor.whiteColor;
    _preedit.hidden = YES;
    [self addSubview:_preedit];
    [self registerForDraggedTypes:@[mouse::fileType, NSPasteboardTypeFileURL, NSPasteboardTypeString]];
    return self;
}

- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isOpaque { return _surface.opaque; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent*)event { return YES; }

- (BOOL)becomeFirstResponder {
    if (![super becomeFirstResponder]) return NO;
    [self.paneHost terminalDidFocus:self];
    return YES;
}

- (BOOL)resignFirstResponder {
    if (![super resignFirstResponder]) return NO;
    if (_focused) [self setPaneActive:NO dimmed:NO];
    if (self.hasMarkedText) {
        [self.inputContext discardMarkedText];
        [self unmarkText];
    }
    return YES;
}

- (BOOL)isRemote { return _profile.workspace!=nullptr; }
- (BOOL)filesAvailable {
    return !_closed && (!self.isRemote || (_retry.established && !_disconnected && !_automatic &&
                                          !_queued && !_authenticating && _remoteStatus==RemoteStatus::None));
}
- (NSString*)fileSourceKey {
    return self.isRemote ? [NSString stringWithUTF8String:_profile.workspace->fileSource.c_str()] : @"local";
}
- (BOOL)acceptsFileSource:(NSString*)key {
    return self.filesAvailable && [key isEqualToString:self.fileSourceKey];
}
- (NSString*)localDirectory {
    auto dir = _session->pty.workingDirectory();
    return dir.empty() ? NSHomeDirectory() : [NSString stringWithUTF8String:dir.c_str()] ?: NSHomeDirectory();
}

- (NSString*)themeHost { return [NSString stringWithUTF8String:_profile.host.c_str()] ?: @""; }
- (NSString*)themePort { return [NSString stringWithUTF8String:_profile.port.c_str()] ?: @""; }
- (NSDictionary*)theme { return [CubeThemes themeForHost:self.themeHost port:self.themePort]; }

- (void)policyChanged:(NSNotification*)note {
    if (_closed) return;
    NSString* setting=CubeThemes.effectivePerformanceMode;
    auto preference=[setting isEqual:@"performance"] ? PacingMode::Performance :
                    [setting isEqual:@"efficiency"] ? PacingMode::Efficiency : PacingMode::Auto;
    auto policy=effectivePacing(preference, CubeBattery.shouldConserve);
    if (policy==_pacing.mode()) return;
    // Keep PTY demand intact. The next snapshot must drain pending output
    // even if the old mode still had a drawable request in flight.
    [self suspendDrawing];
    _pacing.setMode(policy);
    [self updateRefreshRate];
    [self scheduleFrame];
}

- (void)themeChanged:(NSNotification*)note {
    if (_closed) return;
    [self policyChanged:note];
    _suggestions=[CubeThemes.settings[@"commandSuggestions"] boolValue];
    [self dismissHints];
    NSDictionary* next=self.theme;
    if (note && [_theme isEqual:next]) return;
    BOOL geometry=![_theme[@"size"] isEqual:next[@"size"]] || ![_theme[@"font"] isEqual:next[@"font"]] ||
        ![_theme[@"lh"] isEqual:next[@"lh"]];
    _theme=next;
    Palette palette;
    palette.fg=parseColor(next[@"fg"]);
    palette.bg=parseColor(next[@"bg"]);
    palette.cursor=parseColor(next[@"cursor"]);
    palette.selection=parseColor(next[@"sel"]);
    NSColor* selection=themeColor(next[@"sel"]);
    palette.selectionText=(.299*selection.redComponent+.587*selection.greenComponent+.114*selection.blueComponent>.52)
        ? 0x101419 : 0xffffff;
    for (size_t i=0;i<palette.ansi.size();i++) palette.ansi[i]=parseColor(next[@"ansi"][i]);
    {
        std::lock_guard lock(_session->mutex);
        _session->terminal.palette=palette;
    }
    int shape=[next[@"shape"] isEqual:@"bar"] ? 5 : [next[@"shape"] isEqual:@"line"] ? 3 : 1;
    double opacity=[next[@"mode"] isEqual:@"solid"] ? 1 : [next[@"tint"] doubleValue]/100;
    _gpu->setTheme(palette,shape,opacity);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _surface.opaque=opacity>=1;
    _surface.backgroundColor=_surface.opaque ? themeColor(next[@"bg"]).CGColor : nil;
    _thumb.backgroundColor=[themeColor(next[@"fg"]) colorWithAlphaComponent:.42].CGColor;
    if (self.isRemote && !_remoteMarker) {
        _remoteMarker=[CALayer layer];
        _remoteMarker.cornerRadius=1.5;
        _remoteMarker.frame=CGRectMake(4,12,3,24);
        [_surface addSublayer:_remoteMarker];
    }
    _remoteMarker.hidden=!self.isRemote;
    _remoteMarker.backgroundColor=themeColor(next[@"remote"]).CGColor;
    _preedit.backgroundColor=selection;
    _preedit.textColor=palette.selectionText==0xffffff ? NSColor.whiteColor : NSColor.blackColor;
    [CATransaction commit];
    if (geometry) {
        _fontSize=std::clamp([next[@"size"] doubleValue]+_zoomDelta,8.,36.);
        [self updateGeometry];
    } else [self requestFrame];
}

- (NSString*)statusTitle {
    switch (_remoteStatus) {
        case RemoteStatus::None: return nil;
        case RemoteStatus::Waiting: return CubeText(@"Waiting for SSH connection",@"等待 SSH 连接");
        case RemoteStatus::Connecting: return CubeText(@"Connecting…",@"正在连接…");
        case RemoteStatus::Reconnecting: return CubeText(@"Reconnecting…",@"正在重新连接…");
        case RemoteStatus::Paused: return CubeText(@"Reconnect paused · ⌘R to retry",@"重连已暂停 · 按 ⌘R 重试");
        case RemoteStatus::Disconnected: return CubeText(@"Disconnected · ⌘R to retry",@"连接已断开 · 按 ⌘R 重试");
        case RemoteStatus::Countdown:
            return [NSString stringWithFormat:CubeText(@"Reconnecting in %ds · attempt %u/6",@"%d 秒后重连 · 第 %u/6 次尝试"),
                             _reconnectDelay,_retry.attempts];
    }
}

- (NSString*)paneTitle {
    NSString* title = _title.empty() ? nil : [NSString stringWithUTF8String:_title.c_str()];
    if (_profile.location) {
        NSString* detail = self.statusTitle ?: title;
        if (!detail.length) return [NSString stringWithFormat:@"SSH %s",_profile.host.c_str()];
        return [NSString stringWithFormat:@"SSH %s  ·  %@",_profile.host.c_str(),detail];
    }
    return title ?: (_profile.session.empty() ? @"Cube" : [NSString stringWithUTF8String:_profile.session.c_str()]);
}

- (void)remoteStatus:(RemoteStatus)status {
    _remoteStatus = status;
    [self.paneHost terminalTitleChanged:self];
    [self.paneHost terminalConnectionChanged:self];
}

- (Launch)fileProfile {
    if (_profile.location) {
        std::lock_guard lock(_session->mutex);
        if (!_session->remoteDirectory.empty()) _profile.location->directory = _session->remoteDirectory;
    }
    return _profile;
}
- (Launch)tabProfile {
    return [self fileProfile].sibling();
}

- (BOOL)startSplitFrom:(TerminalView*)other {
    Launch next = [other tabProfile];
    _zoomDelta = other->_zoomDelta;
    _optionMeta = other->_optionMeta;
    if (next.host.empty()) _directory = other->_session->pty.workingDirectory();
    return [self start:&next];
}

- (BOOL)start:(const Launch*)profile {
    if (profile) _profile = *profile;
    if (!_profile.host.empty() && (!_profile.workspace || !_profile.location)) {
        errno = EINVAL;
        return NO;
    }
    // Both profiles synchronize sustained output. The optional interactive
    // path only changes presentation policy while input is active.
    _surface.displaySyncEnabled = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(themeChanged:) name:CubeThemeChanged object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(policyChanged:) name:CubePowerChanged object:nil];
    [self themeChanged:nil];
    _link = [self displayLinkWithTarget:self selector:@selector(displayTick:)];
    _link.paused = YES;
    [self updateRefreshRate];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    __weak TerminalView* weakView = self;
    _notifications = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD,0,0,dispatch_get_main_queue());
    dispatch_source_set_event_handler(_notifications, ^{ [weakView scheduleFrame]; });
    dispatch_activate(_notifications);
    {
        // One parked source per pane, armed only in Performance mode.
        _pulse = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,DISPATCH_TIMER_STRICT,dispatch_get_main_queue());
        dispatch_source_set_event_handler(_pulse, ^{
            TerminalView* view = weakView;
            if (!view || view->_closed || view->_link.paused || !view->_pacing.useTimer()) return;
            if (view->_session->demand.urgent() || view->_pacing.repeatDue(CACurrentMediaTime()))
                [view displayTick:view->_link];
        });
        dispatch_source_set_timer(_pulse,DISPATCH_TIME_FOREVER,DISPATCH_TIME_FOREVER,0);
        dispatch_activate(_pulse);
    }

    const char* integration = getenv("CUBE_SSH_INTEGRATION");
    if (_profile.command.empty() && (!integration || std::string_view(integration)!="0")) {
        _bridge = [[SSHBridge alloc] initWithForeground:^BOOL(pid_t pid) {
            TerminalView* view = weakView;
            return view && !view->_closed && !view->_localSession && view->_session->pty.foreground(pid);
        } login:^(const Launch& profile) {
            [weakView beginTypedSSH:profile];
        } interrupt:^{
            [weakView returnToShell:nil];
        }];
    }
    if (![self startChild]) {
        int code = errno;
        [self shutdown];
        errno = code;
        return NO;
    }
    return YES;
}

// The shell keeps its own PTY, process, terminal state and scrollback.
// In particular, a remote terminal reply can never be written to the local
// shell, even when an SSH attempt is cancelled in the middle of login.
- (void)switchGrid {
    [self cancelHistory];
    _historyCleared = false;
    _frame = {};
    _gpu->invalidateRows();
    _scrollCount = 0;
    _offset = _history = 0;
    _lastAlt = _selected = _dragging = false;
    _dragSelection = _dragThumb = false;
    _pressedLink = nil;
    _mouseGesture = {};
    _wheel = _wheelX = 0;
    _retry = {};
    _scheduled = _automatic = _disconnected = _queued = false;
    _title.clear();
    [self themeChanged:nil];
    {
        std::lock_guard lock(_session->mutex);
        auto& t = _session->terminal;
        _title = t.title;
        if (t.screen.cols()!=_cols || t.screen.rows()!=_rows) {
            t.screen.resizeReflow(_cols,_rows);
            _session->pty.resize(_cols,_rows);
        }
    }
    [self remoteStatus:RemoteStatus::None];
    [self requestFrame];
}

- (void)beginTypedSSH:(const Launch&)profile {
    if (_allowClipboard) [self toggleClipboard:nil];
    _localSession = std::move(_session);
    _session = std::make_unique<Session>();
    _profile = profile;
    [self switchGrid];
    if (![self startChild]) [self didExit:255];
}

- (void)finishTypedSSH:(int)status {
    if (!_localSession || _closed) return;
    ++_generation;
    [self endLogin];
    _session->pty.stop();
    if (_allowClipboard) [self toggleClipboard:nil];
    auto remote = std::move(_session);
    _session = std::move(_localSession);
    {
        std::lock_guard lock(_session->mutex);
        auto& grid = _session->terminal.screen;
        auto& source = remote->terminal.screen;
        // Import into the parked grid at its own width. Resizing the local
        // shell to a remote theme's font and back would lose history and
        // send a spurious SIGWINCH. switchGrid applies local metrics once.
        if (source.cols()!=grid.cols()) source.resizeReflow(grid.cols(),source.rows());
        int end = source.rows();
        // Discard transport footers. The local shell should see just one
        // connection-closed notice, as it would after an ordinary SSH job.
        if (!source.alternate() && _retry.established) {
            while (end>0) {
                auto row = source.row(end-1);
                std::u32string_view text(row.text,source.cols());
                text=text.substr(0,text.find_last_not_of(U' ')+1);
                if (!text.empty() && text!=U"[exited]" && text!=U"[detached]" &&
                    !(text.starts_with(U"Shared connection to ") && text.ends_with(U" closed."))) break;
                --end;
            }
        }
        grid.appendTranscript(source,end);
        std::string summary = CubeChinese() ? "与 " + _profile.host + " 的连接已关闭" :
                                             "Connection to " + _profile.host + " closed";
        if (status) summary += (CubeChinese() ? " (退出码 " : " (exit ") + std::to_string(status) + ")";
        _session->terminal.feed(summary + (CubeChinese() ? "。\r\n" : ".\r\n"));
    }
    _profile = {};
    [self switchGrid];
    [_bridge finish:status];
}

- (void)returnToShell:(id)sender { [self finishTypedSSH:130]; }

- (void)remoteReady:(BOOL)tmux pid:(const std::string&)pid generation:(uint64_t)generation {
    if (_closed || generation!=_generation) return;
    _profile.location->mode = tmux ? RemoteMode::Tmux : RemoteMode::Plain;
    _profile.location->pid = pid;
    if (!_retry.established && !_profile.source && _profile.sshConfig.empty() && _profile.sshOptions.empty()) {
        [CommandPalette rememberHost:[NSString stringWithUTF8String:_profile.host.c_str()]
                                port:[NSString stringWithUTF8String:_profile.port.c_str()]
                             session:[NSString stringWithUTF8String:_profile.session.c_str()]
                               plain:_profile.noTmux];
    }
    _profile.source.reset();
    // Keep backoff through short-lived logins, e.g. a broken login
    // profile that exits 255 immediately after the bootstrap marker.
    _retry.established = true;
    if (_retry.attempts) {
        __weak TerminalView* weakView = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC),dispatch_get_main_queue(), ^{
            TerminalView* view = weakView;
            if (view && view->_generation==generation && !view->_disconnected) view->_retry.connected();
        });
    }
    _automatic = _disconnected = false;
    [self remoteStatus:RemoteStatus::None];
}

- (BOOL)startChild {
    __weak TerminalView* weakView = self;
    const uint64_t generation = ++_generation;
    if (_profile.workspace) {
        if (!_profile.workspace->acquire((__bridge const void*)self)) {
            if (!_queued) [self remoteStatus:RemoteStatus::Waiting];
            _queued = true;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(), ^{
                TerminalView* view = weakView;
                if (!view || view->_closed || view->_generation!=generation) return;
                if (![view startChild]) [view didExit:255];
            });
            return YES;
        }
        _queued = false;
        if (!_profile.prepare(_automatic)) {
            _profile.workspace->release((__bridge const void*)self);
            errno = EINVAL;
            return NO;
        }
        [self remoteStatus:_automatic ? RemoteStatus::Reconnecting : RemoteStatus::Connecting];
        auto& workspace = *_profile.workspace;
        if (!workspace.master || !workspace.master->ready(workspace.socket)) {
            workspace.master.reset();
            unlink(workspace.socket.c_str());
            workspace.master = std::make_shared<SSHMaster>();
            auto args = _profile.args(true);
            SSHEnvironment env{_profile.sshAgent,_profile.sshPath};
            bool typed = !_profile.sshDirectory.empty();
            if (!workspace.master->start(_cols,_rows,args.data(),typed ? _profile.sshDirectory.c_str() : nullptr,
                                         typed ? &env : nullptr)) {
                int err = errno;
                workspace.master.reset();
                workspace.release((__bridge const void*)self);
                errno = err;
                return NO;
            }
            _authenticating = true;
            [self pollLogin];
            return YES;
        }
        workspace.release((__bridge const void*)self);
    }
    return [self startChannel];
}

- (void)pollLogin {
    auto& workspace = *_profile.workspace;
    auto& master = *workspace.master;
    auto result = master.status();
    auto prompt = master.takePrompt();
    if (!prompt.empty()) {
        _session->terminal.feed(prompt);
        [self requestFrame];
    }
    if (result>=0) {
        [self didExit:result ? result : 255];
        return;
    }
    if (master.ready(workspace.socket)) {
        _authenticating = false;
        workspace.release((__bridge const void*)self);
        if (![self startChannel]) [self didExit:255];
        return;
    }
    // Only poll while the login PTY is waiting for OpenSSH authentication.
    // Once the socket exists, normal channels use kqueue exclusively.
    __weak TerminalView* weakView = self;
    const uint64_t generation = _generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,25*NSEC_PER_MSEC),dispatch_get_main_queue(), ^{
        TerminalView* view = weakView;
        if (view && !view->_closed && view->_generation==generation && view->_authenticating)
            [view pollLogin];
    });
}

- (void)endLogin {
    if (!_authenticating) return;
    _authenticating = false;
    _profile.workspace->master.reset();
    _profile.workspace->release((__bridge const void*)self);
}

- (BOOL)startChannel {
    __weak TerminalView* weakView = self;
    const uint64_t generation = _generation;
    auto* s = _session.get();
    if (_profile.workspace) {
        // Parsing runs under s->mutex. A late callback from a closed or
        // cancelled PTY must never change another attempt's state.
        s->terminal.remote_info = [s,weakView,generation,signal=RemoteHandshake(_profile.token)]
                                   (std::string_view key, std::string_view body) mutable {
            if (key=="7") {
                auto path = oscDirectory(body);
                if (!path.empty()) s->remoteDirectory = std::move(path);
            } else if (signal.accept(body)) {
                bool tmux = signal.tmux;
                auto pid = signal.pid;
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakView remoteReady:tmux pid:pid generation:generation];
                });
            }
        };
    }
    auto args = _profile.args();
    // The worker never retains the view. stop() joins it before session destruction.
    auto source = _notifications;
    bool local = _profile.command.empty();
    bool typed = !_profile.sshDirectory.empty();
    const auto& directory = typed ? _profile.sshDirectory : _directory;
    SSHEnvironment env{_profile.sshAgent,_profile.sshPath};
    bool ok = s->pty.start(_cols,_rows,[s,source](std::string_view bytes) {
        bool wake;
        {
            std::lock_guard lock(s->mutex);
            ++s->revision;
            s->terminal.feed(bytes);
            wake = s->demand.publish();
        }
        if (wake) dispatch_source_merge_data(source,1);
    }, [weakView,generation,local](int status) {
        dispatch_async(dispatch_get_main_queue(), ^{
            TerminalView* view = weakView;
            if (!view || view->_closed) return;
            if (local && view->_localSession) [view.paneHost terminalDidExit:view];
            else if (local || view->_generation==generation) [view didExit:status];
        });
    },local ? nullptr : args.data(),directory.empty() ? nullptr : directory.c_str(),
      local ? [_bridge hooks] : nullptr,typed ? &env : nullptr);
    if (ok) [self requestFrame];
    return ok;
}

- (BOOL)validateMenuItem:(NSMenuItem*)item {
    if (item.action == @selector(returnToShell:)) return _localSession!=nullptr;
    if (item.action == @selector(reconnect:)) return _disconnected && !_automatic;
    if (item.action == @selector(stopReconnect:)) return _scheduled || _automatic;
    if (item.action == @selector(sshDetails:)) return _profile.workspace!=nullptr;
    if (item.action == @selector(toggleMeta:))
        item.state = _optionMeta ? NSControlStateValueOn : NSControlStateValueOff;
    if (item.action == @selector(toggleClipboard:))
        item.state = _allowClipboard ? NSControlStateValueOn : NSControlStateValueOff;
    if (item.action == @selector(copy:)) return _selected;
    return YES;
}

- (void)toggleMeta:(id)sender { _optionMeta = !_optionMeta; }

// Only the active, opted-in pane can write text. The worker coalesces pending
// copies under its existing mutex. It never accesses the system pasteboard.
- (void)toggleClipboard:(id)sender {
    _allowClipboard = !_allowClipboard;
    auto* s = _session.get();
    std::lock_guard lock(s->mutex);
    s->pendingCopy.clear();
    if (!_allowClipboard) s->terminal.clipboard_write = {};
    else s->terminal.clipboard_write = [s](std::string_view payload) {
        if (payload.size()<=128*1024) s->pendingCopy.assign(payload);
    };
}

- (void)sshDetails:(id)sender {
    if (!_profile.location) return;
    auto& location = *_profile.location;
    auto alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"SSH %s",_profile.host.c_str()];
    NSString* session = location.mode==RemoteMode::Plain ? CubeText(@"Plain SSH · processes cannot be restored",@"普通 SSH · 无法恢复进程")
        : [NSString stringWithFormat:CubeText(@"tmux session  %s",@"tmux 会话  %s"),location.name.c_str()];
    alert.informativeText = [NSString stringWithFormat:CubeText(@"%@\nPort  %@\n%@",@"%@\n端口  %@\n%@"),
        self.statusTitle ?: CubeText(@"Connected",@"已连接"),_profile.port.empty() ? CubeText(@"OpenSSH default",@"OpenSSH 默认值") :
        [NSString stringWithUTF8String:_profile.port.c_str()],session];
    if (location.mode==RemoteMode::Tmux) {
        [alert addButtonWithTitle:CubeText(@"Done",@"完成")];
        [alert addButtonWithTitle:CubeText(@"Copy Session Name",@"复制会话名称")];
    }
    if ([alert runModal]==NSAlertSecondButtonReturn) {
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:[NSString stringWithUTF8String:location.name.c_str()]
                                          forType:NSPasteboardTypeString];
    }
}

- (void)restartSSH:(BOOL)automatic {
    _scheduled = false;
    _automatic = automatic;
    _disconnected = automatic; // Manual login permits passwords and MFA in the PTY.
    _session->pty.stop();
    _session->terminal.resetForReconnect();
    _title.clear();
    _offset = 0;
    _selected = _dragging = false;
    if (![self startChild]) [self didExit:255];
}

- (void)reconnect:(id)sender {
    if (!_disconnected || _automatic || _closed) return;
    _retry.attempts = 0;
    [self restartSSH:NO];
}

- (void)stopReconnect:(id)sender {
    if (_closed || !(_scheduled || _automatic)) return;
    ++_generation;
    _scheduled = _automatic = _queued = false;
    _session->pty.stop();
    [self endLogin];
    [self remoteStatus:RemoteStatus::Paused];
    _session->terminal.feed(CubeChinese() ? "\r\n[已停止自动重连。按 ⌘R 重新连接。]\r\n" :
                            "\r\n[Automatic reconnect stopped. Press ⌘R to reconnect.]\r\n");
    [self requestFrame];
}

- (void)didExit:(int)status {
    if (_closed) return;
    [self cancelHistory];
    if (_profile.workspace) {
        [self endLogin];
        _profile.location->pid.clear();
        if (!_session->remoteDirectory.empty()) _profile.location->directory = _session->remoteDirectory;
    }
    if (_localSession && (status!=255 || !_retry.established)) {
        [self finishTypedSSH:status];
        return;
    }
    if (!status) { [self.paneHost terminalDidExit:self]; return; }
    _disconnected = _profile.workspace!=nullptr;
    _automatic = _queued = false;
    if (_allowClipboard) [self toggleClipboard:nil];
    const int delay = _disconnected ? _retry.next(status) : 0;
    std::string message = (CubeChinese() ? "[进程已退出，状态码 " : "[Process exited with status ") + std::to_string(status);
    if (delay) {
        _reconnectDelay = delay;
        [self remoteStatus:RemoteStatus::Countdown];
        _scheduled = true;
        __weak TerminalView* weakView = self;
        const uint64_t generation = _generation;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,int64_t(delay)*NSEC_PER_SEC),dispatch_get_main_queue(), ^{
            TerminalView* view = weakView;
            if (view && !view->_closed && view->_scheduled && view->_generation==generation)
                [view restartSSH:YES];
        });
    } else if (_disconnected) {
        if (status==73 && _profile.location->mode==RemoteMode::Tmux)
            message += CubeChinese() ? "。原 tmux 会话不可用。按 ⇧⌘K 新建会话。" : ". Original tmux session unavailable. Use ⇧⌘K for a new session.";
        else message += CubeChinese() ? "。按 ⌘R 重新连接。" : ". Press ⌘R to reconnect.";
        [self remoteStatus:RemoteStatus::Disconnected];
    }
    // Leave the last frame visible during automatic recovery. The title
    // carries progress so reconnect notices do not pollute scrollback.
    if (delay) return;
    if (_localSession) message += CubeChinese() ? " 按 Ctrl+C 返回本地终端。" : " Ctrl+C returns to the local shell.";
    {
        std::lock_guard lock(_session->mutex);
        auto& term = _session->terminal;
        term.feed("\030\033[?1049l\033[?6l\033[r\033[0m");
        term.synchronized_output = false;
        term.mouse_mode = 0;
        term.feed("\033[" + std::to_string(_rows) + ";1H\r\n" + message + "]\r\n");
        term.cursor_visible = false;
    }
    [self requestFrame];
}

- (void)requestStop {
    _session->pty.requestStop();
    if (_localSession) _localSession->pty.requestStop();
}

- (void)shutdown {
    if (_closed) return;
    _closed = true;
    [self dismissHints];
    [NSNotificationCenter.defaultCenter removeObserver:self name:CubeThemeChanged object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:CubePowerChanged object:nil];
    [self cancelHistory];
    ++_generation;
    _ready = nil;
    if (_pulse) dispatch_source_cancel(_pulse);
    [_link invalidate];
    _link = nil;
    if (_localSession) _localSession->pty.stop();
    [_bridge invalidate];
    _bridge = nil;
    _session->pty.stop();
    if (_profile.workspace) {
        [self endLogin];
        _profile.workspace.reset();
    }
    if (_notifications) dispatch_source_cancel(_notifications);
}

- (void)updateRefreshRate {
    NSScreen* screen = self.window.screen ?: NSScreen.mainScreen;
    float hz = _pacing.refreshRate(screen.maximumFramesPerSecond);
    _pacing.setRate(hz);
    if (_interactive) [self updatePulse];
    if (hz > 0) _link.preferredFrameRateRange = CAFrameRateRangeMake(hz,hz,hz);
}
- (void)updateVisibility {
    if (self.hidden || !(self.window.occlusionState & NSWindowOcclusionStateVisible))
        [self suspendDrawing];
    // Explicitly rearm even if the PTY was already dirty before hiding.
    [self requestFrame];
}

- (void)setPaneActive:(BOOL)active dimmed:(BOOL)dimmed {
    if (_closed) return;
    // The parent has the same background as Metal. Adjusting layer opacity
    // leaves the terminal palette and the application's selections intact.
    float opacity = dimmed ? 0.70f : 1.f;
    if (_surface.opacity != opacity) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _surface.opacity = opacity;
        [CATransaction commit];
    }
    if (_focused == active) return;
    _focused = active;
    if (!active) {
        [self dismissHints];
        _pointerHidden = false;
        if (_allowClipboard) [self toggleClipboard:nil];
    }
    if (_session->modes().focus) _session->pty.write(active ? "\033[I" : "\033[O");
    [self requestFrame];
}

- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (_surface && self.window) [self updateGeometry];
}
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    if (_surface && self.window) [self updateGeometry];
}
- (void)updateGeometry {
    [self dismissHints];
    _scale = self.window.backingScaleFactor ?: 1;
    NSString* font=_theme[@"font"] ?: @"";
    _gpu->setFont(_fontSize,_scale,font.UTF8String,_theme ? [_theme[@"lh"] doubleValue]/1.5 : 1.0);
    _preedit.font = (font.length ? [NSFont fontWithName:font size:_fontSize] : nil)
        ?: [NSFont monospacedSystemFontOfSize:_fontSize weight:NSFontWeightRegular];
    _cw = _gpu->cellWidth();
    _ch = _gpu->cellHeight();
    NSSize size = self.bounds.size;
    _surface.contentsScale = _scale;
    _surface.drawableSize = CGSizeMake(round(size.width*_scale),round(size.height*_scale));
    int cols = std::clamp(int((size.width-2*padding)/_cw),1,4096);
    int rows = std::clamp(int((size.height-2*padding)/_ch),1,4096);
    if (_cols != cols || _rows != rows) {
        [self cancelHistory];
        _cols = cols;
        _rows = rows;
        _offset = 0;
        _selected = _dragging = false;
        _dragSelection = _dragThumb = false;
        _pressedLink = nil;
        std::lock_guard lock(_session->mutex);
        _session->terminal.screen.resizeReflow(cols,rows);
        _session->pty.resize(cols,rows);
    }
    [self requestFrame];
}
- (void)zoomTo:(double)points {
    _fontSize=std::clamp(points,8.,36.);
    _zoomDelta=_fontSize-[_theme[@"size"] doubleValue];
    [self updateGeometry];
}
- (void)zoomIn:(id)sender { [self zoomTo:_fontSize+1]; }
- (void)zoomOut:(id)sender { [self zoomTo:_fontSize-1]; }
- (void)resetZoom:(id)sender { [self zoomTo:[_theme[@"size"] doubleValue]]; }

- (void)requestFrame {
    if (!_link || _closed) return;
    _session->demand.invalidate();
    [self scheduleFrame];
}

// A short, input-only pulse prevents the first reply from waiting for
// the next display tick. The output-only path stays synchronized by Metal.
- (void)updatePulse {
    if (!_pulse) return;
    if (_interactive && _pacing.useTimer()) {
        uint64_t ns = uint64_t(_pacing.period()*1e9);
        dispatch_source_set_timer(_pulse,dispatch_time(DISPATCH_TIME_NOW,ns),ns,100000);
    } else {
        dispatch_source_set_timer(_pulse,DISPATCH_TIME_FOREVER,DISPATCH_TIME_FOREVER,0);
    }
}

- (void)suspendDrawing {
    [self dismissHints];
    _link.paused = YES;
    _pacing.cancel();
    _ready = nil;
    if (_interactive) {
        _interactive = false;
        _surface.displaySyncEnabled = YES;
        [self updatePulse];
    }
}

- (void)scheduleFrame {
    if (!_link || _closed || _acquiring || !_session->demand.pending() || self.hidden || !self.window.isVisible) return;
    if (_lastDraw && !(self.window.occlusionState & NSWindowOcclusionStateVisible)) return;
    _link.paused = NO;
    auto now=CACurrentMediaTime();
    if (!_pacing.waitForTick(now,_lastDraw) &&
        (_session->demand.urgent() || _pacing.immediate(now))) [self displayTick:_link];
}

- (BOOL)matchesSurface:(id<CAMetalDrawable>)drawable {
    const CGSize size = _surface.drawableSize;
    return drawable && drawable.texture.width == size.width && drawable.texture.height == size.height;
}

- (void)displayTick:(CADisplayLink*)link {
    if (_closed || _acquiring) return;
    if (self.hidden || (_lastDraw && !(self.window.occlusionState & NSWindowOcclusionStateVisible))) {
        [self suspendDrawing];
        return;
    }
    const auto now = CACurrentMediaTime();
    if (_pacing.holding(now)) return;
    bool interactive = _pacing.interactive(now);
    if (interactive != _interactive) {
        _surface.displaySyncEnabled = !interactive;
        _interactive = interactive;
        [self updatePulse];
    }
    if (!_session->demand.pending()) {
        if (!interactive) {
            _ready = nil;
            link.paused = YES;
        }
        // Keep the slot free for delayed output (for example an SSH
        // echo) instead of submitting the old snapshot ahead of it.
        if (!interactive || !_pacing.repeatFrames() || _session->demand.awaitingReply() ||
            !_pacing.repeatDue(now)) return;
    }
    if (!_gpu->canSubmit()) return;
    _pacing.started(now);
    id<CAMetalDrawable> drawable = _ready;
    _ready = nil;
    if ([self matchesSurface:drawable]) {
        [self submitFrame:drawable];
    } else {
        [self fetchDrawable:NO];
    }
}

// Allow at most one reserved slot OR one outstanding acquisition per view.
// A reservation never takes a snapshot, acknowledges output or draws by itself.
- (void)fetchDrawable:(BOOL)reserve {
    if (_closed || _ready || _acquiring || _link.paused) return;
    _acquiring = true;
    CAMetalLayer* surface = _surface;
    __weak TerminalView* weakView = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE,0), ^{
        @autoreleasepool {
            id<CAMetalDrawable> drawable = [surface nextDrawable];
            dispatch_async(dispatch_get_main_queue(), ^{
                TerminalView* view = weakView;
                if (!view || view->_closed) return;
                view->_acquiring = false;
                if (view->_link.paused) {
                    [view scheduleFrame];
                    return;
                }
                // A resize may have won the race. Leave demand set for
                // the next display tick instead of retrying in a loop.
                if (![view matchesSurface:drawable]) return;
                if (reserve || view->_pacing.holding(CACurrentMediaTime())) {
                    view->_ready = drawable;
                    [view scheduleFrame];
                } else {
                    [view submitFrame:drawable];
                }
            });
        }
    });
}

- (void)submitFrame:(id<CAMetalDrawable>)drawable {
    // A deferred snapshot or a failed draw still has urgent demand.
    // Prefetching there would immediately call scheduleFrame in a loop.
    if ([self drawFrame:drawable] && _interactive) [self fetchDrawable:YES];
}

- (BOOL)drawFrame:(id<CAMetalDrawable>)drawable {
    if (self.hidden || (_lastDraw && !(self.window.occlusionState & NSWindowOcclusionStateVisible))) {
        [self suspendDrawing];
        return NO;
    }
    CFTimeInterval now = CACurrentMediaTime();
    // Keep the compositor active for a bounded period during typing. A
    // repeated frame reuses the last snapshot and never acknowledges new data.
    if (!_session->demand.pending()) {
        if (_interactive && _pacing.repeatFrames() && _pacing.interactive(now) &&
            !_session->demand.awaitingReply() && !_frame.lines.empty())
            return _gpu->draw(_frame,drawable.texture,drawable) != nil;
        return NO;
    }
    bool changedTitle = false;
    bool hintAllowed = false;
    std::string pending;
    {
        std::lock_guard lock(_session->mutex);
        auto& t = _session->terminal;
        if (t.synchronized_output) {
            if (!_syncStart) _syncStart = now;
            if (now-_syncStart < 0.15) {
                // Reuse the single available slot until the next tick.
                _ready = drawable;
                return NO;
            }
            t.synchronized_output = false;
        }
        _syncStart = 0;
        const auto& grid = t.screen;
        if (_lastAlt != grid.alternate()) {
            _lastAlt = grid.alternate();
            _offset = 0;
            _selected = _dragging = false;
        }
        _history = grid.history();
        int pushed = int(std::min<uint64_t>(grid.scroll_count()-_scrollCount,grid.history()+grid.rows()));
        _scrollCount = grid.scroll_count();
        if (_offset) _offset = std::min(_history,_offset+pushed);
        if (_selected || _dragging) {
            _anchor -= pushed*_cols;
            _extent -= pushed*_cols;
            if (std::max(_anchor,_extent) < -_history*_cols) _selected = _dragging = false;
            _anchor = std::max(_anchor,-_history*_cols);
            _extent = std::max(_extent,-_history*_cols);
        }
        _frame.capture(t,_offset);
        if (_hintUntil || _hints.superview)
            hintAllowed=t.bracketed_paste && !t.mouse_mode && !_lastAlt && !_offset && t.cursor_visible;
        _session->demand.captured();
        pending.swap(_session->pendingCopy);
        if (_title != t.title) {
            _title = t.title;
            changedTitle = true;
        }
    }
    if (_allowClipboard && _focused && !pending.empty()) {
        NSString* text = clipboardText(pending);
        if (text.length) {
            [NSPasteboard.generalPasteboard clearContents];
            [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];
        }
    }
    if (changedTitle) [self.paneHost terminalTitleChanged:self];
    _frame.focused = _focused;
    _frame.selectionStart = _selected ? std::min(_anchor,_extent)+_offset*_cols : -1;
    _frame.selectionEnd = _selected ? std::max(_anchor,_extent)+_offset*_cols+1 : -1;
    if (_offset || !_thumb.hidden) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _thumb.hidden = !_history || (!_offset && !_dragThumb);
        if (!_thumb.hidden) _thumb.frame = mouse::thumb(self.bounds.size,_rows,_history,_offset);
        [CATransaction commit];
    }
    if (!_preedit.hidden) [self positionPreedit];
    if (!_gpu->draw(_frame,drawable.texture,drawable)) {
        _session->demand.invalidate();
        return NO;
    }
    _lastDraw = now;
    if (_hintUntil || _hints.superview) {
        // The GPU submission never waits for a catalog search or AppKit layout.
        if (!hintAllowed || !_focused || self.hasMarkedText || _authenticating ||
            _disconnected || _queued || _selected) [self dismissHints];
        else {
            NSString* prefix=echoedCommand(_frame);
            // A partial echo or unrelated redraw must not enable an old
            // completion. Track only the expected length, never typed bytes.
            if (_hintUntil && (_hintUntil<now || !prefix)) [self dismissHints];
            else if (_hintUntil && NSInteger(prefix.length)==_hintExpected) {
                _hintUntil=0;
                [self showPrefix:prefix];
            } else if (!_hintUntil && ![_hints.prefix isEqual:prefix]) [self dismissHints];
        }
    }
    return YES;
}

- (BOOL)sendBytes:(std::string_view)data {
    if (data.empty()) return NO;
    if (_localSession && (_disconnected || _queued || _authenticating) && data=="\003") {
        [self returnToShell:nil];
        return YES;
    }
    if (_disconnected || _queued || _closed) { NSBeep(); return NO; }
    if (_authenticating) {
        if (_profile.workspace->master->write(data)) return YES;
        NSBeep();
        return NO;
    }
    _desiredOffset = 0;
    const bool expedite = _pacing.accelerate() && !_closed &&
        (self.window.occlusionState & NSWindowOcclusionStateVisible);
    if (expedite) _session->demand.expectReply();
    bool sent = _session->pty.write(data);
    if (!sent) NSBeep();
    else if (expedite) {
        const double wait = _pacing.input(CACurrentMediaTime(),_lastDraw);
        _link.paused = NO;
        if (wait>0) {
            __weak TerminalView* weakView = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,int64_t(wait*1e9)),dispatch_get_main_queue(), ^{
                TerminalView* view = weakView;
                if (view && !view->_closed && !view->_link.paused && view->_session->demand.pending())
                    [view displayTick:view->_link];
            });
        }
        // Reserve the drawable using the input policy. Waiting until the
        // first reply to change modes puts the key behind the scroll queue.
        if (!_interactive) {
            _surface.displaySyncEnabled = NO;
            _interactive = true;
            [self updatePulse];
            [self fetchDrawable:YES];
        }
    }
    if (_offset || _selected) {
        _offset = 0;
        _selected = _dragging = false;
        [self requestFrame];
    }
    // Repeated cursor requests may synchronously contact WindowServer.
    if (!_pointerHidden) {
        [NSCursor setHiddenUntilMouseMoves:YES];
        _pointerHidden = true;
    }
    return sent;
}
- (void)clearHistory:(id)sender {
    [self cancelHistory];
    // Clearing scrollback is local. Do not resurrect those lines on the
    // next scroll, or remove history from the user's remote tmux server.
    _historyCleared = true;
    {
        std::lock_guard lock(_session->mutex);
        _session->terminal.screen.erase_display(3,{});
    }
    _offset = 0;
    _selected = false;
    [self requestFrame];
}
- (uint64_t)commandGeneration { return _generation; }

- (void)awaitHintEcho:(NSInteger)delta {
    const auto now=CACurrentMediaTime();
    if (!_suggestions || !_focused || _authenticating || _closed || _lastAlt || _offset) return;
    if (!_hintUntil || now>_hintUntil) {
        NSString* prefix=echoedCommand(_frame);
        if (!prefix) { [self dismissHints]; return; }
        _hintExpected=prefix.length;
    }
    _hintExpected+=delta;
    if (_hintExpected<0 || _hintExpected>64) { [self dismissHints]; return; }
    _hintUntil=now+.5;
}

- (void)dismissHints {
    _hintUntil=0;
    if (_hints.superview) [_hints dismiss];
}

- (void)showPrefix:(NSString*)prefix {
    if (!_hints) {
        _hints=[[CommandHints alloc] initWithFrame:NSZeroRect];
        __weak TerminalView* weakView=self;
        _hints.insert=^(NSString* text) {
            TerminalView* view=weakView;
            if (view && view->_focused && !view->_hintUntil && view->_hints.superview &&
                [view->_hints.prefix isEqual:echoedCommand(view->_frame)]) [view insertShellCommand:text];
        };
    }
    [_hints showPrefix:prefix inView:self cursor:[self cursorRect] theme:_theme];
}

- (BOOL)isVimForeground {
    if (_closed || !_session || self.isRemote) return NO;
    auto name=_session->pty.foregroundProgram();
    return name=="vim" || name=="vi" || name=="nvim" || name=="view" ||
           name=="vimdiff" || name=="nvimdiff" || name=="Vim";
}

- (void)insertShellCommand:(NSString*)text {
    if (![text isKindOfClass:NSString.class] || !text.length || !mouse::singleLine(text) ||
        _closed || _disconnected || _authenticating || _queued || _offset || self.hasMarkedText) {
        NSBeep();
        return;
    }
    NSString* prefix=echoedCommand(_frame);
    bool ready=false, bracketed=false;
    {
        std::lock_guard lock(_session->mutex);
        auto& t=_session->terminal;
        auto& grid=t.screen;
        bracketed=t.bracketed_paste;
        ready=!grid.alternate() && !t.mouse_mode && t.cursor_visible &&
              grid.cols()==_frame.cols && grid.rows()==_frame.rows &&
              grid.y()*grid.cols()+grid.x()==_frame.cursor &&
              grid.row(grid.y()).version==_frame.lines[(_frame.base+grid.y())%_frame.rows].version;
    }
    // A palette can outlive a prompt. Refuse stale snapshots, hidden input
    // and non-matching command lines rather than erasing or merging them.
    if (!ready || self.isVimForeground || (_hintUntil && CACurrentMediaTime()<=_hintUntil) ||
        (!bracketed && (!prefix || _hints.superview)) ||
        (prefix.length && ![text hasPrefix:prefix])) {
        [self dismissHints];
        NSBeep();
        return;
    }
    if (prefix.length) text=[text substringFromIndex:prefix.length];
    [self dismissHints];
    [self.window makeFirstResponder:self];
    if (text.length) [self sendBytes:encodePaste(utf8(text),bracketed)];
}

- (void)keyDown:(NSEvent*)event {
    if (self.hasMarkedText) { [self interpretKeyEvents:@[event]]; return; }
    if ([_hints handleKey:event]) {
        if (!_hints.superview) _hintUntil=0;
        return;
    }
    auto flags = event.modifierFlags;
    if (flags & NSEventModifierFlagCommand) { [super keyDown:event]; return; }
    NSString* keys = event.charactersIgnoringModifiers;
    if (keys.length) {
        unichar key = [keys characterAtIndex:0];
        // An early accept must never fall through as Return while a remote
        // shell is still echoing the prefix.
        if (_hintUntil>=CACurrentMediaTime() && (flags & NSEventModifierFlagOption) &&
            (key=='\r' || key==NSEnterCharacter)) return;
        if ((flags & NSEventModifierFlagShift) && (key == NSPageUpFunctionKey || key == NSPageDownFunctionKey)) {
            [self scrollRows:key == NSPageUpFunctionKey ? _rows-1 : 1-_rows];
            return;
        }
        // Plain text still goes through AppKit for compose keys and IMEs.
        // It never needs the writer lock or the key-escape encoder.
        if (key >= 0x20 && key < 0x7f &&
            !(flags & (NSEventModifierFlagControl | NSEventModifierFlagNumericPad)) &&
            !(_optionMeta && (flags & NSEventModifierFlagOption))) {
            [self interpretKeyEvents:@[event]];
            return;
        }
        auto mode = _session->modes();
        mode.optionMeta = _optionMeta;
        auto bytes = encodeKey(key,unsigned(flags),mode);
        if (!bytes.empty()) {
            if (bytes=="\x7f" && _suggestions) {
                if ([self sendBytes:bytes]) [self awaitHintEcho:-1];
            } else {
                [self dismissHints];
                [self sendBytes:bytes];
            }
            return;
        }
    }
    [self interpretKeyEvents:@[event]];
}
- (void)paste:(id)sender {
    [self dismissHints];
    NSString* text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    if (!text.length) return;
    auto bytes = encodePaste(utf8(text),_session->modes().bracketed);
    [self sendBytes:bytes];
}
- (NSString*)selectedText {
    if (!_selected) return nil;
    std::u32string text;
    {
        std::lock_guard lock(_session->mutex);
        auto& grid = _session->terminal.screen;
        if (grid.alternate() != _lastAlt) return nil;
        int first = std::min(_anchor,_extent), last = std::max(_anchor,_extent);
        int delta = int(std::min<uint64_t>(grid.scroll_count()-_scrollCount,grid.history()+grid.rows()))*_cols;
        first = std::max(first-delta,-grid.history()*_cols);
        last -= delta;
        for (int i=first; i<=last;) {
            int col = (i%_cols + _cols)%_cols;
            int y = (i-col)/_cols;
            auto line = grid.row(y);
            int count = std::min(_cols-col,last-i+1);
            int end = col+count;
            if (col && !line.text[col]) --col;
            if (!line.wrapped || end < _cols)
                while (end>col && line.text[end-1]==U' ') --end;
            for (int x=col; x<end; ++x) {
                if (!line.text[x]) continue;
                text += line.text[x];
                if (line.has_combining) text += grid.combining(x,y);
            }
            i += count;
            if (i<=last && !line.wrapped) text += U'\n';
        }
    }
    return [[NSString alloc] initWithBytes:text.data() length:text.size()*4
                                  encoding:NSUTF32LittleEndianStringEncoding];
}
- (void)copy:(id)sender {
    NSString* s = [self selectedText];
    if (!s.length) return;
    NSPasteboard* board = NSPasteboard.generalPasteboard;
    [board clearContents];
    [board setString:s forType:NSPasteboardTypeString];
}
- (void)selectAll:(id)sender {
    _anchor = -_history*_cols;
    _extent = _rows*_cols-1;
    _selected = true;
    [self requestFrame];
}

- (BOOL)insertFilePaths:(NSArray<NSString*>*)paths {
    if (!self.filesAvailable) return NO;
    NSString* text = mouse::quotedPaths(paths);
    if (!text) return NO;
    return [self sendBytes:encodePaste(utf8(text),_session->modes().bracketed)];
}

// A remote path is meaningful only in its originating SSH workspace. Do
// not downgrade a rejected private drag to public text or local file URLs.
- (NSArray<NSString*>*)internalPaths:(id<NSDraggingInfo>)drag {
    if (!drag.draggingSource) return nil;
    NSMutableArray<NSString*>* paths = [NSMutableArray array];
    for (NSPasteboardItem* item in drag.draggingPasteboard.pasteboardItems) {
        NSDictionary* payload = [item propertyListForType:mouse::fileType];
        if (![payload isKindOfClass:NSDictionary.class] ||
            ![payload[@"source"] isKindOfClass:NSString.class] ||
            ![self acceptsFileSource:payload[@"source"]]) return nil;
        NSArray* files = payload[@"paths"];
        if (![files isKindOfClass:NSArray.class] || !files.count || files.count > 4096-paths.count) return nil;
        [paths addObjectsFromArray:files];
    }
    return paths.count ? paths : nil;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)drag {
    if (!self.filesAvailable || drag.draggingSource == self) return NSDragOperationNone;
    auto board = drag.draggingPasteboard;
    if ([board.types containsObject:mouse::fileType]) {
        if (![self internalPaths:drag]) return NSDragOperationNone;
    } else if ([board.types containsObject:NSPasteboardTypeFileURL]) {
        if (self.isRemote && !self.paneHost) return NSDragOperationNone;
    } else if (self.isRemote || !mouse::singleLine([board stringForType:NSPasteboardTypeString])) {
        return NSDragOperationNone;
    }
    auto mask = drag.draggingSourceOperationMask;
    return mask & NSDragOperationCopy ? NSDragOperationCopy : mask & NSDragOperationGeneric;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)drag {
    if (![self draggingEntered:drag]) return NO;
    auto board = drag.draggingPasteboard;
    [self.window makeFirstResponder:self];
    if ([board.types containsObject:mouse::fileType])
        return [self insertFilePaths:[self internalPaths:drag]];
    if ([board.types containsObject:NSPasteboardTypeFileURL]) {
        NSArray* urls = [board readObjectsForClasses:@[NSURL.class]
            options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
        NSMutableArray* paths = [NSMutableArray arrayWithCapacity:urls.count];
        for (NSURL* url in urls) {
            if (!url.isFileURL || !url.path.isAbsolutePath ||
                (url.host.length && ![url.host.lowercaseString isEqualToString:@"localhost"])) return NO;
            [paths addObject:url.path];
        }
        if (self.isRemote) return paths.count && [self.paneHost terminal:self offerUpload:paths];
        return [self insertFilePaths:paths];
    }
    if (self.isRemote) return NO;
    NSString* text = [board stringForType:NSPasteboardTypeString];
    return mouse::singleLine(text) && [self sendBytes:encodePaste(utf8(text),_session->modes().bracketed)];
}

- (NSDragOperation)draggingSession:(NSDraggingSession*)session
        sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    return NSDragOperationCopy;
}
- (void)dragSelectedText:(NSEvent*)event {
    NSString* text = [self selectedText];
    if (!text.length) return;
    NSString* preview = [text substringWithRange:[text rangeOfComposedCharacterSequencesForRange:
        NSMakeRange(0,std::min<NSUInteger>(text.length,80))]];
    NSSize size = NSMakeSize(240,24);
    auto image = [NSImage imageWithSize:size flipped:YES drawingHandler:^BOOL(NSRect rect) {
        [NSColor.windowBackgroundColor setFill];
        NSRectFill(rect);
        [preview drawInRect:NSInsetRect(rect,5,3) withAttributes:
            @{NSForegroundColorAttributeName:NSColor.labelColor}];
        return YES;
    }];
    auto item = [[NSDraggingItem alloc] initWithPasteboardWriter:text];
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    [item setDraggingFrame:NSMakeRect(p.x,p.y,size.width,size.height) contents:image];
    [self beginDraggingSessionWithItems:@[item] event:event source:self];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:
        NSTrackingMouseMoved|NSTrackingMouseEnteredAndExited|NSTrackingActiveInKeyWindow|NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:NSCursor.IBeamCursor];
}
- (int)cellForEvent:(NSEvent*)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    int col = std::clamp(int((point.x-padding)/_cw),0,_cols-1);
    int row = std::clamp(int((point.y-padding)/_ch),0,_rows-1);
    return row*_cols+col;
}
- (BOOL)report:(NSEvent*)event button:(int)button release:(BOOL)release {
    auto* session = _session.get();
    const auto mode = session->modes();
    if (!mode.mouse) {
        _mouseGesture = {};
        return NO;
    }
    const auto flags = event.modifierFlags;
    unsigned mods = 0;
    if (flags & NSEventModifierFlagShift) mods |= MouseGesture::Shift;
    if (flags & NSEventModifierFlagOption) mods |= MouseGesture::Option;
    if (flags & NSEventModifierFlagControl) mods |= MouseGesture::Control;
    const int cell = [self cellForEvent:event];
    return _mouseGesture.report(button,cell%_cols,cell/_cols,release,mods,mode,
        [session](std::string_view bytes) { return session->pty.write(bytes); });
}

- (NSURL*)linkForEvent:(NSEvent*)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(p,NSMakeRect(padding,padding,_cols*_cw,_rows*_ch)) ||
        _frame.cols!=_cols || _frame.rows!=_rows || _frame.historyOffset!=_offset) return nil;
    int cell = [self cellForEvent:event], row = cell/_cols;
    std::lock_guard lock(_session->mutex);
    auto& t = _session->terminal;
    if (t.mouse_mode && !(event.modifierFlags & NSEventModifierFlagShift)) return nil;
    auto& grid = t.screen;
    int delta = int(std::min<uint64_t>(grid.scroll_count()-_scrollCount,grid.history()+_rows));
    int y = row-_offset-delta;
    if (y < -grid.history() || grid.alternate()!=_lastAlt ||
        grid.row(y).version!=_frame.lines[(_frame.base+row)%_rows].version) return nil;
    return mouse::link(grid,cell%_cols,y);
}
- (void)openWebURL:(NSURL*)url {
    if (NSURL* safe = mouse::webURL(url.absoluteString)) [NSWorkspace.sharedWorkspace openURL:safe];
}
- (void)openLink:(NSMenuItem*)item { [self openWebURL:item.representedObject]; }
- (void)copyLink:(NSMenuItem*)item {
    NSURL* url = item.representedObject;
    if (!mouse::webURL(url.absoluteString)) return;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:url.absoluteString forType:NSPasteboardTypeString];
}

// Option-click is a short sequence of ordinary cursor motions. Never
// guess a character count across lines, non-ASCII text, or a child job.
- (BOOL)moveShellCursorToCell:(int)cell {
    if (_offset || _lastAlt || self.isRemote || !_profile.command.empty() ||
        _frame.cols!=_cols || _frame.rows!=_rows ||
        self.hasMarkedText || !_session->pty.foregroundShell()) return NO;
    std::string keys;
    {
        std::lock_guard lock(_session->mutex);
        auto& t = _session->terminal;
        auto& s = t.screen;
        if (!t.bracketed_paste || t.mouse_mode || s.alternate() || !t.cursor_visible ||
            cell/_cols!=s.y() || _frame.cursor!=s.y()*_cols+s.x()) return NO;
        auto row = s.row(s.y());
        if (row.has_combining || row.wrapped ||
            row.version!=_frame.lines[(_frame.base+s.y())%_rows].version) return NO;
        int target = cell%_cols;
        while (target>s.x() && row.text[target-1]==U' ') --target;
        auto motion = encodeKey(target<s.x() ? NSLeftArrowFunctionKey : NSRightArrowFunctionKey,
                                0, Modes{.cursor=t.application_cursor});
        for (int x=std::min(target,s.x()); x<std::max(target,s.x()); ++x) {
            if (row.text[x]<32 || row.text[x]>126) return NO;
            keys += motion;
        }
    }
    return !keys.empty() && [self sendBytes:keys];
}
- (void)mouseDown:(NSEvent*)event {
    [self dismissHints];
    [self.window makeFirstResponder:self];
    _dragSelection = _dragThumb = _dragging = false;
    _pressedLink = nil;
    if ([self report:event button:0 release:NO]) return;
    auto flags = event.modifierFlags;
    if (flags & NSEventModifierFlagControl) {
        if (NSMenu* menu = [self menuForEvent:event])
            [NSMenu popUpContextMenu:menu withEvent:event forView:self];
        return;
    }
    _pressPoint = [self convertPoint:event.locationInWindow fromView:nil];
    if (_history && _pressPoint.x >= self.bounds.size.width-10) {
        CGRect thumb = mouse::thumb(self.bounds.size,_rows,_history,_offset);
        _dragThumb = true;
        _thumbGrab = _pressPoint.y-CGRectGetMinY(thumb);
        if (_thumbGrab<0 || _thumbGrab>thumb.size.height) {
            _thumbGrab = thumb.size.height/2;
            [self mouseDragged:event];
        }
        return;
    }
    int i = [self cellForEvent:event];
    if (flags & NSEventModifierFlagCommand) {
        _pressedLink = [self linkForEvent:event];
        if (_pressedLink) return;
    }
    if ((flags & NSEventModifierFlagOption) && !(flags & NSEventModifierFlagShift) &&
        [self moveShellCursorToCell:i]) return;
    int point = i-_offset*_cols;
    if (_selected && event.clickCount==1) {
        if (flags & NSEventModifierFlagShift) {
            _extent = point;
            _dragging = true;
            [self requestFrame];
            return;
        }
        if (point>=std::min(_anchor,_extent) && point<=std::max(_anchor,_extent)) {
            _dragSelection = true;
            return;
        }
    }
    _anchor = _extent = point;
    _dragging = true;
    _selected = event.clickCount>=2;
    if (_selected && _frame.historyOffset==_offset && !_frame.lines.empty() && _frame.cols==_cols && _frame.rows==_rows) {
        auto& line = _frame.lines[(_frame.base+i/_cols)%_rows];
        int a = i%_cols, b = a;
        if (event.clickCount==2) {
            auto word = [](char32_t c) { return c>127 || !c || c==U'_' ||
                (c>=U'0' && c<=U'9') || (c>=U'a' && c<=U'z') || (c>=U'A' && c<=U'Z'); };
            bool type = word(line.cells[a].cp);
            while (a>0 && word(line.cells[a-1].cp)==type) --a;
            while (b<_cols-1 && word(line.cells[b+1].cp)==type) ++b;
        } else { a=0; b=_cols-1; }
        _anchor += a-i%_cols;
        _extent += b-i%_cols;
    }
    [self requestFrame];
}
- (void)mouseDragged:(NSEvent*)event {
    _pointerHidden = false;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    if (_dragThumb) {
        if (!_history) return;
        auto size = self.bounds.size;
        double travel = size.height-mouse::thumb(size,_rows,_history,_offset).size.height;
        if (travel>0) {
            double position = std::clamp((point.y-_thumbGrab)/travel,0.,1.);
            [self scrollRows:int(std::round((1.-position)*_history))-_offset];
        }
        return;
    }
    if (_dragSelection || _pressedLink) {
        if (std::hypot(point.x-_pressPoint.x,point.y-_pressPoint.y)<3) return;
        _pressedLink = nil;
        if (_dragSelection && _selected) [self dragSelectedText:event];
        _dragSelection = false;
        return;
    }
    if (!_dragging) { [self report:event button:32 release:NO]; return; }
    if (point.y<0) [self scrollRows:1];
    if (point.y>self.bounds.size.height) [self scrollRows:-1];
    _extent = [self cellForEvent:event]-_offset*_cols;
    _selected = true;
    [self requestFrame];
}
- (void)mouseUp:(NSEvent*)event {
    if (_dragThumb || _dragSelection) {
        if (_dragSelection) _selected = false;
        _dragThumb = _dragSelection = false;
        [self requestFrame];
    } else if (_pressedLink) {
        NSURL* link = _pressedLink;
        _pressedLink = nil;
        if ([link isEqual:[self linkForEvent:event]]) [self openWebURL:link];
    } else if (!_dragging) [self report:event button:0 release:YES];
    _dragging = false;
}
- (NSMenu*)menuForEvent:(NSEvent*)event {
    if (_session->modes().mouse && !(event.modifierFlags & NSEventModifierFlagShift)) return nil;
    NSMenu* menu = [NSMenu new];
    if (NSURL* link = [self linkForEvent:event]) {
        auto open = [menu addItemWithTitle:CubeText(@"Open Link",@"打开链接") action:@selector(openLink:) keyEquivalent:@""];
        auto copy = [menu addItemWithTitle:CubeText(@"Copy Link",@"复制链接") action:@selector(copyLink:) keyEquivalent:@""];
        open.representedObject = copy.representedObject = link;
        open.target = copy.target = self;
        [menu addItem:NSMenuItem.separatorItem];
    }
    [menu addItemWithTitle:CubeText(@"Copy",@"复制") action:@selector(copy:) keyEquivalent:@"c"].target = self;
    [menu addItemWithTitle:CubeText(@"Paste",@"粘贴") action:@selector(paste:) keyEquivalent:@"v"].target = self;
    [menu addItemWithTitle:CubeText(@"Select All",@"全选") action:@selector(selectAll:) keyEquivalent:@"a"].target = self;
    NSInteger firstPaneItem = menu.numberOfItems;
    [self.paneHost addPaneItemsToMenu:menu];
    for (NSInteger i=firstPaneItem; i<menu.numberOfItems; ++i) {
        auto item = [menu itemAtIndex:i];
        if (item.action && !item.target) item.target = self.paneHost;
    }
    [menu addItem:NSMenuItem.separatorItem];
    auto files = [menu addItemWithTitle:CubeText(@"Show Files",@"显示文件栏") action:NSSelectorFromString(@"toggleFiles:") keyEquivalent:@"E"];
    files.target = self.paneHost;
    [menu addItemWithTitle:CubeText(@"Command & Vim Guide…",@"命令指南与 Vim 操作…") action:NSSelectorFromString(@"showCommandHints:")
             keyEquivalent:@"L"].target = NSApp.delegate;
    [menu addItemWithTitle:CubeText(@"Keyboard Shortcuts…",@"快捷键…") action:NSSelectorFromString(@"showShortcuts:")
             keyEquivalent:@"/"].target = NSApp.delegate;
    return menu;
}
- (void)rightMouseDown:(NSEvent*)event {
    [self.window makeFirstResponder:self];
    if ([self report:event button:2 release:NO]) return;
    if (NSMenu* menu = [self menuForEvent:event])
        [NSMenu popUpContextMenu:menu withEvent:event forView:self];
}
- (void)rightMouseUp:(NSEvent*)e { [self report:e button:2 release:YES]; }
- (void)rightMouseDragged:(NSEvent*)e {
    _pointerHidden = false;
    [self report:e button:34 release:NO];
}
- (void)otherMouseDown:(NSEvent*)e {
    [self.window makeFirstResponder:self];
    [self report:e button:1 release:NO];
}
- (void)otherMouseUp:(NSEvent*)e { [self report:e button:1 release:YES]; }
- (void)otherMouseDragged:(NSEvent*)e {
    _pointerHidden = false;
    [self report:e button:33 release:NO];
}
- (void)mouseEntered:(NSEvent*)e { _pointerHidden = false; }
- (void)mouseExited:(NSEvent*)e { _pointerHidden = _hoverLink = false; }
- (void)mouseMoved:(NSEvent*)e {
    _pointerHidden = false;
    [self report:e button:35 release:NO];
    bool hand = (e.modifierFlags & NSEventModifierFlagCommand) && [self linkForEvent:e];
    if (hand != _hoverLink) {
        _hoverLink = hand;
        [(hand ? NSCursor.pointingHandCursor : NSCursor.IBeamCursor) set];
    }
}
- (void)cancelHistory {
    ++_historyTicket;
    _historyJob.reset();
    _historyRevision = 0;
    _desiredOffset = 0;
}

// When a burst scrolls more than a screenful, tmux can send just its last
// viewport. A non-PTY channel can retrieve the missing history on demand.
// Never run the capture in the foreground shell or feed its bytes to it.
- (void)fetchHistory {
    if (_historyJob || _historyCleared || _closed || _disconnected || !_retry.established || !_profile.location ||
        _profile.location->mode!=RemoteMode::Tmux || !managedSession(_profile.location->name)) return;
    uint64_t revision;
    {
        std::lock_guard lock(_session->mutex);
        revision = _session->revision;
        if (revision==_historyRevision || _session->terminal.screen.alternate()) return;
    }
    auto args = _profile.args();
    auto tty = std::find_if(args.begin(),args.end()-1,[](const char* a) { return std::string_view(a)=="-tt"; });
    if (tty==args.end()-1) return;
    *tty = "-T";
    auto command = remoteHistory(_profile.location->name,10000);
    if (command.empty()) return;
    args[args.size()-2] = command.c_str();
    SSHEnvironment env{_profile.sshAgent,_profile.sshPath};
    bool typed = !_profile.sshDirectory.empty();
    _desiredOffset = _offset;
    const auto ticket = ++_historyTicket;
    int cols = _cols;
    __weak TerminalView* weakView = self;
    _historyJob = std::make_unique<OutputJob>();
    bool started = _historyJob->start(args.data(),typed ? _profile.sshDirectory.c_str() : nullptr,
        typed ? &env : nullptr,[weakView,revision,ticket,cols](std::string output) {
            // A close or resize can join the output job immediately, even
            // while a large scrollback is still being decoded.
            auto bytes = std::make_shared<std::string>(std::move(output));
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
                // Parse in isolation. The parser has no reply,
                // clipboard or SSH callbacks and never sees a live PTY.
                std::shared_ptr<Terminal> snapshot;
                if (!bytes->empty()) {
                    auto text = historyText(*bytes);
                    if (!text.empty()) {
                        snapshot = std::make_shared<Terminal>(cols,1);
                        snapshot->feed(text);
                    }
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    TerminalView* view = weakView;
                    if (!view || view->_historyTicket!=ticket || view->_closed) return;
                    view->_historyJob.reset();
                    if (!snapshot || !view->_desiredOffset || view->_selected || view->_dragging) return;
                    auto& session = *view->_session;
                    {
                        std::lock_guard lock(session.mutex);
                        auto& screen = session.terminal.screen;
                        if (session.revision!=revision || !screen.replaceHistory(snapshot->screen)) return;
                        view->_historyRevision = revision;
                        view->_history = screen.history();
                        view->_offset = std::min(view->_desiredOffset,view->_history);
                    }
                    [view requestFrame];
                });
            });
        });
    if (!started) [self cancelHistory];
}

- (void)scrollRows:(int)n {
    if (n>0 && !_offset) [self fetchHistory];
    if (_historyJob) _desiredOffset = std::clamp(_desiredOffset+n,0,10000);
    _offset = std::clamp(_offset+n,0,_history);
    [self requestFrame];
}
- (void)scrollWheel:(NSEvent*)event {
    [self dismissHints];
    if (_closed || !_cw || !_ch) return;
    if (event.phase & (NSEventPhaseBegan|NSEventPhaseCancelled)) _wheel = _wheelX = 0;
    auto steps = [&](double delta, double cell, double& remainder) {
        double amount = delta * (event.hasPreciseScrollingDeltas ? 1./cell : 3.);
        remainder = std::clamp(remainder+amount,-100.,100.);
        int count = int(remainder);
        remainder -= count;
        return count;
    };
    int n = steps(event.scrollingDeltaY,_ch,_wheel);
    bool local = event.modifierFlags & NSEventModifierFlagShift;
    if (local) {
        if (n) [self scrollRows:n];
        return;
    }
    if (!n && !event.scrollingDeltaX) return;
    Modes mode = _session->modes();
    if (mode.mouse) {
        for (int i=0; i<abs(n); ++i) [self report:event button:n>0 ? 64 : 65 release:NO];
        int horizontal = steps(event.scrollingDeltaX,_cw,_wheelX);
        for (int i=0; i<abs(horizontal); ++i) [self report:event button:horizontal>0 ? 66 : 67 release:NO];
    } else if (!n) return;
    else if (mode.alt) {
        auto seq = encodeKey(n>0 ? NSUpArrowFunctionKey : NSDownArrowFunctionKey,0,mode);
        for (int i=0; i<abs(n); ++i) _session->pty.write(seq);
    } else [self scrollRows:n];
}

// NSTextInputClient keeps marked text local until the IME commits it.
- (BOOL)hasMarkedText { return !_preedit.hidden; }
- (NSRange)markedRange {
    return self.hasMarkedText ? NSMakeRange(0,_preedit.stringValue.length) : NSMakeRange(NSNotFound,0);
}
- (NSRange)selectedRange { return self.hasMarkedText ? _markedSelection : NSMakeRange(0,0); }
- (void)unmarkText { _preedit.hidden = YES; _preedit.stringValue = @""; }
- (void)insertText:(id)text replacementRange:(NSRange)range {
    if (self.hasMarkedText) [self unmarkText];
    auto bytes=utf8(plainString(text));
    if ([self sendBytes:bytes] && _suggestions) [self awaitHintEcho:bytes.size()];
}
- (void)doCommandBySelector:(SEL)selector {
    [self dismissHints];
    if (selector == @selector(insertNewline:)) [self sendBytes:"\r"];
    else if (selector == @selector(deleteBackward:)) [self sendBytes:"\x7f"];
    else if (selector == @selector(cancelOperation:)) [self sendBytes:"\x1b"];
    else if (selector == @selector(insertTab:)) [self sendBytes:"\t"];
}
- (NSRect)cursorRect {
    int i = std::max(0,_frame.cursor);
    return NSMakeRect(padding+(i%_cols)*_cw,padding+(i/_cols)*_ch,_cw,_ch);
}
- (void)positionPreedit {
    auto rect = [self cursorRect];
    [_preedit sizeToFit];
    rect.size.width = std::min(self.bounds.size.width,_preedit.frame.size.width+6);
    rect.origin.x = std::min(rect.origin.x,self.bounds.size.width-rect.size.width);
    _preedit.frame = rect;
}
- (void)setMarkedText:(id)text selectedRange:(NSRange)selection replacementRange:(NSRange)range {
    [self dismissHints];
    _preedit.stringValue = plainString(text);
    _markedSelection = selection;
    _preedit.hidden = !_preedit.stringValue.length;
    [self positionPreedit];
}
- (NSArray<NSAttributedStringKey>*)validAttributesForMarkedText { return @[]; }
- (nullable NSAttributedString*)attributedSubstringForProposedRange:(NSRange)range
                                                      actualRange:(NSRangePointer)actual {
    if (!self.hasMarkedText || NSMaxRange(range)>_preedit.stringValue.length) return nil;
    if (actual) *actual = range;
    return [_preedit.attributedStringValue attributedSubstringFromRange:range];
}
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual {
    if (actual) *actual = range;
    NSRect r = self.hasMarkedText ? _preedit.frame : [self cursorRect];
    return [self.window convertRectToScreen:[self convertRect:r toView:nil]];
}
- (NSUInteger)characterIndexForPoint:(NSPoint)point { return NSNotFound; }
@end
