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

打开时显示深色「海蓝色」Clear。点选右侧的 iPhone 配色，预览会同时切换玻璃、染色强度与对应外观，并保留背景和圆角。星号标记各组首选。选中后可继续微调强度，「恢复默认值」可回到产品材质。

| 外观 | 配色参考 | 机型 | Demo sRGB | 染色强度 |
| --- | --- | --- | --- | --- |
| 深色 | 海蓝色 ★ | iPhone 12 Pro | `#284656` | 34% |
| 深色 | 苍岭绿色 | iPhone 13 Pro | `#384C3E` | 32% |
| 深色 | 暗紫色 | iPhone 14 Pro | `#4C4058` | 28% |
| 浅色 | 星光色 ★ | iPhone 13 | `#F6EEE1` | 32% |
| 浅色 | 远峰蓝色 | iPhone 13 Pro | `#ACBFD4` | 24% |
| 浅色 | 粉色 | iPhone 15 | `#F2D9DF` | 28% |

名称和机型采用 [Apple 的机型与外观列表](https://support.apple.com/zh-cn/108044)。表中的 sRGB 是为这张 Clear 卡片选的近似色，百分比是传给系统玻璃的 tint 强度。

在 macOS 27.2.1 上逐项点选六个预设，分别检查石墨与色带背景。海蓝色在石墨上接近蓝灰，换上色带后仍能辨出卡边折弯的线条；深色亮斜线经过摘要时，次级字比标题更容易受背景影响。星光色在浅色石墨上呈暖白，标题、模型和摘要层次清楚；浅色三款中，远峰蓝色偏冷，粉色的暖调更明显。选中预设时，已调到 40 pt 的圆角与色带背景均保留。点击还原后，窗口显示 Regular、0% 强度、22 pt、深色石墨背景。

- **玻璃**在 Regular 与 Clear 之间切换。切到「色带」背景，可观察卡片内外同一条斜线的清晰度。
- **染色**打开系统选色器。首次从零强度选色时，预览以 35% 显示该颜色。强度可调到 100%，拉回 0% 即移除整卡染色。
- **圆角**在 0–48 pt 之间调整。卡片表面、内容裁剪和右上卡边的运行态反光共用同一个半径。
- **外观**可选系统、浅色或深色。系统开启「降低透明度」时，预览遵循产品的不透明底色。
- **恢复默认值**把整卡还原为产品使用的 Regular、无染色和 22 pt 圆角，并回到模拟截图的石墨背景和深色外观。所有控件只影响当前预览窗口。

卡片与[徽章尺寸 demo](../running-emoji-badge/README.md)共用同一个[卡片挂载视图](../running-emoji-badge/DemoAgentCard.swift)，由 [HarnessThreadCard](../../app/macos/Sources/Shared/PluginUI/Cards/HarnessThreadCard.swift) 渲染。整卡与徽章的材质约定见 [Overview 手册](../../app/macos/Sources/Host/Overview/README.md)。
