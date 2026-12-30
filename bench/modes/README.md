# Cube 三种调度模式的实测

在 Cube 根目录运行。采集需要 Apple Silicon Mac、可用的 120 Hz 内屏、Xcode 命令行工具、CMake、Ninja、Python 3、pkg-config、libssh 0.11 以上和系统 OpenSSH。普通用户需能读取 IOReport 并绑定本机回环端口。无需 sudo。

## 构建与采集

```sh
sh bench/visible/ssh/build.sh
python3 -B bench/modes/build.py . build-modes/current
caffeinate -d python3 -B bench/modes/run.py build-modes/results --rounds 2 --retries 2
```

使用新的构建和结果目录。`caffeinate -d` 在采集期间临时保持屏幕唤醒。采集会依次显示居中的置顶窗口，忽略鼠标、不激活应用。请保持内屏可见，避免遮挡、切换空间或同时运行高负载任务。脚本在源码副本中加入计时探针，使用纯色 Ink、Menlo 14 pt 和 108×32 网格。每次启动使用独立临时配置，不传递模式覆盖参数。

默认两轮交替运行 Auto、Performance、Efficiency 的 `mixed` 和 `ssh`，共 12 次启动。第 0 轮 Auto 省略 `performanceMode`，检查默认行为。若低电量策略使实际调度模式与目标不符，记录会保留并报错。仅检测到窗口遮挡时重试，默认一次，上述命令最多重试两次，可用 `--retries 0` 关闭。被遮挡样本保存在 `rejected/`，不进入汇总。延迟偏高或缺失回显不会触发重试。

## 离线检查与报告

```sh
python3 -B bench/modes/test_energy.py
python3 -B bench/visible/check.py build-modes/results
python3 -B bench/modes/report.py build-modes/results build-modes/report
```

最后两条命令只读取结果目录顶层的 `*.json.gz`。检查覆盖窗口可见性、网格、输入序号、Metal 回调与 SSH 协商。检查器以 `INVALID` 标记无效记录，以 `MISSING` 标记未匹配的回显，`MISS` 仅表示未达到性能目标。随附的最终样本存在 SSH 回显合并，运行检查器会报告 MISSING 并返回 2，仍可继续运行报告命令。报告额外核对实际调度模式和静止区间，生成 `summary.json` 和可离线打开的 `charts.html`。比较前检查 `same_binary`、`missing_runs`、各轮缺号及 `coverage_ok`。

## 指标口径

| 阶段 | 默认负载与资源统计窗口 |
| --- | --- |
| 静止 | 清屏稳定后等待 2.5 秒，再发送触发输入的标记 |
| 空闲输入、繁忙输入 | 各 40 键，后者叠加 24 MiB/s 彩色日志。各段从首键发送到末键被子进程读取 |
| 固定速率、饱和滚动 | 24 MiB/s 持续 5 秒，再不限速写入 300 MiB。吞吐量计至光标应答，帧率和资源统计去掉开头 250 ms 与末尾 100 ms |
| SSH | 系统 OpenSSH 通过 127.0.0.1 TCP 加密回显 80 键，使用临时密钥和默认按键时序。统计首键到末键读取，排除握手，未模拟公网延迟 |

输入从应用内部发送入口计时。`send` 到子进程读取，`submit` 到对应帧提交前，`display` 到首次匹配的 Metal 呈现，`after_rx` 单独衡量读取到呈现。未测物理键盘与屏幕发光。分位数合并匹配样本，缺号另列。有效帧按画面序号变化计数，FPS 与 MiB/s 取各轮中位数。

进程约每 50 ms 采样，CPU 占满一核为 100%，内存为平均物理占用。`process_w` 来自目标进程 CPU 累计能量差。IOReport 约每 125 ms 采样，`cpu_w`、`gpu_w` 和可用时的 `ane_w` 覆盖系统各域，包含其他任务。**进程功率与系统域功率不能相加，也无法代表整机插座功率。** 按单调时钟的实际重叠时长加权，边界按比例估算。缺失传感器记为 `null`。任一轮任一阶段的进程或 CPU、GPU 域覆盖率低于 90% 会标记，数据仍保留。
