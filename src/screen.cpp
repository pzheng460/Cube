#include "cube/screen.hpp"

#include <algorithm>
#include <array>
#include <cassert>
#include <cstring>
#include <cwchar>
#include <string>
#include <utility>
#include <vector>

#ifdef __APPLE__
#include <xlocale.h>
#endif

namespace cube {
namespace {

constexpr int max_dimension = 4096;
constexpr int cell_budget = 16 * 1024 * 1024;
constexpr size_t max_cluster_suffix = 32;

int cell_width(char32_t c) {
    // Bypass locale lookups for the most common print runs.
    if (c < 0x300) return 1;
    if (Screen::is_wide_bmp(c) || (c >= 0x20000 && c <= 0x3fffd)) return 2;
    if ((c >= 0x300 && c <= 0x36f) || (c >= 0x1f3fb && c <= 0x1f3ff) ||
        (c >= 0xfe00 && c <= 0xfe0f) || (c >= 0xe0100 && c <= 0xe01ef) ||
        (c >= 0x200b && c <= 0x200f) || c == 0xfeff) return 0;
#ifdef __APPLE__
    // Never alter the process locale (the shell and AppKit may use other settings).
    static locale_t utf8 = newlocale(LC_CTYPE_MASK, "UTF-8", nullptr);
    if (utf8) {
        int n = wcwidth_l(static_cast<wchar_t>(c), utf8);
        if (n >= 0) return n;
    }
#else
    int n = wcwidth(static_cast<wchar_t>(c));
    if (n >= 0) return n;
#endif
    // Also handle a host still using the C locale.
    if ((c >= 0x1100 && c < 0x1160) || (c >= 0x2e80 && c <= 0xa4cf) ||
        (c >= 0xf900 && c <= 0xfaff) || (c >= 0xff01 && c <= 0xff60) ||
        (c >= 0xffe0 && c <= 0xffe6) || (c >= 0x1f300 && c <= 0x1faff)) return 2;
    return 1;
}

// Style IDs never change while a cell can still reference them. On exhaustion
// unknown styles fall back to the default until a full terminal reset.
class Styles {
    static constexpr size_t capacity = 1u << 16;
    static constexpr size_t initial = 512;
    // Reserve the worst case once, but fault in pages only as styles arrive.
    // Style itself has default initializers that would touch all 65536 slots.
    struct Entry {
        uint32_t fg, bg;
        uint16_t flags;
        uint8_t fgIndex, bgIndex;
        Style get() const { return {fg, bg, flags, fgIndex, bgIndex}; }
    };
    uint32_t used_ = 1;
    uint32_t mask_ = initial - 1;
    uint16_t recent_ = 0;
    std::array<Entry, capacity> values_;
    std::array<uint16_t, capacity * 2> slots_;

    static uint32_t hash(Style style) {
        uint64_t key = style.fg | (uint64_t(style.bg) << 25) | (uint64_t(style.flags) << 50);
        return uint32_t((key * 0x9e3779b97f4a7c15ULL) >> 47);
    }

    [[gnu::noinline]] uint16_t insert(Style style, uint32_t pos) {
        if (used_ == capacity) return 0;
        if (used_ * 2 > mask_) {
            mask_ = 2 * mask_ + 1;
            std::fill_n(slots_.data(), mask_ + 1, 0);
            for (uint32_t i = 1; i < used_; ++i) {
                auto p = hash(values_[i].get()) & mask_;
                while (slots_[p]) p = (p + 1) & mask_;
                slots_[p] = uint16_t(i);
            }
            pos = hash(style) & mask_;
            while (slots_[pos]) pos = (pos + 1) & mask_;
        }
        values_[used_] = {style.fg, style.bg, style.flags, style.fgIndex, style.bgIndex};
        return recent_ = slots_[pos] = static_cast<uint16_t>(used_++);
    }

public:
    Styles() {
        values_[0] = {Style{}.fg, Style{}.bg, 0, 0, 0};
        reset();
    }
    void reset() {
        mask_ = initial - 1;
        std::fill_n(slots_.data(), initial, 0);
        used_ = 1;
        recent_ = 0;
    }
    Style operator[](uint16_t id) const { return id < used_ ? values_[id].get() : Style{}; }

