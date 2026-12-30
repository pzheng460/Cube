# Cube 与 Alacritty 的同机复测

[交互图表](charts.html) · [完整结果](RESULTS.md) · [补充试验](diagnostics.md) · [结构化汇总](results.json)

## 环境和测量口径

- 测试机为 MacBook Pro，Apple M1 Pro，macOS 26.1，arm64，内屏最高 120 Hz，系统保持原有动态刷新和电源设置。Cube 用 Apple Clang 17，Alacritty 0.17.0 用 Rust 1.95.0，锁定依赖。两边采用 Release，Menlo 14 pt，108×32 格，10,000 行历史，关闭 tmux 状态栏。没有锁定 CPU 频率或隔离系统后台负载。
- 选用 Cube 的 `--low-latency`，Alacritty 除字体、网格、滚动历史与隔离测试配置外使用原刷新策略。两款都通过专用测试构建在独立的原生窗口上绘制完整网格。为减少对桌面工作的影响，在主屏右下角露出约 78×87 pt，窗口不激活、忽略鼠标、允许跨空间显示。两边共用 `edge/place.m`，记录测试窗口的可见性通知。窗口尺寸分别为 942×664 和 888×584 pt，均为 2×。像素数、可见区域和焦点会影响系统合成和功耗。不能直接外推整窗和外接屏幕的表现。
- 正式程序不含上述测试代码。两边使用各自的 PTY、解析、屏幕和渲染路径，输入通过各自的事件循环将字符交给应用内部发送入口。每次输入间隔约 45–75 ms，子进程收到字符后输出六位序号。只在对应序号进入网格并提交的情况下记录延迟。合并样本只计算匹配的序号，完整率独立检查。只要有一个序号丢失，对应场景即不能通过完整性验收。
- `key` 为应用内部发送时间，`enqueued` 为 Cube 任务入队时间，`arrivals` 为子进程实际读取时间，`frame` 与 `after` 分别为调用 Metal 提交或 OpenGL 交换之前与返回之后。Cube 的 `present` 取自 [MTLDrawable.presentedTime](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime)。它是系统报告的呈现时刻，零值另列为 dropped 回调。Alacritty 的 OpenGL 测试没有取得等价时间。两边都没有测到物理键盘和屏幕发光之间的总延迟。
- 同一次输入出现多次相同画面仅匹配首次有效呈现。呈现事件和提交事件独立计数。连续滚动时根据第一行六位计数值变化计算有效帧，重复画面与重复呈现时间均不增加帧数。稳态窗口与上次相同，统一舍弃开始 250 ms 与结束 100 ms。另保留整个区间数据，不按快慢剔除帧。滚动先固定 24 MiB/s 写入 144 MiB，再不限速写入 300 MiB。
- 120 Hz 的稳态验收线为每次启动两种滚动各 119–121 次实际更新/秒，且呈现帧间隔 P95 ≤ 9.1 ms。另列超过 12.5 和 16.8 ms 的次数。空闲、边滚动边输入分别要求全部回显独立呈现，各次启动及合并后的 P95 都严格小于 12 ms。另做两次固定速率 30 秒及不限速 1500 MiB 的延长检查。短测和长测独立报告。两次长测都要通过才算稳定。
- 直接吞吐与资源测试不启动键盘注入和逐帧记录。前者用末尾正确光标应答作为处理终点。每种输入每次启动预热 3 MiB，再各发四次 24 MiB。短查询每次启动 240 次。资源测试每款两次启动，先空闲 2 秒、按 24 MiB/s 滚动 6 秒、再空闲 2 秒。按 PID 对物理占用、CPU 时间和进程 CPU 能量约每 50 ms 取样，整机 CPU/GPU 能量约每 150 ms 采样，统计稳态区间。此负载不含连续敲键时短时重复绘制的额外耗电。见[历史归档](Cube-cadence.zip)中的 `cadence/power/README.md`。
- SSH 使用系统 OpenSSH 10.0p2、隔离的 libssh 0.11.1 服务端和临时密钥。通过 Unix 套接字传递加密流，无外部主机、用户 SSH 配置或凭据。tmux 3.6a 启用单独的服务端。延迟组在每个方向各增加至少 20 ms，没有模拟丢包或限速。为两款固定相同的服务端 PTY 实现。带 tmux 的日志通过窗格应答计时，短消息通过 DCS 透传核对外层应答。详见[历史归档](Cube-cadence.zip)中的 `cadence/transport/README.md`。

## 验收与比较

