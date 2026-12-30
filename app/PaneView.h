#pragma once
#import "TerminalView.h"

// Exactly one PaneView per native tab. A pane owns its PTY, never its window.
@interface PaneView : NSView <TerminalPaneHost, NSWindowDelegate, NSMenuItemValidation>
@property (nonatomic, readonly) TerminalView* activePane;
@property (nonatomic, readonly) NSUInteger paneCount;
@property (nonatomic, readonly) BOOL zoomed;
+ (NSDictionary*)themeForWindow:(NSWindow*)window;
+ (void)installMenu:(NSMenu*)menu;
- (BOOL)start:(const cube::Launch*)profile;
- (BOOL)trySplit:(BOOL)vertical before:(BOOL)before;
- (NSString*)shortcutContext;
- (void)toggleFiles:(id)sender;
- (void)focusFiles:(id)sender;
- (void)splitUp:(id)sender;
- (void)splitLeft:(id)sender;
- (void)splitRight:(id)sender;
- (void)splitDown:(id)sender;
- (void)selectPreviousPane:(id)sender;
- (void)selectNextPane:(id)sender;
- (void)focusPane:(NSMenuItem*)item;
- (void)resizePane:(NSMenuItem*)item;
- (void)equalizePanes:(id)sender;
- (void)togglePaneZoom:(id)sender;
- (void)closePane:(id)sender;
- (void)requestFrame;
- (void)shutdown;
@end