    uint16_t intern(Style style) {
        if (style == Style{}) return 0;
        if (values_[recent_].get() == style) return recent_;
        auto pos = hash(style) & mask_;
        while (uint16_t id = slots_[pos]) {
            if (values_[id].get() == style) return recent_ = id;
            pos = (pos + 1) & mask_;
        }
        return insert(style, pos);
    }
    uint16_t blank(Style style) {
        return style.bg == Style{}.bg ? 0 : intern(Style{.bg = style.bg, .bgIndex = style.bgIndex});
    }
};

struct Mark {
    int x;
    std::u32string suffix;
};

// The two planes are independent. Blank text and default styles can be read
// from a single shared row, so most log output never touches the style slab.
constexpr auto spaces = [] {
    std::array<char32_t, max_dimension> row;
    row.fill(U' ');
    return row;
}();
constexpr std::array<uint16_t, max_dimension> defaults{};

struct alignas(64) Row {
    char32_t* text;
    uint16_t* styles;
    uint64_t version;
    std::vector<Mark> marks;
    int complex_end; // one past the last cell that may hold a wide glyph or suffix
    int style_end;
    bool wrapped, has_text, wide_pad; // unused last cell before a wrapped wide glyph

    const char32_t* codepoints() const { return has_text ? text : spaces.data(); }
    const uint16_t* style_ids() const { return style_end ? styles : defaults.data(); }

    int content_end(int width) const {
        if (wrapped) return width - int(wide_pad);
        int end = has_text ? width : style_end;
        int marked = marks.empty() ? 0 : marks.back().x + 1;
        while (end > marked && codepoints()[end - 1] == U' ' && !style_ids()[end - 1]) --end;
        return std::max(end, marked);
    }

    // The caller overwrites [start, end) immediately. Only initialize the
    // untouched part of a recycled slab row, including after ring rollover.
    void materialize(int start, int end, int width) {
        if (has_text) return;
        std::fill(text, text + start, U' ');
        std::fill(text + end, text + width, U' ');
        has_text = true;
    }
    void paint(int start, int end, int width, uint16_t id) {
        if (!id && !start && end >= style_end) {
            style_end = 0;
            return;
        }
        if (id) {
            if (!style_end && (start || end != width)) std::fill_n(styles, width, 0);
            style_end = std::max(style_end, end);
        } else {
            if (start >= style_end) return;
            if (end >= style_end) style_end = start;
        }
        std::fill(styles + start, styles + end, id);
    }

    auto lower(int x) const {
        return std::lower_bound(marks.begin(), marks.end(), x,
                                [](const Mark& m, int column) { return m.x < column; });
    }
    std::u32string_view combining(int x) const {
        if (marks.empty()) return {};
        auto it = lower(x);
        if (it != marks.end() && it->x == x) return it->suffix;
        return {};
    }
    void combine(int x, char32_t cp) {
        complex_end = std::max(complex_end, x + 1);
        auto it = lower(x);
        if (it == marks.end() || it->x != x) {
            marks.insert(it, Mark{x, std::u32string(1, cp)});
        } else if (it->suffix.size() < max_cluster_suffix) {
            marks[it - marks.cbegin()].suffix.push_back(cp);
        }
    }
    void fill(int start, int end, int width, uint16_t blank) {
        if (has_text) std::fill(text + start, text + end, U' ');
        paint(start, end, width, blank);
    }
    void clear(int width, uint16_t blank, uint64_t stamp) {
        version = stamp;
        wrapped = has_text = false;
        complex_end = 0;
        marks.clear();
        paint(0, width, width, blank);
    }

