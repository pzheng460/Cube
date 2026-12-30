#pragma once

#include <cube/terminal.hpp>
#include <algorithm>
#include <atomic>
#include <string>
#include <vector>

namespace cube {

// The PTY reader and the snapshot owner serialize grid access under the
// session mutex. Only the transition to dirty, or the next read after input,
// needs a main-queue wake. UI invalidations must preserve the latter.
class FrameDemand {
    enum : unsigned char { Idle = 0, Dirty = 1, Notify = 2, Urgent = 4 };
    std::atomic<unsigned char> state{Idle};
public:
    void expectReply() noexcept { state.fetch_or(Notify, std::memory_order_relaxed); }
    void invalidate() noexcept { state.fetch_or(Dirty, std::memory_order_relaxed); }
    bool publish() noexcept {
        auto was = state.load(std::memory_order_relaxed);
        for (;;) {
            if ((was & Dirty) && !(was & Notify)) return false;
            const auto next = (was & Notify) ? Dirty | Urgent : Dirty;
            if (state.compare_exchange_weak(was, next, std::memory_order_relaxed))
                return true;
        }
    }
    bool awaitingReply() const noexcept { return state.load(std::memory_order_relaxed) & Notify; }
    bool urgent() const noexcept { return state.load(std::memory_order_relaxed) & Urgent; }
    bool pending() const noexcept { return state.load(std::memory_order_relaxed) & Dirty; }
    void captured() noexcept { state.fetch_and(Notify, std::memory_order_relaxed); }
};

enum class PacingMode { Auto, Performance, Efficiency };
constexpr PacingMode effectivePacing(PacingMode preference, bool conserve) {
    return preference==PacingMode::Auto && conserve ? PacingMode::Efficiency : preference;
}

// Main thread, monotonic seconds. Auto follows the display link during
// sustained typing, without a second timer. Isolated keystrokes reserve
// a buffer but do not keep redrawing the same grid.
class FramePacing {
    PacingMode policy = PacingMode::Auto;
    bool typing = false;
    double pulse = 1.0/240.0;
    double key = 0, resume = 0, last = 0;
public:
    PacingMode mode() const { return policy; }
    bool accelerate() const { return policy!=PacingMode::Efficiency; }
    bool useTimer() const { return policy==PacingMode::Performance; }
    bool repeatFrames() const { return useTimer() || (policy==PacingMode::Auto && typing); }
    void setMode(PacingMode mode) {
        if (mode == policy) return;
        cancel();
        policy = mode;
    }
    double refreshRate(double hz) const {
        return accelerate() ? hz : std::min(60.,hz);
    }
    // Efficiency wakes immediately after a rest. While output continues,
    // the display link drains pending changes at the requested cadence.
    bool waitForTick(double now, double lastChange) const {
        return !accelerate() && lastChange>0 && now-lastChange<1./60.;
    }
    void setRate(double hz) {
        if (hz>0) pulse = 0.5/std::clamp(hz,60.0,120.0);
    }
    double period() const { return pulse; }
    bool holding(double now) const { return now < resume; }
    bool interactive(double now) const { return key>0 && now < key+0.100; }
    double input(double now, double lastChange) {
        if (!accelerate()) return 0;
        const bool burst = key>0 && now-key<0.0013;
        typing = key>0 && now-key<0.100;
        key = now;
        // In a burst the first PTY read often predates the reply. Allow
        // one short coalescing window without ever blocking the UI thread.
        if (burst || !lastChange || now-lastChange>=0.022 || holding(now)) return 0;
        resume = now+0.0007;
        return resume-now;
    }
    void started(double now) { last = now; }
    bool repeatDue(double now) const { return now-last >= pulse*0.8; }
    bool immediate(double now) const {
        return !interactive(now) || repeatDue(now) ||
            (now-key<0.0035 && now-last>=0.0012);
    }
    void cancel() { typing = false; key = resume = last = 0; }
};

// Own all the data needed after releasing the terminal lock. Slot rotation keeps
// a scrolling row in the same CPU and GPU storage until it leaves the viewport.
struct Frame {
    struct Cell { char32_t cp; Style style; };
    struct Mark { int x; std::u32string suffix; };
    struct Line {
        uint64_t version = 0;
        bool valid = false;
        std::vector<Cell> cells;
        std::vector<Mark> marks;
    };
    int cols = 0, rows = 0, base = 0, historyOffset = 0;
    int cursor = -1, cursorShape = 0;
    bool focused = true;
    int selectionStart = -1, selectionEnd = -1;
    std::vector<Line> lines;

    int capture(const Terminal& term, int offset) {
        const auto& s = term.screen;
        offset = std::clamp(offset, 0, s.history());
        historyOffset = offset;
        if (cols != s.cols() || rows != s.rows()) {
            cols = s.cols();
            rows = s.rows();
            lines.clear();
            lines.resize(rows);
            for (auto& l : lines) l.cells.resize(cols);
        }
        base = (int(s.scroll_count() % rows) + rows - offset % rows) % rows;
        cursor = term.cursor_visible && !offset ? s.y() * cols + s.x() : -1;
        cursorShape = term.cursor_shape;
        int changed = 0;
        for (int y = 0; y < rows; ++y) {
            auto& dest = lines[(base + y) % rows];
            auto src = s.row(y - offset);
            if (dest.valid && dest.version == src.version) continue;
            ++changed;
            dest.version = src.version;
            dest.valid = true;
            dest.marks.clear();
            Style st{};
            for (int x = 0; x < cols; ++x) {
                if (!x || src.styles[x] != src.styles[x-1]) st = s.style(src.styles[x]);
                dest.cells[x] = {src.text[x], st};
                if (src.has_combining) {
                    auto suffix = s.combining(x, y - offset);
                    if (!suffix.empty()) dest.marks.push_back({x, std::u32string(suffix)});
                }
            }
        }
        return changed;
    }
};

} // namespace cube
