#pragma once

#include <cstdint>
#include <memory>
#include <string_view>

namespace cube {

enum Attr : uint16_t {
    Bold = 1, Dim = 2, Italic = 4, Underline = 8, Blink = 16,
    Inverse = 32, Hidden = 64, Strike = 128
};

struct Style {
    // Packed RGB (0xRRGGBB), or 0x1000000 for the theme default.
    uint32_t fg = 0x1000000, bg = 0x1000000;
    uint16_t flags = 0;
    // One-based ANSI references use the former padding. Zero means a
    // literal RGB/default. fg and bg retain the built-in RGB for consumers
    // without a custom palette, including the scrollback and text tests.
    uint8_t fgIndex = 0, bgIndex = 0;
    bool operator==(const Style&) const = default;
};

struct RowView {
    // Spaces are blanks. A zero follows each double-width code point.
    const char32_t* text;
    const uint16_t* styles;
    uint64_t version;
    bool wrapped;
    bool has_combining;
};

// Single writer. Row views are valid until the next screen mutation.
// Dimensions are clamped to 1..4096. The primary grid and history share
// a 16 Mi-cell budget. Resize preserves the cursor row and clips columns.
class Screen {
public:
    Screen(int cols, int rows, int history = 10000);
    ~Screen();
    Screen(Screen&&) noexcept;
    Screen& operator=(Screen&&) noexcept;

    int cols() const;
    int rows() const;
    int history() const;
    uint64_t scroll_count() const; // cumulative rows pushed into primary history
    int x() const;
    int y() const;
    int cursor_row() const; // origin-relative for cursor commands and reports
    bool alternate() const;
    bool origin() const;
    bool wrap() const;
    bool insert() const;

    // Coordinates are zero-based. History spans [-history(), -1].
    RowView row(int y) const;
    std::u32string_view combining(int x, int y) const;
    Style style(uint16_t id) const;

    void resize(int cols, int rows);
    // Rewrap logical lines on the primary grid. The alternate grid retains
    // resize()'s clipping behavior for full-screen applications.
    void resizeReflow(int cols, int rows);
    void reset(bool keepHistory = false);
    // Append rendered primary rows at the current cursor, without replaying
    // remote control sequences or switching this screen's terminal modes.
    void appendTranscript(const Screen& source, int visibleRows = 4096);
    // Copy only the newest history rows that fit, preserving the viewport and
    // scroll count. Reject self, width changes and alternate grids.
    bool replaceHistory(const Screen& snapshot);
    // Printable ASCII only, validated by the parser.
    void put_ascii(std::string_view bytes, Style style);
    void put(char32_t cp, Style style);
    // Shared classifier for verified double-width BMP runs in the decoder.
    static constexpr bool is_wide_bmp(char32_t cp) {
        return (cp >= 0x4e00 && cp <= 0x9fff) || (cp >= 0x3400 && cp <= 0x4dbf) ||
               (cp >= 0xac00 && cp <= 0xd7a3) || (cp >= 0x3000 && cp <= 0x301f) ||
               (cp >= 0x3041 && cp <= 0x3096) || (cp >= 0x30a1 && cp <= 0x30fa) ||
               (cp >= 0xff01 && cp <= 0xff60);
    }
    void move(int x, int y);
    void relative(int dx, int dy);
    void carriage_return();
    void linefeed(Style style);
    void reverse_index(Style style);
    void tab();
    void save_cursor();
    void restore_cursor();
    void set_margins(int top, int bottom);
    void set_alternate(bool enabled, bool clear);
    void set_origin(bool enabled);
    void set_wrap(bool enabled);
    void set_insert(bool enabled);
    void erase_line(int mode, Style style);
    void erase_display(int mode, Style style);
    void erase_chars(int n, Style style);
    void insert_chars(int n, Style style);
    void delete_chars(int n, Style style);
    void insert_lines(int n, Style style);
    void delete_lines(int n, Style style);
    void scroll(int n, Style style); // positive up, negative down

private:
    friend class Terminal;
    // A printable run immediately followed by CR LF.
    void put_ascii_line(std::string_view bytes, Style style);
    // Parser-validated run of double-width BMP ideographs.
    void put_wide(std::u32string_view run, Style style);
    struct State;
    std::unique_ptr<State> state_;
};

} // namespace cube