    // A boundary landing on a wide continuation splits a glyph. Clear
    // both halves before any move or write so no orphan can be copied.
    void split_at(int x, int width, uint16_t blank) {
        if (x > 0 && x < complex_end && has_text && text[x] == 0) {
            fill(x - 1, x + 1, width, blank);
            if (!marks.empty()) marks.erase(lower(x - 1), lower(x + 1));
        }
    }
    void prepare(int x, int end, int width, uint16_t blank) {
        if (x < complex_end) {
            split_at(x, width, blank);
            split_at(end, width, blank);
        }
        if (end == width) wrapped = false;
        if (!marks.empty() && marks.back().x >= x) marks.erase(lower(x), lower(end));
        if (end >= complex_end) complex_end = std::min(x, complex_end);
    }
    void erase(int x, int end, int width, uint16_t blank, uint64_t stamp) {
        if (!x && end == width) return clear(width, blank, stamp);
        version = stamp;
        prepare(x, end, width, blank);
        fill(x, end, width, blank);
    }
    void shift(int x, int n, int width, bool right, uint16_t blank, uint64_t stamp) {
        n = std::min(n, width - x);
        version = stamp;
        wrapped = false;
        split_at(x, width, blank);
        split_at(right ? width - n : x + n, width, blank);
        if (complex_end > x && right) complex_end = std::min(width, complex_end + n);
        int src = right ? x : x + n;
        int dst = right ? x + n : x;
        size_t count = width - x - n;
        if (!marks.empty()) {
            if (right) marks.erase(lower(width - n), marks.end());
            else marks.erase(lower(x), lower(x + n));
            for (Mark& m : marks) {
                if (m.x >= src) m.x += dst - src;
            }
        }
        if (has_text) std::memmove(text + dst, text + src, count * sizeof(*text));
        if (style_end > x) {
            std::memmove(styles + dst, styles + src, count * sizeof(*styles));
            if (right) style_end = std::min(width, style_end + n);
        }
        if (right) fill(x, x + n, width, blank);
        else fill(width - n, width, width, blank);
    }
};

struct Cursor {
    int x = 0, y = 0;
    bool pending = false;
};

struct Saved {
    Cursor pos;
    bool origin = false, wrap = true;
};

// Rows use fixed SoA slabs. Only the visible rows and populated history
// touch backing pages. Partial scrolls swap descriptors, not cell arrays.
struct Grid {
    int width, height, capacity;
    int head = 0, depth = 0;
    int top = 0, bottom;
    Cursor pos;
    Saved saved;
    std::unique_ptr<char32_t[]> text;
    std::unique_ptr<uint16_t[]> styles;
    std::vector<Row> lines;

    Grid(int cols, int rows, int history)
        : width(cols), height(rows),
          capacity(rows + std::clamp(history, 0, cell_budget / cols - rows)),
          bottom(rows - 1),
          text(std::make_unique_for_overwrite<char32_t[]>(width * capacity)),
          styles(std::make_unique_for_overwrite<uint16_t[]>(width * capacity)),
          lines(capacity) {
        for (int i = 0; i < capacity; ++i) {
            lines[i].text = text.get() + i * width;
            lines[i].styles = styles.get() + i * width;
        }
    }

    int physical(int y) const {
        int i = y + head;
        if (i >= capacity) i -= capacity;
        if (i < 0) i += capacity;
        return i;
    }
    Row& row(int y) {
        assert(y >= -depth && y < height);
        return lines[physical(y)];
    }

    void reset(uint64_t& version, bool keepHistory = false) {
        if (!keepHistory) head = depth = 0;
        top = 0;
        bottom = height - 1;
        pos = {};
        saved = {};
        for (int y = 0; y < height; ++y) row(y).clear(width, 0, ++version);
    }

    void resize(int w, int h, int history, uint64_t& version) {
        Grid next(w, h, history);
        // Keep the cursor visible when shrinking. On grow, recover as many
        // rows as possible from history. Horizontal clipping is not reflow.
        int shift = h < height ? std::max(pos.y - h + 1, 0) : -std::min(h - height, depth);
        next.head = next.depth = std::min(depth + shift, next.capacity - h);
        auto adjust = [&](Cursor c) {
            c.pending &= w == width;
            c.x = std::min(c.x, w - 1);
            c.y = std::clamp(c.y - shift, 0, h - 1);
            return c;
        };
        next.pos = adjust(pos);
        next.saved = {adjust(saved.pos), saved.origin, saved.wrap};
        for (int y = -next.depth; y < h; ++y) {
            Row& dst = next.row(y);
            if (y + shift >= height) {
                dst.clear(w, 0, ++version);
                continue;
            }
            Row& src = row(y + shift);
            int count = std::min(width, w);
            if (w < width && src.has_text && src.text[w] == 0) --count;
            dst.has_text = src.has_text;
            dst.complex_end = std::min(count, src.complex_end);
            dst.style_end = std::min(count, src.style_end);
            if (src.has_text) std::copy_n(src.text, count, dst.text);
            if (dst.style_end) {
                std::copy_n(src.styles, count, dst.styles);
                std::fill(dst.styles + count, dst.styles + w, 0);
            }
            if (dst.has_text) std::fill(dst.text + count, dst.text + w, U' ');
            src.marks.erase(src.lower(count), src.marks.end());
            dst.marks = std::move(src.marks);
            dst.wrapped = width == w && src.wrapped;
            dst.wide_pad = dst.wrapped && src.wide_pad;
            dst.version = ++version;
        }
        *this = std::move(next);
    }

