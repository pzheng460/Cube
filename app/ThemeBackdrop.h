#pragma once
#import <AppKit/AppKit.h>

// One backing surface per window. Pane layout and terminal frames never
// trigger image decoding, blurring or a new screen capture.
@interface ThemeBackdrop : NSView
- (void)invalidateImage;
- (void)applyTheme:(NSDictionary*)theme;
@end
