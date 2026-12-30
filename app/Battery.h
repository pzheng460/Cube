#pragma once
#import <Foundation/Foundation.h>

FOUNDATION_EXPORT NSNotificationName const CubePowerChanged;

@interface CubeBattery : NSObject
// Initialize on the main thread. Later calls read the cached decision.
+ (BOOL)shouldConserve;
@end

#ifdef __cplusplus
namespace cube {
// A single IOKit power source description, or nil when no data is available.
bool shouldConservePower(bool systemLowPower, NSDictionary* source);
}
#endif
