#pragma once
#import <Foundation/Foundation.h>

@interface CubeCommand : NSObject
@property (nonatomic, copy, readonly) NSString *text, *detail, *category;
// Stable for filtering when the visible category changes language.
@property (nonatomic, copy, readonly) NSString *categoryKey;
// Only text is inserted. Examples show complete argument values for display.
@property (nonatomic, copy, readonly) NSString *example, *instruction;

// Completion preserves the exact bytes already typed, including spaces.
// Search also considers localized descriptions and English keywords.
+ (NSArray<CubeCommand*>*)matches:(NSString*)query prefixOnly:(BOOL)prefix;
@end