- 普通 SSH 每款启动八次，分四批按 CAAC、ACCA、CACA、ACAC 交错运行。C 为 Cube，A 为 Alacritty。其余输入场景每款两次。每次启动发送 80 个字符，使用相同的固定间隔序列。比较主指标为发送至提交的中位数及 P95，要求两项均低于对手且双方序号完整。接收至提交包含回程，按同一序号的两次时间戳求差。未关闭系统 SSH 的按键时序保护。
- 同时刻若有多个不同序号，不能确认具体显示内容，必须对每个序号另找无歧义的独立呈现。时间为零的回调与缺失的回显序号分别统计。低延迟模式在输入时暂时关闭显示同步，有可能出现撕裂。同一输入重复绘制产生的回调不能折算成额外屏幕刷新。
- 正式程序没有计时插桩。测试版将字符交给应用的输入发送函数，窗口不接管用户键盘。测量没有覆盖焦点窗口的系统按键分发、液晶像素响应、跨公网抖动或丢包。CPU 和功率样本对应不带键盘输入的持续滚动，不能用于估算连续敲键时的额外 GPU 能耗。
- 使用的两个 Rust 包分别为 [alacritty 0.17.0](https://crates.io/crates/alacritty/0.17.0) 和 [alacritty_terminal 0.26.0](https://crates.io/crates/alacritty_terminal/0.26.0)。已按包摘要及 Cargo.lock 校验源代码。显示时钟和 PTY 唤醒的实现对照详见补充试验。

## 重算和复现

解压后在数据包的 cadence 目录执行。Python 3.10+，仅使用标准库。

```sh
python3 results.py
python3 test_verify.py
python3 charts.py
python3 diagnostics.py
python3 verify_frames.py render echo-busy echo-ssh echo-ssh-reverse echo-ssh-alternate echo-ssh-alternate-reverse echo-ssh-tmux echo-ssh-40ms echo-ssh-tmux-40ms
python3 verify_frames.py --full --json render
```

`results.py` 生成报告，即使性能目标未达也会保留数据。检查器以非零状态标记缺失或刷新率未达。文件名中的数字是该应用在批次中的启动次序。分位数取最近秩，偶数样本的中位数为中间两值的平均数。

重新采集需在未放置旧数据的 Cube 源码副本内进行。使用 macOS 14+、Metal、Apple Clang、Ninja、CMake、Rust、Cargo、Python 3、tmux、libssh 0.11+ 与 pkg-config。若通过源码包取得数据，先解压 measurement/Cube-cadence.zip 到单独目录查看记录。下面命令使用该 zip 文件在本机的实际路径。首次构建访问 crates.io。运行时屏幕需解锁。脚本依次打开多个小部分可见的测试窗口，采样期间 caffeinate 临时阻止显示器睡眠，不改变系统设置。

```sh
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build --parallel
unzip /path/to/Cube-cadence.zip 'cadence/*' -d build \
  -x '*/charts.html' '*/diagnostics.md' '*.json' '*.log' '*.csv' '*.sha256' '*/diagnostics/*' '*/RESULTS.md' '*/transport/*/alacritty.toml'
cd build/cadence
sh run.sh
```


## 补充数据

随包的 `diagnostics/` 下，`sync-test` 是 DEC 2026 的终端回显检查，`occlusion` 和 `orderout` 验证遮挡与移出显示列表后恢复 SSH 末帧，`stress` 增加 GPU 起止时间与帧序号。另用常规计时版本进行相同长度的两款终端测试，数据在 `extended`。遮挡实验按 AppKit 报告的真实可见区间检查提交。移出显示列表的实验还要求恢复窗口前没有末帧呈现。`clock-*` 用相同的 Metal 渲染器测试定时重绘方案。`timed` 记录 120 Hz 下直接指定 Metal 呈现时间的另一种实验方案。若桌面空闲，另附两款非激活整窗数据 `full`。主对照始终使用相同窗口策略。

开发阶段记录也独立保留。`old-*` 为上一版单次本机检查，`hi-*`、`cache-*` 和 `guard-*` 分别检查输入期间的加速刷新、缓冲预取及短时间合并。数字后缀单位为毫秒。`repl-*`、`wait-*` 和 `test-*` 是重复实验及预发布检查。`ab-*`、`limit-*` 和 `whole-test` 测试定时器精度、缓冲个数、事务、队列深度与整窗显示。早期对照在发现 DEC 2026 空转后中止，记录与当时的失败测试在 `before-sync`。未将这些短样本计入正式结果。

从源码包中的交付版应用 `diagnostics/original.patch` 或 `diagnostics/before-sync.patch` 可以分别还原上一版或修复空转前的代码。SHA-256 清单标识本轮运行的测试程序和正式应用。构建路径及签名会影响本地重建的摘要。
