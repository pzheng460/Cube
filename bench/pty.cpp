#include "cube/pty.hpp"
#include "cube/terminal.hpp"

#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <mutex>
#include <string>
#include <string_view>
#include <termios.h>
#include <unistd.h>

namespace {

using Clock = std::chrono::steady_clock;
constexpr size_t lineBytes = 128, blockBytes = 65536, blocks = 512;
constexpr int cols = 132, rows = 40;
constexpr std::string_view marker = "CUBE-PTY-OK";
constexpr size_t expected = blockBytes * blocks + marker.size();

bool writeAll(std::string_view data) {
    while (!data.empty()) {
        auto n = write(1, data.data(), data.size());
        if (n > 0) data.remove_prefix(static_cast<size_t>(n));
        else if (n == 0 || errno != EINTR) return false;
    }
    return true;
}

// Use a fixed raw-mode producer instead of a shell or disk-backed fixture.
int producer() {
    termios mode{};
    if (tcgetattr(0, &mode) != 0) return 1;
    cfmakeraw(&mode);
    if (tcsetattr(0, TCSANOW, &mode) != 0) return 1;

    std::string line = "\033[38;5;81mINFO\033[0m request=42 GET /test HTTP/1.1 ";
    line.resize(lineBytes - 2, 'x');
    line += "\r\n";
    std::string block;
    block.reserve(blockBytes);
    while (block.size() < blockBytes) block += line;
    char start;
    if (!writeAll("!") || read(0, &start, 1) != 1 || start != '+') return 2;
    for (size_t i = 0; i < blocks; ++i)
        if (!writeAll(block)) return 3;
    return writeAll(marker) ? 0 : 4;
}

double measure(const char* path) {
    cube::Terminal terminal(cols, rows);
    const char* command[] = {path, "--produce", nullptr};
    std::mutex mutex;
    std::condition_variable done;
    bool running = true, ready = false;
    int status = -1;
    size_t bytes = 0;
    Clock::time_point start, end;
    cube::Pty pty;

    // The initial one-byte handshake excludes exec, PTY setup and fixture
    // construction. Finish after the parser consumes the last byte.
    auto input = [&](std::string_view data) {
        if (!ready) {
            start = Clock::now();
            ready = data == "!" && pty.write("+");
            return;
        }
        terminal.feed(data);
        bytes += data.size();
        if (bytes >= expected) end = Clock::now();
    };
    auto exit = [&](int code) {
        std::lock_guard lock(mutex);
        running = false;
        status = code;
        done.notify_one();
    };
    if (!pty.start(cols, rows, input, exit, command)) {
        std::perror("Pty::start");
        return 0;
    }
    {
        std::unique_lock lock(mutex);
        done.wait_for(lock, std::chrono::seconds(30), [&] { return !running; });
    }
    pty.stop();

    const auto& screen = terminal.screen;
    const auto* last = screen.row(rows - 1).text;
    if (running || status != 0 || !ready || bytes != expected || end <= start ||
        screen.scroll_count() != blockBytes * blocks / lineBytes - rows + 1 ||
        screen.y() != rows - 1 || screen.x() != static_cast<int>(marker.size()) ||
        !std::equal(marker.begin(), marker.end(), last)) {
        std::fprintf(stderr, "PTY validation failed (status %d, %zu/%zu bytes, %llu scrolls)\n",
                     status, bytes, expected, static_cast<unsigned long long>(screen.scroll_count()));
        return 0;
    }
    return (expected / 1048576.0) / std::chrono::duration<double>(end - start).count();
}

} // namespace

int main(int argc, char** argv) {
    cube::Pty::handleSpawn(argc, argv);
    if (argc == 2 && std::string_view(argv[1]) == "--produce") return producer();
    std::array<double, 5> runs{};
    std::printf("Raw PTY + parser + screen, %dx%d, %zu bytes/trial (SGR + CRLF), no rendering\n",
                cols, rows, expected);
    for (size_t i = 0; i < runs.size(); ++i) {
        runs[i] = measure(argv[0]);
        if (runs[i] == 0) return 1;
        std::printf("trial %zu   %7.2f MiB/s\n", i + 1, runs[i]);
    }
    std::sort(runs.begin(), runs.end());
    std::printf("median    %7.2f MiB/s\n", runs[runs.size() / 2]);
}
