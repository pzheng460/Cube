// macOS only. Build with: clang++ -std=c++23 -O2 power.cpp -framework CoreFoundation -o power
// Usage: ./power terminal_pid > samples.csv. Samples CPU/GPU/ANE system domains.
// IOReport is a private API. Require explicit aggregate channel names + units.
// Do not add the cluster, individual GPU or SRAM counters to these totals.
#include <CoreFoundation/CoreFoundation.h>
#include <cerrno>
#include <chrono>
#include <climits>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <dlfcn.h>
#include <libproc.h>
#include <sys/resource.h>
#include <thread>
#include <time.h>

using Dict = CFDictionaryRef;
using Str = CFStringRef;
using Subscription = CFTypeRef;
static volatile std::sig_atomic_t stop = 0;

[[noreturn]] static void fail(const char* why) {
    std::fprintf(stderr, "power: %s\n", why);
    std::exit(1);
}

static int argument(const char* text, int min, int max) {
    char* end = nullptr;
    long n = std::strtol(text, &end, 10);
    if (end == text || *end || n < min || n > max) fail("invalid argument");
    return static_cast<int>(n);
}

static uint64_t now_ns() {
    // Same awake-time clock as Python time.monotonic_ns() on this Mac.
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

template<class F> static F* symbol(void* handle, const char* name) {
    auto p = reinterpret_cast<F*>(dlsym(handle, name));
    if (!p) fail(name);
    return p;
}

static double joules(int64_t value, Str unit) {
    if (value < 0 || !unit) fail("invalid energy sample");
    if (CFEqual(unit, CFSTR("nJ"))) return value * 1e-9;
    if (CFEqual(unit, CFSTR("uJ")) || CFEqual(unit, CFSTR("µJ")) || CFEqual(unit, CFSTR("μJ"))) return value * 1e-6;
    if (CFEqual(unit, CFSTR("mJ"))) return value * 1e-3;
    if (CFEqual(unit, CFSTR("J"))) return double(value);
    fail("unsupported energy unit");
}

int main(int argc, char** argv) {
    if (argc != 2) fail("usage: power terminal_pid");
    const int pid = argument(argv[1], 1, INT_MAX);
    auto birth = [pid]() -> uint64_t {
        rusage_info_v6 info{};
        if (proc_pid_rusage(pid, RUSAGE_INFO_V6, reinterpret_cast<rusage_info_t*>(&info)) ||
            info.ri_proc_exit_abstime) return 0;
        return info.ri_proc_start_abstime;
    };
    const auto started = birth();
    if (!started) fail("target process unavailable");
    std::signal(SIGINT, [](int) { stop = 1; });
    std::signal(SIGTERM, [](int) { stop = 1; });
    auto lib = dlopen("/usr/lib/libIOReport.dylib", RTLD_LOCAL | RTLD_LAZY);
    if (!lib) fail(dlerror());
    auto group = symbol<Dict(Str, Str, uint64_t, uint64_t, uint64_t)>(lib, "IOReportCopyChannelsInGroup");
    auto subscribe = symbol<Subscription(void*, Dict, Dict*, uint64_t, void*)>(lib, "IOReportCreateSubscription");
    auto read = symbol<Dict(Subscription, Dict, void*)>(lib, "IOReportCreateSamples");
    auto delta = symbol<Dict(Dict, Dict, void*)>(lib, "IOReportCreateSamplesDelta");
    auto name = symbol<Str(Dict)>(lib, "IOReportChannelGetChannelName");
    auto unit = symbol<Str(Dict)>(lib, "IOReportChannelGetUnitLabel");
    auto value = symbol<int64_t(Dict, int)>(lib, "IOReportSimpleGetIntegerValue");

    Dict requested = group(CFSTR("Energy Model"), nullptr, 0, 0, 0), granted = nullptr;
    if (!requested) fail("Energy Model unavailable");
    auto sub = subscribe(nullptr, requested, &granted, 0, nullptr);
    if (!sub || !granted) fail("Energy Model subscription denied or unavailable");
    auto sample = [&](uint64_t& stamp) {
        auto before = now_ns();
        auto snap = read(sub, granted, nullptr);
        stamp = before + (now_ns() - before) / 2;
        if (!snap) fail("no IOReport sample");
        return snap;
    };

    uint64_t begin = 0;
    auto prev = sample(begin);
    std::puts("start_ns,end_ns,cpu_j,gpu_j,ane_j,cpu_w,gpu_w,ane_w");
    std::fflush(stdout);
    bool first = true;
    while (!stop) {
        auto deadline = begin + 125000000ULL;
        auto now = now_ns();
        if (deadline > now) std::this_thread::sleep_for(std::chrono::nanoseconds(deadline - now));
        if (stop || birth() != started) break;
        uint64_t end;
        auto next = sample(end);
        auto changes = delta(prev, next, nullptr);
        if (!changes || end <= begin) fail("invalid sample interval");
        auto channels = static_cast<CFArrayRef>(CFDictionaryGetValue(changes, CFSTR("IOReportChannels")));
        if (!channels) fail("no channel array");
        double cpu = -1, gpu = -1, ane = -1;
        for (CFIndex i = 0; i < CFArrayGetCount(channels); ++i) {
            auto channel = static_cast<Dict>(CFArrayGetValueAtIndex(channels, i));
            auto label = name(channel);
            if (!label) continue;
            double* domain = CFEqual(label, CFSTR("CPU Energy")) ? &cpu :
                             CFEqual(label, CFSTR("GPU Energy")) ? &gpu :
                             CFEqual(label, CFSTR("ANE Energy")) ? &ane : nullptr;
            if (!domain) continue;
            if (*domain >= 0) fail("ambiguous aggregate channel");
            auto units = unit(channel);
            *domain = joules(value(channel, 0), units);
            if (first) {
                char text[24], scale[16];
                if (CFStringGetCString(label,text,sizeof text,kCFStringEncodingUTF8) &&
                    CFStringGetCString(units,scale,sizeof scale,kCFStringEncodingUTF8))
                    std::fprintf(stderr,"power: %s (%s)\n",text,scale);
            }
        }
        if (cpu < 0 || gpu < 0) fail("missing aggregate CPU Energy or GPU Energy");
        if (first && ane < 0) std::fprintf(stderr,"power: ANE Energy unavailable\n");
        first = false;
        const double seconds = double(end - begin) * 1e-9;
        std::printf("%llu,%llu,%.9f,%.9f,", begin, end, cpu, gpu);
        if (ane >= 0) std::printf("%.9f",ane);
        std::printf(",%.9f,%.9f,",cpu/seconds,gpu/seconds);
        if (ane >= 0) std::printf("%.9f",ane/seconds);
        std::puts("");
        std::fflush(stdout);
        CFRelease(changes);
        CFRelease(prev);
        prev = next;
        begin = end;
    }
    CFRelease(prev);
    CFRelease(granted);
    CFRelease(sub);
    CFRelease(requested);
}
