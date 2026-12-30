#pragma once
#import <AppKit/AppKit.h>
#include <cassert>

// Opt-in PNGs of only the test's own view, with synthetic fixtures.
inline void saveTestView(NSView* view, NSString* path) {
    if (!path) return;
    [view layoutSubtreeIfNeeded];
    [view displayIfNeeded];
    auto bitmap=[view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:bitmap];
    auto data=[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    assert([data writeToFile:path atomically:YES]);
}
