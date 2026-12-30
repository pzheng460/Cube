#pragma once
#import <AppKit/AppKit.h>

@interface ShortcutGuide : NSObject
// Return Terminal, Files, SSH, or nil to exclude a window. Pass nil to uninstall.
+ (void)installWithContext:(NSString* (^)(NSWindow* window))context;
+ (void)showForWindow:(NSWindow*)parent context:(NSString*)context;
+ (BOOL)holdEnabled;
+ (void)toggleHold:(NSMenuItem*)sender;
@end
