#pragma once
#import <AppKit/AppKit.h>

// Main-thread settings. A preview is transient and never changes the saved
// configuration. Built-ins and inheritance are resolved before use.
extern NSNotificationName const CubeThemeChanged;
@interface CubeThemes : NSObject
+ (NSDictionary*)settings;
// Global setting, independent of themes and host bindings. Older configurations
// expose "auto" through settings even if the file has no performanceMode field.
+ (NSArray<NSString*>*)performanceModes;
+ (void)setSessionPerformanceMode:(NSString*)value;
+ (NSString*)sessionPerformanceMode;
+ (NSString*)effectivePerformanceMode;
+ (NSArray<NSString*>*)names:(NSDictionary*)settings;
+ (NSDictionary*)backgroundDefaults:(NSString*)mode;
+ (NSDictionary*)resolve:(NSString*)name settings:(NSDictionary*)settings;
+ (NSString*)validationError:(NSDictionary*)settings;
+ (void)preview:(NSDictionary*)settings;
+ (BOOL)save:(NSDictionary*)settings error:(NSError**)error;
+ (NSData*)exportTheme:(NSString*)name settings:(NSDictionary*)settings;
+ (NSString*)importTheme:(NSData*)data into:(NSMutableDictionary*)settings error:(NSError**)error;
+ (NSString*)bindingKey:(NSString*)host port:(NSString*)port;
+ (NSString*)nameForHost:(NSString*)host port:(NSString*)port settings:(NSDictionary*)settings;
+ (NSDictionary*)themeForHost:(NSString*)host port:(NSString*)port;
+ (NSString*)path;
+ (BOOL)reload:(NSError**)error;
@end

namespace cube {
uint32_t parseColor(NSString* value);
NSColor* themeColor(NSString* hex);
NSColor* themeMix(NSColor* base, NSColor* text, CGFloat fraction);
NSAppearance* themeAppearance(NSDictionary* theme);
}
