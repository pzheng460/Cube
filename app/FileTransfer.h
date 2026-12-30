#pragma once
#import <Foundation/Foundation.h>
#include "Launch.hpp"

// A single transfer on an established connection. Progress and completion
// run on the main queue. A negative total denotes directory discovery.
@interface FileTransfer : NSObject
@property(nonatomic,copy) NSString* downloadName;
- (instancetype)initWithProfile:(const cube::Launch&)profile;
- (void)startUpload:(BOOL)upload sources:(NSArray<NSString*>*)sources
       destination:(NSString*)directory
          progress:(void (^)(int64_t completed,int64_t total,NSString* name))progress
        completion:(void (^)(NSError* error))completion;
- (void)cancel;
@end
