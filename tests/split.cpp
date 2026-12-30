#include "SplitLayout.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <limits>
#include <random>
#include <vector>

using Layout = cube::SplitLayout;
using Direction = Layout::Direction;
using Rect = Layout::Rect;

#define CHECK(expr) do { \
    if (!(expr)) { \
        std::fprintf(stderr, "%s:%d check failed: %s\n", __FILE__, __LINE__, #expr); \
        std::abort(); \
    } \
} while (false)

static bool near(double x, double y) { return std::abs(x - y) < 1e-6; }

static Rect pane(const Layout& layout, int id) {
    for (auto p : layout.panes()) if (p.id == id) return p.rect;
    std::abort();
}

static void geometry(const Layout& layout, double width, double height) {
    CHECK(layout.panes().size() == layout.dividers().size() + 1);
    std::vector<Rect> all;
    const auto min = layout.minimum();
    for (auto p : layout.panes()) {
        CHECK(p.id > 0);
        if (width >= min.w) CHECK(p.rect.w >= 180 - 1e-6);
        if (height >= min.h) CHECK(p.rect.h >= 96 - 1e-6);
        all.push_back(p.rect);
    }
    for (auto d : layout.dividers()) {
        CHECK(d.id > 0);
        if (d.vertical && width >= min.w) CHECK(near(d.rect.w, 5));
        if (!d.vertical && height >= min.h) CHECK(near(d.rect.h, 5));
        all.push_back(d.rect);
    }
    double area = 0;
    for (size_t i = 0; i < all.size(); ++i) {
        auto r = all[i];
        CHECK(r.x >= 0 && r.y >= 0 && r.w >= 0 && r.h >= 0);
        CHECK(r.x + r.w <= width + 1e-6 && r.y + r.h <= height + 1e-6);
        area += r.w * r.h;
        for (size_t j = 0; j < i; ++j) {
            auto q = all[j];
            CHECK(std::min(r.x + r.w, q.x + q.w) <= std::max(r.x, q.x) + 1e-6 ||
                  std::min(r.y + r.h, q.y + q.h) <= std::max(r.y, q.y) + 1e-6);
        }
    }
    CHECK(near(area, width * height));
}

static void limits() {
    Layout l;
    CHECK(l.minimum().w == 180 && l.minimum().h == 96);
    CHECK(l.panes().size() == 1 && l.panes()[0].id == 1);
    CHECK(!l.close(1) && !l.split(1, true) && l.cycle(1, -1) == 1);
    l.resize(364.9, 196.9);
    CHECK(!l.canSplit(1, true) && !l.canSplit(1, false));
    l.resize(365, 96);
    CHECK(l.canSplit(1, true) && !l.canSplit(1, false));
    int b = l.split(1, true);
    CHECK(b > 1 && l.dividers().size() == 1 && l.dividers()[0].vertical);
    CHECK(near(pane(l, b).x, 185) && l.minimum().w == 365);
    CHECK(!l.canSplit(1, true) && !l.canSplit(b, false));
    geometry(l, 365, 96);
    CHECK(l.close(1) == b && !l.close(b));
    l.resize(180, 197);
    int c = l.split(b, false);
    CHECK(c != 1 && c != b && !l.dividers()[0].vertical);
    CHECK(l.minimum().h == 197 && near(pane(l, c).y, 101));
    CHECK(!l.canSplit(0, false) && !l.split(-1, true) && !l.close(99));
    CHECK(!l.neighbor(0, Direction::Up) && !l.cycle(0, 1));
    l.move(0, 140);
    l.reset(12345);
    l.nudge(99, Direction::Down, 10);
    geometry(l, 180, 197);
}

static void navigation() {
    Layout l;
    l.resize(1005, 605);
    int b = l.split(1, true);
    int c = l.split(1, false);
    int d = l.split(b, false);
    CHECK(l.minimum().w == 365 && l.minimum().h == 197);
    CHECK(l.neighbor(1, Direction::Down) == c && l.neighbor(c, Direction::Right) == d);
    CHECK(l.neighbor(b, Direction::Left) == 1 && l.neighbor(d, Direction::Up) == b);
    CHECK(!l.neighbor(d, Direction::Down) && !l.neighbor(1, Direction::Left));
    CHECK(l.cycle(1, 1) == b && l.cycle(b, 1) == c && l.cycle(c, -1) == b);
    CHECK(l.cycle(1, -1) == d && l.cycle(d, 9) == 1 && l.cycle(c, 0) == c);
    CHECK(l.cycle(b, std::numeric_limits<int>::min()) == b);
    l.nudge(c, Direction::Up, 30);
    CHECK(near(pane(l, c).y, 275) && near(pane(l, d).y, 305));
    l.nudge(d, Direction::Right, 50);
    CHECK(near(pane(l, b).x, 555) && near(pane(l, d).x, 555));
    l.nudge(b, Direction::Left, 50);
    CHECK(near(pane(l, 1).w, 500));
    geometry(l, 1005, 605);
    CHECK(l.close(c) == 1 && l.cycle(b, 1) == d);
    CHECK(l.close(1) == b && l.close(b) == d);
    CHECK(!l.close(d) && !l.neighbor(d, Direction::Right));
    geometry(l, 1005, 605);
}