    void reflow(int w, int h, int history, uint64_t& version) {
        // Stream directly into the new ring. Even a single logical line
        // spanning the entire scrollback needs no extra line-sized buffer.
        Grid next(w, h, history);
        next.pos.y = -1;
        next.saved = saved;
        next.saved.pos.y = -1;
        int x = 0, y = 0;
        Row* dst = &next.lines.front();
        dst->clear(w, 0, ++version);
        auto advance = [&](bool wrapped) {
            // Never let output below the cursor evict it from the viewport.
            if (next.pos.y >= 0 && y + 1 >= next.pos.y + h) return false;
            dst->wrapped = wrapped;
            dst->wide_pad = wrapped && x < w;
            x = 0;
            dst = &next.lines[++y % next.capacity];
            dst->clear(w, 0, ++version);
            return true;
        };

        auto append = [&](int sy, Row& src) {
            int end = src.content_end(width);
            if (sy == pos.y) end = std::max(end, pos.x + int(pos.pending));
            auto mark = src.marks.begin();
            for (int from = 0; from < end;) {
                if (x == w && !advance(true)) return false;
                int n = std::min(w - x, end - from);
                if (from + n < end && !src.codepoints()[from + n]) --n;
                if (!n && w > 1) {
                    if (!advance(true)) return false;
                    continue;
                }
                // A one-column screen uses the same replacement as put().
                const bool replacement = n == 0;
                const int take = replacement ? 2 : n;
                if (replacement) n = 1;
                if (src.has_text) {
                    dst->materialize(x, x + n, w);
                    if (replacement) dst->text[x] = 0xfffd;
                    else std::copy_n(src.text + from, n, dst->text + x);
                }
                if (from < src.style_end) {
                    if (!dst->style_end && (x || n < w)) std::fill_n(dst->styles, w, 0);
                    std::copy_n(src.styles + from, n, dst->styles + x);
                    dst->style_end = x + n;
                }
                if (from < src.complex_end) dst->complex_end = x + n;
                while (mark != src.marks.end() && mark->x < from + take) {
                    dst->marks.push_back({x + mark->x - from, std::move(mark->suffix)});
                    ++mark;
                }
                auto map = [&](Cursor old, Cursor& mapped) {
                    if (old.y == sy && !old.pending && old.x >= from && old.x < from + take)
                        mapped = {x + std::min(old.x - from, n - 1), y};
                };
                map(pos, next.pos);
                map(saved.pos, next.saved.pos);
                x += n;
                from += take;
            }
            // At the end of a logical line the insertion point can lie just
            // beyond a full row. Only a subsequent printable triggers wrap.
            auto finish = [&](Cursor old, Cursor& mapped) {
                if (old.y != sy || mapped.y >= 0) return;
                const int offset = x + old.x + int(old.pending) - end;
                mapped = {std::min(offset, w - 1), y, offset == w};
            };
            finish(pos, next.pos);
            finish(saved.pos, next.saved.pos);
            return true;
        };

        int last = height - 1;
        while (last > pos.y && !row(last).content_end(width)) --last;
        int visible = 0;
        for (int sy = -depth; sy <= last; ++sy) {
            if (sy > -depth && !row(sy - 1).wrapped && !advance(false)) break;
            if (!sy) visible = y;
            if (!append(sy, row(sy))) break;
        }
        // Empty rows below the prompt absorb expansion before pushing
        // content into history. Keep a cleared viewport clear on resize.
        const int bottom = y + 1 - h;
        const int topRow = std::max({0, bottom, std::min(visible, bottom + height - 1 - last)});
        next.head = topRow % next.capacity;
        next.depth = std::min(topRow, next.capacity - h);
        next.pos.y -= topRow;
        if (next.saved.pos.y < 0) {
            // A saved cursor can be in the trailing blank rows we skipped.
            const int offset = std::max(0, saved.pos.y - last);
            next.saved.pos = {std::min(saved.pos.x, w - 1), std::min(y - topRow + offset, h - 1)};
        } else next.saved.pos.y = std::max(next.saved.pos.y - topRow, 0);
        next.saved.pos.pending &= next.saved.wrap;
        for (int i = y + 1 - topRow; i < h; ++i) next.row(i).clear(w, 0, ++version);
        *this = std::move(next);
    }

