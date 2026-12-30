#include "Input.hpp"
#include <cassert>
using namespace cube;

static void mouseOwnership() {
    MouseGesture gesture;
    Modes mode{};
    mode.mouse = 1002;
    mode.sgr = true;
    std::string wire;
    auto report = [&](int button, int x, bool up=false, unsigned mods=0) {
        return gesture.report(button,x,2,up,mods,mode,[&](std::string_view bytes) {
            wire += bytes;
            return true;
        });
    };
    // Pressing Shift after the pane border was grabbed cannot swallow release.
    assert(report(0,59));
    report(32,63,false,MouseGesture::Shift);
    report(0,63,true,MouseGesture::Shift);
    assert(wire=="\033[<0;60;3M\033[<32;64;3M\033[<0;64;3m");
    wire.clear();
    // Shift at mouse-down owns the whole gesture locally, even after a resize.
    assert(!report(0,3,false,MouseGesture::Shift));
    report(32,4);
    report(0,4,true);
    report(1,4,true);
    assert(wire.empty());
    // The right button remains owned by the PTY during local selection.
    assert(report(2,5));
    assert(!report(0,5,false,MouseGesture::Shift));
    report(34,7);
    report(0,7,true);
    report(2,7,true);
    report(34,8);
    assert(wire=="\033[<2;6;3M\033[<34;8;3M\033[<2;8;3m");
    wire.clear();
    // A failed write must not create a phantom drag.
    assert(!gesture.report(1,0,2,false,0,mode,[](auto) { return false; }));
    report(33,1);
    report(1,1,true);
    assert(wire.empty());
    mode.mouse = 1000;
    assert(report(1,2));
    report(33,4);
    report(1,4,true);
    report(35,5);
    assert(wire=="\033[<1;3;3M\033[<1;5;3m");
    wire.clear();
    mode.mouse = 1003;
    report(35,6);
    report(64,6);
    assert(wire=="\033[<35;7;3M\033[<64;7;3M");
    wire.clear();
    // Legacy coordinates stop at 223. A tracked button still needs an up
    // event when a drag goes beyond that range on a wide terminal.
    mode.sgr = false;
    assert(report(0,0));
    report(32,240);
    report(0,240,true);
    assert(wire=="\033[M !#\033[M#\xff#");
    wire.clear();
    assert(!report(0,240));
    report(0,2,true);
    assert(wire.empty());
}

int main() {
    mouseOwnership();
    Modes m{};
    assert(encodeKey(NSLeftArrowFunctionKey,0,m)=="\033[D");
    m.cursor = true;
    assert(encodeKey(NSLeftArrowFunctionKey,0,m)=="\033OD");
    assert(encodeKey(NSUpArrowFunctionKey,NSEventModifierFlagControl,m)=="\033[1;5A");
    assert(encodeKey(NSRightArrowFunctionKey,NSEventModifierFlagOption,m)=="\033f");
    m.optionMeta = true;
    assert(encodeKey('b',NSEventModifierFlagOption,m)=="\033b");
    assert(encodeKey(NSLeftArrowFunctionKey,NSEventModifierFlagOption,m)=="\033[1;3D");
    assert(encodeKey('b',NSEventModifierFlagControl,m)=="\002");
    @autoreleasepool {
        assert([clipboardText("5L2g5aW9") isEqualToString:@"你好"]);
        assert(!clipboardText("?") && !clipboardText("AA==") && !clipboardText("/w=="));
    }
    assert(encodeKey(NSF12FunctionKey,0,m)=="\033[24~");
    assert(encodeKey('c',NSEventModifierFlagControl,m)=="\003");
    assert(encodeKey('/',NSEventModifierFlagControl,m)=="\037");
    assert(encodeKey(' ',NSEventModifierFlagControl,m)==std::string(1,'\0'));
    assert(encodeKey('\t',NSEventModifierFlagShift,m)=="\033[Z");
    assert(encodeKey('\x7f',0,m)=="\x7f");
    assert(encodeKey(U'界',0,m).empty());
    assert(encodeMouse(1,2,3,true,true)=="\033[<1;3;4m");
    assert(encodeMouse(0,0,0,false,false)=="\033[M !!");
    assert(encodeMouse(0,223,0,false,false).empty());
    assert(encodePaste("一\n二\r\n三\r四",false)=="一\r二\r三\r四");
    assert(encodePaste("ok\033[201~\003\n",true)=="\033[200~ok[201~\r\033[201~");
}
