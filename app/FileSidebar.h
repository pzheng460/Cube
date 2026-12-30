#pragma once
#import <AppKit/AppKit.h>
@class TerminalView;

// One sidebar per tab. Files belong to the focused terminal's connection.
@interface FileSidebar : NSView
- (void)applyTheme:(NSDictionary*)theme;
- (void)bindTo:(TerminalView*)pane;
- (void)focusList;
- (BOOL)offerUpload:(NSArray<NSString*>*)paths;
- (BOOL)containsFocus;
- (void)shutdown;
@end
