#import "CommandCatalog.h"
#import "Language.h"

namespace {
// One stable catalog supports live language changes and searches in either language.
struct Label {
    NSString* en;
    NSString* zh;
    NSString* value() const { return CubeText(en,zh); }
};
// Only manual search accepts conversational questions. Keep literal shell
// completion independent of this normalization, including trailing spaces.
NSString* searchPhrase(NSString* query) {
    NSCharacterSet* space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString* phrase = [query.lowercaseString stringByTrimmingCharactersInSet:space];
    if ([phrase canBeConvertedToEncoding:NSASCIIStringEncoding]) return phrase;
    phrase = [phrase stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"？?！!。呀呢吗"]];
    for (NSString* start in @[@"请问",@"请帮我",@"帮我",@"我想要",@"我想",@"我要",@"怎么才能",
                                @"怎么样",@"怎么",@"如何",@"怎样"]) {
        if (phrase.length > start.length && [phrase hasPrefix:start])
            phrase = [[phrase substringFromIndex:start.length] stringByTrimmingCharactersInSet:space];
    }
    return [phrase stringByReplacingOccurrencesOfString:@"一个" withString:@""];
}
}

@implementation CubeCommand {
    NSString* _search;
    Label _detailText, _categoryText, _instructionText;
}

- (NSString*)categoryKey { return _categoryText.en; }
- (NSString*)detail { return _detailText.value(); }
- (NSString*)category { return _categoryText.value(); }
- (NSString*)instruction { return _instructionText.value(); }

