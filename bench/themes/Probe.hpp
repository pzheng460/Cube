#pragma once
#import <AppKit/AppKit.h>
#include "Frame.hpp"
#include <cstdio>
#include <cstdlib>
#include <time.h>

// Included only by the staged measurement copy. The production application
// never opens a trace file, posts input or installs these callbacks.
namespace probe {
using Stamp = unsigned long long;
inline Stamp now() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
inline Stamp cpu() { return clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID); }
inline FILE* trace() {
    static FILE* f = [] {
        FILE* file = std::fopen(std::getenv("CUBE_BENCH_TRACE"),"w");
        if (!file) std::abort();
        setvbuf(file,nullptr,_IOFBF,256*1024);
        return file;
    }();
    return f;
}
inline NSView* visibleDescendant(NSView* root, Class type) {
    if (!root || root.hidden || !type) return nil;
    if ([root isKindOfClass:type]) return root;
    for (NSView* child in root.subviews)
        if (NSView* match=visibleDescendant(child,type)) return match;
    return nil;
}
inline void backdrop(NSWindow* window, int phase) {
    NSView* view=visibleDescendant(window.contentView,NSClassFromString(@"ThemeBackdrop"));
    NSView* glass=visibleDescendant(view,NSVisualEffectView.class);
    static const void* initial;
    const void* photo=(__bridge const void*)view.layer.contents;
    if (phase==0) initial=photo;
    std::fprintf(trace(),"backdrop,%d,%d,%d,%d,%d,%d\n",phase,view!=nil,glass!=nil,
                 photo!=nullptr,photo && photo==initial,(int)window.keyWindow);
}
inline int marker(const cube::Frame& frame) {
    if (!frame.rows || frame.cols<6) return 0;
    int value=0;
    for (int i=0;i<6;++i) {
        auto c=frame.lines[frame.base].cells[i].cp;
        if (c<'0' || c>'9') return 0;
        value=10*value+(c-'0');
    }
    return value;
}

inline void watch(id<MTLCommandBuffer> command, id<CAMetalDrawable> drawable,
                  const cube::Frame& frame) {
    static unsigned seq=0;
    const unsigned index=++seq;
    const int mark=marker(frame);
    [drawable addPresentedHandler:^(id<MTLDrawable> result) {
        Stamp time=Stamp(result.presentedTime*1e9+0.5);
        std::fprintf(trace(),"present,%u,%llu\n",index,time);
    }];
    [command addCompletedHandler:^(id<MTLCommandBuffer> result) {
        double duration=(result.GPUEndTime-result.GPUStartTime)*1e9;
        std::fprintf(trace(),"gpu,%u,%.0f\n",index,duration);
    }];
    std::fprintf(trace(),"submit,%u,%d,%llu,%llu\n",index,mark,now(),cpu());
}
} // namespace probe