    void reverse_rows(int start, int end) {
        while (start < --end) std::swap(row(start++), row(end));
    }
};

inline void widen(char32_t* __restrict dst, const char* __restrict src, int n) {
    for (int i = 0; i < n; ++i) dst[i] = static_cast<unsigned char>(src[i]);
}

} // namespace

struct Screen::State {
    int history_limit;
    Grid primary, secondary;
    bool alt = false, origin = false, wrap = true, insert = false;
    uint64_t version = 0, scrolled = 0;
    Styles palette;

    State(int w, int h, int limit)
        : history_limit(limit), primary(w, h, limit), secondary(w, h, 0) {
        primary.reset(version);
        secondary.reset(version);
    }

    Grid& grid() { return alt ? secondary : primary; }

    void importRow(Row& dest, const Row& src, const Styles& sourcePalette) {
        dest.version = ++version;
        dest.has_text = src.has_text;
        if (src.has_text) std::copy_n(src.text, primary.width, dest.text);
        dest.wrapped = src.wrapped;
        dest.wide_pad = src.wide_pad;
        dest.complex_end = src.complex_end;
        dest.marks = src.marks;
        dest.style_end = src.style_end;
        if (!src.style_end) return;
        // Each screen has its own style table. Translate one run at a time.
        for (int x = 0; x < src.style_end;) {
            const auto id = src.styles[x];
            int end = x + 1;
            while (end < src.style_end && src.styles[end] == id) ++end;
            std::fill(dest.styles + x, dest.styles + end, palette.intern(sourcePalette[id]));
            x = end;
        }
        std::fill(dest.styles + src.style_end, dest.styles + primary.width, 0);
    }

    void roll(Grid& g, int count) {
        g.head = g.physical(count);
        g.depth = std::min(g.depth + count, g.capacity - g.height);
        if (!alt && g.capacity > g.height) scrolled += count;
    }

    void scroll(int start, int end, int delta, uint16_t blank, bool record) {
        auto& g = grid();
        int height = end - start + 1;
        delta = std::clamp(delta, -height, height);
        if (!delta) return;
        if (delta > 0 && start == 0 && end == g.height - 1 && record) {
            roll(g, delta);
        } else {
            // Rotate a subregion in place, even when the ring wraps inside it.
            int mid = delta > 0 ? start + delta : end + 1 + delta;
            g.reverse_rows(start, mid);
            g.reverse_rows(mid, end + 1);
            g.reverse_rows(start, end + 1);
        }
        int first = delta > 0 ? end + 1 - delta : start;
        int limit = delta > 0 ? end + 1 : start - delta;
        for (int i = first; i < limit; ++i) g.row(i).clear(g.width, blank, ++version);
    }

    void advance(Grid& g, uint16_t blank, bool overwrite = false) {
        g.pos.pending = false;
        if (g.pos.y != g.bottom) {
            if (g.pos.y < g.height - 1) ++g.pos.y;
        } else if (g.top == 0 && g.bottom == g.height - 1) {
            roll(g, 1);
            // A complete ASCII row follows immediately on a long run. Avoid
            // writing all six bytes per cell twice in that case.
            if (!overwrite) g.row(g.pos.y).clear(g.width, blank, ++version);
        } else {
            scroll(g.top, g.bottom, 1, blank, true);
        }
    }

    void wrap_line(Grid& g, uint16_t blank, bool overwrite = false) {
        Row& line = g.row(g.pos.y);
        line.wrapped = true;
        line.wide_pad = !g.pos.pending && line.codepoints()[g.pos.x] == U' ' &&
                        !line.style_ids()[g.pos.x] && line.combining(g.pos.x).empty();
        line.version = ++version;
        g.pos.x = 0;
        advance(g, blank, overwrite);
    }

    Row& prepare(Grid& g, int length, uint16_t blank, uint16_t id) {
        Row& line = g.row(g.pos.y);
        int x = g.pos.x, end = x + length, width = g.width;
        if (insert) [[unlikely]] line.shift(x, length, width, true, blank, ++version);
        else {
            if (x < line.complex_end) [[unlikely]] line.prepare(x, end, width, blank);
            else if (end == width) line.wrapped = false;
            line.version = ++version;
        }
        line.materialize(x, end, width);
        if (id || x < line.style_end) line.paint(x, end, width, id);
        return line;
    }

    void forward(Grid& g, int n) const {
        g.pos.x += n;
        if (g.pos.x == g.width) {
            --g.pos.x;
            g.pos.pending = wrap;
        }
    }

