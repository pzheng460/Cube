#pragma once
#import <AppKit/AppKit.h>

// Uses only the bounded thumbnail already decoded for the selected row.
@interface ImagePanel : NSPanel
- (void)showImage:(NSImage*)image title:(NSString*)title parent:(NSWindow*)parent;
@end
