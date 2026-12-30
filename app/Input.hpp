#pragma once
#ifdef __OBJC__
#import <AppKit/AppKit.h>
#endif
#include <algorithm>
#include <string>
#include <string_view>

namespace cube {

struct Modes {
    bool cursor, keypad, newline, bracketed, sgr, focus, alt;
    int mouse;
    bool optionMeta = false;
};

#ifdef __OBJC__
inline std::string encodeKey(unichar key, unsigned mods, Modes mode) {
    const bool shift = mods & NSEventModifierFlagShift;
    const bool ctrl = mods & NSEventModifierFlagControl;
    const bool opt = mods & NSEventModifierFlagOption;
    int modifier = 1 + shift + 2*opt + 4*ctrl;
    auto finalKey = [&](char final, bool application) {
        if (modifier == 1) return std::string(application ? "\033O" : "\033[") + final;
        return "\033[1;" + std::to_string(modifier) + final;
    };
    auto tilde = [&](int code) {
        std::string result = "\033[" + std::to_string(code);
        if (modifier != 1) result += ";" + std::to_string(modifier);
        return result + "~";
    };
    switch (key) {
        case NSUpArrowFunctionKey: return finalKey('A',mode.cursor);
        case NSDownArrowFunctionKey: return finalKey('B',mode.cursor);
        case NSRightArrowFunctionKey: return modifier==3 && !mode.optionMeta ? "\033f" : finalKey('C',mode.cursor);
        case NSLeftArrowFunctionKey: return modifier==3 && !mode.optionMeta ? "\033b" : finalKey('D',mode.cursor);
        case NSHomeFunctionKey: return finalKey('H',mode.cursor);
        case NSEndFunctionKey: return finalKey('F',mode.cursor);
        case NSInsertFunctionKey: return tilde(2);
        case NSDeleteFunctionKey: return tilde(3);
        case NSPageUpFunctionKey: return tilde(5);
        case NSPageDownFunctionKey: return tilde(6);
        case '\x1b': return "\033";
        case '\r': case NSEnterCharacter:
            if (key == NSEnterCharacter && mode.keypad) return "\033OM";
            return mode.newline ? "\r\n" : "\r";
        case NSBackTabCharacter: return "\033[Z";
        case '\t': return shift ? "\033[Z" : "\t";
        case '\x7f': case '\x08': return opt ? "\033\177" : "\177";
    }
    if (key >= NSF1FunctionKey && key <= NSF4FunctionKey)
        return finalKey('P'+key-NSF1FunctionKey,true);
    if (key >= NSF5FunctionKey && key <= NSF12FunctionKey) {
        constexpr int codes[]{15,17,18,19,20,21,23,24};
        return tilde(codes[key-NSF5FunctionKey]);
    }
    if (mode.optionMeta && opt && key>=32 && key<=126) {
        if (ctrl) {
            auto control = encodeKey(key,mods & ~unsigned(NSEventModifierFlagOption),mode);
            if (!control.empty()) return "\033" + control;
        }
        return std::string("\033") + char(key);
    }
    if (ctrl && key < 128) {
        if (key == ' ' || key == '2') key = '@';
        if (key >= '3' && key <= '7') key = '[' + key - '3';
        if (key == '8' || key == '?') return "\177";
        if (key == '-' || key == '/') key = '_';
        if (key >= '@') return std::string(1,char(key & 31));
    }
    if (mode.keypad && (mods & NSEventModifierFlagNumericPad)) {
        if (key >= '0' && key <= '9') return std::string("\033O") + char('p'+key-'0');
        switch (key) {
            case '.': return "\033On";
            case '*': return "\033Oj";
            case '+': return "\033Ok";
            case '-': return "\033Om";
            case '/': return "\033Oo";
        }
    }
    return {}; // hand printable text and IME composition to AppKit
}
#endif

inline std::string encodeMouse(int button, int x, int y, bool release, bool sgr) {
    if (sgr) return "\033[<" + std::to_string(button) + ";" + std::to_string(x+1) + ";" +
                    std::to_string(y+1) + (release ? "m" : "M");
    if (release) {
        x = std::min(x,222);
        y = std::min(y,222);
    } else if (x >= 223 || y >= 223) return {};
    return std::string("\033[M") + char((release ? 3 : button)+32) + char(x+33) + char(y+33);
}

struct MouseGesture {
    enum : unsigned { Shift=4, Option=8, Control=16 };

    // Only the button-down chooses local selection or PTY reporting. The
    // local selection may be cancelled by a resize before the button goes up.
    bool report(int button, int x, int y, bool release, unsigned mods, Modes mode, auto&& send) {
        if (!mode.mouse) {
            pressed = 0;
            return false;
        }
        const unsigned bit = 1u << (button & 3);
        const bool press = !release && button < 3;
        const bool drag = button >= 32 && button <= 34;
        if (press) pressed &= ~bit;
        if (release || drag) {
            if (!(pressed & bit)) return false;
            if (release) pressed &= ~bit;
        } else if (mods & Shift) return false;
        if ((drag && mode.mouse < 1002) || (button == 35 && mode.mouse < 1003)) return false;
        auto bytes = encodeMouse(button | (mods & (Option|Control)),x,y,release,mode.sgr);
        if (bytes.empty() || !send(bytes)) return false;
        if (press) pressed |= bit;
        return true;
    }
private:
    unsigned pressed = 0;
};

#ifdef __OBJC__
inline NSString* clipboardText(std::string_view encoded) {
    if (encoded.empty() || encoded.size()>128*1024) return nil;
    NSData* source = [NSData dataWithBytes:encoded.data() length:encoded.size()];
    NSData* bytes = [[NSData alloc] initWithBase64EncodedData:source options:0];
    if (!bytes.length || memchr(bytes.bytes,0,bytes.length)) return nil;
    return [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
}
#endif

inline std::string encodePaste(std::string_view bytes, bool bracketed) {
    std::string result;
    result.reserve(bytes.size()+12);
    if (bracketed) result += "\033[200~";
    char last = 0;
    for (char c : bytes) {
        // Prevent the clipboard from prematurely closing a bracketed paste.
        if (c == '\n') {
            if (last != '\r') result += '\r';
        } else if (c == '\r' || c == '\t' || (static_cast<unsigned char>(c)>=32 && c!=127))
            result += c;
        last = c;
    }
    if (bracketed) result += "\033[201~";
    return result;
}

} // namespace cube
