#import "VimGuide.h"
#import "Language.h"

namespace {
struct Label {
    NSString* en;
    NSString* zh;
    NSString* value() const { return CubeText(en,zh); }
};
NSString* compact(NSString* value) {
    return [[value componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
            componentsJoinedByString:@""];
}

NSString* keySequence(NSString* s) {
    if (s.length>3 && [s.lowercaseString hasPrefix:@"esc"]) {
        s=[s substringFromIndex:3];
        if ([s hasPrefix:@"+"] || [s hasPrefix:@"→"]) s=[s substringFromIndex:1];
    }
    if ([s.lowercaseString hasSuffix:@"enter"]) s=[s substringToIndex:s.length-5];
    if ([s hasSuffix:@"回车"]) s=[s substringToIndex:s.length-2];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"→"]];
}

// Normalize words separately from literal Vim keys. In particular, v and V
// have different meanings, and the exclamation mark in :q! is significant.
NSString* intent(NSString* input) {
    NSString* s=input.lowercaseString;
    for (NSString* filler in @[@"neovim",@"nvim",@"vim",@"howto",@"howdoi",@"please",
                               @"请问",@"请教",@"我想",@"我要",@"怎样才能",@"怎么才能",@"如何",
                               @"怎样",@"怎么",@"直接",@"一下",@"快捷键",@"的命令",@"？",@"?"])
        s=[s stringByReplacingOccurrencesOfString:filler withString:@""];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"吗呢啊呀。"]];
}
} // namespace

@implementation CubeVimTip {
    NSArray<NSString*>* _shortcuts;
    NSArray<NSString*>* _aliases;
    Label _categoryText, _titleText, _keyText, _instructionText;
    Label _titles, _keys, _categories;
}

- (NSString*)title { return _titleText.value(); }
- (NSString*)category { return _categoryText.value(); }
- (NSString*)keys { return _keyText.value(); }
- (NSString*)instruction { return _instructionText.value(); }