    void ascii(Grid& g, std::string_view bytes, uint16_t id, uint16_t blank) {
        while (!bytes.empty()) {
            if (g.pos.pending) wrap_line(g, blank, bytes.size() >= size_t(g.width));
            int n = static_cast<int>(std::min<size_t>(g.width - g.pos.x, bytes.size()));
            Row& line = prepare(g, n, blank, id);
            widen(line.text + g.pos.x, bytes.data(), n);
            forward(g, n);
            bytes.remove_prefix(n);
            if (!wrap && !bytes.empty()) {
                line.text[g.width - 1] = static_cast<unsigned char>(bytes.back());
                return;
            }
        }
    }
};

Screen::Screen(int cols, int rows, int history)
    : state_(std::make_unique<State>(std::clamp(cols, 1, max_dimension),
                                    std::clamp(rows, 1, max_dimension), history)) {}
Screen::~Screen() = default;
Screen::Screen(Screen&&) noexcept = default;
Screen& Screen::operator=(Screen&&) noexcept = default;

int Screen::cols() const { return state_->grid().width; }
int Screen::rows() const { return state_->grid().height; }
int Screen::history() const { return state_->grid().depth; }
uint64_t Screen::scroll_count() const { return state_->scrolled; }
int Screen::x() const { return state_->grid().pos.x; }
int Screen::y() const { return state_->grid().pos.y; }
int Screen::cursor_row() const { return y() - (state_->origin ? state_->grid().top : 0); }
bool Screen::alternate() const { return state_->alt; }
bool Screen::origin() const { return state_->origin; }
bool Screen::wrap() const { return state_->wrap; }
bool Screen::insert() const { return state_->insert; }

RowView Screen::row(int y) const {
    auto& line = state_->grid().row(y);
    return {line.codepoints(), line.style_ids(), line.version, line.wrapped, !line.marks.empty()};
}
std::u32string_view Screen::combining(int x, int y) const {
    return state_->grid().row(y).combining(x);
}
Style Screen::style(uint16_t id) const { return state_->palette[id]; }

void Screen::reset(bool keepHistory) {
    auto& s = *state_;
    s.primary.reset(s.version,keepHistory);
    s.secondary.reset(s.version);
    if (!keepHistory) s.palette.reset();
    s.alt = s.origin = s.insert = false;
    s.wrap = true;
}

void Screen::appendTranscript(const Screen& source, int visibleRows) {
    auto& s = *state_;
    auto& g = s.primary;
    auto& src = source.state_->primary;
    if (this == &source || s.alt || g.width != src.width) return;
    int limit = std::clamp(visibleRows,0,src.height);
    while (limit && !src.row(limit-1).content_end(src.width)) --limit;
    // Rows that would immediately fall out of the destination ring can be
    // skipped. Keep one slot for the next local prompt.
    int first = std::max(-src.depth,limit-g.capacity+1);
    if (first>=limit) return;
    if (g.pos.x || g.pos.pending) s.advance(g,0);
    g.pos.x = 0;
    for (int y=first;y<limit;++y) {
        s.importRow(g.row(g.pos.y), src.row(y), source.state_->palette);
        s.advance(g,0);
    }
}

bool Screen::replaceHistory(const Screen& snapshot) {
    auto& s = *state_;
    auto& g = s.primary;
    auto& src = snapshot.state_->primary;
    if (this == &snapshot || s.alt || snapshot.alternate() || g.width != src.width) return false;
    // Negative coordinates wrap immediately before the current ring head.
    // Leave the head fixed so no live row moves or receives a new version.
    g.depth = std::min(src.depth, g.capacity - g.height);
    for (int y = -g.depth; y < 0; ++y)
        s.importRow(g.row(y), src.row(y), snapshot.state_->palette);
    return true;
}

void Screen::resize(int cols, int rows) {
    auto& s = *state_;
    cols = std::clamp(cols, 1, max_dimension);
    rows = std::clamp(rows, 1, max_dimension);
    if (cols == s.primary.width && rows == s.primary.height) return;
    s.primary.resize(cols, rows, s.history_limit, s.version);
    s.secondary.resize(cols, rows, 0, s.version);
}

void Screen::resizeReflow(int cols, int rows) {
    auto& s = *state_;
    cols = std::clamp(cols, 1, max_dimension);
    rows = std::clamp(rows, 1, max_dimension);
    // Preserve fixed layouts for applications using scroll regions or
    // disabling autowrap. The alternate screen is always a clipped grid.
    if (cols == s.primary.width || s.primary.top || s.primary.bottom != s.primary.height - 1 ||
        (!s.alt && (!s.wrap || s.origin))) return resize(cols, rows);
    s.primary.reflow(cols, rows, s.history_limit, s.version);
    s.secondary.resize(cols, rows, 0, s.version);
}

void Screen::put_ascii(std::string_view bytes, Style style) {
    auto& s = *state_;
    const uint16_t id = s.palette.intern(style);
    s.ascii(s.grid(), bytes, id, s.palette.blank(style));
}

void Screen::put_ascii_line(std::string_view bytes, Style style) {
    auto& s = *state_;
    auto& g = s.grid();
    const uint16_t id = s.palette.intern(style);
    const uint16_t blank = s.palette.blank(style);
    if (!g.pos.pending && bytes.size() <= size_t(g.width - g.pos.x)) {
        auto& line = s.prepare(g, int(bytes.size()), blank, id);
        widen(line.text + g.pos.x, bytes.data(), int(bytes.size()));
    } else s.ascii(g, bytes, id, blank);
    g.pos.x = 0;
    s.advance(g, blank);
}

void Screen::put_wide(std::u32string_view run, Style style) {
    auto& s = *state_;
    auto& g = s.grid();
    const int cells = int(run.size()) * 2;
    if (cells > g.width - g.pos.x || s.insert || !g.row(g.pos.y).marks.empty()) {
        for (char32_t cp : run) put(cp,style);
        return;
    }
    auto blank = s.palette.blank(style);
    auto& line = s.prepare(g, cells, blank, s.palette.intern(style));
    line.complex_end = std::max(line.complex_end, g.pos.x + cells);
    auto* dst = line.text + g.pos.x;
    for (size_t i = 0; i < run.size(); ++i) {
        dst[2*i] = run[i];
        dst[2*i+1] = 0;
    }
    s.forward(g,cells);
}

void Screen::put(char32_t cp, Style style) {
    auto& s = *state_;
    auto& g = s.grid();
    if (!cp || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)) cp = 0xfffd;
    int width = cell_width(cp);
    Row& prev = g.row(g.pos.y);
    if (width == 0 || !prev.marks.empty()) {
        int col = g.pos.pending ? g.pos.x : g.pos.x - 1;
        if (col > 0 && !prev.codepoints()[col]) --col;
        if (col >= 0) {
            auto suffix = prev.combining(col);
            if (width == 0 || (!suffix.empty() && suffix.size() < max_cluster_suffix &&
                               suffix.back() == 0x200d)) {
                prev.combine(col, cp);
                prev.version = ++s.version;
                return;
            }
        }
        if (width == 0) return;
    }
    uint16_t blank = s.palette.blank(style);
    if (width > g.width || (!s.wrap && g.pos.x + width > g.width)) {
        cp = 0xfffd;
        width = 1;
    }
    if (g.pos.pending || g.pos.x + width > g.width) s.wrap_line(g, blank);
    Row& line = s.prepare(g, width, blank, s.palette.intern(style));
    line.text[g.pos.x] = cp;
    if (width == 2) {
        line.complex_end = std::max(line.complex_end, g.pos.x + 2);
        line.text[g.pos.x + 1] = 0;
    }
    s.forward(g, width);
}

