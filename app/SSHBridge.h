#pragma once
#import <Foundation/Foundation.h>
#include <cube/pty.hpp>
#include "Launch.hpp"

// The local shell job never talks through terminal escape sequences.
// All callbacks run on the main queue.
@interface SSHBridge : NSObject
- (instancetype)initWithForeground:(BOOL (^)(pid_t pid))foreground
                              login:(void (^)(const cube::Launch& profile))login
                          interrupt:(void (^)(void))interrupt;
- (const cube::ShellHooks*)hooks;
- (void)finish:(int)status;
- (void)invalidate;
@end
