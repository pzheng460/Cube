#include <cube/terminal.hpp>
#include <array>
#include <cassert>
#include <string>

using namespace cube;

static std::u32string_view line(const Screen& s, int y) {
    return {s.row(y).text, size_t(s.cols())};
}

static void preservation() {
    Terminal terminal(9, 4, 5), capture(9, 1, 8);
    auto& s = terminal.screen;
    terminal.feed("\033[32mold\r\nvisible\033[0m\r\nnext\r\nmore\r\nprompt");
    assert(s.history() == 1);
    s.set_alternate(true, true);
    s.move(0, 0);
    s.put_ascii("alternate", {.fg = 0x445566});
    const auto alt = s.row(0).version;
    s.set_alternate(false, false);
    s.set_margins(1, 2);
    s.set_origin(true);
    s.set_insert(true);
    s.set_wrap(false);
    s.move(5, 1);
    s.save_cursor();
    s.move(2, 0);
    const auto scrolls = s.scroll_count();
    std::array<uint64_t, 4> versions;
    for (int i = 0; i < s.rows(); ++i) versions[i] = s.row(i).version;
    const auto green = s.style(s.row(0).styles[0]);

    // The same palette index means different colors on the two screens.
    capture.feed("\033[1;38;2;10;20;30mA界e\xcc\x81\033[0m!\r\n"
                 "\033[48;2;7;8;9m\033[2K\033[0m\r\nlast\r\n");
    assert(capture.screen.history() == 3);
    assert(capture.screen.row(-3).styles[0] == s.row(0).styles[0]);
    assert(s.replaceHistory(capture.screen));
    assert(s.history() == 3 && s.scroll_count() == scrolls);
    assert(s.x() == 2 && s.y() == 1 && s.cursor_row() == 0);
    assert(!s.alternate() && s.origin() && s.insert() && !s.wrap());
    for (int i = 0; i < s.rows(); ++i) assert(s.row(i).version == versions[i]);
    assert(line(s, 0) == U"visible  " && line(s, 3) == U"prompt   ");
    assert(s.style(s.row(0).styles[0]) == green);
    auto previous = alt;
    for (int i = -3; i < 0; ++i) {
        assert(s.row(i).version > previous);
        previous = s.row(i).version;
        assert(line(s, i) == line(capture.screen, i));
        for (int x = 0; x < s.cols(); ++x)
            assert(s.style(s.row(i).styles[x]) == capture.screen.style(capture.screen.row(i).styles[x]));
    }
    assert(s.row(-3).text[1] == U'界' && s.row(-3).text[2] == 0);
    assert(s.row(-3).has_combining && s.combining(3, -3) == U"\u0301");
    assert(s.style(s.row(-3).styles[0]).fg == 0x0a141e);
    assert(s.style(s.row(-3).styles[3]).flags & Bold);
    assert(s.style(s.row(-2).styles[8]).bg == 0x070809);
    assert(line(s, -1) == U"last     ");
    capture.feed("\033c");
    assert(s.combining(3, -3) == U"\u0301" && s.style(s.row(-3).styles[2]).fg == 0x0a141e);
    s.restore_cursor();
    assert(s.x() == 5 && s.y() == 2 && s.cursor_row() == 1);
    s.set_alternate(true, false);
    assert(s.row(0).version == alt && line(s, 0) == U"alternate");
    assert(s.style(s.row(0).styles[8]).fg == 0x445566);
}

static void rollover() {
    Terminal term(4, 2, 3), snapshot(4, 1, 5);
    auto& s = term.screen;
    term.feed("a\r\nb\r\nc\r\nd\r\ne\r\nf\r\ng\r\nh");
    snapshot.feed("0\r\n1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7\r\n8\r\n9\r\n");
    assert(s.history() == 3 && snapshot.screen.history() == 5);
    const auto count = s.scroll_count();
    assert(s.replaceHistory(snapshot.screen));
    assert(s.history() == 3 && s.scroll_count() == count);
    assert(line(s, -3) == U"7   " && line(s, -2) == U"8   " && line(s, -1) == U"9   ");
    assert(line(s, 0) == U"g   " && line(s, 1) == U"h   ");
    term.feed("\r\ni");
    assert(s.scroll_count() == count + 1 && s.history() == 3);
    assert(line(s, -3) == U"8   " && line(s, -1) == U"g   ");
    snapshot.feed("\033conly\r\n");
    assert(s.replaceHistory(snapshot.screen));
    assert(s.history() == 1 && line(s, -1) == U"only");
    snapshot.feed("\033c");
    assert(s.replaceHistory(snapshot.screen));
    assert(!s.history() && s.scroll_count() == count + 1 && line(s, 0) == U"h   ");
    term.feed("\r\nj");
    assert(s.history() == 1 && line(s, -1) == U"h   ");
    Screen disabled(4, 1, 0);
    assert(disabled.replaceHistory(s) && !disabled.history() && !disabled.scroll_count());
}

static void guards() {
    Terminal t(5, 1, 5), capture(5, 1, 5), other(6, 1, 5);
    auto& s = t.screen;
    t.feed("prior\r\nright");
    capture.feed("abcd界e\r\n");
    other.feed("wrong\r\n");
    auto old = s.row(-1).version, visible = s.row(0).version;
    assert(!s.replaceHistory(other.screen) && !s.replaceHistory(s));
    capture.screen.set_alternate(true, true);
    assert(!s.replaceHistory(capture.screen));
    capture.screen.set_alternate(false, false);
    s.set_alternate(true, true);
    auto alt = s.row(0).version;
    assert(!s.replaceHistory(capture.screen));
    assert(s.alternate() && !s.history() && s.row(0).version == alt);
    s.set_alternate(false, false);
    assert(s.history() == 1 && s.row(-1).version == old && s.row(0).version == visible);
    assert(s.replaceHistory(capture.screen));
    assert(s.history() == 2 && s.row(-2).wrapped && !s.row(-1).wrapped);
    s.put_ascii("X", {}); // Preserve the live pending autowrap at column five.
    assert(s.history() == 3 && line(s, -1) == U"right" && line(s, 0) == U"X    ");
    s.resizeReflow(8, 1);
    assert(s.history() == 1 && line(s, -1) == std::u32string_view(U"abcd界\0e ", 8));
    assert(line(s, 0) == U"rightX  ");
}

static void fullCapture() {
    Terminal t(80, 2), capture(80, 1);
    t.feed("live");
    for (int i = 0; i < 10012; ++i) {
        capture.feed("\033[31mA\033[0m/\033[34mB\033[0m ");
        capture.feed(std::to_string(i));
        capture.feed("\r\n");
    }
    auto& s = t.screen;
    assert(s.replaceHistory(capture.screen));
    assert(s.history() == 10000 && !s.scroll_count());
    assert(line(s, -10000).starts_with(U"A/B 12 ") && line(s, -1).starts_with(U"A/B 10011 "));
    assert(line(s, 0).starts_with(U"live") && s.x() == 4);
    for (int y = -s.history(); y < 0; ++y) {
        assert(line(s, y) == line(capture.screen, y));
        assert(s.style(s.row(y).styles[0]).fg == ansi_color(1));
        assert(s.row(y).styles[1] == 0 && s.row(y).styles[3] == 0);
        assert(s.style(s.row(y).styles[2]).fg == ansi_color(4));
    }
}

int main() {
    preservation();
    rollover();
    guards();
    fullCapture();
}
