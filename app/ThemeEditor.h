#pragma once
#import <AppKit/AppKit.h>

// One draft per application. Empty host and port edit the default theme.
@interface ThemeEditor : NSObject
+ (void)showForWindow:(NSWindow*)parent host:(NSString*)host port:(NSString*)port;
@end
