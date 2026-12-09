# Agent Thread 标题扫光原生预览

在仓库根目录运行以下命令。需要 macOS 26 或更新版本及项目的 Xcode Swift 工具链。

```sh
python3 demos/agent-title-sweep/build.py --open
```

生成的 `.build/agent-title-sweep/AgentTitleSweepDemo.app` 可在 Finder 中双击打开。窗口左侧是常规标题，右侧是长标题。切换「运行中」可以查看扫光与静止状态，切换「深色」可以检查两种外观。悬停标题可查看全文。

两张 320 × 196 pt 卡片使用[原生徽章 demo 的卡片组件](../running-emoji-badge/DemoAgentCard.swift)，挂载生产卡片、玻璃、文本、运行态徽章与卡边。标题扫光只在这个 demo 中挂载。叠层用相同宽度与字体生成单行字形蒙版，覆盖标题及可见的尾部截断号。标题反光和生产[徽章](../../app/macos/Sources/Shared/PluginUI/Cards/RunningThreadBadge.swift)、[卡边](../../app/macos/Sources/Shared/PluginUI/Cards/RunningThreadEdge.swift)按同一墙钟相位运行。斜向波前每轮扫过 2.25 秒，间隔 0.55 秒，在卡边可受光的区域与生产轨迹衔接。

`--capture` 在隔离窗口录制深色运行、浅色运行和空闲三段，将 `preview.mp4` 写入同一产物目录。构建只需要 Codex 卡片相关 Swift 模块。演示使用内存 fixture，无需启动 Chief 或连接 Runtime。录像覆盖此独立窗口，生产卡片契约见 [Overview 说明](../../app/macos/Sources/Host/Overview/README.md)。
