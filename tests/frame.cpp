#include "Frame.hpp"
#include <cassert>
#include <iostream>

using namespace cube;

static void testFrameDemand() {
    FrameDemand demand;
    assert(!demand.pending());
    for (int i=0;i<1000;++i) assert(demand.publish()==(i==0));
    assert(demand.pending());
    demand.captured();
    assert(!demand.pending() && demand.publish());

    // Even when a log changed the grid, the next PTY read after a key
    // should wake us. An unrelated redraw cannot consume the wake.
    demand.expectReply();
    assert(demand.pending() && demand.publish() && demand.urgent());
    assert(!demand.publish() && demand.urgent());
    demand.captured();
    demand.expectReply();
    assert(demand.awaitingReply());
    demand.invalidate();
    assert(demand.pending() && !demand.urgent());
    demand.captured();
    assert(demand.awaitingReply());
    assert(!demand.pending() && demand.publish() && demand.urgent());
    assert(!demand.awaitingReply());
    demand.invalidate();
    assert(demand.urgent());
    demand.captured();
    assert(!demand.pending() && !demand.urgent());
    assert(demand.publish() && !demand.urgent());
}

static void testFramePacing() {
    FramePacing pace;
    assert(pace.mode()==PacingMode::Auto && pace.accelerate() && !pace.repeatFrames());
    assert(effectivePacing(PacingMode::Auto,true)==PacingMode::Efficiency);
    assert(effectivePacing(PacingMode::Auto,false)==PacingMode::Auto);
    assert(effectivePacing(PacingMode::Performance,true)==PacingMode::Performance);
    assert(effectivePacing(PacingMode::Efficiency,false)==PacingMode::Efficiency);
    assert(pace.refreshRate(120)==120 && !pace.waitForTick(1.01,1));
    pace.input(.55,0);
    assert(!pace.repeatFrames() && !pace.useTimer());
    pace.input(.63,.551);
    assert(pace.repeatFrames() && !pace.useTimer());
    assert(!pace.interactive(.74));
    pace.input(.8,0);
    assert(!pace.repeatFrames());
    pace.input(.81,.801);
    assert(pace.repeatFrames());
    pace.setMode(PacingMode::Efficiency);
    assert(!pace.accelerate() && !pace.repeatFrames() && !pace.interactive(.82));
    assert(pace.input(.84,.83)==0 && !pace.interactive(.85));
    assert(pace.refreshRate(120)==60 && pace.refreshRate(50)==50);
    assert(pace.waitForTick(1.01,1) && !pace.waitForTick(1.02,1));
    pace.setMode(PacingMode::Performance);
    assert(pace.accelerate() && pace.repeatFrames() && pace.useTimer() && pace.refreshRate(120)==120);
    assert(!pace.interactive(1));
    assert(pace.immediate(1));
    assert(pace.input(1,0)==0); // idle input is never deferred
    assert(pace.interactive(1.001));
    assert(pace.immediate(1.001));
    pace.started(1.001);
    assert(!pace.immediate(1.0011));
    assert(!pace.repeatDue(1.0025));
    assert(pace.immediate(1.0025)); // another read after a partial reply
    assert(pace.repeatDue(1.005));
    assert(!pace.interactive(1.101));
    assert(pace.immediate(1.101));

    // Coalesce a log burst once. Auto-repeat must not postpone it again.
    assert(pace.input(2,1.998)>0);
    assert(pace.holding(2.0005));
    assert(!pace.holding(2.0008));
    assert(pace.input(2.001,1.998)==0);
    assert(!pace.holding(2.0011));
    assert(!pace.holding(2.0015));
    assert(pace.interactive(2.1005));
    assert(pace.input(2.25,2.1)==0);
    pace.setRate(60);
    assert(pace.period()>0.008);
    pace.setRate(0); // detached screen
    assert(pace.period()>0.008);
    pace.setRate(240);
    assert(pace.period()>=1.0/240.0);
    assert(pace.input(3,2.999)>0);
    pace.cancel();
    assert(!pace.interactive(3.0001) && !pace.holding(3.0001));
    assert(pace.immediate(3.0001));
}

int main() {
    testFramePacing();
    testFrameDemand();
    Frame f;
    Terminal t(24,4,32);
    auto& s = t.screen;
    t.feed("first\r\nsecond\r\n甲乙丙丁\r\nlast");
    assert(f.capture(t,0)==4);
    assert(f.capture(t,0)==0);
    t.feed("\r\n");
    assert(f.capture(t,0)==1);
    assert(f.lines[f.base].cells[0].cp=='s');
    assert(f.capture(t,1)==1);
    assert(f.historyOffset==1);
    assert(f.cursor==-1 && f.lines[f.base].cells[0].cp=='f');
    for (int n=0;n<12;n++) {
        t.feed("12345\r\n");
        assert(f.capture(t,n+2)==0);
    }
    auto check = [&](int offset) {
        f.capture(t,offset);
        for (int y=0; y<s.rows(); ++y) {
            auto row = s.row(y-offset);
            auto& copy = f.lines[(y+f.base)%f.rows];
            assert(row.version == copy.version);
            for (int x=0; x<s.cols(); ++x) {
                assert(row.text[x] == copy.cells[x].cp);
                assert(s.style(row.styles[x]) == copy.cells[x].style);
            }
        }
    };
    for (int i=0;i<128;i++) {
        t.feed("\033[32m好巧\033[0m e\xcc\x81\r\n");
        check(0);
        check(i%(s.history()+1));
    }
    t.feed("\033[?1049h\033[H\033[2Jpane");
    check(0);
    t.feed("\033[?1049l");
    check(0);
    s.resize(12,8);
    check(1);
    std::cout << "Frame capture and scroll anchoring passed\n";
}
