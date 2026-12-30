#import "Language.h"
#import "view_snapshot.h"
#import "CommandHints.h"
#import "CommandGuide.h"
#import "CommandPalette.h"
#import "CubeThemes.h"
#import "PaneView.h"
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <cube/pty.hpp>
#include <cassert>
#include <cstring>
#include <termios.h>
#include <unistd.h>

@interface GuideTerminal : TerminalView
@end
@implementation GuideTerminal
- (TerminalView*)activePane { return self; }
@end
static NSPanel* guidePanel;
@interface GuidePalette : CommandPalette
@end
@implementation GuidePalette
- (void)showPanel:(NSPanel*)window {
    guidePanel=window;
    window.ignoresMouseEvents=YES;
    window.alphaValue=0;
    [window orderFrontRegardless];
}
@end

// Exercise an actual PTY with a predictable prompt and no user shell files.
static int shell() {
    termios t{};
    if (tcgetattr(0,&t)) return 2;
    cfmakeraw(&t);
    if (tcsetattr(0,TCSANOW,&t)) return 3;
    constexpr auto prompt="\033[?2004h\rcube % ";
    dprintf(1,"%s\033]2;ready\007",prompt);
    bool privateInput=false, pasted=false;
    std::string input;
    char c;
    while (read(0,&c,1)==1) {
        if (privateInput) {
            if (c=='i') dprintf(1,"\033]2;private\007");
            continue;
        }
        if (c==27) {
            char seq[5]{};
            for (auto& b:seq) if (read(0,&b,1)!=1) return 4;
            if (!memcmp(seq,"[200~",5)) pasted=true;
            else if (!memcmp(seq,"[201~",5)) dprintf(1,"\033]2;inserted-%s\007",input.c_str());
            else return 5;
        } else if (c=='\r') {
            dprintf(1,"\r\n%s\033]2;run-%s\007",prompt,input.c_str());
            input.clear();
        } else if (c=='!') {
            privateInput=true;
            dprintf(1,"\033[?2004l\r\nPassword: \033]2;asking\007");
        } else {
            input+=c;
            if (write(1,&c,1)!=1) return 6;
        }
    }
    return pasted ? 0 : 7;
}