static void rows() {
    Layout l;
    l.resize(805, 1015);
    int bottom = l.split(1, false);
    int middle = l.split(1, false);
    int fourth = l.split(bottom, false);
    int right = l.split(middle, true);
    CHECK(l.minimum().w == 365 && l.minimum().h == 399);
    l.balance();
    for (auto p : l.panes()) CHECK(near(p.rect.h, 250));
    CHECK(near(pane(l, right).w, 400));
    l.nudge(right, Direction::Down, 20);
    CHECK(near(pane(l, bottom).y, 530));
    l.nudge(middle, Direction::Up, 10);
    CHECK(near(pane(l, 1).h, 250) && near(pane(l, right).y, 255));
    CHECK(l.neighbor(right, Direction::Down) == bottom);
    geometry(l, 805, 1015);
    l.resize(0, 0);
    CHECK(l.close(fourth) == bottom);
    int focus = l.close(1);
    CHECK(focus == middle || focus == right);
    l.resize(805, 1015);
    l.balance();
    CHECK(near(pane(l, bottom).h, 505));
    geometry(l, 805, 1015);
}

static void ratios() {
    Layout l;
    l.resize(1205, 605);
    int b = l.split(1, true);
    int root = l.dividers()[0].id;
    int c = l.split(b, true);
    int branch = l.dividers()[1].id;
    l.move(branch, 907.5);
    CHECK(near(pane(l, b).w, 300) && near(pane(l, c).x, 910));
    l.move(root, -800);
    CHECK(near(pane(l, 1).w, 180));
    l.move(root, 9000);
    CHECK(near(pane(l, b).w, 180) && near(pane(l, c).w, 180));
    l.move(root, 402.5);
    l.resize(1505, 605);
    CHECK(near(pane(l, 1).w, 500));
    l.resize(3, 1);
    geometry(l, 3, 1);
    l.move(root, 1);
    l.resize(-1, std::numeric_limits<double>::infinity());
    geometry(l, 0, 0);
    l.resize(1205, 605);
    l.move(root, std::numeric_limits<double>::quiet_NaN());
    CHECK(near(pane(l, 1).w, 400));
    l.reset(root);
    CHECK(near(pane(l, 1).w, 600) && near(pane(l, b).w, 300));
    l.reset(branch);
    CHECK(near(pane(l, b).w, 297.5));
    l.nudge(b, Direction::Right, 20);
    CHECK(near(pane(l, 1).w, 600) && near(pane(l, b).w, 317.5));
    l.nudge(b, Direction::Left, 15);
    CHECK(near(pane(l, 1).w, 585));
    int d = l.split(1, false);
    l.balance();
    for (double width : {1210., 1474.25}) {
        l.resize(width, 605);
        for (auto p : l.panes()) CHECK(near(p.rect.w, (width - 10) / 3));
        CHECK(near(pane(l, d).h, 300));
        geometry(l, width, 605);
    }
    CHECK(l.close(1) == d && l.close(b) == c);
    l.move(branch, 42); // Removed divider cannot target a different split.
    l.reset(root);
    CHECK(near(pane(l, d).w, (1474.25 - 5) / 2));
}

static void splitBefore() {
    Layout l;
    l.resize(1005,605);
    int left = l.split(1,true,true);
    int top = l.split(left,false,true);
    CHECK(l.neighbor(left,Direction::Up)==top);
    CHECK(l.neighbor(top,Direction::Right)==1);
    CHECK(l.cycle(1,1)==left && l.cycle(left,1)==top);
    CHECK(l.close(top)==left && l.close(left)==1);
    geometry(l,1005,605);
}

static void randomized() {
    Layout l;
    std::mt19937 rng(42);
    double w = 1451, h = 861;
    l.resize(w, h);
    for (int i = 0; i < 1500; ++i) {
        const int id = l.panes()[rng() % l.panes().size()].id;
        switch (rng() % 7) {
        case 0: case 1: l.split(id, rng() % 2, rng() % 2); break;
        case 2: if (auto focus = l.close(id)) pane(l, focus); break;
        case 3: l.resize(w = rng() % 2050, h = rng() % 1410); break;
        case 4: l.balance(); break;
        case 5: l.nudge(id, static_cast<Direction>(rng() % 4), rng() % 200); break;
        case 6: if (!l.dividers().empty()) {
            auto d = l.dividers()[rng() % l.dividers().size()];
            l.move(d.id, double(rng() % 2500) - 100);
        } break;
        }
        geometry(l, w, h);
    }
}

int main() {
    limits();
    navigation();
    rows();
    ratios();
    splitBefore();
    randomized();
}
