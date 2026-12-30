# 整窗性能测量

[实测报告](../../VISIBLE_PERFORMANCE.md) · [离线图表](../../measurement/visible/charts.html) · [汇总数据](../../measurement/visible/summary.json)

## 离线检查

从 Cube 源码根目录运行，仅需 Python 3.10+ 和标准库。原始文件是 gzip 压缩的 JSON。以下命令不会启动终端或发出网络请求。

```sh
d=measurement/visible
python3 -B bench/visible/test_measurements.py "$d/results"
python3 -B bench/visible/check.py "$d/results" "$d/before"
python3 -B bench/visible/diagnose.py "$d/results"
python3 -B bench/visible/summarize.py "$d/results" "$d/before" "$d/summary.json"
python3 -B bench/visible/chart.py "$d/results" "$d/charts.html"
```

- `check.py` 独立重算并核对窗口、主题、网格、客户端与服务端、时钟、逐帧证据及上报的分位数。INVALID 表示证据不完整或不符合协议，退出码 1。MISSING 表示存在没能独立提交或呈现的回显，退出码 2。MISS 表示性能未达标，单独出现时不产生非零退出码。
- 回显序号可以合并。即使所有字符都到达对端，也可能有序号未出现在任何帧中。图表与汇总同时列出未匹配数，只对有观测的输入计算分位数。`diagnose.py` 跟踪每个标记的首个提交、该帧 GPU 完成与该标记第一次有效呈现。第一次提交若被替换，最后一段也包含等待下一帧的时间。各段分位数不能相加。
- `results` 是当前版本和 Alacritty。`before` 是上一版本的纯色对照。通过 `summary.json` 中的 `runs` 可以追溯到每个原始文件的指标、观察窗口和程序摘要。两组分别统计，避免混合不同版本的延迟。

## 构建独立探针

使用 macOS 14+、支持 Metal 的内置 120 Hz 屏、Apple Clang、CMake、Ninja、Python 3.10+、pkg-config、libssh 0.11+ 和 tmux。默认源码目录不需要变更。运行时使用未占用的输出目录，脚本拒绝覆盖已有记录。测试过程中窗口居中且不接收鼠标和焦点。请让屏幕保持唤醒。每次仅启动一个测试窗口。

```sh
python3 -B bench/visible/build.py . build-visible/current
sh bench/visible/ssh/build.sh
"$PWD/build-visible/ssh/smoke" "$PWD/build-visible/ssh/loopback"
sh bench/visible/alac/build.sh
```

Cube 测试版由脚本复制源码后插桩构建。要生成上版对照，向临时副本应用随数据提供的反向差异。不要将补丁应用到工作目录。

```sh
mkdir -p build-visible/old-source
cp -R CMakeLists.txt app include src resources bench tests build-visible/old-source/
patch -d build-visible/old-source -p1 < measurement/visible/to-before.patch
python3 -B bench/visible/build.py build-visible/old-source build-visible/baseline
```

Alacritty 使用[本地已插桩探针](alac/README.md)。构建脚本核对当前机器的二进制摘要，源码压缩包不分发该 Rust 可执行文件。仅复测 Cube 可略过 Alacritty 构建，并在每条采集命令附加 `--modes solid glass photo`。SSH 的约束和依赖见[本机 TCP 说明](ssh/README.md)。

## 重新采集

示例用新目录，按相同负载复测。轮次顺序可与现场补测不同。正式数据的程序和运行时间顺序由原始记录中的 `begin`、`end`、`sha256` 及 Alacritty 的 `binary`、`placement` 标识。计时基准均为本机单调时钟。程序不访问外部服务器。

```sh
d=build-visible/replay
python3 -B bench/visible/run.py "$d/results" --tasks mixed ssh --rounds 2
python3 -B bench/visible/run.py "$d/results" --tasks ssh --offset 2 --rounds 2
python3 -B bench/visible/run.py "$d/results" --tasks ssh5 ssh-tmux throughput long
python3 -B bench/visible/run.py "$d/before" --cube baseline --modes solid --tasks mixed ssh --rounds 2
```

用上方离线检查命令复核新目录。若记录显示遮挡，先保留该记录到独立目录，再对同一组合执行 `--modes 模式 --tasks 任务 --offset 原轮次`。保留有效试验中的性能未达标、长帧和未匹配回显。

## 读取原始记录

- `visibility` 为窗口尺寸、内置屏几何和可见性事件。时间单位为纳秒，矩形使用 AppKit 点。检查系统指针层和窗口层时只读取几何、层次与可见性元数据。
- `trace` 中，Cube 记录 `key,编号,时间`、`submit,帧,编号,时间,CPU时间`、`gpu,帧,时长,完成时间`、`present,帧,呈现时间` 和主题探针。Alacritty 记录 `key|frame|after,时间,编号`。零呈现时间不能当作看到回显。呈现回调与 GPU 完成回调可异步写入，按帧号与时间重新匹配。
- `pty` 保存每个字符的接收时间、负载起止及数据量。忙时在下方 31 行流式写入，每三次写完整的 1,024 条 96 字节日志。按总字节数限速。第一行显示独立编号。持续滚动时则使用全屏首行行号计数。
- `usage` 每行记录 `ns,phys,rss,lifetime_max,cpu_ns,energy_nj,instructions,cycles`，内存单位为字节。进程 CPU 和能量只用同一阶段内的差值，不包含子进程、WindowServer 或整机 GPU 能耗。

`measurement/visible/scheduling/clock_runner` 是针对当时源码的历史实验，覆盖同步、提前取缓冲、显示时钟配合预取和仅显示时钟四种调度。当前版本已经更改帧调度逻辑，无法直接用该脚本复测。历史实验的结果不进入正式版本统计。

`measurement/visible/manifest.json` 给出逐文件摘要、编译后测试程序和服务器封装的摘要、撤出的早期负载及遮挡记录。分发的纯数据包可以离线核验和重绘图表，重新构建 Cube 或测量调度需要完整源码。
