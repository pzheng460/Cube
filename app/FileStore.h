#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include "Launch.hpp"

// One store per pane. Calls and completions run on the main queue, I/O on a
// serial worker. A navigation change can discard reads without cancelling a
// copy or move already accepted by the user.
@interface FileStore : NSObject
// Synchronous on the wallpaper worker. Shares validated local image decoding.
+ (CGImageRef)copyWallpaper:(NSString*)path CF_RETURNS_RETAINED;
+ (BOOL)isImageName:(NSString*)name;
- (instancetype)initWithProfile:(const cube::Launch&)profile;
- (void)perform:(NSString*)op path:(NSString*)path sources:(NSArray<NSString*>*)sources
     completion:(void (^)(NSDictionary* result, NSString* error))completion;
- (void)cancelReads;
@end
