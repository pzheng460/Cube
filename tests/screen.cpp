#include "cube/screen.hpp"
#include "cube/terminal.hpp"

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

static std::u32string_view text(const Screen& s, int y) {
    return {s.row(y).text, static_cast<size_t>(s.cols())};
}

static void scrolling() {
    Screen s(3, 2, 2);
    s.put_ascii("abcdef", {});
    CHECK(s.history() == 0 && s.x() == 2 && s.y() == 1);
    CHECK(s.row(0).wrapped && !s.row(1).wrapped);
    auto first = s.row(0).version;
    s.put_ascii("ghi", {});
    CHECK(s.history() == 1 && s.scroll_count() == 1);
    CHECK(s.row(-1).version == first && text(s, -1) == U"abc");
    s.put_ascii("jklmno", {});
    CHECK(s.history() == 2 && s.scroll_count() == 3);
    CHECK(text(s, -2) == U"def" && text(s, -1) == U"ghi");
    CHECK(text(s, 0) == U"jkl" && text(s, 1) == U"mno");
    auto version = s.row(0).version;
    s.scroll(-1, {});
    CHECK(text(s, 0) == U"   " && text(s, 1) == U"jkl");
    CHECK(s.row(1).version == version && s.history() == 2);
    s.erase_display(3, {});
    CHECK(s.history() == 0 && text(s, 1) == U"jkl");
    s.set_wrap(false);
    s.carriage_return();
    s.put_ascii("abcde", {});
    CHECK(text(s, 1) == U"abe" && s.x() == 2);
    s.reset();
    CHECK(!s.history() && !s.y() && !s.x() && s.row(0).version > version);
}

static void regions() {
    Screen s(2, 5, 2);
    s.put_ascii("11223344556677889900", {});
    CHECK(text(s, 0) == U"66" && text(s, -1) == U"55");
    s.set_margins(1, 3);
    s.set_origin(true);
    CHECK(s.y() == 1 && s.cursor_row() == 0);
    s.move(1, 99);
    CHECK(s.y() == 3 && s.cursor_row() == 2);
    s.linefeed({});
    CHECK(text(s, 0) == U"66" && text(s, 1) == U"88" && text(s, 2) == U"99");
    CHECK(text(s, 3) == U"  " && text(s, 4) == U"00" && text(s, -1) == U"55");
    s.relative(0, -99);
    CHECK(s.y() == 1);
    s.reverse_index({});
    CHECK(text(s, 1) == U"  " && text(s, 2) == U"88" && text(s, 3) == U"99");
    s.delete_lines(1, {});
    CHECK(text(s, 1) == U"88" && text(s, 2) == U"99" && text(s, 3) == U"  ");
    s.insert_lines(2, {});
    CHECK(text(s, 1) == U"  " && text(s, 2) == U"  " && text(s, 3) == U"88");
    s.set_wrap(false);
    s.save_cursor();
    s.set_wrap(true);
    s.set_origin(false);
    s.restore_cursor();
    CHECK(s.y() == 1 && s.cursor_row() == 0);
    s.put_ascii("ABC", {});
    CHECK(text(s, 1) == U"AC");
}

static void alternate_and_resize() {
    Screen s(3, 3, 5);
    s.put_ascii("aaabbbcccddde", {});
    s.set_alternate(true, true);
    CHECK(s.alternate() && s.history() == 0 && text(s, 0) == U"   ");
    s.put_ascii("abcdefghijkl", {});
    CHECK(s.history() == 0 && s.scroll_count() == 2);
    s.set_alternate(false, true);
    CHECK(!s.alternate() && s.x() == 1 && s.y() == 2 && s.history() == 2);
    s.resize(4, 2);
    CHECK(s.history() == 3 && text(s, -1) == U"ccc " && text(s, 0) == U"ddd ");
    CHECK(s.x() == 1 && s.y() == 1 && text(s, 1) == U"e   ");
    s.resize(2, 6);
    CHECK(s.y() == 4 && s.history() == 0 && text(s, 0) == U"aa" && text(s, 5) == U"  ");
    s.resize(1, 1);
    s.put(U'界', {});
    CHECK(text(s, 0) == U"\ufffd");
    s.put_ascii("ab", {});
    CHECK(text(s, 0) == U"b" && text(s, -1) == U"a");
}

