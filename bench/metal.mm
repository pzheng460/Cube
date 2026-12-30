#import "Renderer.hpp"
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>

namespace {
using namespace cube;
using Clock = std::chrono::steady_clock;
constexpr int cols = 132, rows = 40, scale = 2;
constexpr int warmup = 30, samples = 301;

[[noreturn]] void fail(const char* message) {
    std::fprintf(stderr, "Metal benchmark failed: %s\n", message);
    std::exit(1);
}

// Fixed-width colored log records. Generate input outside the timed region.
void update(Terminal& term, int count, int tick) {
    for (int y = rows - count; y < rows; ++y) {
        int n = tick * rows + y;
        char line[320];
        int size = std::snprintf(line, sizeof(line),
            "\033[%d;1H\033[90m09:%02d:%02d.%03d\033[0m  \033[1;%dm%s\033[0m  worker-%02d  "
            "\033[36mGET /api/v2/jobs/%05d/logs?offset=%06d\033[0m  "
            "\033[%dm%d\033[0m  %05d bytes  %03d ms  trace=\033[35m%08x%08x\033[0m",
            y + 1, n / 60 % 60, n % 60, n * 37 % 1000, n % 7 ? 32 : 33,
            n % 7 ? "INFO" : "WARN", y, n, n * 17, n % 7 ? 32 : 31,
            n % 7 ? 200 : 429, n * 41 % 100000, n % 1000,
            unsigned(n) * 2654435761u, unsigned(n) * 2246822519u);
        if (size <= 0 || size >= int(sizeof(line))) fail("invalid fixture");
        term.feed({line, static_cast<size_t>(size)});
    }
}

void run(Renderer& renderer, id<MTLTexture> target, Terminal& term, Frame& frame, int count) {
    std::array<double, samples> cpu{}, gpu{};
    for (int i = -warmup; i < samples; ++i) {
        @autoreleasepool {
            // Update the same last row each time in the single-row case.
            update(term, count, i + warmup + 1);
            auto begin = Clock::now();
            int captured = frame.capture(term, 0);
            auto command = renderer.draw(frame, target);
            auto submitted = Clock::now();
            if (!command) fail("command submission");
            [command waitUntilCompleted];
            if (command.error || command.status != MTLCommandBufferStatusCompleted) {
                NSLog(@"%@", command.error);
                fail("GPU completion");
            }
            if (i < 0) continue;
            if (captured != count || renderer.uploadedRows() != count) fail("unexpected dirty rows");
            cpu[i] = std::chrono::duration<double, std::micro>(submitted - begin).count();
            gpu[i] = (command.GPUEndTime - command.GPUStartTime) * 1e6;
            if (!std::isfinite(gpu[i]) || gpu[i] <= 0) fail("missing GPU timestamps");
        }
    }
    std::sort(cpu.begin(), cpu.end());
    std::sort(gpu.begin(), gpu.end());
    constexpr int median = samples / 2, p95 = (samples * 95 + 99) / 100 - 1;
    std::printf("%13d %15d %12.2f %10.2f %12.2f %10.2f\n", count, renderer.uploadedRows(),
                cpu[median], cpu[p95], gpu[median], gpu[p95]);
}
} // namespace

int main() {
    @autoreleasepool {
        auto device = MTLCreateSystemDefaultDevice();
        if (!device) { std::fprintf(stderr, "No Metal device available.\n"); return 77; }
        Renderer renderer(device);
        if (!renderer.ready()) fail("renderer setup");
        renderer.setFont(15, scale);
        int w = scale * (cols * renderer.cellWidth() + 2 * padding);
        int h = scale * (rows * renderer.cellHeight() + 2 * padding);
        auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                      width:w height:h mipmapped:NO];
        desc.usage = MTLTextureUsageRenderTarget;
        desc.storageMode = MTLStorageModePrivate;
        auto target = [device newTextureWithDescriptor:desc];
        if (!target) fail("offscreen texture");
        Terminal term(cols, rows, 0);
        Frame frame;
        update(term, rows, 0);
        std::printf("%s | offscreen %dx%d @%dx (%dx%d px) | %d warmup + %d measured per case\n",
                    device.name.UTF8String, cols, rows, scale, w, h, warmup, samples);
        std::puts("Microseconds, serialized. CPU capture + submit excludes input and GPU wait.");
        std::puts(" changed rows   uploaded rows   CPU median    CPU p95   GPU median    GPU p95");
        run(renderer, target, term, frame, 1);
        run(renderer, target, term, frame, rows);
    }
}
