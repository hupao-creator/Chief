# Agent Thread 标题扫光原生预览

在 macOS 26 或更新版本上，使用项目的 Xcode Swift 工具链从仓库根目录运行：

```sh
python3 demos/agent-title-sweep/build.py --open
```

生成的 `.build/agent-title-sweep/AgentTitleSweepDemo.app` 可在 Finder 中双击打开。左侧展示常规标题，右侧展示在徽章前省略的长标题。悬停标题可查看全文。切换「深色」可对照两种外观。关闭「运行中」可查看原始字色和玻璃表面，重新打开后两张卡一同开始下一轮。

每轮 8 秒。弧光取卡片所属 Harness 在当前外观下的主题色。本例使用 [Codex 主题色](../../app/macos/Sources/Plugins/Harnesses/Codex/CodexLogo.swift)，浅色外观为靛蓝，深色外观为浅靛蓝。高光从左上圆弧进入顶边，在前约 2 秒逐渐显亮。靠近徽章时开始收光，沿右上圆角留下逐渐变淡的余光。左侧只露出一小段弧光，右侧的余光延伸到距顶边约 84 pt 处。光带稍后水平穿过标题，在扫到的笔画和可见省略号内显出细密微孔，再逐列点亮徽章外圈较疏的微孔。同一列的圆点同时接光，中央的 emoji 保持清晰。行进 6.4 秒后停驻 1.6 秒。光带离开后，字形与徽章回到原貌。两轮之间和空闲时均无点阵。

两张卡使用 320 × 196 pt 的[生产卡片与标题布局](../../app/macos/Sources/Shared/PluginUI/Cards/HarnessThreadCard.swift)、[Overview 玻璃表面](../../app/macos/Sources/Shared/PluginUI/Cards/ThreadCardMaterials.swift)与[原生徽章](../../app/macos/Sources/Shared/PluginUI/Cards/ThreadCardBrand.swift)。每张卡的边光沿轮廓移动，内容反光保持水平，两者共用 Core Animation 的起始时刻、缓动和周期。字形蒙版按生产标题的字体、单行宽度和尾部省略方式生成。动效仅挂载于此独立 demo，数据来自内存 fixture。

用 `python3 demos/agent-title-sweep/build.py --capture` 生成同目录下的 `preview.mp4`。录制需要可用的 macOS 图形会话，在窗口后方放置非激活面板，仅保留 2 pt 与屏幕相交，通过 ScreenCaptureKit 只捕获 demo 的窗口内容。深色和浅色各从头展示一轮，最后关闭「运行中」展示静止状态。已有本工作树的原生模块时可加 `--skip-build`。生产行为见 [Overview 说明](../../app/macos/Sources/Host/Overview/README.md)。