void Screen::move(int x, int y) {
    auto& g = state_->grid();
    int top = state_->origin ? g.top : 0;
    int bottom = state_->origin ? g.bottom : g.height - 1;
    g.pos = {std::clamp(x, 0, g.width - 1), top + std::clamp(y, 0, bottom - top)};
}

void Screen::relative(int dx, int dy) {
    auto& g = state_->grid();
    int y = g.pos.y;
    int top = (y >= g.top && dy < 0) ? g.top : 0;
    int bottom = (y <= g.bottom && dy > 0) ? g.bottom : g.height - 1;
    g.pos.x += std::clamp(dx, -g.pos.x, g.width - g.pos.x - 1);
    g.pos.y += std::clamp(dy, top - y, bottom - y);
    g.pos.pending = false;
}

void Screen::carriage_return() {
    auto& pos = state_->grid().pos;
    pos.x = 0;
    pos.pending = false;
}
void Screen::linefeed(Style style) {
    state_->advance(state_->grid(), state_->palette.blank(style));
}
void Screen::reverse_index(Style style) {
    auto& g = state_->grid();
    g.pos.pending = false;
    if (g.pos.y == g.top) scroll(-1, style);
    else if (g.pos.y > 0) --g.pos.y;
}
void Screen::tab() { relative(8 - x() % 8, 0); }

