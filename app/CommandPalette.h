#pragma once
#import <AppKit/AppKit.h>

@interface CommandPalette : NSObject
+ (void)showShellCommandsForWindow:(NSWindow*)parent;
+ (void)showForWindow:(NSWindow*)parent hostsOnly:(BOOL)only
             connect:(void (^)(NSString* host, NSString* port, NSString* session, BOOL plain))connect;
+ (void)rememberHost:(NSString*)host port:(NSString*)port session:(NSString*)session plain:(BOOL)plain;
@end