+ (NSArray<CubeCommand*>*)catalog {
    static NSArray<CubeCommand*>* catalog;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        auto rows = [NSMutableArray<CubeCommand*> array];
        // Order doubles as the completion ranking. Leave user-supplied
        // operands blank, with a trailing space for the next keystroke.
        auto add = [&](NSString* text, Label detail, Label category, NSString* terms,
                       NSString* example = nil, Label instruction = {@"",@""}) {
            CubeCommand* item = [CubeCommand new];
            item->_text = text;
            item->_detailText = detail;
            item->_categoryText = category;
            item->_example = example ?: text;
            item->_instructionText = instruction;
            item->_search = [NSString stringWithFormat:@"%@ %@ %@ %@ %@ %@ ",
                             text,category.zh,detail.zh,terms,category.en,detail.en].lowercaseString;
            [rows addObject:item];
        };

        add(@"ls -la", {@"List all files, including hidden ones, with permissions",@"列出所有文件和权限，包含隐藏文件"}, {@"Files",@"文件"},
            @"list all files hidden permissions 查看隐藏文件 看隐藏文件", nil,
            {@"-l shows details and -a includes names that start with a dot.",@"-l 显示详细信息，-a 还会列出名字以点开头的文件。"});
        add(@"git status", {@"Check staged and unstaged changes",@"查看工作区和暂存区状态"}, {@"Git",@"Git"},
            @"working tree changes staged 查看改动 哪些文件改了", nil,
            {@"Run this inside a Git repository. Git lists staged changes separately from changes still in your working tree.",@"先进入 Git 项目目录，输出会把已暂存和未暂存的改动分开列出。"});
        add(@"pwd", {@"Show the current folder",@"查看我在哪个文件夹"}, {@"Shell",@"Shell"},
            @"where am i current working directory path 我在哪 我在哪里 我现在在哪 我现在在哪里 当前位置 当前目录的完整路径 当前路径 当前文件夹 看当前目录 查看当前目录 查看当前路径", nil,
            {@"Press Enter to see the full path of the folder you are in.",@"直接按回车，输出的路径就是你现在所在的文件夹。"});
        add(@"ls", {@"List files and folders here",@"看看这里有哪些文件和文件夹"}, {@"Files",@"文件"},
            @"list folder contents 目录里有什么 看看文件夹里有什么 文件列表 看看有哪些文件 列出文件 查看文件夹 当前目录下的文件 显示当前目录下的文件", nil,
            {@"Press Enter to see the contents of the current folder. Use ls -a to include hidden files.",@"直接按回车查看当前位置，想看隐藏文件可以改用 ls -a。"});
        add(@"cd ..", {@"Go up one folder",@"返回上一级目录"}, {@"Shell",@"Shell"},
            @"change parent directory up 回到上一级 返回上层 文件夹往上退", nil,
            {@"Leave a space between cd and the two dots. Run pwd afterward to check your location.",@"cd 和两个点之间要留一个空格，按回车后可用 pwd 确认位置。"});
        add(@"ls -lh", {@"List file sizes in easy-to-read units",@"用易读单位显示文件大小"}, {@"Files",@"文件"},
            @"list files human readable size");
        add(@"git log", {@"Browse the commit history",@"查看提交历史"}, {@"Git",@"Git"},
            @"commit history 提交记录", nil,
            {@"Run this inside a Git repository. Press q to leave the history viewer.",@"在 Git 项目里运行，进入分页阅读时按 q 返回终端。"});
        add(@"git diff", {@"Compare unstaged changes",@"比较尚未暂存的改动"}, {@"Git",@"Git"},
            @"compare unstaged changes", nil,
            {@"A plus marks an added line and a minus marks a removed line. Use git diff --staged to see staged changes.",@"行首的加号表示新增，减号表示删除，已暂存的改动要用 git diff --staged 查看。"});
        add(@"cd ", {@"Go to a folder",@"进入指定文件夹"}, {@"Shell",@"Shell"},
            @"change directory folder 进入文件夹 进入目录 切换目录 打开文件夹 换目录", @"cd Documents",
            {@"Replace Documents with the folder name. Put double quotes around names that contain spaces.",@"把 Documents 换成文件夹名，名称里有空格时用英文双引号括起来。"});
        add(@"touch ", {@"Create an empty file",@"新建空白文件"}, {@"Files",@"文件"},
            @"create empty file 新建文件 创建文件 创建新文件 建文件", @"touch notes.txt",
            {@"Enter a filename. If it already exists, touch updates its timestamps and keeps its contents.",@"换成你要的文件名，重名时会更新原文件的时间，内容保持不变。"});
        add(@"mkdir ", {@"Create a folder",@"新建文件夹"}, {@"Files",@"文件"},
            @"create directory folder 新建目录 创建文件夹 创建新文件夹 创建目录 建文件夹", @"mkdir photos",
            {@"Replace photos with a name for the new folder. It will appear in your current folder.",@"把 photos 换成新文件夹名，它会建在当前位置。"});
        add(@"cat ", {@"Read a text file",@"查看文本文件内容"}, {@"Files",@"文件"},
            @"read file contents print 查看文件内容 看文件内容 读取文件", @"cat notes.txt",
            {@"Enter the name of an existing text file. For longer files, try less to read one page at a time.",@"填入已有的文本文件名，文件很长时可以用 less 分页阅读。"});
        add(@"vim ", {@"Open a file for editing in Vim",@"用 Vim 打开并编辑文件"}, {@"Files",@"文件"},
            @"edit text editor 打开vim 进入vim 修改文件 写文件", @"vim notes.txt",
            {@"Enter the filename you want to edit. If you are new to Vim, try vimtutor first.",@"填入要编辑的文件名，第一次用 Vim 可以先运行 vimtutor 学习基本操作。"});
        add(@"vim -R ", {@"Open a file in Vim in read-only mode",@"用 Vim 以只读模式打开文件"}, {@"Files",@"文件"},
            @"read only view 只读打开 只看不改", @"vim -R notes.txt",
            {@"Replace notes.txt with an existing filename. The -R option warns you if you try to save changes.",@"把 notes.txt 换成已有文件名，-R 会在写入时提醒你。"});
        add(@"vimtutor", {@"Start Vim’s hands-on tutorial",@"打开 Vim 自带的练习教程"}, {@"Files",@"文件"},
            @"learn vim tutorial 学习 入门 教程", nil,
            {@"Press Enter and follow the instructions in the practice file.",@"直接按回车，跟着练习文件里的说明操作即可。"});
        add(@"clear", {@"Clear the terminal screen",@"清空终端画面"}, {@"Shell",@"Shell"},
            @"clear screen 清屏 清空屏幕 清理屏幕", nil,
            {@"Press Enter to clear the display. Your current folder and the files on disk stay the same.",@"按回车后仍停留在原文件夹，磁盘上的文件会保留。"});
        add(@"rg -n ", {@"Search folders for text and show line numbers",@"递归搜索文本并显示行号"}, {@"Search",@"查找"},
            @"ripgrep search lines text recursive 搜索内容", @"rg -n error .",
            {@"Enter a search term followed by the folder to search. A dot means the current folder.",@"先填关键词，再填搜索目录，点号代表当前目录。"});
        add(@"grep -n ", {@"Find matching lines and show their numbers",@"查找匹配的文本并显示行号"}, {@"Search",@"查找"},
            @"search text line number pattern 查找内容 搜索文件内容", @"grep -n error app.log",
            {@"Enter the search term, then a space, then the filename.",@"先填要找的词，再填文件名，两个参数之间留一个空格。"});
        add(@"find . -name ", {@"Find files and folders by name",@"按名称查找文件或文件夹"}, {@"Search",@"查找"},
            @"search files name recursive 找文件 搜索文件 文件在哪 按文件名查找", @"find . -name '*.txt'",
            {@"The dot starts the search here. Put single quotes around *.txt to match all files with that extension.",@"点号表示从当前目录开始找，用英文单引号括住 *.txt 可匹配所有同后缀文件。"});
        add(@"df -h", {@"Check free disk space",@"查看各磁盘的可用空间"}, {@"Disks",@"磁盘"},
            @"disk space free filesystem usage 查看磁盘空间 剩余空间 硬盘还有多少空间", nil,
            {@"Find the row mounted at / and read the Avail column to see how much space is left.",@"找到挂载点为 / 的那一行，Avail 一列显示可用空间。"});
        add(@"du -sh .", {@"Check how much space this folder uses",@"统计当前目录占用的磁盘空间"}, {@"Disks",@"磁盘"},
            @"folder directory disk size usage 当前文件夹大小", nil,
            {@"The dot stands for the current folder. Large folders may take a while to scan.",@"点号表示当前位置，文件多时统计可能需要一会儿。"});
        add(@"docker ps", {@"List running containers",@"列出运行中的容器"}, {@"Docker",@"Docker"},
            @"list running containers", nil,
            {@"Start Docker first. Use a name from the NAMES column in other Docker commands.",@"先启动 Docker，结果中的 NAMES 列可用来指定容器。"});
        add(@"ssh ", {@"Connect to a remote server",@"登录远程服务器"}, {@"SSH",@"SSH"},
            @"connect remote login host 连接服务器 连接远程主机 远程登录 连服务器", @"ssh alex@server.example",
            {@"Replace alex with your username and put the server address after @. Passwords usually stay hidden as you type.",@"把 alex 换成用户名，@ 后面填服务器地址，输入密码时屏幕通常不显示字符。"});
        add(@"tmux ls", {@"List tmux sessions",@"列出终端复用会话"}, {@"tmux",@"tmux"},
            @"list sessions terminal multiplexer", nil,
            {@"If no sessions are running, tmux may report that it cannot find a server.",@"没有运行中的会话时，tmux 可能提示找不到服务器。"});
        add(@"lsof -nP -iTCP -sTCP:LISTEN", {@"Find which process is listening on a TCP port",@"查看监听 TCP 端口的进程"}, {@"Network",@"网络"},
            @"listen ports process sockets 查看端口占用 谁占用了端口 端口被谁占用 端口冲突", nil,
            {@"Find the port in the NAME column. Look across the same row for the program (COMMAND) and process ID (PID).",@"在 NAME 列找到端口号，同一行的 COMMAND 和 PID 就是程序名和进程编号。"});

        add(@"git log --oneline", {@"Show one commit per line",@"每行显示一条提交记录"}, {@"Git",@"Git"},
            @"compact commit history summary");
        add(@"git log --oneline --graph --all", {@"Show a graph of commits across all branches",@"查看所有分支的提交关系图"}, {@"Git",@"Git"},
            @"branch graph history commits");
        add(@"git branch", {@"List local branches",@"列出本地分支"}, {@"Git",@"Git"},
            @"list local branches");
        add(@"git branch -a", {@"List local and remote-tracking branches",@"列出本地和远程跟踪分支"}, {@"Git",@"Git"},
            @"list branches remote tracking");
        add(@"git diff --stat", {@"Summarize lines added and removed per file",@"汇总各文件的增删行数"}, {@"Git",@"Git"},
            @"diff summary changed files");
        add(@"git diff --staged", {@"Review changes staged for the next commit",@"查看即将提交的改动"}, {@"Git",@"Git"},
            @"compare index cached staged changes");
        add(@"git status --short", {@"Show a compact working tree summary",@"简洁显示工作区状态"}, {@"Git",@"Git"},
            @"compact working tree changes");
        add(@"git show --stat", {@"Show the latest commit and its file statistics",@"查看最新提交及文件变动统计"}, {@"Git",@"Git"},
            @"latest commit summary");
        add(@"git remote", {@"List remote repository names",@"列出远程仓库名称"}, {@"Git",@"Git"},
            @"list repository remotes");
        add(@"git tag --list", {@"List version tags",@"列出版本标签"}, {@"Git",@"Git"},
            @"tags releases versions");
        add(@"git stash list", {@"List stashed changes",@"查看暂存的工作进度"}, {@"Git",@"Git"},
            @"saved changes stashes");
        add(@"git worktree list", {@"List linked working trees",@"列出关联工作树"}, {@"Git",@"Git"},
            @"working directories paths");
        add(@"git rev-parse --show-toplevel", {@"Show the repository root folder",@"显示仓库根目录"}, {@"Git",@"Git"},
            @"repository root directory path");

        add(@"ls -lt", {@"List files with the most recently modified first",@"按修改时间倒序列出文件"}, {@"Files",@"文件"},
            @"list files time modified newest");
        add(@"ls -lah", {@"Show hidden files, permissions and readable sizes",@"显示隐藏文件、权限和易读大小"}, {@"Files",@"文件"},
            @"list hidden files size permissions");
        add(@"ls -l", {@"Show file details, sizes and permissions",@"详细列出文件、大小和权限"}, {@"Files",@"文件"},
            @"list files long permissions");
        add(@"ls -a", {@"Include hidden files and folders",@"显示隐藏文件和目录"}, {@"Files",@"文件"},
            @"list all hidden files directories");
        add(@"tree -L 2", {@"Show two levels of the folder tree",@"展示两层目录结构"}, {@"Files",@"文件"},
            @"directory tree depth folders");
        add(@"less ", {@"Read a long file one page at a time",@"分页阅读较长的文件"}, {@"Files",@"文件"},
            @"pager read text view 大文件 翻页", @"less notes.txt",
            {@"Enter a filename. Press Space for the next page and q to quit.",@"填入文件名，打开后按空格翻页，按 q 退出。"});
        add(@"head -n 20 ", {@"Show the first 20 lines of a file",@"查看文件开头的 20 行"}, {@"Files",@"文件"},
            @"first lines preview 查看前几行", @"head -n 20 notes.txt",
            {@"Enter a filename. Increase 20 to see more lines.",@"填入文件名，想看更多行可以把 20 改大。"});
        add(@"tail -n 50 ", {@"Show the last 50 lines of a file",@"查看文件末尾的 50 行"}, {@"Files",@"文件"},
            @"last lines log 看日志 查看日志 最后几行", @"tail -n 50 app.log",
            {@"Replace app.log with the path to your log file. Change 50 to the number of lines you want.",@"把 app.log 换成日志文件路径，数字 50 可以改成你需要的行数。"});
        add(@"tail -f ", {@"Follow a log file as it grows",@"持续显示日志文件的新内容"}, {@"Files",@"文件"},
            @"follow live log 实时日志 实时查看日志 追踪日志", @"tail -f app.log",
            {@"Enter the log filename. Press Control+C to stop watching.",@"填入日志文件名，按 Control+C 停止跟踪。"});
        add(@"wc -l ", {@"Count lines in a file",@"统计文件行数"}, {@"Files",@"文件"},
            @"count lines 多少行", @"wc -l notes.txt",
            {@"Enter a filename. The count excludes a final line that has no newline at the end.",@"填入文件名，最后一行如果没有换行符就不会计入。"});
        add(@"file ", {@"Identify a file’s type and encoding",@"识别文件格式和编码"}, {@"Files",@"文件"},
            @"type format encoding 什么类型", @"file picture.png",
            {@"Enter the filename. This also works for files without extensions.",@"换成要检查的文件名，即使文件没有后缀也可以试试。"});
        add(@"stat ", {@"Show file size, permissions and timestamps",@"查看文件大小、权限和时间戳"}, {@"Files",@"文件"},
            @"metadata permissions timestamps 文件信息", @"stat notes.txt",
            {@"Enter a file or folder name. The output looks slightly different on macOS and Linux.",@"填入文件名或目录名，macOS 和 Linux 的输出格式略有不同。"});
        add(@"readlink ", {@"Show where a symbolic link points",@"查看符号链接指向的路径"}, {@"Files",@"文件"},
            @"symlink target path 软链接", @"readlink current",
            {@"Replace current with the name of a link. A regular file has no link target to show.",@"把 current 换成链接名，普通文件不会显示目标路径。"});
        add(@"tar -tf ", {@"List a tar archive without extracting it",@"列出归档内容，无需解压"}, {@"Files",@"文件"},
            @"list archive contents 查看压缩包", @"tar -tf photos.tar",
            {@"Enter the name of a tar archive. The paths shown are relative to the archive.",@"填入已有的 tar 归档文件名，列表中的路径是包内路径。"});
        add(@"unzip -l ", {@"List the contents of a ZIP archive",@"查看 ZIP 压缩包内的文件"}, {@"Files",@"文件"},
            @"list archive compressed files", @"unzip -l photos.zip",
            {@"Replace photos.zip with your archive name. Keep -l to list the files without extracting them.",@"把 photos.zip 换成压缩包名，保留 -l 可以只看清单。"});

        add(@"rg --files", {@"List searchable files in the project",@"列出可搜索的项目文件"}, {@"Search",@"查找"},
            @"ripgrep list files project");
        add(@"rg -i ", {@"Search text without matching case",@"搜索文本并忽略大小写"}, {@"Search",@"查找"},
            @"ripgrep case insensitive text search", @"rg -i error .",
            {@"Enter a search term and a folder. The example finds both error and ERROR.",@"填入关键词和搜索目录，示例会同时匹配 error 和 ERROR。"});
        add(@"rg -F ", {@"Search for literal text instead of a regular expression",@"按原文搜索，忽略正则语法"}, {@"Search",@"查找"},
            @"ripgrep literal fixed string search", @"rg -F 'a.b' .",
            {@"Enter the exact text followed by a folder. In the example, each dot matches only a literal dot.",@"先填要找的原文，再填目录，示例中的点号只代表字符本身。"});
        add(@"grep -in ", {@"Ignore case and show matching line numbers",@"忽略大小写查找并显示行号"}, {@"Search",@"查找"},
            @"case insensitive text search lines", @"grep -in warning app.log",
            {@"Enter a search term followed by a filename. Each result starts with its line number.",@"先填关键词，再填文件名，结果开头的数字是对应行号。"});
        add(@"find . -type f", {@"List regular files in this folder and its subfolders",@"列出当前目录树中的普通文件"}, {@"Search",@"查找"},
            @"list regular files recursive");
        add(@"find . -type d", {@"List folders under the current path",@"列出当前目录树中的文件夹"}, {@"Search",@"查找"},
            @"list directories recursive folders");
        add(@"find . -type l", {@"Find symbolic links under the current path",@"查找当前目录树中的符号链接"}, {@"Search",@"查找"},
            @"symbolic links symlink recursive");

        add(@"cd -", {@"Return to your previous folder",@"返回上次所在目录"}, {@"Shell",@"Shell"},
            @"previous directory back");
        add(@"cd", {@"Go to your home folder",@"返回用户主目录"}, {@"Shell",@"Shell"},
            @"home directory");
        add(@"which ", {@"Locate an executable",@"查找可执行文件路径"}, {@"Shell",@"Shell"},
            @"command executable path lookup 命令在哪", @"which git",
            {@"Enter a command name. If there is no result, check whether the program is installed.",@"填入命令名，找不到时请检查是否已经安装。"});
        add(@"type ", {@"Check whether a command is built in, an alias or a program",@"判断命令是内建命令、别名还是程序"}, {@"Shell",@"Shell"},
            @"builtin alias command lookup", @"type cd",
            {@"Enter just the command name, such as cd. Leave out its arguments.",@"只填命令本身，比如 cd，后面无需跟文件夹名。"});
        add(@"man ", {@"Open a command’s manual page",@"打开命令手册"}, {@"Shell",@"Shell"},
            @"manual help documentation 命令帮助 用法", @"man ls",
            {@"Replace ls with the command you want to learn about. Press Space for the next page and q to quit.",@"把 ls 换成想了解的命令，按空格翻页，按 q 返回终端。"});
        add(@"whoami", {@"Show your username",@"查看当前用户名"}, {@"Shell",@"Shell"},
            @"current user name");
        add(@"id", {@"Show your user and group IDs",@"查看用户和组的标识"}, {@"Shell",@"Shell"},
            @"user groups uid gid");
        add(@"date", {@"Show the current date and time",@"显示当前日期和时间"}, {@"Shell",@"Shell"},
            @"clock local time");
        add(@"uname -a", {@"Show the OS, kernel and hardware architecture",@"查看系统、内核和硬件架构"}, {@"System",@"系统"},
            @"system kernel architecture");
        add(@"sw_vers", {@"Check the macOS version",@"查看 macOS 系统版本"}, {@"System",@"系统"},
            @"macos version build");
        add(@"uptime", {@"Show uptime and average system load",@"查看开机时长和平均负载"}, {@"System",@"系统"},
            @"load average running time");
        add(@"pmset -g batt", {@"Check Mac battery and power status",@"查看 Mac 电池和供电状态"}, {@"System",@"系统"},
            @"macos battery power charge");
        add(@"vm_stat", {@"Show virtual memory statistics on macOS",@"查看 macOS 虚拟内存统计"}, {@"System",@"系统"},
            @"ram memory statistics");
        add(@"free -h", {@"Check memory usage on Linux",@"查看 Linux 内存使用情况"}, {@"System",@"系统"},
            @"linux ram memory usage");

        add(@"ps -e -o pid,ppid,comm", {@"List process IDs, parent IDs and command names",@"列出进程编号、父进程和命令名"}, {@"Processes",@"进程"},
            @"list process parent command");
        add(@"top -l 1 -n 10", {@"Show a snapshot of ten processes on your Mac",@"查看 Mac 的前十个活跃进程"}, {@"Processes",@"进程"},
            @"macos cpu process snapshot");
        add(@"pgrep -l ", {@"Find processes and their IDs by name",@"按名称查询进程及其编号"}, {@"Processes",@"进程"},
            @"search process name pid 查进程", @"pgrep -l zsh",
            {@"Enter a program name. Each result starts with its process ID.",@"输入程序名，输出中每一行开头的数字是进程编号。"});
        add(@"lsof -p ", {@"List files opened by a process",@"按进程编号列出打开的文件"}, {@"Processes",@"进程"},
            @"pid open files", @"lsof -p 1234",
            {@"Replace 1234 with a process ID. Use pgrep -l to find it by name.",@"把 1234 换成实际的进程编号，可以先用 pgrep -l 查找。"});
        add(@"jobs -l", {@"List background jobs in the current shell",@"查看当前终端中的后台任务"}, {@"Processes",@"进程"},
            @"background shell jobs");
        add(@"df -i", {@"Check filesystem inode usage",@"查看文件系统的节点使用情况"}, {@"Disks",@"磁盘"},
            @"filesystem free inodes");
        add(@"du -sh ", {@"Check the disk space used by a file or folder",@"统计指定目录或文件的大小"}, {@"Disks",@"磁盘"},
            @"disk usage file folder size 文件夹多大", @"du -sh Documents",
            {@"Replace Documents with the path to the file or folder you want to measure.",@"把 Documents 换成你要统计的文件夹路径。"});
        add(@"diskutil list", {@"List Mac disks and partitions",@"列出 Mac 磁盘和分区"}, {@"Disks",@"磁盘"},
            @"macos disks partitions volumes");
        add(@"lsblk", {@"List Linux block devices and mount points",@"列出 Linux 块设备和挂载点"}, {@"Disks",@"磁盘"},
            @"linux drives block devices mounts");

        add(@"ifconfig", {@"Show network interfaces and IP addresses",@"查看网络接口和 IP 地址"}, {@"Network",@"网络"},
            @"interfaces network address");
        add(@"ip addr", {@"Show network interfaces and IP addresses on Linux",@"查看 Linux 网卡和 IP 地址"}, {@"Network",@"网络"},
            @"linux interfaces network address");
        add(@"netstat -rn", {@"Show the routing table with numeric addresses",@"以数字地址显示路由表"}, {@"Network",@"网络"},
            @"routing table gateway");
        add(@"ss -lnt", {@"List listening TCP ports on Linux",@"列出 Linux 正在监听的 TCP 端口"}, {@"Network",@"网络"},
            @"linux listen ports sockets");
        add(@"scutil --dns", {@"Check DNS settings on macOS",@"查看 macOS 域名解析配置"}, {@"Network",@"网络"},
            @"macos network resolver settings");
        add(@"ping -c 4 ", {@"Test whether a host responds and check latency",@"测试主机连通性和延迟"}, {@"Network",@"网络"},
            @"connectivity latency host 网络通不通", @"ping -c 4 127.0.0.1",
            {@"The example checks this computer. Replace the address to send four requests to another host.",@"示例测试本机，换成目标地址后会发送四次请求。"});
        add(@"curl -q -I ", {@"Request only the HTTP response headers",@"只请求网页的 HTTP 响应头"}, {@"Network",@"网络"},
            @"url headers http response 网站状态", @"curl -q -I https://example.com",
            {@"Enter a complete URL starting with https://. The first line usually shows the HTTP status code.",@"填入带 https:// 的完整网址，第一行通常会显示状态码。"});
        add(@"ssh -p ", {@"Connect to a server on a specific port",@"通过指定端口连接主机"}, {@"SSH",@"SSH"},
            @"remote custom port connect 端口登录", @"ssh -p 2222 alex@server.example",
            {@"Enter the port number, then a space, then your username and server address.",@"先填服务器端口号，再填用户名和地址，两项之间留一个空格。"});
        add(@"ssh -i ", {@"Sign in with an SSH identity file",@"使用指定的身份文件登录"}, {@"SSH",@"SSH"},
            @"remote identity key path 密钥登录", @"ssh -i ~/.ssh/id_ed25519 alex@server.example",
            {@"Enter the path to your private key, then the username and host. Never paste the key itself.",@"先填私钥文件的路径，再填用户名和地址，切勿粘贴密钥内容。"});
        add(@"ssh -J ", {@"Connect through a jump host",@"通过跳板机登录目标主机"}, {@"SSH",@"SSH"},
            @"jump host proxy bastion", @"ssh -J alex@jump.example alex@server.example",
            {@"Enter the jump host login first, then a space and the destination server login.",@"先写跳板机的登录信息，空一格再写目标服务器的登录信息。"});
        add(@"ssh -V", {@"Check the local OpenSSH client version",@"显示本机 OpenSSH 客户端版本"}, {@"SSH",@"SSH"},
            @"client version");
        add(@"sftp ", {@"Start an interactive file transfer session",@"打开交互式文件传输"}, {@"SSH",@"SSH"},
            @"remote transfer files 传文件", @"sftp alex@server.example",
            {@"Enter your login as user@host. Type bye to end the session.",@"按用户名@服务器地址填写，进入后输入 bye 可以退出。"});
        add(@"tmux list-windows", {@"List windows in the current tmux session",@"查看当前会话中的窗口"}, {@"tmux",@"tmux"},
            @"session windows");
        add(@"tmux list-panes -a", {@"List panes across all tmux sessions",@"列出所有会话的窗格"}, {@"tmux",@"tmux"},
            @"panes splits sessions");
        add(@"tmux list-keys", {@"Show tmux key bindings",@"查看 tmux 快捷键绑定"}, {@"tmux",@"tmux"},
            @"keyboard shortcuts bindings");
        add(@"tmux -V", {@"Check the tmux version",@"显示 tmux 版本"}, {@"tmux",@"tmux"},
            @"version");

        add(@"docker ps -a", {@"List all containers, including stopped ones",@"列出所有容器，包含已停止的容器"}, {@"Docker",@"Docker"},
            @"list all containers stopped");
        add(@"docker images", {@"List local images",@"列出本地镜像"}, {@"Docker",@"Docker"},
            @"list local images");
        add(@"docker logs --tail 100 ", {@"Read the last 100 lines of container logs",@"查看容器最近 100 行日志"}, {@"Docker",@"Docker"},
            @"container log recent lines 容器日志", @"docker logs --tail 100 web",
            {@"Replace web with a container name. Run docker ps to find the name.",@"把 web 换成容器名，可以先用 docker ps 查看名称。"});
        add(@"docker stats --no-stream", {@"Show a snapshot of container resource usage",@"查看容器资源使用快照"}, {@"Docker",@"Docker"},
            @"containers cpu memory usage");
        add(@"docker compose ps", {@"Check service status in a Compose project",@"查看 Compose 项目服务状态"}, {@"Docker",@"Docker"},
            @"project services containers");
        add(@"docker volume ls", {@"List Docker volumes",@"列出数据卷"}, {@"Docker",@"Docker"},
            @"list storage volumes");
        add(@"docker network ls", {@"List container networks",@"列出容器网络"}, {@"Docker",@"Docker"},
            @"list container networks");
        add(@"docker system df", {@"Check disk space used by images and containers",@"查看镜像和容器的磁盘占用"}, {@"Docker",@"Docker"},
            @"storage disk space usage");

        add(@"brew list", {@"List installed Homebrew packages",@"列出已安装的 Homebrew 软件包"}, {@"Packages",@"包管理"},
            @"list installed packages");
        add(@"brew list --versions", {@"Check installed package versions",@"查看已安装软件包的版本"}, {@"Packages",@"包管理"},
            @"homebrew installed package versions");
        add(@"brew leaves", {@"List formulae that no other installed formula needs",@"列出未被其他配方依赖的包"}, {@"Packages",@"包管理"},
            @"homebrew packages dependencies");
        add(@"npm list --depth 0", {@"Show direct project dependencies",@"查看项目的直接依赖"}, {@"Packages",@"包管理"},
            @"node packages dependencies");
        add(@"python3 -m pip list --disable-pip-version-check", {@"List packages in the current Python environment",@"列出当前 Python 环境的软件包"}, {@"Packages",@"包管理"},
            @"installed packages environment");
        add(@"dpkg -l", {@"List Debian packages and their status",@"列出 Debian 系软件包和状态"}, {@"Packages",@"包管理"},
            @"linux ubuntu installed packages");
        add(@"rpm -qa", {@"List installed RPM packages",@"列出已安装的 RPM 软件包"}, {@"Packages",@"包管理"},
            @"linux installed packages");
        add(@"cmake --list-presets", {@"List project configuration presets",@"列出项目中的配置预设"}, {@"Build",@"构建"},
            @"build project configuration");
        add(@"cmake --version", {@"Check the CMake version",@"检查 CMake 版本"}, {@"Build",@"构建"},
            @"build tools version");
        add(@"ninja -t targets", {@"List Ninja build targets",@"列出 Ninja 构建目标"}, {@"Build",@"构建"},
            @"build list targets");
        add(@"make --version", {@"Check the Make version",@"检查 Make 版本"}, {@"Build",@"构建"},
            @"build tools version");
        add(@"clang++ --version", {@"Check the C++ compiler version",@"查看 C++ 编译器版本"}, {@"Build",@"构建"},
            @"compiler llvm version");
        add(@"xcodebuild -version", {@"Check Xcode and build tool versions",@"查看 Xcode 和构建工具版本"}, {@"Build",@"构建"},
            @"macos toolchain version");
        add(@"python3 --version", {@"Check the Python interpreter version",@"查看 Python 解释器版本"}, {@"Build",@"构建"},
            @"interpreter runtime version");
        add(@"node --version", {@"Check the Node.js runtime version",@"查看 Node.js 运行时版本"}, {@"Build",@"构建"},
            @"javascript runtime version");
        add(@"go version", {@"Check the Go toolchain version",@"查看 Go 工具链版本"}, {@"Build",@"构建"},
            @"golang compiler toolchain");
        add(@"cargo --version", {@"Check the Cargo package manager version",@"查看 Rust 包管理器版本"}, {@"Build",@"构建"},
            @"rust package manager");
        catalog = rows.copy;
    });
    return catalog;
}