static void reflow() {
    Screen s(8, 3, 8);
    s.put_ascii("abcdefghijklmnop", {});
    s.carriage_return();
    s.linefeed({});
    s.resizeReflow(4, 3);
    CHECK(s.history() == 2 && !s.scroll_count());
    CHECK(text(s, -2) == U"abcd" && text(s, -1) == U"efgh");
    CHECK(text(s, 0) == U"ijkl" && text(s, 1) == U"mnop");
    CHECK(s.row(-2).wrapped && s.row(-1).wrapped && s.row(0).wrapped && !s.row(1).wrapped);
    CHECK(s.x() == 0 && s.y() == 2);
    // A hard break following a full row must not leave wrap pending.
    s.put_ascii("Q", {});
    CHECK(text(s, 2) == U"Q   " && s.history() == 2);
    s.resizeReflow(12, 3);
    CHECK(!s.history() && s.x() == 1 && s.y() == 2);
    CHECK(text(s, 0) == U"abcdefghijkl" && text(s, 1) == U"mnop        ");
    CHECK(s.row(0).wrapped && !s.row(1).wrapped && text(s, 2).starts_with(U"Q"));

    Screen cursor(8, 5);
    cursor.put_ascii("abcdef", {});
    cursor.save_cursor();
    cursor.put_ascii("ghijkl", {});
    cursor.resizeReflow(3, 5);
    CHECK(cursor.x() == 2 && cursor.y() == 3);
    cursor.put_ascii("m", {});
    CHECK(text(cursor, 3) == U"jkl" && text(cursor, 4) == U"m  ");
    cursor.restore_cursor();
    cursor.put_ascii("X", {});
    CHECK(text(cursor, 2) == U"Xhi");
    cursor.resizeReflow(14, 5);
    CHECK(cursor.x() == 7 && cursor.y() == 0 && text(cursor, 0) == U"abcdefXhijklm ");

    Screen cap(8, 2, 2);
    cap.put_ascii("abcdefghijklmnopqrstuvwx", {});
    cap.resizeReflow(2, 2);
    CHECK(cap.history() == 2 && text(cap, -2) == U"qr" && text(cap, 1) == U"wx");
    cap.resizeReflow(8, 2);
    CHECK(!cap.history() && text(cap, 0) == U"qrstuvwx");
    cap.put_ascii("!", {});
    CHECK(cap.row(0).wrapped && text(cap, 1).starts_with(U"!"));

    Screen blank(8, 6);
    blank.move(3, 2);
    blank.save_cursor();
    blank.move(0, 0);
    blank.resizeReflow(6, 6);
    blank.restore_cursor();
    CHECK(blank.x() == 3 && blank.y() == 2);

    Screen clipped(8, 2, 0);
    clipped.put_ascii("abcdefghijklmnop", {});
    clipped.move(1, 0);
    clipped.resizeReflow(2, 2);
    CHECK(clipped.x() == 1 && clipped.y() == 0 && text(clipped, 0) == U"ab");
    CHECK(text(clipped, 1) == U"cd" && !clipped.row(1).wrapped);
}

static void reflow_unicode_and_alternate() {
    Screen s(10, 4);
    const Style bright{.fg = 0x00aa22, .bg = 0x003344, .flags = Bold};
    s.put_ascii("abc", {});
    s.put(U'界', bright);
    s.put(0x301, {});
    s.put_ascii("d", {});
    s.put(0x308, {});
    s.put_ascii(" ", bright);
    s.resizeReflow(4, 4);
    CHECK(text(s, 0) == U"abc " && s.row(0).wrapped);
    CHECK(s.row(1).text[0] == U'界' && !s.row(1).text[1] && s.row(1).text[2] == U'd');
    CHECK(s.combining(0, 1) == U"\u0301" && s.combining(2, 1) == U"\u0308");
    CHECK(s.style(s.row(1).styles[1]) == bright && s.style(s.row(1).styles[3]) == bright);
    s.resizeReflow(10, 4);
    CHECK(s.x() == 7 && !s.y() && s.row(0).text[3] == U'界' && !s.row(0).text[4]);
    CHECK(s.combining(3, 0) == U"\u0301" && s.combining(5, 0) == U"\u0308");
    CHECK(s.style(s.row(0).styles[6]) == bright);

    // Distinguish padding before a wide character from a printed space.
    Screen wide(4, 3);
    wide.put_ascii("abc", {});
    wide.put(U'界', {});
    wide.resizeReflow(8, 3);
    CHECK(wide.row(0).text[3] == U'界' && wide.x() == 5);
    wide.resizeReflow(4, 3);
    wide.reset();
    wide.put_ascii("abc ", {});
    wide.put(U'界', {});
    wide.resizeReflow(8, 3);
    CHECK(wide.row(0).text[4] == U'界' && wide.x() == 6);

    // Full-screen applications repaint the clipped alternate grid. The
    // hidden shell must still be readable when the application exits.
    Terminal terminal(8, 3);
    Screen& alt = terminal.screen;
    terminal.feed("abcdefghijk\033[?1049h\033[H0123456789");
    alt.resizeReflow(4, 3);
    CHECK(!alt.history() && text(alt, 0) == U"0123" && text(alt, 1) == U"89  ");
    terminal.feed("\033[?1049l");
    CHECK(text(alt, 0) == U"abcd" && text(alt, 1) == U"efgh" && text(alt, 2) == U"ijk ");
    CHECK(alt.x() == 3 && alt.y() == 2);
    terminal.feed("界\u0301");
    alt.resizeReflow(16, 3);
    CHECK(alt.row(0).text[11] == U'界' && alt.combining(11, 0) == U"\u0301");
    alt.resizeReflow(1, 2);
    CHECK(text(alt, 1) == U"\ufffd" && alt.combining(0, 1) == U"\u0301");

    Screen tui(8, 3);
    tui.set_wrap(false);
    tui.put_ascii("abcdefgh", {});
    tui.resizeReflow(4, 3);
    CHECK(text(tui, 0) == U"abcd" && text(tui, 1) == U"    ");

    Screen saved(8, 2);
    saved.set_wrap(false);
    saved.put_ascii("abcd", {});
    saved.save_cursor();
    saved.set_wrap(true);
    saved.resizeReflow(4, 2);
    saved.restore_cursor();
    saved.put_ascii("!", {});
    CHECK(!saved.wrap() && text(saved, 0) == U"abc!");
}

