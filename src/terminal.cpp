#include "cube/terminal.hpp"

#include "cube/scan.hpp"

#include <algorithm>
#include <charconv>
#include <cstdio>
#include <utility>

#if !defined(CUBE_FORCE_SCALAR) && defined(__aarch64__) && !defined(__AARCH64EB__)
#include <arm_neon.h>
#include <cstring>
#endif

namespace cube {

uint32_t ansi_color(unsigned index) noexcept {
    static constexpr auto base = Palette{}.ansi;
    if (index < 16) return base[index];
    if (index < 232) {
        constexpr uint32_t cube[] = {0, 95, 135, 175, 215, 255};
        index -= 16;
        return (cube[index / 36] << 16) | (cube[index / 6 % 6] << 8) | cube[index % 6];
    }
    if (index < 256) return 0x010101u * (8 + (index - 232) * 10);
    return 0x1000000;
}

namespace {

inline void indexed(uint32_t& color, uint8_t& ref, unsigned index) {
    color = ansi_color(index);
    ref = index < 16 ? index + 1 : 0;
}

void simple_sgr(Style& style, int p) {
    switch (p) {
    case 0: style = {}; break;
    case 1: style.flags |= Bold; break;
    case 2: style.flags |= Dim; break;
    case 3: style.flags |= Italic; break;
    case 4: style.flags |= Underline; break;
    case 5: case 6: style.flags |= Blink; break;
    case 7: style.flags |= Inverse; break;
    case 8: style.flags |= Hidden; break;
    case 9: style.flags |= Strike; break;
    case 21: style.flags |= Underline; break;
    case 22: style.flags &= ~(Bold | Dim); break;
    case 23: style.flags &= ~Italic; break;
    case 24: style.flags &= ~Underline; break;
    case 25: style.flags &= ~Blink; break;
    case 27: style.flags &= ~Inverse; break;
    case 28: style.flags &= ~Hidden; break;
    case 29: style.flags &= ~Strike; break;
    case 39: style.fg = Style{}.fg; style.fgIndex = 0; break;
    case 49: style.bg = Style{}.bg; style.bgIndex = 0; break;

    default:
        if (p >= 30 && p < 38) indexed(style.fg,style.fgIndex,p - 30);
        else if (p >= 40 && p < 48) indexed(style.bg,style.bgIndex,p - 40);
        else if (p >= 90 && p < 98) indexed(style.fg,style.fgIndex,p - 90 + 8);
        else if (p >= 100 && p < 108) indexed(style.bg,style.bgIndex,p - 100 + 8);
    }
}

// Try complete semicolon-separated SGR with up to three digits per field.
// A private Style copy makes the operation transactional: an incomplete packet,
// other CSI final byte or uncommon syntax falls back to the full VT parser.
inline unsigned compound_sgr(std::string_view bytes, Style& style) {
    Style update = style;
    unsigned i = 2;
    unsigned fields = 0;
    auto number = [&]() -> unsigned {
        if (++fields > 32 || i >= bytes.size()) return 1000;
        unsigned v = bytes[i] - '0';
        if (v > 9) return 1000;
        ++i;
        for (unsigned n = 0; n < 2 && i < bytes.size(); ++n) {
            unsigned d = bytes[i] - '0';
            if (d > 9) break;
            v = 10*v + d;
            ++i;
        }
        return v;
    };
    auto more = [&]() { return i < bytes.size() && bytes[i++] == ';'; };
    for (;;) {
        const unsigned attr = number();
        if (attr > 999) return 0;
        if (attr == 38 || attr == 48) {
            if (!more()) return 0;
            auto kind = number();
            if (!more()) return 0;
            auto& color = attr == 38 ? update.fg : update.bg;
            auto& ref = attr == 38 ? update.fgIndex : update.bgIndex;
            if (kind == 5) {
                unsigned index = number();
                if (index > 255) return 0;
                indexed(color,ref,index);
            } else if (kind == 2) {
                unsigned r = number();
                if (!more()) return 0;
                unsigned g = number();
                if (!more()) return 0;
                unsigned b = number();
                if ((r | g | b) > 255) return 0;
                color = r << 16 | g << 8 | b;
                ref = 0;
            } else {
                return 0;
            }
        } else {
            if (attr == 58) return 0; // The full SGR parser consumes underline colors.
            simple_sgr(update, attr);
        }

        if (i >= bytes.size()) return 0;
        if (bytes[i] == 'm') {
            style = update;
            return i + 1;
        }
        if (!more()) return 0;
    }
}

// Match common SGR sequences such as ESC[0m and ESC[32m in one step.
// Compound attributes take the bounded parser, incomplete input uses the FSM.
inline unsigned short_sgr(std::string_view bytes, Style& style) {
    if (bytes.size() < 3 || bytes[1] != '[') return 0;
    if (bytes[2] == 'm') {
        style = {};
        return 3;
    }
    const unsigned digit = bytes[2] - '0';
    if (digit > 9 || bytes.size() < 4) return 0;
    if (bytes[3] == 'm') {
        simple_sgr(style, digit);
        return 4;
    }
    const unsigned last = bytes[3] - '0';
    if (last > 9 || bytes.size() < 5 || bytes[4] != 'm') {
        if (bytes[3] == ';' || (bytes.size() >= 5 && bytes[4] == ';'))
            return compound_sgr(bytes, style);
        return 0;
    }
    simple_sgr(style, digit * 10 + last);
    return 5;
}

// Continue a run of validated double-width BMP code points. Incomplete UTF-8,
// modifiers and all other widths are left to the streaming decoder.
inline std::size_t wide_run(std::string_view bytes, char32_t (&run)[64]) {
    const auto* p = reinterpret_cast<const unsigned char*>(bytes.data());
    const auto limit = std::min(std::size(run), bytes.size() / 3);
    std::size_t n = 1;
    while (n < limit) {
        const auto* next = p + n*3;
#if !defined(CUBE_FORCE_SCALAR) && defined(__aarch64__) && !defined(__AARCH64EB__)
        // Restrict the interleaved load to longer runs with a plausible
        // ideograph in the final lane. Every triple is verified below.
        if (n >= 4 && limit - n >= 8 && static_cast<unsigned>(next[21] - 0xe4) < 6) {
            const auto v = vld3_u8(next);
            // Widen by shifting four, then another eight bits below to move
            // the four payload bits into position and discard the UTF-8 prefix.
            const auto lead = vshll_n_u8(v.val[0], 4);
            const auto mid = vshll_n_u8(vand_u8(v.val[1], vdup_n_u8(63)), 6);
            const auto tail = vmovl_u8(vand_u8(v.val[2], vdup_n_u8(63)));
            const auto cp = vorrq_u16(vshlq_n_u16(lead, 8), vorrq_u16(mid, tail));
            const auto valid = vceq_u8(vand_u8(v.val[0], vdup_n_u8(0xf0)), vdup_n_u8(0xe0));
            const auto a = vceq_u8(vand_u8(v.val[1], vdup_n_u8(0xc0)), vdup_n_u8(0x80));
            const auto b = vceq_u8(vand_u8(v.val[2], vdup_n_u8(0xc0)), vdup_n_u8(0x80));
            const auto ideographs = vcleq_u16(vsubq_u16(cp, vdupq_n_u16(0x4e00)),
                                               vdupq_n_u16(0x9fff - 0x4e00));
            if (vminv_u8(vand_u8(vand_u8(valid, a), vand_u8(b, vmovn_u16(ideographs))))) {
                const auto lo = vmovl_u16(vget_low_u16(cp));
                const auto hi = vmovl_u16(vget_high_u16(cp));
                std::memcpy(run + n, &lo, sizeof(lo));
                std::memcpy(run + n + 4, &hi, sizeof(hi));
                n += 8;
                continue;
            }
        }
#endif
        if ((next[0] & 0xf0) != 0xe0 || (next[1] & 0xc0) != 0x80 || (next[2] & 0xc0) != 0x80)
            break;
        const char32_t cp = ((next[0] & 15) << 12) | ((next[1] & 63) << 6) | (next[2] & 63);
        // This whitelist also excludes overlong forms and surrogates.
        if (!Screen::is_wide_bmp(cp)) break;
        run[n++] = cp;
    }
    return n;
}

} // namespace

Terminal::Terminal(int cols, int rows, int history) : screen(cols, rows, history) {}

// Reject overlong encodings, UTF-16 surrogates, and values beyond U+10FFFF
// on the first offending byte so a following escape cannot be swallowed.
bool Terminal::Decoder::accept(uint8_t byte) {
    if (remaining) {
        if (byte < low || byte > high) return false;
        low = 0x80;
        high = 0xbf;
        code = (code << 6) | (byte & 63);
        --remaining;
    } else if (byte < 0x80) {
        code = byte;
    } else if (byte < 0xc2 || byte > 0xf4) {
        return false;
    } else if (byte < 0xe0) {
        code = byte & 31;
        remaining = 1;
    } else if (byte < 0xf0) {
        code = byte & 15;
        remaining = 2;
        if (byte == 0xe0) low = 0xa0;
        if (byte == 0xed) high = 0x9f;
    } else {
        code = byte & 7;
        remaining = 3;
        if (byte == 0xf0) low = 0x90;
        if (byte == 0xf4) high = 0x8f;
    }
    return true;
}

void Terminal::feed(std::string_view bytes) {
    while (!bytes.empty()) {
        const auto c = static_cast<uint8_t>(bytes.front());
        if (state_ == State::csi) {
            bytes.remove_prefix(csi(bytes));
            continue;
        } else if (state_ != State::ground) {
            process(c);
        } else if (decoder_.remaining || c >= 0x80) {
            // Latin extensions and common combining marks are two-byte scalars.
            if (!decoder_.remaining && c >= 0xc2 && c <= 0xdf && bytes.size() >= 2 &&
                (bytes[1] & 0xc0) == 0x80) {
                const char32_t cp = ((c & 31) << 6) | (bytes[1] & 63);
                if (cp >= 0xa0) screen.put(last_ = cp, current_.style);
                bytes.remove_prefix(2);
                continue;
            }
            // A contiguous, valid three-byte sequence covers most CJK text.
            // E0 and ED need stricter second-byte bounds, handled below.
            if (!decoder_.remaining && c >= 0xe1 && c <= 0xef && c != 0xed && bytes.size() >= 3) {
                const auto b1 = static_cast<uint8_t>(bytes[1]);
                const auto b2 = static_cast<uint8_t>(bytes[2]);
                if ((b1 & 0xc0) == 0x80 && (b2 & 0xc0) == 0x80) {
                    last_ = ((c & 15) << 12) | ((b1 & 63) << 6) | (b2 & 63);
                    if (Screen::is_wide_bmp(last_) && bytes.size() >= 6) {
                        char32_t run[64];
                        run[0] = last_;
                        const auto n = wide_run(bytes, run);
                        if (n > 1) {
                            screen.put_wide({run,n}, current_.style);
                            last_ = run[n-1];
                            bytes.remove_prefix(3*n);
                            continue;
                        }
                    }
                    screen.put(last_, current_.style);
                    bytes.remove_prefix(3);
                    continue;
                }
            }
            if (!decoder_.remaining && c >= 0xf0 && c <= 0xf4 && bytes.size() >= 4) {
                const auto b1 = static_cast<uint8_t>(bytes[1]);
                const auto b2 = static_cast<uint8_t>(bytes[2]);
                const auto b3 = static_cast<uint8_t>(bytes[3]);
                const char32_t cp = ((c & 7) << 18) | ((b1 & 63) << 12) |
                                    ((b2 & 63) << 6) | (b3 & 63);
                if ((b1 & 0xc0) == 0x80 && (b2 & 0xc0) == 0x80 && (b3 & 0xc0) == 0x80 &&
                    cp >= 0x10000 && cp <= 0x10ffff) {
                    screen.put(last_ = cp, current_.style);
                    bytes.remove_prefix(4);
                    continue;
                }
            }
            if (!decoder_.accept(c)) {
                const bool retry = decoder_.remaining != 0;
                decoder_ = {};
                screen.put(last_ = U'\ufffd', current_.style);
                if (retry) continue;
            } else if (!decoder_.remaining && decoder_.code >= 0xa0) {
                screen.put(last_ = decoder_.code, current_.style);
            }
        } else if (c < 0x20) {
            if (c == 0x1b) {
                if (const auto n = short_sgr(bytes, current_.style)) {
                    bytes.remove_prefix(n);
                    continue;
                }
            }
            control(c);
        } else if (c != 0x7f) {
            if (current_.graphics[current_.charset]) {
                static constexpr char32_t graphics[] = U"◆▒␉␌␍␊°±␤␋┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·";
                last_ = c >= 0x60 ? graphics[c - 0x60] : c;
                screen.put(last_, current_.style);
            } else {
                // The first byte is already known to be printable.
                const bool pair = bytes.size() >= 2 && static_cast<unsigned char>(bytes[1] - 32) < 95;
                const std::size_t n = pair ? 2 + ascii_prefix(bytes.substr(2)) : 1;
                last_ = bytes[n - 1];
                if (bytes.size() - n >= 2 && bytes[n] == '\r' && bytes[n + 1] == '\n') {
                    screen.put_ascii_line(bytes.substr(0, n), current_.style);
                    bytes.remove_prefix(n + 2);
                } else {
                    screen.put_ascii(bytes.substr(0, n), current_.style);
                    bytes.remove_prefix(n);
                }
                continue;
            }
        }
        bytes.remove_prefix(1);
    }
}

void Terminal::control(uint8_t c) {
    switch (c) {
    case '\b': screen.relative(-1, 0); break;
    case '\t': screen.tab(); break;
    case '\n': case '\v': case '\f':
        if (auto_newline) screen.carriage_return();
        screen.linefeed(current_.style);
        break;
    case '\r': screen.carriage_return(); break;
    case 0x0e: current_.charset = 1; break;
    case 0x0f: current_.charset = 0; break;
    case 0x18: case 0x1a: state_ = State::ground; break; // CAN / SUB
    case 0x1b:
        state_ = State::escape;
        intermediate_ = prefix_ = 0;
        ignore_ = false;
        break;
    }
}

void Terminal::process(uint8_t c) {
    if (state_ == State::string || state_ == State::string_escape) {
        if (c == 0x18 || c == 0x1a) {
            state_ = State::ground;
        } else if (string_kind_ == ']' && c == 7 && state_ == State::string_escape) {
            state_ = State::ground; // A stray ESC before BEL invalidates the OSC.
        } else if ((state_ == State::string_escape && c == '\\') || (string_kind_ == ']' && c == 7)) {
            state_ = State::ground;
            if (!ignore_) finish_string();
        } else if (state_ == State::string_escape) {
            // tmux doubles every ESC in a DCS payload, including an inner
            // terminator. Any other embedded ESC invalidates the entire string.
            state_ = State::string;
            if (string_kind_ == 'P' && c == 0x1b) append_string(c);
            else ignore_ = true;
        } else if (c == 0x1b) {
            state_ = State::string_escape;
        } else if (string_kind_ == ']' && (c < 0x20 || c == 0x7f)) {
            ignore_ = true;
        } else {
            append_string(c);
        }
        return;
    }
    if (c < 0x20) control(c);
    else if (c != 0x7f) escape(c);
}

namespace {
constexpr std::size_t clipboard_limit = 128 * 1024;
constexpr std::size_t passthrough_limit = clipboard_limit + 1024;
constexpr unsigned max_tmux_depth = 4;

bool clipboard_target(std::string_view s) {
    return s.starts_with("52;c;") || s.starts_with("52;;");
}
} // namespace

void Terminal::append_string(uint8_t c) {
    if (ignore_ || (string_kind_ != ']' && string_kind_ != 'P')) return;
    if (string_size_ < inline_string_.size()) {
        inline_string_[string_size_++] = static_cast<char>(c);
        return;
    }
    if (string_size_ == inline_string_.size()) {
        const std::string_view head(inline_string_);
        const bool clipboard = string_kind_ == ']' && clipboard_write && clipboard_target(head);
        const bool passthrough = string_kind_ == 'P' && head.starts_with("tmux;") &&
                                 tmux_depth_ < max_tmux_depth;
        if (!clipboard && !passthrough) {
            ignore_ = true;
            return;
        }
        spill_.assign(head);
    }
    if (string_size_ == passthrough_limit) {
        ignore_ = true;
        return;
    }
    spill_ += static_cast<char>(c);
    ++string_size_;
}

void Terminal::finish_string() {
    const std::string_view text = string_size_ > inline_string_.size()
        ? std::string_view(spill_) : std::string_view(inline_string_.data(), string_size_);
    if (string_kind_ == ']') {
        osc(text);
    } else if (string_kind_ == 'P') {
        if (text.starts_with("+q")) {
            capabilities(text.substr(2));
        } else if (text.starts_with("tmux;") && tmux_depth_ < max_tmux_depth) {
            // Keep this frame alive while nested control strings reuse parser
            // storage. Only replay complete, well-quoted frames, never a prefix.
            const std::string frame = string_size_ > inline_string_.size()
                ? std::move(spill_) : std::string(text);
            ++tmux_depth_;
            feed(std::string_view(frame).substr(5));
            --tmux_depth_;
            // An incomplete inner sequence cannot consume outer stream bytes.
            state_ = State::ground;
            decoder_ = {};
        }
    }
}

void Terminal::escape(uint8_t c) {
    if (c >= 0x20 && c <= 0x2f) {
        if (intermediate_) ignore_ = true;
        intermediate_ = static_cast<char>(c);
        return;
    }
    state_ = State::ground;
    if (ignore_) return;
    if (intermediate_) {
        if (intermediate_ == '(' || intermediate_ == ')')
            current_.graphics[intermediate_ == ')'] = c == '0';
        return;
    }
    switch (c) {
    case '[':
        state_ = State::csi;
        count_ = 1;
        params_[0] = -1;
        separators_[0] = 0;
        break;
    case ']': case 'P': case 'X': case '^': case '_':
        state_ = State::string;
        string_kind_ = c;
        string_size_ = 0;
        break;
    case '7': save(); break;
    case '8': restore(); break;
    case 'D': screen.linefeed(current_.style); break;
    case 'E':
        screen.carriage_return();
        screen.linefeed(current_.style);
        break;
    case 'M': screen.reverse_index(current_.style); break;
    case 'Z': respond("\x1b[?1;2c"); break;
    case '=': application_keypad = true; break;
    case '>': application_keypad = false; break;
    case 'c': reset(); break;
    }
}

std::size_t Terminal::csi(std::string_view bytes) {
    std::size_t i = 0;
    while (i < bytes.size()) {
        const auto c = static_cast<uint8_t>(bytes[i++]);
        if (c >= 0x40 && c <= 0x7e) {
            state_ = State::ground;
            if (!ignore_) dispatch(static_cast<char>(c));
            break;
        }
        if (c < 0x20) {
            control(c);
            break;
        }
        if (ignore_ || c == 0x7f) continue;
        if (c >= 0x20 && c <= 0x2f) {
            if (intermediate_) ignore_ = true;
            intermediate_ = static_cast<char>(c);
        } else if (intermediate_) {
            ignore_ = true;
        } else if (c >= '0' && c <= '9') {
            int& v = params_[count_ - 1];
            v = std::min(65535, std::max(0, v) * 10 + c - '0');
        } else if (c == ';' || c == ':') {
            if (count_ == static_cast<int>(params_.size())) {
                ignore_ = true;
                continue;
            }
            separators_[count_] = static_cast<char>(c);
            params_[count_++] = -1;
        } else if (c >= '<' && c <= '?' && count_ == 1 && params_[0] < 0 && !prefix_) {
            prefix_ = static_cast<char>(c);
        } else {
            ignore_ = true;
        }
    }
    return i;
}

int Terminal::param(int i, int fallback) const {
    return i < count_ && params_[i] >= 0 ? params_[i] : fallback;
}

void Terminal::dispatch(char final) {
    const int v = param(0);
    const int n = std::max(1, v);
    if (intermediate_) {
        if (!prefix_ && intermediate_ == ' ' && final == 'q' && v <= 6) cursor_shape = v;
        if (intermediate_ == '$' && final == 'p' && (!prefix_ || prefix_ == '?') &&
            count_ == 1 && params_[0] >= 0) report_mode(v);
        return;
    }
    if (prefix_ == '>') {
        if (final == 'q' && count_ == 1 && !v) respond("\033P>|Cube(0.1.0)\033\\");
        if (final == 'c' && !v) respond("\x1b[>0;1;0c");
        return;
    }
    if (prefix_ && prefix_ != '?') return;
    if (final == 'h' || final == 'l') {
        for (int i = 0; i < count_; ++i) mode(param(i), final == 'h');
        return;
    }
    if (final == 'n') {
        if (!reply) return;
        if (v == 5 && !prefix_) respond("\x1b[0n");
        if (v == 6) {
            char buf[48];
            std::snprintf(buf, sizeof(buf), "\x1b[%s%d;%dR", prefix_ ? "?" : "",
                          screen.cursor_row() + 1, screen.x() + 1);
            respond(buf);
        }
        return;
    }
    if (prefix_) return;
    const auto style = current_.style;
    switch (final) {
    case '@': screen.insert_chars(n, style); break;
    case 'A': screen.relative(0, -n); break;
    case 'B': case 'e': screen.relative(0, n); break;
    case 'C': case 'a': screen.relative(n, 0); break;
    case 'D': screen.relative(-n, 0); break;
    case 'E': case 'F':
        screen.carriage_return();
        screen.relative(0, final == 'E' ? n : -n);
        break;
    case 'G': case '`': screen.move(n - 1, screen.cursor_row()); break;
    case 'H': case 'f': screen.move(std::max(param(1), 1) - 1, n - 1); break;
    case 'I':
        for (int i = 0; i < n && screen.x() < screen.cols() - 1; ++i) screen.tab();
        break;
    case 'J': screen.erase_display(v, style); break;
    case 'K': screen.erase_line(v, style); break;
    case 'L': screen.insert_lines(n, style); break;
    case 'M': screen.delete_lines(n, style); break;
    case 'P': screen.delete_chars(n, style); break;
    case 'S': screen.scroll(n, style); break;
    case 'T': if (count_ == 1) screen.scroll(-n, style); break;
    case 'X': screen.erase_chars(n, style); break;
    case 'Z': screen.move(std::max(0, (screen.x() + 7) / 8 - n) * 8, screen.cursor_row()); break;
    case 'b':
        if (last_)
            for (int i = 0; i < std::min(n, 4096); ++i) screen.put(last_, style);
        break;
    case 'c': if (v == 0) respond("\x1b[?1;2c"); break;
    case 'd': screen.move(screen.x(), n - 1); break;
    case 'm': sgr(); break;
    case 'r': screen.set_margins(n - 1, (param(1) ? param(1) : screen.rows()) - 1); break;
    case 's': save(); break;
    case 't':
        if (v == 18 && reply) {
            char buf[48];
            std::snprintf(buf, sizeof(buf), "\x1b[8;%d;%dt", screen.rows(), screen.cols());
            respond(buf);
        }
        break;
    case 'u': restore(); break;
    }
}

void Terminal::report_mode(int number) const {
    if (!reply) return;
    int status = 0; // 0 = unknown, 1 = set, 2 = reset
    auto report = [&](bool set) { status = set ? 1 : 2; };
    if (prefix_ == '?') {
        switch (number) {
        case 1: report(application_cursor); break;
        case 6: report(screen.origin()); break;
        case 7: report(screen.wrap()); break;
        case 25: report(cursor_visible); break;
        case 66: report(application_keypad); break;
        case 47: case 1047: case 1049: report(screen.alternate()); break;
        case 1000: case 1002: case 1003: report(mouse_mode == number); break;
        case 1004: report(focus_events); break;
        case 1006: report(mouse_sgr); break;
        case 2004: report(bracketed_paste); break;
        case 2026: report(synchronized_output); break;
        }
    } else {
        if (number == 4) report(screen.insert());
        if (number == 20) report(auto_newline);
    }
    char buf[32];
    std::snprintf(buf, sizeof(buf), "\033[%s%d;%d$y", prefix_ ? "?" : "", number, status);
    respond(buf);
}

// XTGETTCAP names and string values are hex, including literal ESC bytes in
// terminfo strings. Never echo unvalidated characters to the PTY.
void Terminal::capabilities(std::string_view names) const {
    if (!reply) return;
    constexpr char hex[] = "0123456789abcdef";
    for (int i = 0; i < 16 && !names.empty(); ++i) {
        const auto sep = names.find(';');
        const auto encoded = names.substr(0, sep);
        if (encoded.empty() || encoded.size() > 32 || encoded.size() % 2) return;
        char key[16];
        for (std::size_t j = 0; j < encoded.size(); j += 2) {
            unsigned v;
            const auto p = encoded.data() + j;
            const auto result = std::from_chars(p, p + 2, v, 16);
            if (result.ec != std::errc{} || result.ptr != p + 2) return;
            key[j / 2] = static_cast<char>(v);
        }

        const std::string_view name(key, encoded.size() / 2);
        std::string_view value;
        if (name == "TN") value = "xterm-256color";
        else if (name == "Co" || name == "colors") value = "256";
        else if (name == "RGB") value = "8/8/8";
        else if (name == "Tc") value = "1";
        else if (name == "setrgbf") value = "\033[38;2;%p1%d;%p2%d;%p3%dm";
        else if (name == "setrgbb") value = "\033[48;2;%p1%d;%p2%d;%p3%dm";
        else if (name == "Ss") value = "\033[%p1%d q";
        else if (name == "Se") value = "\033[0 q";
        else if (name == "Sync") value = "\033[?2026%?%p1%{1}%=%th%el%;";
        // Do not advertise styled underlines, clipboard access or image modes.
        std::string answer = value.empty() ? "\033P0+r" : "\033P1+r";
        answer += encoded;
        if (!value.empty()) {
            answer += '=';
            for (unsigned char c : value) {
                answer += hex[c >> 4];
                answer += hex[c & 15];
            }
        }
        answer += "\033\\";
        respond(answer);
        if (sep == std::string_view::npos) break;
        names.remove_prefix(sep + 1);
    }
}

void Terminal::mode(int number, bool enable) {
    if (prefix_ != '?') {
        if (number == 4) screen.set_insert(enable);
        if (number == 20) auto_newline = enable;
        return;
    }
    switch (number) {
    case 1: application_cursor = enable; break;
    case 6: screen.set_origin(enable); break;
    case 7: screen.set_wrap(enable); break;
    case 25: cursor_visible = enable; break;
    case 66: application_keypad = enable; break;
    case 1000: case 1002: case 1003:
        if (enable) mouse_mode = number;
        else if (mouse_mode == number) mouse_mode = 0;
        break;
    case 1004: focus_events = enable; break;
    case 1006: mouse_sgr = enable; break;
    case 1048:
        if (enable) save();
        else restore();
        break;
    case 47: case 1047: case 1049:
        if (screen.alternate() != enable) {
            if (enable) {
                primary_ = current_;
                if (number == 1049) save();
                if (number != 47) saved_[1] = {};
            }
            screen.set_alternate(enable, number != 47);
            if (!enable) {
                if (number == 1049) restore();
                else current_ = primary_;
            }
        }
        break;
    case 2004: bracketed_paste = enable; break;
    case 2026: synchronized_output = enable; break;
    }
}

void Terminal::save() {
    saved_[screen.alternate()] = current_;
    screen.save_cursor();
}

void Terminal::restore() {
    current_ = saved_[screen.alternate()];
    screen.restore_cursor();
}

void Terminal::resetForReconnect() {
    state_ = State::ground;
    string_size_ = 0;
    string_kind_ = 0;
    spill_.clear();
    tmux_depth_ = 0;
    reset(true);
}

void Terminal::reset(bool keepHistory) {
    screen.reset(keepHistory);
    current_ = saved_[0] = saved_[1] = primary_ = {};
    decoder_ = {};
    last_ = 0;
    cursor_visible = true;
    application_cursor = application_keypad = auto_newline = false;
    bracketed_paste = mouse_sgr = focus_events = synchronized_output = false;
    mouse_mode = cursor_shape = 0;
    title.clear();
}

void Terminal::sgr() {
    auto& style = current_.style;
    for (int i = 0, next; i < count_; i = next) {
        next = i + 1;
        while (next < count_ && separators_[next] == ':') ++next;
        const int p = param(i);
        switch (p) {
        case 38: case 48: case 58: {
            // Also consume unsupported underline colors (58) as a unit.
            const bool subparams = next > i + 1;
            const int kind = param(i + 1);
            if (!subparams)
                next = std::min(count_, i + (kind == 2 ? 5 : kind == 5 ? 3 : 2));
            if (p == 58) break;
            auto& color = p == 38 ? style.fg : style.bg;
            auto& ref = p == 38 ? style.fgIndex : style.bgIndex;
            if (kind == 5 && next >= i + 3 && static_cast<unsigned>(params_[i + 2]) < 256) {
                indexed(color,ref,params_[i + 2]);
            } else if (kind == 2 && next >= i + 5) {
                // A colon-separated color may include an unused color-space ID.
                const int first = i + (next >= i + 6 ? 3 : 2);
                const unsigned r = params_[first], g = params_[first + 1], b = params_[first + 2];
                if ((r | g | b) < 256) {
                    color = (r << 16) | (g << 8) | b;
                    ref = 0;
                }
            }
            break;
        }
        default:
            if (p == 4 && next > i + 1 && param(i + 1) == 0) style.flags &= ~Underline;
            else simple_sgr(style, p);
        }
    }
}

void Terminal::respond(std::string_view text) const {
    if (reply) reply(text);
}

void Terminal::osc(std::string_view text) {
    if (clipboard_target(text)) {
        if (!clipboard_write) return;
        const auto payload = text.substr(text.starts_with("52;c;") ? 5 : 4);
        if (payload.empty() || payload.size() > clipboard_limit || payload.size() % 4) return;
        const auto n = payload.size() - (payload.ends_with("==") ? 2 : payload.ends_with("=") ? 1 : 0);
        for (char c : payload.substr(0, n)) {
            if (!(c >= 'A' && c <= 'Z') && !(c >= 'a' && c <= 'z') &&
                !(c >= '0' && c <= '9') && c != '+' && c != '/') return;
        }
        clipboard_write(payload);
        return;
    }
    const auto sep = text.find(';');
    if (sep == std::string_view::npos) return;
    const auto key = text.substr(0, sep), value = text.substr(sep + 1);
    if (key == "7" || key == "777") {
        if (remote_info) remote_info(key, value);
        return;
    }
    if (key == "0" || key == "2") {
        Decoder decoder;
        for (unsigned char c : value) {
            if (!decoder.accept(c)) return;
            if (!decoder.remaining && decoder.code >= 0x80 && decoder.code <= 0x9f) return;
        }
        if (!decoder.remaining) title.assign(value);
        return;
    }
    if (!reply) return;

    // Answer batched queries, keeping the user's palette read-only to PTY
    // programs. In particular OSC 10;?;? queries both foreground and background.
    auto answer = [&](const char* prefix, unsigned n, uint32_t color) {
        char buf[64];
        std::snprintf(buf, sizeof(buf), "\x1b]%s%u;rgb:%04x/%04x/%04x\x1b\\", prefix, n,
                      ((color >> 16) & 255) * 257, ((color >> 8) & 255) * 257, (color & 255) * 257);
        respond(buf);
    };
    auto rest = value;
    if (key == "4") {
        while (!rest.empty()) {
            unsigned index;
            auto [end,ec] = std::from_chars(rest.data(),rest.data()+rest.size(),index);
            if (ec!=std::errc{} || index>=256) return;
            rest.remove_prefix(end-rest.data());
            if (!rest.starts_with(";?") || (rest.size()>2 && rest[2]!=';')) return;
            answer("4;",index,index<16 ? palette.ansi[index] : ansi_color(index));
            rest.remove_prefix(rest.size()>2 ? 3 : 2);
        }
    } else if (key=="10" || key=="11" || key=="12") {
        const uint32_t colors[]{palette.fg,palette.bg,palette.cursor};
        for (int i=key[1]-'0'; i<3 && !rest.empty(); ++i) {
            if (rest.front()!='?' || (rest.size()>1 && rest[1]!=';')) return;
            answer("",10+i,colors[i]);
            rest.remove_prefix(rest.size()>1 ? 2 : 1);
        }
    }
}

} // namespace cube
