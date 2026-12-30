#pragma once
#import <Foundation/Foundation.h>

extern NSNotificationName const CubeLanguageChanged;

// Language selection is a global UI preference. Only the main thread changes
// it. Background jobs can safely read the resolved language.
@interface CubeLanguage : NSObject
+ (NSString*)preference; // system, en, zh-Hans
+ (void)setPreference:(NSString*)preference;
@end

BOOL CubeChinese();
inline NSString* CubeText(NSString* english, NSString* chinese) {
    return CubeChinese() ? chinese : english;
}
