#import "Battery.h"
#import <IOKit/ps/IOPSKeys.h>

#include <cassert>
#include <initializer_list>

int main() {
    @autoreleasepool {
        using cube::shouldConservePower;
        assert(!shouldConservePower(false,nil));
        assert(shouldConservePower(true,nil));
        assert(!shouldConservePower(false,@{}));

        NSMutableDictionary* battery = [@{ @kIOPSTypeKey: @kIOPSInternalBatteryType,
                           @kIOPSIsPresentKey: @YES,
                           @kIOPSPowerSourceStateKey: @kIOPSBatteryPowerValue,
                           @kIOPSMaxCapacityKey: @100 } mutableCopy];
        assert(!shouldConservePower(false,battery));
        for (int level : {21,20,19,0,20,21,100}) {
            battery[@kIOPSCurrentCapacityKey] = @(level);
            assert(shouldConservePower(false,battery) == (level <= 20));
        }
        battery[@kIOPSMaxCapacityKey] = @4000;
        battery[@kIOPSCurrentCapacityKey] = @801;
        assert(!shouldConservePower(false,battery));
        battery[@kIOPSCurrentCapacityKey] = @800;
        assert(shouldConservePower(false,battery));
        battery[@kIOPSPowerSourceStateKey] = @kIOPSACPowerValue;
        assert(!shouldConservePower(false,battery));
        assert(shouldConservePower(true,battery));
        battery[@kIOPSPowerSourceStateKey] = @kIOPSBatteryPowerValue;
        assert(shouldConservePower(false,battery));
        battery[@kIOPSIsPresentKey] = @NO;
        assert(!shouldConservePower(false,battery));
        battery[@kIOPSIsPresentKey] = @YES;
        battery[@kIOPSTypeKey] = @kIOPSUPSType;
        assert(!shouldConservePower(false,battery));
        battery[@kIOPSTypeKey] = @kIOPSInternalBatteryType;
        for (id invalid in @[@(-1), @NO, @"0", NSNull.null]) {
            battery[@kIOPSCurrentCapacityKey] = invalid;
            assert(!shouldConservePower(false,battery));
            assert(shouldConservePower(true,battery));
        }
        battery[@kIOPSCurrentCapacityKey] = @0;
        battery[@kIOPSMaxCapacityKey] = @0;
        assert(!shouldConservePower(false,battery));

        __block int posts = 0;
        auto center = NSNotificationCenter.defaultCenter;
        id token = [center addObserverForName:CubePowerChanged object:nil queue:nil
                                   usingBlock:^(NSNotification*) { ++posts; }];
        BOOL initial = [CubeBattery shouldConserve];
        for (int i = 0; i < 100; ++i) assert([CubeBattery shouldConserve] == initial);
        assert(posts == 0);
        [center removeObserver:token];
    }
}
