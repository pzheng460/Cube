#import "Battery.h"
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/ps/IOPowerSources.h>

#include <atomic>

NSNotificationName const CubePowerChanged = @"CubePowerChanged";

namespace {
std::atomic<bool> conserve{false};
bool watchingSources = false; // Main run loop only.

bool capacity(id value, int& result) {
    return [value isKindOfClass:NSNumber.class] &&
           CFGetTypeID((__bridge CFTypeRef)value) == CFNumberGetTypeID() &&
           CFNumberGetValue((__bridge CFNumberRef)value,kCFNumberIntType,&result);
}

bool readPower() {
    bool lowPower = NSProcessInfo.processInfo.lowPowerModeEnabled;
    if (lowPower || !watchingSources) return lowPower;
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info) return lowPower;
    CFArrayRef sources = IOPSCopyPowerSourcesList(info);
    if (sources) {
        for (CFIndex i = 0; i < CFArrayGetCount(sources); ++i) {
            auto item = CFArrayGetValueAtIndex(sources,i);
            auto source = (__bridge NSDictionary*)IOPSGetPowerSourceDescription(info,item);
            if (cube::shouldConservePower(lowPower,source)) {
                lowPower = true;
                break;
            }
        }
        CFRelease(sources);
    }
    CFRelease(info);
    return lowPower;
}

void refresh(void*) {
    bool next = readPower();
    if (conserve.exchange(next,std::memory_order_relaxed) != next)
        [NSNotificationCenter.defaultCenter postNotificationName:CubePowerChanged object:nil];
}
} // namespace

bool cube::shouldConservePower(bool systemLowPower, NSDictionary* source) {
    if (systemLowPower) return true;
    if (![source[@kIOPSTypeKey] isEqual:@kIOPSInternalBatteryType] ||
        ![source[@kIOPSIsPresentKey] isEqual:@YES] ||
        ![source[@kIOPSPowerSourceStateKey] isEqual:@kIOPSBatteryPowerValue]) return false;
    // The units may be percent or mAh. Compare without rounding up or
    // multiplying a potentially large capacity.
    int current, maximum;
    return capacity(source[@kIOPSCurrentCapacityKey],current) &&
           capacity(source[@kIOPSMaxCapacityKey],maximum) &&
           maximum > 0 && current >= 0 && current <= maximum / 5;
}

@implementation CubeBattery
+ (BOOL)shouldConserve {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSCAssert(NSThread.isMainThread, @"Initialize CubeBattery on the main thread");
        // Both observers live for the process. NSProcessInfo posts from a
        // background queue, so serialize its changes with the IOKit callback.
        [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoPowerStateDidChangeNotification
             object:nil queue:NSOperationQueue.mainQueue
             usingBlock:^(NSNotification*) { refresh(nullptr); }];
        CFRunLoopSourceRef source = IOPSNotificationCreateRunLoopSource(refresh,nullptr);
        if (source) {
            CFRunLoopAddSource(CFRunLoopGetMain(),source,kCFRunLoopCommonModes);
            CFRelease(source);
            watchingSources = true;
        }
        conserve.store(readPower(),std::memory_order_relaxed);
    });
    return conserve.load(std::memory_order_relaxed);
}
@end