static void unicode_and_editing() {
    Screen s(6, 2, 2);
    const Style bright{.fg = 0xaaddef, .bg = 0x102030, .flags = Bold | Underline};
    s.put(U'界', bright);
    s.put(0x301, {});
    CHECK(s.x() == 2 && s.row(0).text[1] == 0 && s.combining(0, 0) == U"\u0301");
    CHECK(s.style(s.row(0).styles[1]) == bright);
    s.put_ascii("ABCD", bright);
    s.put(0x308, {});
    CHECK(s.combining(5, 0) == U"\u0308");
    s.move(1, 0);
    s.put_ascii("x", {});
    CHECK(text(s, 0) == U" xABCD" && s.combining(0, 0).empty());
    s.delete_chars(2, {});
    CHECK(text(s, 0) == U" xCD  " && s.combining(3, 0) == U"\u0308");
    s.set_insert(true);
    s.put_ascii("yz", {});
    CHECK(text(s, 0) == U" xyzCD" && s.combining(5, 0) == U"\u0308");
    s.insert_chars(99, bright);
    CHECK(text(s, 0) == U" xyz  " && !s.row(0).has_combining);
    CHECK(s.style(s.row(0).styles[5]) == Style{.bg = bright.bg});
    s.put(U'語', {});
    s.resize(5, 2);
    CHECK(text(s, 0) == U" xyz ");
    s.reset();
    s.put(U'👩', {});
    s.put(0x200d, {});
    s.put(U'💻', {});
    CHECK(s.combining(0, 0) == U"\u200d💻" && s.x() == 2);
    s.erase_chars(2, {});
    s.scroll(1, {});
    CHECK(s.combining(0, -1) == U"\u200d💻" && s.row(-1).has_combining);
    s.move(4, 0);
    s.put(U'界', {});
    CHECK(s.y() == 1 && s.x() == 2 && s.row(0).wrapped);
    // A truncated joiner sequence must not absorb all future Unicode input.
    for (int i = 0; i < 40; ++i) s.put(0x200d, {});
    s.put(U'漢', {});
    CHECK(s.x() == 4 && s.row(1).text[2] == U'漢');
}

static void palette_exhaustion() {
    Screen s(2, 1, 0);
    s.set_wrap(false);
    for (uint32_t i = 0; i != 66000; ++i) s.put(U'X', Style{.fg = i});
    CHECK(s.style(s.row(0).styles[0]).fg == 0 && s.row(0).styles[1] == 0);
    s.put(U'Y', Style{.fg = 42});
    CHECK(s.style(s.row(0).styles[1]).fg == 42);
    s.reset();
    s.put(U'Z', Style{.fg = 66000});
    CHECK(s.style(s.row(0).styles[0]).fg == 66000);
}

