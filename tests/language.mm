#import "Language.h"
#import "Menus.h"
#include <cassert>
#include <cstdio>
#include <thread>

namespace {
NSMenu* languageMenu() {
    auto app=NSApp.mainMenu.itemArray.firstObject.submenu;
    return [app itemWithTitle:CubeText(@"Language",@"语言")].submenu;
}

void choose(NSString* title) {
    auto item=[languageMenu() itemWithTitle:title];
    assert(item.action && item.target);
    assert([NSApp sendAction:item.action to:item.target from:item]);
}

void checkMenus() {
    [CubeMenus install];
    assert([languageMenu() itemWithTitle:@"English"].state==NSControlStateValueOn);
    NSMenu* split=[NSApp.mainMenu itemWithTitle:@"Split"].submenu;
    auto action=[split itemWithTitle:@"Split Right"];
    assert([action.keyEquivalent isEqual:@"d"]);
    choose(@"简体中文");
    assert([languageMenu() itemWithTitle:@"简体中文"].state==NSControlStateValueOn);
    NSMenu* chinese=[NSApp.mainMenu itemWithTitle:@"分屏"].submenu;
    auto other=[chinese itemWithTitle:@"向右分屏"];
    assert([chinese.identifier isEqual:split.identifier]);
    assert(action.action==other.action && [action.keyEquivalent isEqual:other.keyEquivalent]);
    assert(action.keyEquivalentModifierMask==other.keyEquivalentModifierMask);
    auto shell=[NSApp.mainMenu itemWithTitle:@"终端"].submenu;
    assert([shell itemWithTitle:@"命令指南与 Vim 操作…"].action==NSSelectorFromString(@"showCommandHints:"));
    choose(@"跟随系统");
    assert([CubeLanguage.preference isEqual:@"system"]);
    auto first=NSLocale.preferredLanguages.firstObject;
    assert(CubeChinese()==([first isEqual:@"zh"] || [first hasPrefix:@"zh-"]));
    choose(@"English");
    assert(!CubeChinese() && [NSApp.mainMenu itemWithTitle:@"Shell"]);
}
}

int main() {
    @autoreleasepool {
        assert(!setenv("CUBE_LANGUAGE","en",1));
        auto defaults=NSUserDefaults.standardUserDefaults;
        id before=[defaults objectForKey:@"CubeInterfaceLanguage"];
        assert(!CubeChinese() && [CubeLanguage.preference isEqual:@"en"]);
        __block int notifications=0;
        auto center=NSNotificationCenter.defaultCenter;
        id token=[center addObserverForName:CubeLanguageChanged object:nil queue:nil
                                 usingBlock:^(NSNotification*){ ++notifications; }];
        [CubeLanguage setPreference:@"zh-Hans"];
        [CubeLanguage setPreference:@"zh-Hans"];
        [CubeLanguage setPreference:@"invalid"];
        assert(notifications==1 && [CubeText(@"Copy",@"复制") isEqual:@"复制"]);
        std::thread([]{ assert(CubeChinese()); }).join();
        [CubeLanguage setPreference:@"en"];
        assert(notifications==2);
        [center removeObserver:token];
        assert([defaults objectForKey:@"CubeInterfaceLanguage"]==before ||
               [[defaults objectForKey:@"CubeInterfaceLanguage"] isEqual:before]);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (!NSScreen.mainScreen) return 77;
        [NSApp finishLaunching];
        checkMenus();
        puts("Language, menu actions, shortcuts and isolated preferences passed");
    }
}
