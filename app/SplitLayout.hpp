#pragma once

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <limits>
#include <memory>
#include <vector>

namespace cube {

// All coordinates are in points relative to the top-left of the window content.
class SplitLayout {
public:
    enum class Direction { Left, Right, Up, Down };
    struct Rect { double x, y, w, h; };
    struct Pane { int id; Rect rect; };
    struct Divider { int id; bool vertical; Rect rect; };
    struct Size { double w, h; };

    SplitLayout() { layout(); }
    const std::vector<Pane>& panes() const { return panes_; }
    const std::vector<Divider>& dividers() const { return dividers_; }
    Size minimum() const { return root_->minimum; }

    void resize(double width, double height) {
        const Size next{extent(width), extent(height)};
        if (next.w == size_.w && next.h == size_.h) return;
        size_ = next;
        layout();
    }

    bool canSplit(int pane, bool vertical) const {
        const auto* p = lookup(pane);
        if (!p || next_ == std::numeric_limits<int>::max()) return false;
        return p->rect.w >= (vertical ? leaf.w * 2 + gutter : leaf.w)
            && p->rect.h >= (vertical ? leaf.h : leaf.h * 2 + gutter);
    }

    int split(int pane, bool vertical, bool before = false) {
        if (!canSplit(pane, vertical)) return 0;
        Node* old = find(*root_, pane, false);
        auto& slot = owner(old);
        const int id = next_++;
        auto branch = std::make_unique<Node>(id - 1, old->parent);
        branch->vertical = vertical;
        branch->second = std::make_unique<Node>(id, branch.get());
        branch->first = std::move(slot);
        branch->first->parent = branch.get();
        if (before) std::swap(branch->first, branch->second);
        slot = std::move(branch);
        updateMinimum(*slot);
        layout();
        return id;
    }

    int close(int pane) {
        auto* old = find(*root_, pane, false);
        if (!old || !old->parent) return 0;
        auto* parent = old->parent;
        bool first = parent->first.get() == old;
        Direction toward = parent->vertical ? (first ? Direction::Right : Direction::Left)
                                            : (first ? Direction::Down : Direction::Up);
        int focus = neighbor(pane, toward);
        auto& slot = owner(parent);
        auto sibling = std::move(first ? parent->second : parent->first);
        // A collapsed window may have no positive-area neighboring pane.
        if (!focus) {
            auto* p = sibling.get();
            while (p->first) p = (first ? p->first : p->second).get();
            focus = p->id;
        }
        sibling->parent = parent->parent;
        slot = std::move(sibling);
        if (slot->parent) updateMinimum(*slot->parent);
        layout();
        return focus;
    }

    int neighbor(int pane, Direction direction) const {
        const auto* p = lookup(pane);
        if (!p || !valid(direction)) return 0;
        const bool x = horizontal(direction);
        const bool positive = forward(direction);
        const Rect a = p->rect;
        const double lo = x ? a.y : a.x, hi = lo + (x ? a.h : a.w);
        double gap = std::numeric_limits<double>::infinity(), overlap = 0, offset = 0;
        int result = 0;
        for (auto [id, b] : panes_) {
            if (id == pane) continue;
            const double start = x ? b.y : b.x, end = start + (x ? b.h : b.w);
            const double shared = std::min(end, hi) - std::max(start, lo);
            if (shared <= 0) continue;
            const double dx = positive ? b.x - (a.x + a.w) : a.x - (b.x + b.w);
            const double dy = positive ? b.y - (a.y + a.h) : a.y - (b.y + b.h);
            const double distance = x ? dx : dy;
            if (distance < 0 || distance > gap) continue;
            const double center = std::abs((start - lo) + (end - hi));
            if (distance == gap && (shared < overlap || (shared == overlap && center >= offset))) continue;
            gap = distance;
            overlap = shared;
            offset = center;
            result = id;
        }
        return result;
    }

    // IDs are monotonic and the pane snapshot is ordered by creation time.
    int cycle(int pane, int step) const {
        const auto* p = lookup(pane);
        if (!p) return 0;
        const auto n = static_cast<long long>(panes_.size());
        const auto i = (p - panes_.data() + static_cast<long long>(step)) % n;
        return panes_[static_cast<std::size_t>(i < 0 ? i + n : i)].id;
    }

    void move(int dividerID, double position) {
        auto* node = find(*root_, dividerID, true);
        if (!node || !std::isfinite(position)) return;
        const bool x = node->vertical;
        const auto r = node->rect;
        const double span = x ? r.w : r.h;
        if (span <= axis(node->minimum, x)) return;
        const double available = span - gutter;
        const double length = position - (x ? r.x : r.y) - gutter / 2;
        node->ratio = std::clamp(length, axis(node->first->minimum, x),
                                 available - axis(node->second->minimum, x)) / available;
        node->balanced = false;
        layout();
    }

    void balance() {
        balance(*root_);
        layout();
    }