// Blank lines and default styles share read-only backing. A write must
// materialize only the affected line and leave all other lines unchanged.
static void lazy_storage() {
    Screen s(8, 3, 2);
    CHECK(s.row(0).styles == s.row(1).styles);
    CHECK(s.row(0).text == s.row(1).text);
    s.move(2, 0);
    s.put_ascii("abc", {});
    CHECK(text(s, 0) == U"  abc   " && text(s, 1) == U"        ");
    CHECK(s.row(0).styles == s.row(1).styles);
    Style red{.fg = 0xff0000};
    s.put_ascii("d", red);
    CHECK(s.style(s.row(0).styles[5]) == red && !s.row(1).styles[5]);
    s.delete_chars(2, {});
    s.scroll(3, {});
    CHECK(s.row(2).styles == s.row(1).styles && s.row(2).text == s.row(1).text);
    s.move(3, 2);
    Style bg{.bg = 0x030405};
    s.insert_chars(2, bg);
    CHECK(s.style(s.row(2).styles[3]) == bg && !s.row(2).styles[2]);
    CHECK(text(s, 2) == U"        ");
    s.set_insert(true);
    s.put(U'界', red);
    CHECK(s.row(2).text[4] == 0 && s.style(s.row(2).styles[6]) == bg);
    s.resize(10, 3);
    CHECK(!s.row(2).styles[9] && s.row(2).text[9] == U' ');
    s.erase_display(2, {});
    CHECK(s.row(0).styles == s.row(2).styles && s.row(0).text == s.row(2).text);

    // Recycled storage may hold a previously colored wide continuation and
    // marks. Overwriting a full row must invalidate both, including on wrap.
    Screen ring(4, 1, 1);
    ring.put(U'界', red);
    ring.put(0x301, {});
    ring.put_ascii("ab01234567", {});
    CHECK(text(ring, -1) == U"0123" && text(ring, 0) == U"4567");
    CHECK(!ring.row(0).has_combining && ring.row(0).styles == ring.row(-1).styles);
    ring.move(0, 0);
    ring.put_ascii("r", red);
    ring.move(0, 0);
    ring.erase_chars(1, {});
    CHECK(ring.row(0).styles == ring.row(-1).styles);
    ring.move(3, 0);
    ring.put_ascii("r", red);
    CHECK(!ring.row(0).styles[0] && ring.style(ring.row(0).styles[3]) == red);
}

// Compare the bulk writer to one code point at a time, including after
// editing commands that can leave a partial row or a pending wrap.
static void differential() {
    Screen batch(9, 5, 5), scalar(9, 5, 5);
    std::minstd_rand rng(713);
    for (int i = 0; i < 5000; ++i) {
        int op = rng() % 20, a = rng() % 19, b = rng() % 8;
        Style style = b % 3 ? Style{} : Style{0x222222, 0x101010, Bold};
        auto bytes = std::string_view("abcdefghijklmnopqrstuvwxyz").substr(0, a + 1);
        for (Screen* s : {&batch, &scalar}) {
            switch (op) {
            case 0: s->move(a, b); break;
            case 1: s->linefeed(style); break;
            case 2: s->set_wrap(b % 2); break;
            case 3: s->set_insert(b % 2); break;
            case 4: s->resize(a + 1, b + 1); break;
            case 5: s->set_alternate(a % 2, b % 2); break;
            case 6: s->insert_chars(b, style); break;
            case 7: s->delete_chars(b, style); break;
            case 8: s->erase_chars(b, style); break;
            case 9: s->scroll(b - 4, style); break;
            case 10: s->put(0x301, style); break;
            case 11: case 12: s->put(U'界', style); break;
            default:
                if (s == &batch) s->put_ascii(bytes, style);
                else for (char c : bytes) s->put(c, style);
            }
        }
        CHECK(batch.x() == scalar.x() && batch.y() == scalar.y());
        CHECK(batch.history() == scalar.history());
        for (int y = -batch.history(); y < batch.rows(); ++y) {
            CHECK(text(batch, y) == text(scalar, y));
            auto r = batch.row(y), ref = scalar.row(y);
            CHECK(r.wrapped == ref.wrapped && r.version != 0);
            for (int x = 0; x < batch.cols(); ++x) {
                CHECK(batch.style(r.styles[x]) == scalar.style(ref.styles[x]));
                CHECK(batch.combining(x, y) == scalar.combining(x, y));
                CHECK((r.text[x] == 0) == (x > 0 && r.text[x - 1] == U'界'));
                if (r.text[x] == U'界') CHECK(x + 1 < batch.cols());
            }
        }
    }
}

int main() {
    scrolling();
    regions();
    alternate_and_resize();
    reflow();
    reflow_unicode_and_alternate();
    unicode_and_editing();
    palette_exhaustion();
    lazy_storage();
    differential();
}
