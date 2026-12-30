#import "Language.h"
#include <atomic>

NSNotificationName const CubeLanguageChanged = @"CubeLanguageChanged";

namespace {
NSString* const key = @"CubeInterfaceLanguage";
bool valid(NSString* code) {
    return [code isKindOfClass:NSString.class] &&
        ([code isEqual:@"system"] || [code isEqual:@"en"] || [code isEqual:@"zh-Hans"]);
}
bool resolve(NSString* code) {
    if ([code isEqual:@"system"]) {
        auto first=NSLocale.preferredLanguages.firstObject;
        return [first isEqual:@"zh"] || [first hasPrefix:@"zh-"];
    }
    return [code isEqual:@"zh-Hans"];
}

struct LanguageState {
    NSString* code;
    bool temporary;
    std::atomic<bool> chinese;
    LanguageState() {
        NSString* session=NSProcessInfo.processInfo.environment[@"CUBE_LANGUAGE"];
        temporary=valid(session);
        code=temporary ? session : [NSUserDefaults.standardUserDefaults stringForKey:key];
        if (!valid(code)) code=@"system";
        chinese.store(resolve(code));
    }
};
LanguageState& state() {
    static LanguageState current;
    return current;
}
}

BOOL CubeChinese() { return state().chinese.load(std::memory_order_relaxed); }

@implementation CubeLanguage
+ (NSString*)preference { return state().code; }
+ (void)setPreference:(NSString*)preference {
    NSCAssert(NSThread.isMainThread, @"Change the UI language on the main thread");
    auto& current=state();
    if (!valid(preference) || [current.code isEqual:preference]) return;
    current.code=[preference copy];
    current.chinese.store(resolve(current.code),std::memory_order_relaxed);
    if (!current.temporary) {
        if ([preference isEqual:@"system"]) [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
        else [NSUserDefaults.standardUserDefaults setObject:current.code forKey:key];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:CubeLanguageChanged object:nil];
}
@end
