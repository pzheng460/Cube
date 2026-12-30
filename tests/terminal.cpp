#include "cube/terminal.hpp"
#include "cube/scan.hpp"

#include <array>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <string>

using namespace cube;

#define CHECK(expr) do { \
    if (!(expr)) { \
        std::fprintf(stderr, "%s:%d check failed: %s\n", __FILE__, __LINE__, #expr); \
        std::abort(); \
    } \
} while (false)

namespace {

std::u32string_view line(const Terminal& term, int y = 0) {
    return {term.screen.row(y).text, static_cast<std::size_t>(term.screen.cols())};
}

Style style(const Terminal& term, int x, int y = 0) {
    return term.screen.style(term.screen.row(y).styles[x]);
}

void scan_tests() {
    CHECK(ascii_prefix({}) == 0);
    std::array<char, 256> data;
    data.fill('~');
    for (int offset = 0; offset < 32; ++offset) {
        for (int pos = 0; pos <= 70; ++pos) {
            for (unsigned value = 0; value < 256; ++value) {
                const auto bytes = std::string_view(data).substr(offset, 100);
                data[offset + pos] = static_cast<char>(value);
                CHECK(ascii_prefix(bytes) == ascii_prefix_scalar(bytes));
            }
            data[offset + pos] = ' ';
        }
    }

    // Probe each lane of the unrolled scanner, including the second block.
    data.fill('A');
    for (std::size_t i = 0; i < data.size(); ++i) {
        for (unsigned char c : {0, 27, 31, 127, 128, 255}) {
            data[i] = static_cast<char>(c);
            CHECK(ascii_prefix(std::string_view(data)) == i);
        }
        data[i] = 'A';
    }

    // Include tails ending exactly at the end of the allocation under ASan.
    std::mt19937 rng(2084);
    for (int i = 0; i < 20000; ++i) {
        const auto n = rng() % (data.size() + 1);
        const auto start = data.size() - n;
        for (auto j = start; j < data.size(); ++j)
            data[j] = static_cast<char>(rng() % 20 == 0 ? rng() % 256 : 32 + rng() % 95);
        const auto bytes = std::string_view(data).substr(start);
        CHECK(ascii_prefix(bytes) == ascii_prefix_scalar(bytes));
    }
}

void utf8_and_controls() {
    Terminal term(40, 4, 0);
    for (char c : std::string("a汉e\xcc\x81")) term.feed({&c, 1});
    CHECK(line(term)[0] == U'a');
    CHECK(line(term)[1] == U'汉');
    CHECK(line(term)[2] == 0);
    CHECK(line(term)[3] == U'e');
    CHECK(term.screen.combining(3, 0) == U"\u0301");
    CHECK(term.screen.x() == 4);
    term.feed("\r\nabc\bD\x7f\t!");
    CHECK(line(term, 1).starts_with(U"abD     !"));
    term.feed("\r\n\xf0\x91");
    term.feed("\x1b[31mR\xed\xa0\x80\xc0X");
    CHECK(line(term, 2).starts_with(U"\ufffdR\ufffd\ufffd\ufffd\ufffdX"));
    CHECK(style(term, 0, 2) == Style{});
    CHECK(style(term, 1, 2).fg == ansi_color(1));
    term.feed("\r\n\x1b(0lqqk\x1b(B!\x1b)0\x0ex\x0f!");
    CHECK(line(term, 3).starts_with(U"┌──┐!│!"));
}

void colors() {
    Terminal term(24, 2, 0);
    term.feed("\x1b[1;3;4;9;38;2;8;24;255;48;5;196mT\x1b[0mD"
              "\x1b[38:2::222:9:18;48:5:233;4:3mS\x1b[24;39;49mC"
              "\x1b[38:2:12:34:56;58;5;1;7mX\x1b[0;92;107mY");
    CHECK(style(term, 0).fg == 0x0818ff && style(term, 0).bg == 0xff0000);
    CHECK(style(term, 0).flags == (Bold | Italic | Underline | Strike));
    CHECK(style(term, 1) == Style{});
    CHECK(style(term, 2).fg == 0xde0912 && style(term, 2).bg == 0x121212);
    CHECK(style(term, 2).flags == Underline);
    CHECK(style(term, 3) == Style{});
    CHECK(style(term, 4).fg == 0x0c2238 && style(term, 4).flags == Inverse);
    CHECK(style(term, 5).fg == ansi_color(10) && style(term, 5).bg == ansi_color(15));
    term.feed("\x1b[0;38;2;256;1;2mA\x1b[48;5;99999999999999999999999999999999mB");
    CHECK(style(term, 6) == Style{} && style(term, 7) == Style{});
}

void themed_colors() {
    static_assert(sizeof(Style)==12);
    Terminal t(12,2,1);
    t.palette.fg=0x123456;
    t.palette.bg=0x13579b;
    t.palette.cursor=0x09abff;
    t.palette.ansi[1]=0x334455;
    std::string reply;
    t.reply=[&](std::string_view part) { reply+=part; };
    t.feed("\033]4;1;?;196;?\a\033]10;?;?;?\033\\");
    CHECK(reply=="\033]4;1;rgb:3333/4444/5555\033\\\033]4;196;rgb:ffff/0000/0000\033\\"
                 "\033]10;rgb:1212/3434/5656\033\\\033]11;rgb:1313/5757/9b9b\033\\"
                 "\033]12;rgb:0909/abab/ffff\033\\");
    // Explicit truecolor can match the default ANSI swatch exactly. Its
    // style ID must remain distinct before and after a palette change.
    t.feed("\033[31;41mA\033[38;2;244;120;130;48;2;244;120;130mB"
           "\033[38:5:1;48:5:1mC\033[39;49mD\033[41m\033[K");
    CHECK(style(t,0).fg==style(t,1).fg && style(t,0).bg==style(t,1).bg);
    CHECK(style(t,0)!=style(t,1) && style(t,0)==style(t,2) && style(t,3)==Style{});
    CHECK(style(t,4)!=Style{.bg=ansi_color(1)});
    t.feed("\033c");
    CHECK(t.palette.bg==0x13579b);
}

void short_sgr_equivalence() {
    std::string trace = "\x1b[mA";
    for (int n = 0; n < 100; ++n)
        trace += "\x1b[1;48;5;236;34m\x1b[" + std::to_string(n) + "mX";
    Terminal bulk(120, 1, 0), incremental(120, 1, 0);
    bulk.feed(trace);
    for (const auto c : trace) incremental.feed({&c, 1});
    CHECK(line(bulk) == line(incremental));
    for (int i = 0; i < bulk.screen.cols(); ++i)
        CHECK(style(bulk, i) == style(incremental, i));
}

void commands() {
    Terminal term(12, 5, 3);
    std::string replies;
    term.reply = [&](std::string_view text) { replies += text; };
    term.feed("abc\x1b[2D\x1b[2@XY\x1b[P\x1b[2C\x1b[2b");
    CHECK(line(term).starts_with(U"aXYc YY"));
    term.feed("\x1b[2;3H\x1b[32m\x1b" "7\x1b[1;1H\x1b[0m\x1b" "8A");
    CHECK(line(term, 1)[2] == U'A' && style(term, 2, 1).fg == ansi_color(2));
    term.feed("\x1b[5n\x1b[6n\x1b[c\x1b[>c\x1b[18t");
    CHECK(replies == "\x1b[0n\x1b[2;4R\x1b[?1;2c\x1b[>0;1;0c\x1b[8;5;12t");
    replies.clear();
    term.feed("\x1b[2;4r\x1b[?6h\x1b[2;7H\x1b[3G!\x1b[?6n");
    CHECK(line(term, 2)[2] == U'!' && replies == "\x1b[?2;4R");
    term.feed("\x1b[?6l\x1b[r\x1b[3;2H\x1b[?1049h\x1b[H\x1b[34mALT");
    CHECK(term.screen.alternate() && line(term).starts_with(U"ALT"));
    term.feed("\x1b[?1049lB");
    CHECK(!term.screen.alternate() && line(term, 2)[1] == U'B');
    CHECK(style(term, 1, 2).fg == ansi_color(2));
    term.feed("\x1b[?25l\x1b[?1;1002;1004;1006;2004;2026h\x1b[6 q\x1b=\x1b[20h");
    CHECK(!term.cursor_visible && term.application_cursor && term.application_keypad);
    CHECK(term.mouse_mode == 1002 && term.mouse_sgr && term.focus_events);
    CHECK(term.bracketed_paste && term.synchronized_output && term.auto_newline);
    CHECK(term.cursor_shape == 6);
    term.feed("\x1b" "c");
    CHECK(term.cursor_visible && !term.application_cursor && !term.application_keypad);
    CHECK(!term.mouse_mode && !term.mouse_sgr && !term.focus_events);
    CHECK(!term.bracketed_paste && !term.synchronized_output && !term.auto_newline);
    CHECK(!term.cursor_shape && line(term) == U"            ");
}

void strings() {
    Terminal term(24, 3, 0);
    std::string replies;
    term.reply = [&](std::string_view text) { replies += text; };
    term.feed("\x1b]0;工作目录\x1b");
    CHECK(term.title.empty());
    term.feed("\\A\x1b]2;\xf0\x91\aB\x1bP1;2+qignored\a\x1b\\C\x1b]52;c;payload\a");
    CHECK(term.title == "工作目录" && line(term).starts_with(U"ABC") && replies.empty());
    term.feed("\x1b]2;" + std::string(65536, 'z') + "\x1b\\D");
    CHECK(term.title == "工作目录" && line(term).starts_with(U"ABCD"));
    term.feed("\x1b]11;?\a\x1b]4;196;?\x1b\\");
    CHECK(replies == "\x1b]11;rgb:1010/1414/1919\x1b\\\x1b]4;196;rgb:ffff/0000/0000\x1b\\");
    term.feed("\x1b[1" + std::string(10000, ';') + "31mE\x1b[32\x18" "F");
    CHECK(line(term).starts_with(U"ABCDEF") && style(term, 4) == Style{});
}

std::string tmux_frame(std::string_view bytes) {
    std::string result = "\033Ptmux;";
    for (char c : bytes) {
        if (c == '\033') result += c;
        result += c;
    }
    return result + "\033\\";
}

void protocol_queries() {
    Terminal term(40, 5, 0);
    std::string replies;
    term.reply = [&](std::string_view s) { replies += s; };
    term.feed("\033[>q\033[?2026$p\033[?7$p\033[?9999$p");
    CHECK(replies == "\033P>|Cube(0.1.0)\033\\\033[?2026;2$y\033[?7;1$y\033[?9999;0$y");
    replies.clear();
    term.feed("\033[?2026;1002;2004;6h\033[?7l\033[4h\033[?6$p\033[?7$p\033[4$p"
              "\033[?1002$p\033[?1003$p\033[?2004$p\033[?2026$p");
    CHECK(replies == "\033[?6;1$y\033[?7;2$y\033[4;1$y\033[?1002;1$y\033[?1003;2$y"
                     "\033[?2004;1$y\033[?2026;1$y");
    replies.clear();
    term.feed("\033[?2026l\033[?2026$p\033P+q524742;436F;536d756c78\033\\");
    CHECK(replies == "\033[?2026;2$y\033P1+r524742=382f382f38\033\\"
                     "\033P1+r436F=323536\033\\\033P0+r536d756c78\033\\");
    replies.clear();
    term.feed("\033P+q4z\033\\\033P+qabc\033\\\033P+qzzzz\033\\");
    CHECK(replies.empty());
}

void passthrough() {
    Terminal term(40, 5, 0);
    std::string replies;
    term.reply = [&](std::string_view s) { replies += s; };
    auto nested = tmux_frame(tmux_frame("\033]2;远程窗口\033\\\033[?2004h\033[6n"));
    for (char c : nested) term.feed({&c, 1});
    CHECK(term.title == "远程窗口" && term.bracketed_paste && replies == "\033[1;1R");
    term.feed("\033Punknown;\033[?2004l\033[31mX\033\\");
    term.feed("\033Ptmux;\033\033[?2004l\033[32mY\033\\");
    term.feed("\033Ptmux;\033\033[?2004l" + std::string(150000, 'a') + "\033\\");
    CHECK(term.bracketed_paste && term.screen.x() == 0);
    std::string deep = "\033[?2004l";
    for (int i = 0; i < 5; ++i) deep = tmux_frame(deep);
    term.feed(deep);
    CHECK(term.bracketed_paste);
    term.feed(tmux_frame("\033[?2004l\033["));
    term.feed("31m");
    CHECK(!term.bracketed_paste && line(term).starts_with(U"31m") && style(term, 0) == Style{});
}

void clipboard_policy() {
    Terminal term(12, 2, 0);
    std::string replies, last;
    int writes = 0;
    term.reply = [&](std::string_view s) { replies += s; };
    term.feed(tmux_frame("\033]52;c;SGk=\a"));
    term.clipboard_write = [&](std::string_view s) { ++writes; last = s; };
    term.feed("\033]52;c;?\a\033]52;;?\a\033]52;p;SGk=\a\033]52;c;\a"
              "\033]52;c;AAAA=\a\033]52;c;A===\a\033]52;;AA!A\a\033]52;;x\txxx\a");
    term.feed(tmux_frame("\033]52;c;?\033\\\033]52;c;SGk=\033\a"));
    CHECK(replies.empty() && writes == 0);
    term.feed("\033]52;c;SGk=\a");
    CHECK(writes == 1 && last == "SGk=");
    term.feed(tmux_frame(tmux_frame("\033]52;;SGVsbG8=\033\\")));
    CHECK(writes == 2 && last == "SGVsbG8=");
    const std::string limit(128 * 1024, 'A');
    const auto large = tmux_frame(tmux_frame("\033]52;c;" + limit + "\a"));
    for (std::size_t i = 0; i < large.size(); i += 257)
        term.feed(std::string_view(large).substr(i, 257));
    CHECK(writes == 3 && last == limit);
    term.feed("\033]52;c;" + limit + "AAAA\a");
    term.feed("\033Pignore;\033]52;c;SGk=\a\033\\");
    term.feed("\033Ptmux;\033\033]52;c;SGk=\a\033[0m\033\\");
    CHECK(writes == 3 && replies.empty() && term.screen.x() == 0);
}

void wide_lanes() {
    Terminal bulk(180, 2, 0), stream(180, 2, 0);
    const std::string run = "一二三四五六七八九十十一十二十三十四十五十六十七十八十九二十";
    for (std::size_t i = 0; i < run.size(); ++i) {
        for (unsigned char c : {31, 65, 127, 128, 191, 192, 224, 237, 240, 255}) {
            std::string bytes = run;
            bytes[i] = static_cast<char>(c);
            bytes += "\033[2b";
            bulk.feed("\033[H\033[2J");
            stream.feed("\033[H\033[2J");
            bulk.feed(bytes);
            for (char byte : bytes) stream.feed({&byte, 1});
            CHECK(line(bulk) == line(stream));
            CHECK(bulk.screen.x() == stream.screen.x());
        }
    }
}

// Feeding one byte at a time bypasses all contiguous-span fast paths. Compare
// cell contents and modes after arbitrary cuts, including malformed sequences.
void hostile_splits() {
    std::mt19937 random(0x51b16);
    const std::string_view tokens[] = {
        "\033[0m", "\033[1;38;2;001;42;255;48;5;9;4m", "\033[1;48;5;254;9m",
        "\033[31;42;1m", "\033[38;2;4:56:78m", "\033[38:2::43:91:17m", "\033[31;99p",
        "\033[31;1\030X", "\033[1;38;5;99;99999999999m", "\033[34;48;2;32;256;5m",
        "\033[58;2;8;1;2;39m", "\033[2;5H", "\033[?7l", "\033[?7h", "\033[4h", "\033[4l",
        "\033[1;2;3;4;5;6;7;8;9;1;2;3;4;5;6;7;8;9;1;2;3;4;5;6;7;8;9;1;2;3;4;5;6;7;8m",
        "\033[20h", "\033[20l", "\033[6n", "\033[2b", "\033[1;1H", "\033[3X", "\033[1;2r",
        "\0337", "\0338", "\r\n", "\n", "\b", "\t", "multi-byte\r\n", "~\x7f" "A",
        "中文，終端。かなカナ１２３한글", "㐀㐁一丁龿가힣", "甲乙丙丁戊己庚辛壬癸零一二三四五六七八九",
        "a\xcc\x81", "漢\xe2\x80\x8d字", "\xe4\xb7\xbf\xe9\xbf\xbf", "\xed\xa0\x80",
        "\xe0\x9f\x80", "\xe4\xb7\x1b[31m", "\xf0\x80\x80\xbf", "\xf4\x90\x80\x80", "👩‍💻",
    };
    for (int width : {1, 5, 20, 147}) {
        Terminal reference(width, 4, 5), split(width, 4, 5);
        std::string a, b;
        reference.reply = [&](std::string_view s) { a += s; };
        split.reply = [&](std::string_view s) { b += s; };
        for (int trial = 0; trial < 240; ++trial) {
            std::string bytes;
            for (int i = 0; i < 18; ++i) bytes += tokens[random() % std::size(tokens)];
            bytes += "X\033[6n";
            for (char c : bytes) reference.feed({&c, 1});
            for (std::string_view input(bytes); !input.empty();) {
                auto part = input.substr(0, 1 + random() % 64);
                split.feed(part);
                input.remove_prefix(part.size());
            }
            CHECK(a == b && reference.screen.x() == split.screen.x());
            CHECK(reference.screen.y() == split.screen.y());
            CHECK(reference.screen.wrap() == split.screen.wrap());
            CHECK(reference.screen.insert() == split.screen.insert());
            CHECK(reference.auto_newline == split.auto_newline);
            CHECK(reference.screen.history() == split.screen.history());
            CHECK(reference.screen.scroll_count() == split.screen.scroll_count());
            for (int y = -reference.screen.history(); y < reference.screen.rows(); ++y) {
                CHECK(line(reference, y) == line(split, y));
                CHECK(reference.screen.row(y).wrapped == split.screen.row(y).wrapped);
                for (int x = 0; x < width; ++x) {
                    CHECK(style(reference, x, y) == style(split, x, y));
                    CHECK(reference.screen.combining(x, y) == split.screen.combining(x, y));
                }
            }
        }
    }
}

void chunk_boundaries() {
    const std::string trace =
        "你好世界\x1b[2b\r\n甲乙丙丁戊己庚\x1b[4h中文测试\x1b[4l\r\n"
        "log:\x1b[1;38;2;12;132;54m1234567890\x1b[0m中文\r\n"
        "\x1b]2;终端\x1b\\e\xcc\x81 / \xf0\x9f\x8c\x8d\r\n"
        "\x1b[?1049hALT\x1b[?1049l\x1b[?2004h\x1b[2;4H\x1b[3X"
        "abcdefghijklmnopqr\x1b[6n\r\n\x1b(0x\x1b(B\x1b[38:5:90mEND";
    std::string expected;
    Terminal baseline(12, 4, 8);
    baseline.reply = [&](std::string_view text) { expected += text; };
    baseline.feed(trace);
    for (std::size_t step = 1; step <= trace.size(); ++step) {
        Terminal test(12, 4, 8);
        std::string got;
        test.reply = [&](std::string_view text) { got += text; };
        for (std::size_t i = 0; i < trace.size(); i += step)
            test.feed(std::string_view(trace).substr(i, step));
        CHECK(test.title == baseline.title && test.bracketed_paste && got == expected);
        CHECK(test.screen.history() == baseline.screen.history());
        CHECK(test.screen.x() == baseline.screen.x() && test.screen.y() == baseline.screen.y());
        for (int y = -test.screen.history(); y < test.screen.rows(); ++y) {
            CHECK(line(test, y) == line(baseline, y));
            CHECK(test.screen.row(y).wrapped == baseline.screen.row(y).wrapped);
            for (int x = 0; x < test.screen.cols(); ++x) {
                CHECK(style(test, x, y) == style(baseline, x, y));
                CHECK(test.screen.combining(x, y) == baseline.screen.combining(x, y));
            }
        }
    }
}

} // namespace

int main() {
    scan_tests();
    utf8_and_controls();
    colors();
    themed_colors();
    short_sgr_equivalence();
    commands();
    strings();
    protocol_queries();
    passthrough();
    clipboard_policy();
    chunk_boundaries();
    hostile_splits();
    wide_lanes();
    std::printf("Terminal checks passed (%s)\n", scan_backend());
}
