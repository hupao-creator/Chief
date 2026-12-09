# Agent Thread 标题扫光原生预览

在 macOS 26 或更新版本上，使用项目的 Xcode Swift 工具链从仓库根目录运行：

```sh
python3 demos/agent-title-sweep/build.py --open
```

生成的 `.build/agent-title-sweep/AgentTitleSweepDemo.app` 可在 Finder 中双击打开。左侧展示常规标题，右侧展示在徽章前省略的长标题。悬停标题可查看全文。切换「深色」可对照两种外观。关闭「运行中」可查看原始字色和玻璃表面，重新打开后两张卡一同开始下一轮。

每轮 8 秒。弧光取卡片所属 Harness 在当前外观下的主题色。本例使用 [Codex 主题色](../../app/macos/Sources/Plugins/Harnesses/Codex/CodexLogo.swift)，浅色外观为靛蓝，深色外观为浅靛蓝。高光沿左侧切线进入左上圆弧，再连续转上顶边，在前约 2 秒逐渐显亮。靠近徽章时开始收光，沿右上圆角留下逐渐变淡的余光。左侧只露出一小段弧光，右侧的余光延伸到距顶边约 84 pt 处。标题与可见省略号以连续的字形反光从左向右响应。标题上方的三行微孔沿两侧圆角排布，在左上弧段渐显，经过徽章顶端后沿右上圆角延伸，再沿右侧渐隐。窄带两边的点纹较淡。光带经过时，这小段点纹才显现。徽章外圈的微孔按与边上光源的实际距离接光：弧光沿顶边靠近时先照到徽章上部，绕过右上角后，亮点移至靠右一侧，再沿右下方淡去。顶部与徽章共用以徽章圆心定位的方格，孔径 1.2 pt，横纵点距均为 5.25 pt。两处由同一束 Harness 色调的光照亮，深色外观呈浅色亮点，浅色外观呈深色点纹。中央的 emoji 保持清晰。每轮行进 6.4 秒后停驻 1.6 秒。停驻与空闲时，顶部和徽章均无点阵。

两张卡使用 320 × 196 pt 的[生产卡片与标题布局](../../app/macos/Sources/Shared/PluginUI/Cards/HarnessThreadCard.swift)、[Overview 玻璃表面](../../app/macos/Sources/Shared/PluginUI/Cards/ThreadCardMaterials.swift)与[原生徽章](../../app/macos/Sources/Shared/PluginUI/Cards/ThreadCardBrand.swift)。边光与微孔共用同一条轮廓轨迹和亮度曲线，微孔只接收近处的光。标题的水平光带与边光使用同一时钟。字形蒙版按生产标题的字体、单行宽度和尾部省略方式生成。动效仅挂载于此独立 demo，数据来自内存 fixture。

用 `python3 demos/agent-title-sweep/build.py --capture` 生成同目录下的 `preview.mp4`。录制需要可用的 macOS 图形会话，在窗口后方放置非激活面板，仅保留 2 pt 与屏幕相交，通过 ScreenCaptureKit 只捕获 demo 的窗口内容。深色和浅色各从头展示一轮，最后关闭「运行中」展示静止状态。已有本工作树的原生模块时可加 `--skip-build`。生产行为见 [Overview 说明](../../app/macos/Sources/Host/Overview/README.md)。