+ (NSArray<CubeCommand*>*)matches:(NSString*)query prefixOnly:(BOOL)prefix {
    NSArray<CubeCommand*>* all = [self catalog];
    auto direct = [NSMutableArray<CubeCommand*> array];
    if (prefix) {
        for (CubeCommand* item in all)
            if (item->_text.length > query.length && [item->_text hasPrefix:query])
                [direct addObject:item];
        return direct;
    }

    NSCharacterSet* space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString* needle = searchPhrase(query);
    if (!needle.length) return all;
    NSArray<NSString*>* words = [needle componentsSeparatedByCharactersInSet:space];
    NSString* whole = [NSString stringWithFormat:@" %@ ",needle];
    auto terms = [NSMutableArray<CubeCommand*> array];
    auto related = [NSMutableArray<CubeCommand*> array];
    for (CubeCommand* item in all) {
        if ([item->_text rangeOfString:needle options:NSCaseInsensitiveSearch | NSAnchoredSearch].location == 0) {
            if (item->_text.length == needle.length) [direct insertObject:item atIndex:0];
            else [direct addObject:item];
            continue;
        }
        // A named task outranks a substring, e.g. 搜索文件 versus 搜索文件内容.
        if (words.count == 1 && [item->_search containsString:whole]) {
            [terms addObject:item];
            continue;
        }
        bool matches = true;
        for (NSString* word in words) {
            if (word.length && ![item->_search containsString:word]) {
                matches = false;
                break;
            }
        }
        if (matches) [related addObject:item];
    }
    [direct addObjectsFromArray:terms];
    [direct addObjectsFromArray:related];
    return direct;
}
@end
