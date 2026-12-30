#pragma once

#include "cube/screen.hpp"

#include <array>
#include <functional>
#include <string>

namespace cube {

inline constexpr uint32_t default_foreground = 0xdbe5ed;
inline constexpr uint32_t default_background = 0x101419;
inline constexpr uint32_t default_cursor = 0x6de5c1;

struct Palette {
    uint32_t fg = default_foreground, bg = default_background, cursor = default_cursor;
    uint32_t selection = 0x325574, selectionText = 0xffffff;
    std::array<uint32_t,16> ansi = {
        0x20262f, 0xf47882, 0x73d6a3, 0xe9bc73, 0x78adf6, 0xbf96ec, 0x69cdd9, 0xc2cdd8,
        0x778593, 0xff9297, 0x8be9b5, 0xffd58d, 0x9ac9ff, 0xd7adff, 0x90eff0, 0xf4f8fc,
    };
    bool operator==(const Palette&) const = default;
};

[[nodiscard]] uint32_t ansi_color(unsigned index) noexcept;

// A stream can be split at any byte, including in a code point or control string.
// All methods and the reply callback run synchronously on the owning thread.
class Terminal {
public:
    Terminal(int cols, int rows, int history = 10000);
    void feed(std::string_view bytes);
    // Start a fresh stream after transport loss. Keep primary history.
    void resetForReconnect();

    Screen screen;
    Palette palette;
    bool cursor_visible = true;
    bool application_cursor = false;
    bool application_keypad = false;
    bool auto_newline = false;
    bool bracketed_paste = false;
    bool mouse_sgr = false;
    bool focus_events = false;
    bool synchronized_output = false;
    int mouse_mode = 0;   // 0, 1000, 1002 or 1003
    int cursor_shape = 0; // DECSCUSR
    std::string title;
    // Copy the view before returning if the write is asynchronous.
    std::function<void(std::string_view)> reply;
    // Opt-in only. The host validates and decodes this base64 payload before
    // writing. Clipboard reads are never requested from the host.
    std::function<void(std::string_view)> clipboard_write;
    // Optional, synchronous OSC 7 and bootstrap notifications. Both views
    // are valid only for the duration of the callback.
    std::function<void(std::string_view,std::string_view)> remote_info;

private:
    enum class State { ground, escape, csi, string, string_escape };
    State state_ = State::ground;

    struct Rendition {
        Style style{};
        bool graphics[2]{};
        int charset = 0;
    };
    Rendition current_{}, saved_[2]{}, primary_{};
    char32_t last_ = 0;

    struct Decoder {
        char32_t code = 0;
        int remaining = 0;
        uint8_t low = 0x80, high = 0xbf;
        bool accept(uint8_t byte);
    } decoder_;

    // Empty parameters are -1. Remember ':' subparameters separately to
    // distinguish e.g. 38:2::r:g:b from 38;2;r;g;b.
    std::array<int, 32> params_{};
    std::array<char, 32> separators_{};
    int count_ = 0;
    char prefix_ = 0, intermediate_ = 0;
    bool ignore_ = false;

    // Ordinary OSCs and queries stay inline. Only clipboard writes and
    // passthrough frames may spill, with explicit byte and nesting limits.
    std::array<char, 1024> inline_string_{};
    std::string spill_;
    std::size_t string_size_ = 0;
    uint8_t string_kind_ = 0;
    unsigned tmux_depth_ = 0;

    void control(uint8_t byte);
    void process(uint8_t byte);
    void escape(uint8_t byte);
    std::size_t csi(std::string_view bytes);
    void dispatch(char final);
    void append_string(uint8_t byte);
    void finish_string();
    void osc(std::string_view text);
    void capabilities(std::string_view names) const;
    void report_mode(int number) const;
    void sgr();
    void mode(int number, bool enable);
    void save();
    void restore();
    void reset(bool keepHistory = false);
    void respond(std::string_view text) const;
    int param(int index, int fallback = 0) const;
};

} // namespace cube
