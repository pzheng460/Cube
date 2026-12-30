#pragma once
#import <AppKit/AppKit.h>
#include "Frame.hpp"

namespace cube {
// Only inspect the echoed line, never the user's unechoed input bytes.
// nil means there is no recognizable prompt or the cursor is mid-command.
NSString* echoedCommand(const Frame& frame);
}

@interface CommandHints : NSView
@property(nonatomic,copy) void (^insert)(NSString* text);
@property(nonatomic,readonly) NSString* prefix;
- (BOOL)showPrefix:(NSString*)query inView:(NSView*)owner cursor:(NSRect)cursor theme:(NSDictionary*)theme;
- (BOOL)handleKey:(NSEvent*)event;
- (void)dismiss;
@end
