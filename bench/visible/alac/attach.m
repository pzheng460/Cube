// Loaded only by the local, checksum-pinned cadence test binary. Its existing
// placement callback already makes the one WinitWindow visible. Observe that
// window on AppKit's main queue and then use the shared placement code.
#import <AppKit/AppKit.h>
#include <stdlib.h>

extern void placeVisibleBenchView(NSView *);

static void ready(int remaining) {
    for (NSWindow *window in NSApp.windows) {
        if (!window.visible || !window.contentView ||
            ![NSStringFromClass(window.class) isEqualToString:@"WinitWindow"]) continue;
        placeVisibleBenchView(window.contentView);
        return;
    }
    if (!remaining) {
        fprintf(stderr,"Visible probe failed to find its own WinitWindow.\n");
        exit(77);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        ready(remaining-1);
    });
}
__attribute__((constructor)) static void observeOwnWindow(void) {
    // Do not pass this measurement module on to the PTY child.
    unsetenv("DYLD_INSERT_LIBRARIES");
    dispatch_async(dispatch_get_main_queue(),^{ ready(500); });
}