static void until(BOOL (^ready)(),int line) {
    auto end=[NSDate dateWithTimeIntervalSinceNow:4];
    while (!ready() && end.timeIntervalSinceNow>0) @autoreleasepool {
        auto event=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:.005]
              inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
        [NSApp updateWindows];
    }
    if (!ready()) { fprintf(stderr,"Timed out on line %d\n",line); abort(); }
}
#define WAIT(expr) until(^BOOL{ return (expr); },__LINE__)
static void type(TerminalView* v,NSString* text) {
    [v insertText:text replacementRange:NSMakeRange(NSNotFound,0)];
}
static void key(TerminalView* view,unichar code,NSEventModifierFlags flags=0) {
    auto text=[NSString stringWithCharacters:&code length:1];
    [view keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:0 windowNumber:view.window.windowNumber context:nil characters:text
        charactersIgnoringModifiers:text isARepeat:NO keyCode:0]];
}
static void run(NSString* preview) {
    cube::Terminal t(80,6);
    cube::Frame f;
    auto matches=[&](std::string_view line) {
        t.feed("\r\033[2K");
        t.feed(line);
        f.capture(t,0);
        return cube::echoedCommand(f);
    };
    assert([matches("dev@lab:~$ git ") isEqual:@"git "]);
    assert([matches("~ ❯ ls -") isEqual:@"ls -"]);
    assert(!matches("Password: gi") && !matches("cube %  private"));
    assert(!matches("cube % git status\033[5D"));
    assert(!matches("cube % git | ls"));
    assert(!matches("cube % echo foo > gi") && !matches("$ echo # gi"));
    assert(!matches(">>> gi") && !matches("sqlite> gi"));
    auto rect=NSMakeRect(0,0,790,476);
    auto win=[[NSWindow alloc] initWithContentRect:rect styleMask:NSWindowStyleMaskBorderless
                                            backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed=NO;
    win.ignoresMouseEvents=YES;
    win.hasShadow=NO;
    auto view=[[TerminalView alloc] initWithFrame:rect];
    win.contentView=view;
    cube::Launch profile;
    profile.command={NSBundle.mainBundle.executablePath.fileSystemRepresentation,"--child"};
    assert([view start:&profile]);
    NSRect screen=NSScreen.mainScreen.frame;
    [win setFrameOrigin:NSMakePoint(NSMaxX(screen)-78,NSMinY(screen)+72-NSHeight(rect))];
    win.level=NSFloatingWindowLevel;
    [win orderFrontRegardless];
    [view setPaneActive:YES dimmed:NO];
    [view updateVisibility];
    WAIT([view.paneTitle isEqual:@"ready"]);
    auto hints=^CommandHints*{ return [view valueForKey:@"hints"]; };
    auto layer=(CAMetalLayer*)view.layer;
    NSMutableDictionary* settings=[CubeThemes.settings mutableCopy];
    settings[@"performanceMode"]=@"performance";
    [CubeThemes preview:settings];
    type(view,@"gi");
    assert(!layer.displaySyncEnabled);
    WAIT(hints().superview && [hints().prefix isEqual:@"gi"]);
    type(view,@"t");
    // Accept before another frame has run. The previous "gi" result
    // must not send "t status", or fall through as an ordinary Return.
    key(view,'\r',NSEventModifierFlagOption);
    type(view,@" ");
    WAIT([hints().prefix isEqual:@"git "]);
    assert(NSContainsRect(view.bounds,hints().frame));
    auto table=(NSTableView*)[hints() valueForKey:@"list"];
    assert(table.numberOfRows>5);
    saveTestView(hints(),preview);
    key(view,NSDownArrowFunctionKey,NSEventModifierFlagOption);
    assert(table.selectedRow==1);
    auto caption=(NSTextField*)[hints() valueForKey:@"caption"];
    assert([caption.stringValue hasPrefix:@"Suggestions"]);
    [CubeLanguage setPreference:@"zh-Hans"];
    assert([caption.stringValue hasPrefix:@"命令建议"] && table.selectedRow==1);
    assert([table.accessibilityLabel containsString:@"命令"]);
    [CubeLanguage setPreference:@"en"];
    assert([caption.stringValue hasPrefix:@"Suggestions"] && table.selectedRow==1);
    key(view,NSUpArrowFunctionKey,NSEventModifierFlagOption);
    key(view,'\r',NSEventModifierFlagOption);
    WAIT([view.paneTitle isEqual:@"inserted-git status"]);
    assert(!hints().superview);
    settings[@"performanceMode"]=@"efficiency";
    [CubeThemes preview:settings];
    assert(layer.displaySyncEnabled);
    auto link=(CADisplayLink*)[view valueForKey:@"link"];
    assert(link.preferredFrameRateRange.maximum<=60);
    key(view,'\r');
    WAIT([view.paneTitle isEqual:@"run-git status"]);
    type(view,@"ls");
    WAIT(hints().superview);
    key(view,27);
    assert(!hints().superview && layer.displaySyncEnabled);
    [view insertShellCommand:@"ls -la"];
    WAIT([view.paneTitle isEqual:@"inserted-ls -la"]);
    key(view,'\r');
    WAIT([view.paneTitle isEqual:@"run-ls -la"]);
    type(view,@"gi");
    WAIT(hints().superview && [hints().prefix isEqual:@"gi"]);
    NSRect cell=[table rectOfRow:0];
    auto point=[table convertPoint:NSMakePoint(NSMidX(cell),NSMidY(cell)) toView:nil];
    [table mouseDown:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:point modifierFlags:0
        timestamp:0 windowNumber:win.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1]];
    WAIT([view.paneTitle isEqual:@"inserted-git status"]);
    assert(!hints().superview && win.firstResponder==view);
    key(view,'\r');
    WAIT([view.paneTitle isEqual:@"run-git status"]);
    settings[@"commandSuggestions"]=@NO;
    [CubeThemes preview:settings];
    type(view,@"git ");
    WAIT(link.paused);
    assert(!hints().superview);
    key(view,'\r');
    WAIT([view.paneTitle isEqual:@"run-git "]);
    [CubeThemes preview:nil];
    type(view,@"!");
    WAIT([view.paneTitle isEqual:@"asking"]);
    type(view,@"gi");
    WAIT([view.paneTitle isEqual:@"private"]);
    assert(!hints().superview);
    [view shutdown];

    // A real interactive zsh, isolated from shell config, history and plugins.
    auto zsh=[[TerminalView alloc] initWithFrame:rect];
    win.contentView=zsh;
    profile.command={"/usr/bin/env","-i","HOME=/var/empty","TERM=xterm-256color",
                     "PATH=/usr/bin:/bin","PS1=%{\033]2;zsh-ready\007%}fixture %% ","/bin/zsh","-dfi"};
    assert([zsh start:&profile]);
    [zsh setPaneActive:YES dimmed:NO];
    [zsh updateVisibility];
    WAIT([zsh.paneTitle isEqual:@"zsh-ready"]);
    auto real=^CommandHints*{ return [zsh valueForKey:@"hints"]; };
    type(zsh,@"g");
    type(zsh,@"i");
    WAIT(real().superview && [real().prefix isEqual:@"gi"]);
    type(zsh,@"t ");
    WAIT([real().prefix isEqual:@"git "]);
    key(zsh,'\r',NSEventModifierFlagOption);
    assert(!real().superview);
    [zsh shutdown];

    // Use the real foreground process via the PTY. Vim has no files open,
    // no plugins, swap or history. The guide must never type on its behalf.
    auto vim=[[GuideTerminal alloc] initWithFrame:rect];
    win.contentView=vim;
    profile.command={"/usr/bin/env","-i","HOME=/var/empty","TERM=xterm-256color",
        "PATH=/usr/bin:/bin","HISTFILE=/dev/null","/bin/bash","--noprofile","--norc","-i","-c",
        "/usr/bin/vim -Nu NONE -n -i NONE --noplugin && printf '\\033]2;vim-ended\\007' && read -r line"};
    assert([vim start:&profile]);
    [vim setPaneActive:YES dimmed:NO];
    [vim updateVisibility];
    WAIT(vim.isVimForeground && [[vim valueForKey:@"lastAlt"] boolValue]);
    [GuidePalette showShellCommandsForWindow:win];
    auto help=(CommandGuide*)[(id)guidePanel.delegate valueForKey:@"guide"];
    assert(guidePanel.visible && help.vimPage);
    [help.pin performClick:nil];
    assert(guidePanel.visible && help.pinned && win.firstResponder==vim);
    [help.action performClick:nil];
    assert(guidePanel.visible && vim.isVimForeground);
    type(vim,@"iHello");
    key(vim,27);
    type(vim,@":qa!");
    key(vim,'\r');
    WAIT([vim.paneTitle isEqual:@"vim-ended"]);
    assert(!vim.isVimForeground && guidePanel.visible);
    [help.close performClick:nil];
    [vim shutdown];
    [win orderOut:nil];
}
int main(int argc,char** argv) {
    cube::Pty::handleSpawn(argc,argv);
    if (argc==2 && !strcmp(argv[1],"--child")) return shell();
    @autoreleasepool {
        setenv("CUBE_LANGUAGE","en",1);
        [CubeLanguage setPreference:@"en"];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!MTLCreateSystemDefaultDevice() || !NSScreen.mainScreen) return 77;
        [NSApp finishLaunching];
        run(argc==2 ? [NSString stringWithUTF8String:argv[1]] : nil);
    }
}
