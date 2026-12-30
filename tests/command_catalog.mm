#import "CommandCatalog.h"
#import "Language.h"
#include <cstdlib>

#include <cassert>

static NSArray<NSString*>* search(NSString* query, BOOL prefix = NO) {
    return [[CubeCommand matches:query prefixOnly:prefix] valueForKey:@"text"];
}

int main() {
    @autoreleasepool {
        setenv("CUBE_LANGUAGE","zh-Hans",1);
        [CubeLanguage setPreference:@"zh-Hans"];
        NSArray<CubeCommand*>* all = [CubeCommand matches:@"" prefixOnly:NO];
        assert(all.count >= 124);
        assert([all.firstObject.category isEqual:@"文件"]);
        NSArray* chineseDetails=[all valueForKey:@"detail"];
        NSArray* examples=[all valueForKey:@"example"];
        NSArray* commands=[all valueForKey:@"text"];
        auto prefixGit=search(@"git ",YES);
        auto hidden=search(@"hidden files");
        auto seen = [NSMutableSet<NSString*> set];
        auto groups = [NSMutableSet<NSString*> set];
        // Deliberately exclude shell operators, quotes, substitutions, control
        // characters, redirections and placeholders. A final space is allowed.
        auto invalid = [NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 -_.,/:+"].invertedSet;
        auto destructive = [NSSet setWithArray:@[@"rm",@"mv",@"cp",@"sudo",@"kill",@"reboot",
                                                @"shutdown",@"reset",@"delete",@"prune",@"push",@"exec"]];
        for (CubeCommand* c in all) {
            assert(c.category.length && c.detail.length && c.text.length);
            assert([c.example hasPrefix:c.text] && ![c.example hasSuffix:@" "]);
            assert([c.example rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound);
            assert(c.instruction && ![c.instruction isEqual:c.detail]);
            if ([c.text hasSuffix:@" "]) {
                assert(c.example.length > c.text.length && c.instruction.length);
                assert(![search(c.text,YES) containsObject:c.example]);
            }
            assert(![seen containsObject:c.text] && ![c.text hasPrefix:@" "]);
            assert([c.text rangeOfCharacterFromSet:invalid].location == NSNotFound);
            for (NSString* token in [c.text componentsSeparatedByString:@" "])
                assert(![destructive containsObject:token]);
            [seen addObject:c.text];
            [groups addObject:c.category];
        }
        assert(groups.count >= 10);
        assert([search(@"git ",YES).firstObject isEqual:@"git status"]);
        assert([search(@"git ",YES) containsObject:@"git log"]);
        assert([search(@"ls -",YES) containsObject:@"ls -la"]);
        assert(![search(@"git status",YES) containsObject:@"git status"]);
        assert(search(@"Git ",YES).count == 0);
        assert(search(@" git",YES).count == 0);
        assert(search(@"git  ",YES).count == 0);
        assert(search(@"文件",YES).count == 0);
        assert(search(@"ls\r",YES).count == 0);
        for (NSString* q in @[@"git ",@"ls -",@"docker ",@"ssh ",@"tmux ",@"brew ",@"cmake "]) {
            NSMutableArray* expected = [NSMutableArray array];
            for (CubeCommand* c in all)
                if ([c.text hasPrefix:q] && c.text.length > q.length) [expected addObject:c.text];
            assert(expected.count && [search(q,YES) isEqual:expected]);
        }
        assert([search(@"GIT ST").firstObject isEqual:@"git status"]);
        assert([search(@"STAT").firstObject hasPrefix:@"stat "]);
        assert([search(@"隐藏文件") containsObject:@"ls -la"]);
        assert([search(@"hidden files") containsObject:@"ls -la"]);
        assert([search(@"  git  状态  ") containsObject:@"git status"]);
        assert([search(@"LISTEN ports") containsObject:@"lsof -nP -iTCP -sTCP:LISTEN"]);
        assert([search(@"磁盘") containsObject:@"df -h"]);
        assert(!search(@"nosuchcommand999999").count);
        assert([search(@"   ") isEqual:search(@"")]);

        NSDictionary* tasks = @{
            @"我在哪":@"pwd", @"怎么看当前目录":@"pwd", @"请问我在哪里？":@"pwd",
            @"我现在在哪":@"pwd", @"查看隐藏文件":@"ls -la", @"怎么创建一个文件夹":@"mkdir ",
            @"我想创建一个新文件":@"touch ", @"搜索文件":@"find . -name ",
            @"看看文件夹里有什么":@"ls", @"怎么进入文件夹":@"cd ", @"返回上一级":@"cd ..",
            @"新建文件夹":@"mkdir ", @"新建文件":@"touch ", @"查找文件":@"find . -name ",
            @"找文件":@"find . -name ", @"编辑文件":@"vim ", @"打开vim":@"vim ",
            @"怎么打开 Vim？":@"vim ", @"连接服务器":@"ssh ", @"看日志":@"tail -n 50 ",
            @"查看端口占用":@"lsof -nP -iTCP -sTCP:LISTEN", @"查看磁盘空间":@"df -h",
            @"清屏":@"clear", @"查看文件内容":@"cat ", @"只读打开":@"vim -R ",
            @"学习 Vim":@"vimtutor"
        };
        for (NSString* query in tasks) {
            auto result = [CubeCommand matches:query prefixOnly:NO].firstObject;
            if (![result.text isEqual:tasks[query]])
                NSLog(@"Query %@ expected %@ but matched %@",query,tasks[query],result.text);
            assert([result.text isEqual:tasks[query]]);
            assert(result.instruction.length);
            assert(!search(query,YES).count);
        }
        assert([search(@"ls").firstObject isEqual:@"ls"]);
        assert([search(@"ls",YES).firstObject isEqual:@"ls -la"]);
        assert([search(@"vim ",YES).firstObject isEqual:@"vim -R "]);
        [CubeLanguage setPreference:@"en"];
        assert([all.firstObject.category isEqual:@"Files"]);
        assert([all.firstObject.instruction containsString:@"dot"]);
        assert([commands isEqual:search(@"")] && [examples isEqual:[all valueForKey:@"example"]]);
        assert([prefixGit isEqual:search(@"git ",YES)] && [hidden isEqual:search(@"hidden files")]);
        assert([search(@"where am I").firstObject isEqual:@"pwd"]);
        assert([search(@"create folder").firstObject isEqual:@"mkdir "]);
        assert([search(@"connect to a remote server").firstObject isEqual:@"ssh "]);
        auto han=[NSCharacterSet characterSetWithRange:NSMakeRange(0x4e00,0x5200)];
        for (CubeCommand* c in all) {
            assert(c.category.length && c.detail.length && c.instruction);
            assert(![c.text hasSuffix:@" "] || c.instruction.length);
            for (NSString* s in @[c.category,c.detail,c.instruction])
                assert([s rangeOfCharacterFromSet:han].location == NSNotFound);
        }
        for (NSString* query in tasks) assert([search(query).firstObject isEqual:tasks[query]]);
        [CubeLanguage setPreference:@"zh-Hans"];
        assert([chineseDetails isEqual:[all valueForKey:@"detail"]]);
    }
}