    void reset(int dividerID) {
        if (auto* node = find(*root_, dividerID, true)) {
            node->balanced = false;
            node->ratio = 0.5;
            layout();
        }
    }

    void nudge(int pane, Direction direction, double amount) {
        if (!valid(direction) || !(amount > 0) || !std::isfinite(amount)) return;
        const bool x = horizontal(direction), positive = forward(direction);
        Node* edge = nullptr;
        // Prefer the requested edge, falling back to the opposite edge at the window border.
        for (auto* p = find(*root_, pane, false); p && p->parent; p = p->parent) {
            auto* parent = p->parent;
            if (parent->vertical != x) continue;
            if (!edge) edge = parent;
            if ((parent->first.get() == p) == positive) {
                edge = parent;
                break;
            }
        }
        if (edge) {
            const auto r = edge->first->rect;
            const double center = (x ? r.x + r.w : r.y + r.h) + gutter / 2;
            move(edge->id, center + (positive ? amount : -amount));
        }
    }

private:
    static constexpr Size leaf{180, 96};
    static constexpr double gutter = 5;
    struct Node {
        int id;
        Node* parent;
        std::unique_ptr<Node> first, second;
        Rect rect{};
        Size minimum = leaf;
        double ratio = 0.5;
        bool vertical = false, balanced = false;
        Node(int i, Node* p) : id(i), parent(p) {}
    };

    std::unique_ptr<Node> root_ = std::make_unique<Node>(1, nullptr);
    int next_ = 2;
    Size size_{};
    std::vector<Pane> panes_;
    std::vector<Divider> dividers_;

    static double extent(double n) { return std::isfinite(n) && n > 0 ? n : 0; }
    static double axis(Size s, bool x) { return x ? s.w : s.h; }
    static bool valid(Direction d) { return d >= Direction::Left && d <= Direction::Down; }
    static bool horizontal(Direction d) { return d == Direction::Left || d == Direction::Right; }
    static bool forward(Direction d) { return d == Direction::Right || d == Direction::Down; }

    const Pane* lookup(int id) const {
        auto it = std::lower_bound(panes_.begin(), panes_.end(), id,
                                   [](const Pane& p, int value) { return p.id < value; });
        return it != panes_.end() && it->id == id ? &*it : nullptr;
    }

    std::unique_ptr<Node>& owner(Node* n) {
        if (!n->parent) return root_;
        return n->parent->first.get() == n ? n->parent->first : n->parent->second;
    }

    static Node* find(Node& n, int id, bool divider) {
        if (n.id == id && bool(n.first) == divider) return &n;
        if (!n.first) return nullptr;
        if (auto* found = find(*n.first, id, divider)) return found;
        return find(*n.second, id, divider);
    }

    static void updateMinimum(Node& n) {
        const auto a = n.first->minimum, b = n.second->minimum;
        n.minimum = n.vertical ? Size{a.w + gutter + b.w, std::max(a.h, b.h)}
                               : Size{std::max(a.w, b.w), a.h + gutter + b.h};
        if (n.parent) updateMinimum(*n.parent);
    }

    static int balance(Node& n) {
        if (!n.first) return 1;
        int a = balance(*n.first), b = balance(*n.second);
        if (n.first->vertical != n.vertical) a = 1;
        if (n.second->vertical != n.vertical) b = 1;
        n.balanced = true;
        n.ratio = double(a) / (a + b);
        return a + b;
    }

    void layout() {
        panes_.clear();
        dividers_.clear();
        place(*root_, {0, 0, size_.w, size_.h});
        std::sort(panes_.begin(), panes_.end(), [](const Pane& a, const Pane& b) { return a.id < b.id; });
    }

    void place(Node& n, Rect r) {
        n.rect = r;
        if (!n.first) {
            panes_.push_back({n.id, r});
            return;
        }
        const bool x = n.vertical;
        const double length = x ? r.w : r.h;
        const double need = axis(n.minimum, x);
        const double a = axis(n.first->minimum, x), b = axis(n.second->minimum, x);
        // Scale panes and gutters together below minimum without changing saved ratios.
        const double gap = gutter * std::min(1.0, length / need);
        const double room = length - gap;
        // Balancing counts an extra gutter per group so the cells themselves are equal.
        const double target = n.balanced ? n.ratio * (length + gutter) - gutter : n.ratio * room;
        const double left = length < need ? room * (a / (a + b)) : std::clamp(target, a, room - b);
        const double right = room - left;
        Rect separator = x ? Rect{r.x + left, r.y, gap, r.h} : Rect{r.x, r.y + left, r.w, gap};
        dividers_.push_back({n.id, x, separator});
        place(*n.first, x ? Rect{r.x, r.y, left, r.h} : Rect{r.x, r.y, r.w, left});
        place(*n.second, x ? Rect{separator.x + gap, r.y, right, r.h}
                           : Rect{r.x, separator.y + gap, r.w, right});
    }
};

} // namespace cube
