#include "cube/scan.hpp"
#include "cube/terminal.hpp"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <string_view>

#if defined(__unix__) || defined(__APPLE__)
#include <sys/utsname.h>
#endif

namespace {

using Clock = std::chrono::steady_clock;
constexpr int cols = 132, rows = 40, history = 10000;
constexpr std::size_t chunk = 65536, line_bytes = 128, mib = 1 << 20;
constexpr int trials = 5, warmup = 32;
using Samples = std::array<double, trials>;
static_assert(chunk % line_bytes == 0);

[[noreturn]] void fail(const char* reason) {
    std::fprintf(stderr, "Benchmark validation failed: %s\n", reason);
    std::exit(1);
}

// Each line has a distinct sequence number. Color changes and UTF-8 have
// different visible widths, but all log records occupy exactly 128 input bytes.
std::string fixture(std::string_view body) {
    std::string data;
    data.reserve(chunk);
    for (std::size_t i = 0; i < chunk / line_bytes; ++i) {
        const auto start = data.size();
        data += std::to_string(i);
        data += " ";
        data += body;
        if (data.size() - start > line_bytes - 2) fail("line too long");
        data.resize(start + line_bytes - 2, 'x');
        data += "\r\n";
    }
    return data;
}

// Hash the logical grid in display order, including history and true colors.
// Row versions and interned IDs are intentionally excluded. Run outside the
// ingestion timer so this pass cannot dominate short parser trials.
uint64_t checksum(const cube::Screen& screen) {
    uint64_t hash = 14695981039346656037ull;
    auto mix = [&](uint64_t v) { hash = (hash ^ v) * 1099511628211ull; };
    mix(screen.history());
    mix(screen.x());
    mix(screen.y());
    for (int y = -screen.history(); y < screen.rows(); ++y) {
        const auto line = screen.row(y);
        mix(line.wrapped);
        for (int x = 0; x < screen.cols(); ++x) {
            mix(line.text[x]);
            const auto style = screen.style(line.styles[x]);
            mix(style.fg | (uint64_t(style.bg) << 25) | (uint64_t(style.flags) << 50));
            if (line.has_combining) {
                const auto marks = screen.combining(x, y);
                mix(marks.size());
                for (auto cp : marks) mix(cp);
            }
        }
    }
    return hash;
}

void report(const char* name, std::size_t bytes, Samples samples, uint64_t result) {
    std::sort(samples.begin(), samples.end());
    std::printf("%-17s %4zu %11.1f %11.1f %11.1f   %016llx\n", name, bytes / mib,
                samples[trials / 2], samples.front(), samples.back(),
                static_cast<unsigned long long>(result));
}

void engine(const char* name, const std::string& data) {
    constexpr std::size_t bytes = 16 * mib;
    if (data.size() != chunk) fail("engine chunk size");
    Samples samples;
    uint64_t result = 0;
    for (int i = 0; i < trials; ++i) {
        cube::Terminal terminal(cols, rows, history);
        for (int n = 0; n < warmup; ++n) terminal.feed(data);
        const auto start = Clock::now();
        for (std::size_t n = 0; n < bytes / chunk; ++n) terminal.feed(data);
        const auto elapsed = std::chrono::duration<double>(Clock::now() - start).count();
        samples[i] = (bytes / mib) / elapsed;
        if (terminal.screen.history() != history) fail("scrollback did not fill");
        const auto digest = checksum(terminal.screen);
        if (i && result != digest) fail("inconsistent screen across trials");
        result = digest;
    }
    report(name, bytes, samples, result);
}

void scanner() {
    constexpr std::size_t bytes = 128 * mib;
    constexpr std::size_t repeats = bytes / chunk;
    std::string data(chunk + 63, 'A');
    Samples samples;
    uint64_t result = 0;
    const std::string_view view(data);
    for (int i = 0; i < trials; ++i) {
        // Rotate alignment to exercise unaligned loads and keep each invocation
        // observable even when link-time optimization inlines the scanner.
        std::size_t count = 0;
        const auto start = Clock::now();
        for (std::size_t n = 0; n < repeats; ++n)
            count += cube::ascii_prefix(view.substr(n % 64, chunk));
        const auto elapsed = std::chrono::duration<double>(Clock::now() - start).count();
        if (count != bytes) fail("ASCII prefix count");
        samples[i] = (bytes / mib) / elapsed;
        result = count;
    }
    report("scan only", bytes, samples, result);
}

} // namespace

int main() {
#if defined(__unix__) || defined(__APPLE__)
    struct utsname system {};
    if (uname(&system) == 0) std::printf("%s %s %s | ", system.sysname, system.release, system.machine);
#endif
#if defined(__VERSION__)
    std::printf("%s | ", __VERSION__);
#endif
#ifdef NDEBUG
    std::printf("NDEBUG | ");
#else
    std::printf("assertions on | ");
#endif
    std::printf("%s\n", cube::scan_backend());
    std::printf("Single thread, %d trials, %zu KiB chunks. Engine: %dx%d, %d history, "
                "%zu MiB warmup, no PTY or rendering.\n",
                trials, chunk / 1024, cols, rows, history, warmup * chunk / mib);
    std::puts("workload           MiB  median MiB/s         min         max   checksum / count");
    scanner();
    engine("ASCII wrap", std::string(chunk, 'A'));
    engine("ASCII CRLF", fixture("INFO request=42 GET /health HTTP/1.1 status=200 "));
    engine("SGR logs", fixture("\033[32mINFO\033[0m id=42 \033[1;38;5;81mGET\033[0m /v1 "
                               "\033[38;2;120;220;170m200\033[0m "));
    engine("CJK logs", fixture("终端模拟器正在处理来自伪终端的数据流，按行更新屏幕并渲染字符。"));
    engine("UTF-8 mixed", fixture("请求完成 路径=/v1/终端 状态=成功 耗时=7ms "
                                   "日本語 한글 café e\xcc\x81 🌍 "));
}
