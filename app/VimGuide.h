#pragma once
#import <Foundation/Foundation.h>

@interface CubeVimTip : NSObject
@property(nonatomic, readonly, copy) NSString* title;
@property(nonatomic, readonly, copy) NSString* keys;
@property(nonatomic, readonly, copy) NSString* instruction;
@property(nonatomic, readonly, copy) NSString* category;
@property(nonatomic, readonly) BOOL caution;

+ (NSArray<CubeVimTip*>*)matches:(NSString*)query;
@end