+ (NSArray<CubeVimTip*>*)allTips {
    static NSArray<CubeVimTip*>* tips=[] {
        auto list=[NSMutableArray<CubeVimTip*> array];
        auto add=[&](Label category, Label title, Label keys, Label instruction,
                     NSString* shortcuts, NSString* aliases, BOOL caution=NO) {
            CubeVimTip* tip=[CubeVimTip new];
            tip->_categoryText=category;
            tip->_titleText=title;
            tip->_keyText=keys;
            tip->_keys={compact(keys.en),compact(keys.zh)};
            tip->_titles={intent(compact(title.en)),intent(compact([title.zh stringByFoldingWithOptions:NSWidthInsensitiveSearch locale:nil]))};
            tip->_categories={compact(category.en.lowercaseString),compact(category.zh)};
            tip->_instructionText=instruction;
            tip->_caution=caution;
            tip->_shortcuts=[shortcuts componentsSeparatedByString:@"|"];
            tip->_aliases=[aliases componentsSeparatedByString:@"|"];
            [list addObject:tip];
        };

        add({@"Getting Started",@"入门"}, {@"Start typing (Insert mode)",@"开始打字（插入模式）"},
            {@"Esc → i",@"Esc → i"},
            {@"Use an English keyboard layout. Arrows show the order. Press Esc for Normal mode, then lowercase i to type.",
             @"先切到英文。箭头表示依次按键。按 Esc 回到普通模式，再按小写 i 就能输入文字。"},
            @"i",@"打字|输入|写字|写代码|编辑|开始编辑|进入插入模式|插入模式|输入模式|insert|type|edit");
        add({@"Getting Started",@"入门"}, {@"Quit the current window",@"退出当前窗口"},
            {@"Esc → :q → Enter",@"Esc → :q → 回车"},
            {@"Press Esc, type :q and press Enter. Closing the last window exits Vim. Vim warns you about unsaved changes.",
             @"按 Esc 后输入英文冒号和 q，再按回车。最后一个窗口关闭时退出 Vim。有未存修改时会提示。"},
            @":q|q|:quit",@"退出|退出编辑器|关闭|关闭文件|退出来|退不出|退出不了|quit|exit|close");
        add({@"Getting Started",@"入门"}, {@"Save and quit",@"保存并退出"},
            {@"Esc → :wq → Enter",@"Esc → :wq → 回车"},
            {@"Press Esc, type :wq including the colon, then press Enter. Vim saves the file and closes the current window.",
             @"按 Esc，输入 :wq（含英文冒号），再按回车。文件保存后会关闭当前窗口。"},
            @":wq|wq",@"保存退出|保存后退出|保存并关闭|保存并且退出|写入并退出|saveandquit|saveandexit|savequit");
        add({@"Getting Started",@"入门"}, {@"Quit without saving",@"不保存退出"},
            {@"Esc → :q! → Enter",@"Esc → :q! → 回车"},
            {@"You will lose unsaved changes. To discard them, press Esc, type :q! including the exclamation mark and press Enter.",
             @"未保存的修改会丢失。确认要放弃后，按 Esc，输入 :q!（含英文感叹号），再按回车。"},
            @":q!|q!|:quit!",@"强制退出|强退|放弃修改|放弃更改|不保存|不保存并退出|退出不保存|不想保存退出|丢弃修改|quitwithoutsaving|exitwithoutsaving|forcequit|discard",YES);
        add({@"Getting Started",@"入门"}, {@"Save the file",@"只保存文件"},
            {@"Esc → :w → Enter",@"Esc → :w → 回车"},
            {@"Type :w and press Enter to save and keep editing. For an unnamed file, use :w followed by a space and a filename.",
             @"输入 :w 后按回车，写入当前文件并继续编辑。如果还没有文件名，可用 :w 文件名。"},
            @":w|:write",@"保存|保存文件|保存不退出|保存但不退出|写入|存盘|save|write");
        add({@"Getting Started",@"入门"}, {@"Return to Normal mode",@"回到普通模式"},
            {@"Esc",@"Esc"},
            {@"Press Esc to stop typing or cancel a selection. In Normal mode, letters run commands. Press i to type again.",
             @"按键盘左上角的 Esc 结束输入或取消选区。普通模式下，字母会执行命令，按 i 可继续打字。"},
            @"Esc",@"esc|escape|普通模式|正常模式|命令模式|退出插入模式|退出输入模式|停止输入|取消|normal|cancel");
        add({@"Getting Started",@"入门"}, {@"Type a colon",@"输入英文冒号"},
            {@"Esc → Shift + semicolon",@"Esc → Shift + 分号键"},
            {@"On a US keyboard, press Esc, then hold Shift and press the key to the right of L. Type a command and press Enter.",
             @"先切到英文，按 Esc。按住 Shift 再按 L 右边的分号键。底部出现冒号后，输入命令并按回车。"},
            @":",@"输入冒号|冒号在哪|打冒号|冒号命令|colon");

        add({@"Typing",@"输入"}, {@"Start typing on a new line",@"在下一行输入"},
            {@"Esc → o",@"Esc → o"},
            {@"Press lowercase o to open a blank line below the current one and start typing. Press Esc when done.",
             @"按小写字母 o，在当前行下方插入空行并开始输入。写好后按 Esc。"},
            @"o",@"换行|另起一行|插入空行|新建一行|下一行|newline|openline");
        add({@"Typing",@"输入"}, {@"Add text at the end of a line",@"在行尾追加文字"},
            {@"Esc → A",@"Esc → A"},
            {@"Hold Shift and press a to move to the end of the line and start typing. Press Esc when done.",
             @"按住 Shift 再按 a，光标会移到行尾并进入插入模式。输入完按 Esc。"},
            @"A",@"末尾输入|行尾输入|行末追加|append");

        add({@"Movement",@"移动"}, {@"Move the cursor",@"移动光标"},
            {@"Esc → h, j, k or l",@"Esc → h、j、k 或 l"},
            {@"Use the arrow keys, or press one letter at a time. Use h for left, j for down, k for up and l for right.",
             @"也可以直接按方向键。用字母时，h 向左，j 向下，k 向上，l 向右，每次只按一个。"},
            @"h|j|k|l|hjkl",@"上下左右|方向键|移动|光标|move|cursor|arrow");
        add({@"Movement",@"移动"}, {@"Move by word",@"按单词移动"},
            {@"Esc → w or b",@"Esc → w 或 b"},
            {@"Press w to jump to the start of the next word or b to go back to a word boundary. Repeat as needed.",
             @"按 w 跳到下一个词的开头，按 b 往回跳到词首。可连续按几次。"},
            @"w|b",@"上一个词|下一个词|单词|word");
        add({@"Movement",@"移动"}, {@"Go to either end of a line",@"跳到行首或行尾"},
            {@"Esc → 0 or $",@"Esc → 0 或 $"},
            {@"Press the digit 0 to go to the start of the line. Press $ for the end. On a US keyboard, use Shift + 4 for $.",
             @"数字 0 跳到行首。美元符号 $ 跳到行尾，英文键盘上可按住 Shift 再按 4。"},
            @"0|$",@"行首|行尾|行头|行末|行开头|行结尾|startofline|endofline");
        add({@"Movement",@"移动"}, {@"Go to the first or last line",@"跳到文件开头或末尾"},
            {@"Esc → gg or G",@"Esc → gg 或 G"},
            {@"Press lowercase g twice to jump to the first line. Hold Shift and press g for uppercase G to reach the last line.",
             @"连按两次小写 g 到第一行。按住 Shift 再按 g，输入大写 G 到最后一行。"},
            @"gg|G",@"开头|末尾|第一行|最后一行|顶部|底部|top|bottom");
        add({@"Movement",@"移动"}, {@"Go to a line number",@"跳到指定行"},
            {@"Esc → :42 → Enter",@"Esc → :42 → 回车"},
            {@"This example takes you to line 42. Replace 42 with the line number you want and keep the colon.",
             @"示例会跳到第 42 行。把 42 换成要去的行号，保留前面的英文冒号。"},
            @":42",@"跳转|跳行|定位行|跳到某行|跳到行号|goto|gotoline");
        add({@"Movement",@"移动"}, {@"Show line numbers",@"显示行号"},
            {@"Esc → :set number → Enter",@"Esc → :set number → 回车"},
            {@"Leave a space between set and number. To hide line numbers, type :set nonumber and press Enter.",
             @"在 set 和 number 中间输入一个空格。要隐藏行号，可输入 :set nonumber 后按回车。"},
            @":setnumber|:setnu|:setnonumber",@"行号|开启行号|关闭行号|linenumber|number");

        add({@"Editing",@"编辑"}, {@"Undo a change",@"撤销修改"},
            {@"Esc → u",@"Esc → u"},
            {@"Press lowercase u to undo the last change. Press it again to undo earlier changes.",
             @"按小写 u 撤销上次修改。再按一次会继续撤销更早的修改。"},
            @"u",@"撤销|撤回|后悔|回退|误删|undo");
        add({@"Editing",@"编辑"}, {@"Redo a change",@"重做修改"},
            {@"Esc → Ctrl + r",@"Esc → Ctrl + r"},
            {@"Press Esc first. A plus means you hold the keys together. Hold Control and press r to redo the last change you undid.",
             @"先按一下 Esc。加号表示组合键，按住 Control 再按 r，恢复刚撤销的修改。"},
            @"Ctrl+r",@"重做|恢复撤销|恢复修改|反撤销|redo|ctrl+r|ctrl-r|ctrlr|control+r");
        add({@"Editing",@"编辑"}, {@"Delete a character",@"删除一个字符"},
            {@"Esc → x",@"Esc → x"},
            {@"Move the cursor onto the character and press lowercase x. Press u to undo a mistake.",
             @"把光标移到要删除的字上，按小写 x。误删时按 u 撤销。"},
            @"x",@"删除字符|删除一个字|删字|deletecharacter");
        add({@"Editing",@"编辑"}, {@"Replace a character",@"替换一个字符"},
            {@"Esc → r → new character",@"Esc → r → 新字符"},
            {@"Move the cursor onto the character you want to change. Press lowercase r and type the new character.",
             @"把光标移到要改的字上，按小写 r，再输入替换它的新字符。"},
            @"r",@"替换字符|改一个字|replace");
        add({@"Editing",@"编辑"}, {@"Cut a line",@"剪切一行"},
            {@"Esc → dd",@"Esc → dd"},
            {@"Press lowercase d twice to cut the whole line. Move to another line and press p to paste below it.",
             @"连按两次小写 d 删除整行。要移动这行，把光标移到目标行，按 p 粘贴到它下方。"},
            @"dd",@"删除一行|删除当前行|删除整行|删除行|删行|剪切|删除|cut|deleteline|delete");

        add({@"Copy and Paste",@"复制粘贴"}, {@"Copy a line",@"复制一行"},
            {@"Esc → yy",@"Esc → yy"},
            {@"Press lowercase y twice to copy the current line within Vim. Move to the destination line and press p to paste.",
             @"连按两次小写 y，把当前行复制到 Vim 内部。移到目标行后按 p 粘贴。"},
            @"yy",@"复制|复制整行|复制当前行|复制行|拷贝一行|copy|copyline|yank");
        add({@"Copy and Paste",@"复制粘贴"}, {@"Paste text",@"粘贴文字"},
            {@"Esc → p",@"Esc → p"},
            {@"Press p to paste text copied or cut in Vim. Whole lines go below the current line. Shorter selections go after the cursor.",
             @"按 p 粘贴 Vim 里复制或剪切的内容。整行放在当前行下方，片段放在光标后。"},
            @"p",@"粘贴|贴上|粘贴一行|paste|put");
        add({@"Copy and Paste",@"复制粘贴"}, {@"Select text",@"选中文字"},
            {@"Esc → v → arrow keys",@"Esc → v → 方向键"},
            {@"Press lowercase v for Visual mode. Extend the selection with the arrow keys. Press y to copy, d to cut or Esc to cancel.",
             @"按小写 v 进入可视模式，用方向键扩大选区。按 y 复制，按 d 剪切，按 Esc 取消。"},
            @"v",@"可视模式|选择模式|选择文字|选中|复制一段|复制选区|visual|select");
        add({@"Copy and Paste",@"复制粘贴"}, {@"Copy multiple lines",@"复制多行"},
            {@"Esc → V → arrow keys → y",@"Esc → V → 方向键 → y"},
            {@"Hold Shift and press v to select a whole line. Use the up or down arrow to select more lines, then press y to copy.",
             @"按住 Shift 再按 v 选中整行。用上下方向键选中更多行，最后按小写 y 复制。"},
            @"V",@"多行复制|选择多行|选中多行|复制几行|copylines|visualline");

        add({@"Search",@"查找"}, {@"Search for text",@"搜索文字"},
            {@"Esc → /text → Enter",@"Esc → /关键词 → 回车"},
            {@"Type / followed by the text to find, then press Enter. Press n for the next match.",
             @"先输入英文斜杠 /，再输入想找的文字，按回车查看匹配。按 n 找下一个。"},
            @"/",@"搜索|查找|查找文字|搜索关键字|搜单词|search|find");
        add({@"Search",@"查找"}, {@"Go to the next or previous match",@"下一个或上一个匹配"},
            {@"Esc → n or N",@"Esc → n 或 N"},
            {@"Search first. Press lowercase n to continue in the same direction or uppercase N to search in reverse.",
             @"先搜索一次。按小写 n 沿搜索方向继续找，按大写 N 反向查找。"},
            @"n|N",@"下一个|上一个|下一个结果|上一个结果|next|previous");
        add({@"Search",@"查找"}, {@"Clear search highlighting",@"取消搜索高亮"},
            {@"Esc → :noh → Enter",@"Esc → :noh → 回车"},
            {@"Hide the highlights from the last search. You can still press n to find the next match.",
             @"暂时去掉上次搜索留下的底色。以后仍能按 n 继续查找。"},
            @":noh|:nohlsearch",@"去掉高亮|清除高亮|取消高亮|关闭高亮|nohlsearch|highlight");
        add({@"Help",@"帮助"}, {@"Open help",@"打开帮助"},
            {@"Esc → :help → Enter",@"Esc → :help → 回车"},
            {@"Help opens in a new window. Type :help i and press Enter to learn about i. Use :q in the help window to return.",
             @"帮助会在新窗口打开。输入 :help i 再按回车可查 i 的用法。在帮助窗口用 :q 返回。"},
            @":help|:h",@"帮助|求助|查看帮助|help|manual");
        return [list copy];
    }();
    return tips;
}