void Screen::save_cursor() {
    auto& s = *state_;
    auto& g = s.grid();
    g.saved = {g.pos, s.origin, s.wrap};
}
void Screen::restore_cursor() {
    auto& s = *state_;
    auto& g = s.grid();
    s.origin = g.saved.origin;
    s.wrap = g.saved.wrap;
    g.pos = g.saved.pos;
    if (s.origin) g.pos.y = std::clamp(g.pos.y, g.top, g.bottom);
}

void Screen::set_margins(int top, int bottom) {
    auto& g = state_->grid();
    if (top < 0 || top >= bottom || bottom >= g.height) return;
    g.top = top;
    g.bottom = bottom;
    move(0, 0);
}

void Screen::set_alternate(bool enabled, bool clear) {
    auto& s = *state_;
    if (s.alt == enabled) return;
    if (enabled) {
        if (clear) s.secondary.reset(s.version);
        s.secondary.pos = s.primary.pos;
        s.secondary.pos.pending = false;
    }
    s.alt = enabled;
    auto& g = s.grid();
    if (s.origin) g.pos.y = std::clamp(g.pos.y, g.top, g.bottom);
    g.pos.pending &= s.wrap;
}
void Screen::set_origin(bool enabled) {
    state_->origin = enabled;
    move(0, 0);
}
void Screen::set_wrap(bool enabled) {
    state_->wrap = enabled;
    if (!enabled) state_->grid().pos.pending = false;
}
void Screen::set_insert(bool enabled) { state_->insert = enabled; }

void Screen::erase_line(int mode, Style style) {
    auto& g = state_->grid();
    if (mode < 0 || mode > 2) return;
    g.pos.pending = false;
    int start = mode == 0 ? g.pos.x : 0;
    int end = mode == 1 ? g.pos.x + 1 : g.width;
    g.row(g.pos.y).erase(start, end, g.width, state_->palette.blank(style), ++state_->version);
}
void Screen::erase_display(int mode, Style style) {
    auto& g = state_->grid();
    if (mode == 3) {
        g.depth = 0;
        return;
    }
    if (mode < 0 || mode > 2) return;
    g.pos.pending = false;
    if (mode != 2) erase_line(mode, style);
    int start = mode == 0 ? g.pos.y + 1 : 0;
    int end = mode == 1 ? g.pos.y : g.height;
    uint16_t blank = state_->palette.blank(style);
    for (int y = start; y < end; ++y) g.row(y).clear(g.width, blank, ++state_->version);
}

void Screen::erase_chars(int n, Style style) {
    auto& g = state_->grid();
    if (n <= 0) return;
    g.pos.pending = false;
    int end = g.pos.x + std::min(n, g.width - g.pos.x);
    g.row(g.pos.y).erase(g.pos.x, end, g.width, state_->palette.blank(style), ++state_->version);
}
void Screen::insert_chars(int n, Style style) {
    auto& g = state_->grid();
    if (n <= 0) return;
    g.pos.pending = false;
    g.row(g.pos.y).shift(g.pos.x, n, g.width, true, state_->palette.blank(style), ++state_->version);
}
void Screen::delete_chars(int n, Style style) {
    auto& g = state_->grid();
    if (n <= 0) return;
    g.pos.pending = false;
    g.row(g.pos.y).shift(g.pos.x, n, g.width, false, state_->palette.blank(style), ++state_->version);
}
void Screen::insert_lines(int n, Style style) {
    auto& g = state_->grid();
    if (n <= 0 || g.pos.y < g.top || g.pos.y > g.bottom) return;
    carriage_return();
    state_->scroll(g.pos.y, g.bottom, -n, state_->palette.blank(style), false);
}
void Screen::delete_lines(int n, Style style) {
    auto& g = state_->grid();
    if (n <= 0 || g.pos.y < g.top || g.pos.y > g.bottom) return;
    carriage_return();
    state_->scroll(g.pos.y, g.bottom, n, state_->palette.blank(style), false);
}
void Screen::scroll(int n, Style style) {
    auto& g = state_->grid();
    g.pos.pending = false;
    state_->scroll(g.top, g.bottom, n, state_->palette.blank(style), true);
}

} // namespace cube
