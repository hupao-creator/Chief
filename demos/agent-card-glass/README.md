# Agent Thread 卡片材质

在仓库根目录运行以下命令，构建并打开独立的 macOS 预览。需要 Apple Silicon、macOS 26 或更高版本，以及项目的 Xcode 工具链。

```sh
python3 demos/agent-card-glass/build.py --open
```

下次可直接在 Finder 打开 `.build/agent-card-glass/AgentCardGlass.app`，或运行：

```sh
open .build/agent-card-glass/AgentCardGlass.app
```

预览按 320 × 196 pt 原尺寸展示运行中的 Codex 卡片。标题、模型、用量与摘要使用截图中的示例数据。44 pt 的 🎛️ 徽章由产品组件绘制，沿用 Clear 玻璃的原生边缘、emoji 取色和运行态微孔扫光。拉伸窗口只会增加预览周围的空间。

- **玻璃**在 Regular 与 Clear 之间切换。切到「色带」背景，可观察卡片内外同一条斜线的清晰度。
- **染色**打开系统选色器。首次从零强度选色时，预览以 35% 显示该颜色。强度可调到 100%，拉回 0% 即移除整卡染色。
- **圆角**在 0–48 pt 之间调整。卡片表面、内容裁剪和右上卡边的运行态反光共用同一个半径。
- **外观**可选系统、浅色或深色。系统开启「降低透明度」时，预览遵循产品的不透明底色。
- **恢复默认值**把整卡还原为产品使用的 Regular、无染色和 22 pt 圆角，并回到模拟截图的石墨背景和深色外观。所有控件只影响当前预览窗口。

卡片与[徽章尺寸 demo](../running-emoji-badge/README.md)共用同一个[卡片挂载视图](../running-emoji-badge/DemoAgentCard.swift)，由 [HarnessThreadCard](../../app/macos/Sources/Shared/PluginUI/Cards/HarnessThreadCard.swift) 渲染。整卡与徽章的材质约定见 [Overview 手册](../../app/macos/Sources/Host/Overview/README.md)。
