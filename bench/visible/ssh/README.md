# 本机 TCP SSH 对照

从 Cube 根目录运行。需要 macOS、Xcode 命令行工具、pkg-config、libssh 0.11 以上和系统 `/usr/bin/ssh`。tmux 测试还需要在 Homebrew 默认目录或 `/usr/bin` 中安装 tmux。运行环境需允许绑定本机回环 TCP 端口。

```sh
sh bench/visible/ssh/build.sh
"$PWD/build-visible/ssh/smoke" "$PWD/build-visible/ssh/loopback"
```

无窗口检查在 108×32 的 PTY 中启动客户端，核对另一端的尺寸、TERM、带空格和单引号的参数、ANSI 文本以及外层终端的光标位置应答。tmux 模式用 DCS 透传光标查询，以免 tmux 代替外层终端作答。普通 SSH 测试的远端进程故意以 37 退出，tmux 返回客户端状态 0。检查涵盖默认时序及独立的 5 ms 对照，并确认其他值会被拒绝。

## 接入测量

在终端窗口的 `-e` 后直接传入以下参数。使用绝对可执行文件和输出路径，程序的工作目录及 HOME 为每次启动新建的临时目录。可选的 trace 必须是尚不存在的文件。

```text
build-visible/ssh/loopback [--tmux] [--trace /absolute/trace.log] [--interval-ms 5] -- /absolute/program [args...]
```

- 每次调用生成新的 Ed25519 主机密钥与客户身份，监听 `127.0.0.1` 随机端口，只接受一次连接。OpenSSH 强制核对该临时端口的指定主机密钥，禁用代理身份，跳过用户和系统 SSH 配置。libssh 只接受对应私钥签名和单个会话。对端没有指定命令的接口，实际运行的程序由本机调用者通过 argv 指定。
- 客户端为系统 OpenSSH，使用 `-tt` 和交互式 shell 请求。服务端使用 libssh、独立 PTY 和通知管道。tmux 使用本次专用套接字和配置，关闭状态栏。正常结束时清理临时目录。trace 记录协商的密钥交换算法、双向加密算法、窗口尺寸、是否使用 tmux、时序选项和退出码。
- 默认路径不传递按键时序选项。仅补充实验允许 `--interval-ms 5`，它向本次回环客户端传递 `ObscureKeystrokeTiming=interval:5`，保留时序保护。该选项不会写入任何配置。可用 `/usr/bin/ssh -G -F /dev/null -tt test@127.0.0.1 | grep obscurekeystroketiming` 查看当前系统默认值。
- 这里包含真实 TCP、OpenSSH、SSH 加密和远端 PTY 处理，但两端使用同一台机器，没有跨网络传输、丢包或远程主机负载。测量窗口仅应统计负载开始之后的工作。两个终端应使用同一版本的封装程序和相同选项。
