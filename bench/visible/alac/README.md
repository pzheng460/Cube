# Alacritty 可见窗口探针

在 Cube 根目录执行 `sh bench/visible/alac/build.sh`。脚本只使用本地文件，从 `build/cadence/edge/target/release/alacritty` 复制已插桩的 arm64 macOS 探针，并校验 SHA-256。所有产物在 `build-visible/alac/`。构建本身不会运行终端。需要该探针原件，单独的上游 Alacritty 可执行文件不含测量逻辑。

所用探针与 `build/refresh/edge/target/release/alacritty` 的内容一致。版本为 Alacritty 0.17.0、alacritty_terminal 0.26.0。原有 Rust 采样修改见 `build/cadence/alac-probe/alacritty-0.17.0-probe.patch`，非激活窗口设置见 `build/cadence/edge/stage.py`。本轮没有联网、重编 Rust、修改原件或系统安装。可核对 `build-visible/alac/hashes.txt` 中的启动脚本、放置模块、探针本体和配置摘要。

## 运行接口

上级驱动 `bench/visible/run.py` 提供私有工作目录、子进程、超时和记录路径。调用格式为

```sh
CUBE_PROBE_FILE=/absolute/output.csv \
  "$PWD/build-visible/alac/alacritty" \
  --config-file "$PWD/bench/visible/alac/solid.toml" -e /absolute/child [args...]
```

`glass.toml` 启用 Alacritty 原生背景模糊，背景不透明度 0.70。winit 0.30.13 在 macOS 使用固定半径 80。Cube 玻璃模式使用系统视觉效果材质。两边的背景不透明度对齐，但不同模糊实现和实际像素面积仍会影响结果。两组配置固定 Menlo 14 pt、108 × 32、每边 12 pt 留白和 10,000 行历史。以子进程报告的网格和实际记录的窗口尺寸为准。

启动脚本设置私有 HOME 与配置目录，再以相同 PID 运行副本。仅该实验进程加载 placement.dylib，初始化后清除加载变量，再由 PTY 启动工作负载。原探针以 Accessory 模式打开居中窗口，忽略鼠标，使用 FULL_GRID。附加模块只查找该进程自身的 WinitWindow，随后调用与 Cube 共用的 place.m，在内置屏上居中并设为 NSStatusWindowLevel。它不修改 OpenGL、交换缓冲、调度逻辑或键事件。

## 证据与边界

- CSV 每行是 `key|frame|after,纳秒,编号`。使用 CLOCK_UPTIME_RAW。首行前六格出现 900000 后触发 80 个进程内事件，编号 1 到 80。key 记录进入文本分发的时刻，frame 和 after 分别记录 OpenGL 交换前后。二者都不是面板呈现时间。
- stderr 中以 `VISIBLE ` 开头的 JSON 行记录定位、约 150 ms 后的稳定检查、每秒一次采样、遮挡状态变化和关闭。ts_ns 使用相同时间基准。frame 与 screen 采用 AppKit 点坐标，scale 为屏幕倍率。
- uncovered 要求窗口可见、在屏内，且 WindowServer 顺序中没有覆盖其边界的非透明窗口。仅精确属于系统指针层且宽高均不超过 64 点的小矩形计入 pointers 并单独排除。此检查仅读取窗口元数据，不截取桌面内容。
- 初始放置与退出也保留记录。核对测量期前最近的稳定采样及测量期内所有采样和遮挡事件。验证 builtin、contained、visible、uncovered 为 1，key、active、mouse、overlaps 为 0。定时采样可能漏掉短暂重叠，边界矩形也可能高估形状不规则窗口的实际遮挡。

本次 Alacritty 纯色长测中，层级 25 的整屏窗口反复遮挡测试窗口。保留这些无效数据后，单独用同一探针和层级 26 的放置模块重测。其余组合保持层级 25。模块只调整窗口顺序，几何、可见性核验与 OpenGL 可执行文件均不变。复现这项补测时，在构建标准版后运行以下命令，使用空的输出目录。

```sh
sh bench/visible/alac/level26.sh
python3 -B bench/visible/run.py build-visible/retry --root build-visible/level26 --tasks long --modes alac-solid
```