+ (NSArray<CubeVimTip*>*)matches:(NSString*)query {
    NSString* literal=compact([query stringByFoldingWithOptions:NSWidthInsensitiveSearch locale:nil]);
    auto tips=self.allTips;
    if (!literal.length) return tips;
    NSString* keys=keySequence(literal);
    NSString* word=intent(literal);
    NSMutableArray<CubeVimTip*>* groups[]={[NSMutableArray array],[NSMutableArray array],[NSMutableArray array]};
    for (CubeVimTip* tip in tips) {
        int rank=3;
        if ([literal isEqual:tip->_keys.en] || [literal isEqual:tip->_keys.zh] || [tip->_shortcuts containsObject:keys]) rank=0;
        else if ([keys hasPrefix:@":"]) {
            for (NSString* command in tip->_shortcuts)
                if ([command hasPrefix:keys]) { rank=2; break; }
        }
        else if (word.length) {
            if ([word isEqual:tip->_titles.en] || [word isEqual:tip->_titles.zh] || [tip->_aliases containsObject:word]) rank=1;
            else if ([tip->_titles.en containsString:word] || [tip->_titles.zh containsString:word] ||
                     [tip->_categories.en containsString:word] || [tip->_categories.zh containsString:word]) rank=2;
            else if (word.length>=2) {
                for (NSString* alias in tip->_aliases)
                    if ([alias containsString:word]) { rank=2; break; }
            }
        }
        if (rank<3) [groups[rank] addObject:tip];
    }
    if (!word.length && !groups[0].count) return tips;
    NSMutableArray* found=[NSMutableArray array];
    for (auto group:groups) [found addObjectsFromArray:group];
    return [found copy];
}
@end
