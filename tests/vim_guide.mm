#import "VimGuide.h"
#import "Language.h"
#include <cstdio>
#include <cstdlib>

namespace {
void require(bool condition, NSString* message) {
    if (condition) return;
    std::fprintf(stderr,"Vim guide: %s\n",message.UTF8String);
    std::exit(1);
}

void first(NSString* query, NSString* title) {
    auto tip=[CubeVimTip matches:query].firstObject;
    require([tip.title isEqualToString:title],
            [NSString stringWithFormat:@"“%@” expected “%@”, got “%@”",query,title,tip.title]);
}
} // namespace

int main() {
    @autoreleasepool {
        setenv("CUBE_LANGUAGE","zh-Hans",1);
        [CubeLanguage setPreference:@"zh-Hans"];
        auto tips=[CubeVimTip matches:@""];
        require(tips.count==28,@"unexpected number of tips");
        require([tips isEqual:[CubeVimTip matches:@"  \t\n"]],@"empty search");
        require([tips.firstObject.title isEqual:@"开始打字（插入模式）"],@"first lesson");
        NSMutableSet* titles=[NSMutableSet set];
        for (CubeVimTip* tip in tips) {
            require(tip.title.length && tip.title.length<=15 && tip.keys.length && tip.keys.length<=30 &&
                    tip.category.length && tip.instruction.length && tip.instruction.length<=54,tip.title);
            require(![titles containsObject:tip.title],tip.title);
            [titles addObject:tip.title];
            first(tip.title,tip.title);
            first(tip.keys,tip.title);
            require(![tip.keys hasPrefix:@"Esc →"],tip.title);
            if (![tip.keys isEqual:@"Esc"])
                first([@"Esc → " stringByAppendingString:tip.keys],tip.title);
        }
        first(@"怎么退出vim",@"退出当前窗口");
        first(@"保存并退出",@"保存并退出");
        first(@"vim怎么打字",@"开始打字（插入模式）");
        first(@"不保存退出",@"不保存退出");
        first(@"不保存直接退出 Vim",@"不保存退出");
        first(@"退出",@"退出当前窗口");
        first(@"复制一行",@"复制一行");
        first(@"请问 Vim 如何复制多行？",@"复制多行");
        first(@"怎么保存",@"只保存文件");
        first(@"怎么回到普通模式",@"回到普通模式");
        first(@"Esc",@"回到普通模式");
        first(@"搜索",@"搜索文字");
        first(@"撤销",@"撤销修改");
        first(@"怎么粘贴",@"粘贴文字");
        first(@"可视模式",@"选中文字");
        first(@"how to exit Vim?",@"退出当前窗口");
        first(@"SAVE AND QUIT",@"保存并退出");
        first(@"quit without saving",@"不保存退出");
        first(@"undo",@"撤销修改");
        first(@"Ctrl + R",@"重做修改");
        first(@":wq",@"保存并退出");
        first(@"wq",@"保存并退出");
        first(@":w",@"只保存文件");
        first(@":q",@"退出当前窗口");
        first(@" ：q！ ",@"不保存退出");
        first(@"怎么输入冒号",@"输入英文冒号");
        first(@"Esc :wq Enter",@"保存并退出");
        first(@"Esc → V → 方向键 → y",@"复制多行");
        first(@"Esc → Shift + semicolon",@"输入英文冒号");
        require([tips.firstObject.keys isEqual:@"i"],@"start typing with i");
        require([[CubeVimTip matches:@":wq"].firstObject.keys isEqual:@":wq → 回车"],@"concise save and quit");
        first(@":set",@"显示行号");
        require([CubeVimTip matches:@":"].count>=6,@"list colon commands by prefix");
        first(@"dd",@"剪切一行");
        first(@"yy",@"复制一行");
        first(@":help",@"打开帮助");
        first(@"v",@"选中文字");
        first(@"V",@"复制多行");
        auto quit=[CubeVimTip matches:@":q!"].firstObject;
        require(quit.caution && [quit.instruction containsString:@"丢失"] &&
                [tips indexOfObject:quit]<5,@"force quit must be early and warn of data loss");
        require(![CubeVimTip matches:@"退出"].firstObject.caution,@"safe default quit");
        require([CubeVimTip matches:@"退出"].count>=3,@"include multiple exit choices");
        require(![CubeVimTip matches:@"找不到的操作_xyz"].count,@"unknown queries should stay empty");
        NSArray* zhTitles=[tips valueForKey:@"title"];
        NSArray* zhKeys=[tips valueForKey:@"keys"];
        auto exits=[CubeVimTip matches:@"退出"];
        [CubeLanguage setPreference:@"en"];
        require([tips.firstObject.title isEqual:@"Start typing (Insert mode)"],@"live English title");
        require([tips.firstObject.category isEqual:@"Getting Started"],@"English category");
        require([quit.instruction containsString:@"lose unsaved changes"] && [quit.keys isEqual:@":q! → Enter"],@"English caution");
        require([exits isEqual:[CubeVimTip matches:@"退出"]],@"bilingual search order");
        first(@"怎么退出vim",@"Quit the current window");
        first(@"SAVE AND QUIT",@"Save and quit");
        first(@"v",@"Select text");
        first(@"V",@"Copy multiple lines");
        first(@"Esc",@"Return to Normal mode");
        require([[CubeVimTip matches:@"dd"].firstObject.keys isEqual:@"dd"],@"cut a line with dd");
        auto han=[NSCharacterSet characterSetWithRange:NSMakeRange(0x4e00,0x5200)];
        for (NSUInteger i=0;i<tips.count;++i) {
            CubeVimTip* tip=tips[i];
            for (NSString* s in @[tip.category,tip.title,tip.instruction,tip.keys])
                require(s.length && [s rangeOfCharacterFromSet:han].location==NSNotFound,tip.title);
            first(tip.title,tip.title);
            first(tip.keys,tip.title);
            require(![tip.keys hasPrefix:@"Esc →"],tip.title);
            if (![tip.keys isEqual:@"Esc"])
                first([@"Esc → " stringByAppendingString:tip.keys],tip.title);
            first(zhTitles[i],tip.title);
            first(zhKeys[i],tip.title);
        }
        [CubeLanguage setPreference:@"zh-Hans"];
        require([zhTitles isEqual:[tips valueForKey:@"title"]],@"restore Chinese titles");
        first(@"Quit the current window",@"退出当前窗口");
        std::printf("Vim guide: %zu lessons and search checks passed\n",size_t(tips.count));
    }
}
