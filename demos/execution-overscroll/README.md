# Execution 页边标题预览

这是一个独立的 macOS App。五条内存示例按同一笔门店收据的处理时间排列，打开时位于第三条。中间三条是可滚动的完整回复，首尾两条是短回复。窗口可以调整大小。

从页边拉出的标题使用 Chief 的[原生 Liquid Glass 材质](../../app/macos/Sources/Shared/PluginUI/Cards/ThreadCardMaterials.swift)，与阅读面板同宽，上下两端完全展开时均高 109.2 pt。标题覆盖正文和顶部关闭按钮，圆环填满时显示勾选并请求一次系统触觉反馈。开启 macOS「降低透明度」时，标题使用不透明底色。

## 体验

1. 在正文上用触控板双指滚动。滚到顶部或底部，抬手后重新朝同一边缘快速拉动；要轻拉，可先让页面停稳 250 毫秒。顶部拉出上一条的 emoji 和标题，底部拉出下一条。
2. 继续拖动，直到目标标题停稳并出现「松手打开」。此时抬手会进入目标 execution 的标题。提前松手、反向拖到「松手打开」消失或取消手势，标题都会收回。
3. 短回复打开后，可朝有相邻 execution 的方向快拉，也可以停稳后轻拉。第一条的顶部和最后一条的底部保留系统边缘表现。目录的点按和键盘导航仍由原生详情处理。

方向指文档边缘，手指移动方向随 macOS 自然滚动设置而定。到边的原手势和惯性都交给原生容器。停稳前在边缘重新起手，前 160 毫秒内至少三次以纵向向外为主的增量合计达到 36 点，才会拉出预览。确认前不显示卡片，确认后的进度包含本次已测得的距离。同一次接触按起始移动锁定纵向或横向。纵向拖动中夹杂的横向小步保留已有进度，纯横向手势交给正文。AppKit 报告的向外滚动增量累计到 144 点时，页边标题完全展开并出现松手提示。轻微回摆仍可松手切换，主动拖回到 112 点或以下会撤销提示。手势之间分别计数，惯性和回弹不参与累计。无手势阶段的传统滚轮可以滚动阅读正文。

## 构建与窗口回放

在仓库根目录运行以下命令，需要本项目的 macOS / Xcode 工具链。

```sh
python3 demos/execution-overscroll/build.py --replay
```

已有当前 worktree 的 Debug 生产对象时可以加 `--skip-build`。省略 `--replay` 只构建 app。回放取得共享资源锁后创建后台窗口，向该窗口投递带阶段的 AppKit 滚动事件。结果、各场景的滚动位置和单窗口截图输出到构建脚本打印的独立 `replay-*` 目录。脚本结束时验证签名，并打印带构建标识的独立 app 路径。可对该路径执行 `open -n` 打开新实例。

回放先用普通滚动手势移到正文中段，再从正文内发起一次新手势，检查到达页边后继续拖动和随后的惯性都不会显示相邻 execution 的预览。

[ThreadConversation](../../app/macos/Sources/Shared/PluginUI/Conversation/ThreadConversation.swift) 从执行索引选择当前页和相邻历史页，并根据两条记录在目录中的先后决定垂直翻页方向。[HarnessMessageTimeline](../../app/macos/Sources/Shared/PluginUI/Conversation/ThreadTimeline.swift) 按创建时间升序渲染，使用 [NativeScrollView](../../app/macos/Sources/Shared/PluginUI/Design/NativeScrollView.swift) 管理滚动。预览把五条示例交给产品的 ThreadConversation、ThreadDetailTurn 和 NativeMarkdownView。手势识别、目标标题与切换均由产品阅读组件提供。此目录只提供内存数据、独立窗口和回放驱动。

## Super Thread 关联执行回放

[关联列表契约](../../design/reading.md#report-and-execution-sidecards) 的回放挂载产品的
`NativeReportDetail` 和 `NativeReferencedExecutionReader`。列表包含三个可打开的
来源 Thread 和一个已删除的来源。第一张卡引用旧执行，点击必须打开该 Thread 的最新执行。
单来源场景连续向上、向下各翻两次，检查翻页中的离场阅读器保留原阅读请求，
并检查新页从标题落地且拥有匹配的输入目标。
从长页底部停稳后重新向外拖动，跳过已删除的来源，抵达中间短页。短页分别从顶部和底部切到邻居，
松手后检查新页标题处的原生滚动位置。只有一张关联卡片和有多张卡片时，回放都从真实卡片入口打开最新执行，向上拉到同一 Thread 的旧执行，再从底部拉回，逐次核对正文和输入框绑定。回放同时检查 144 点阈值、反向撤回、取消事件、
松手后的惯性、首尾边界、左侧文档的挂载身份。返回带摘要的列表后，回放向两张不同卡片依次投递鼠标事件，逐次核对来源 Thread、最新执行和输入目标。
从关联列表打开长页后，回放用定向 AppKit 滚动事件抵达底部，检查末行布局下沿到视口下沿的距离为
34 pt（容差 1 pt）。`report-replay.json` 记录末行间距、实际偏移和滚动上限，`report-bottom.png` 保留窗口截图。

每次运行分别记录[单张关联卡片](evidence/single-source-replay.json)和[多张关联卡片](evidence/report-replay.json)的结果，把提交和工作树状态写入 `launch.json`。
回放使用内存关系、执行数据和左侧文档，覆盖挂载的原生阅读组件与定向 AppKit 事件。
实体触控板手感、真实 Runtime 数据变化和 WebKit 内容另需验证。

## 图形会话实测

macOS 27.2.1（26B131）、Apple Silicon、Xcode 26.5，常规窗口内容区 838 × 585 pt。窄窗为 480 × 585 pt，[顶部](evidence/narrow-top.png)和[底部](evidence/narrow-bottom.png)均拉出同一条长标题，用于检查两行省略、emoji 与松手提示的间距。达到阈值前另有[顶部进度](evidence/narrow-top-progress.png)和[底部进度](evidence/narrow-bottom-progress.png)，可核对方向、继续拉动的提示和未填满的圆环。窄窗顶部也记录了较长的英文提示 [Keep pulling down](evidence/narrow-top-progress-en.png) 和 [Release to open](evidence/narrow-top-en.png)。下方证据来自本目录的构建与窗口回放命令。回放经应用事件队列投递输入，从挂载的滚动容器读取落点，并从阅读组件读取提示状态。示例使用内存记录，不连接 Runtime。

后台真实窗口的[回放记录](evidence/replay.json)覆盖上下两端到边后继续拖动、快速重新起手、证据不足时隐藏预览、静止和停稳后轻拉、朝两个方向松手切一条、切换后标题落点、阈值前松手、过阈值后反向撤回、系统取消、单独惯性及切页后的惯性、短内容和首尾边界。回放还从第一条短回复向后一条拖动，交替注入向下页的滚动增量与纯横向小步，核对页边标题达到松手状态。松手与惯性起点合并到同一事件后，只进入第二条标题。额外核对了 96 点松手留在原页、143 点仍可预览、144 点才可松手打开，以及单独的横向手势和轻微反向抖动。输入来自定向合成事件；实体触控板上的力度、速度和舒适度未实测。

[长页末尾的 Markdown 表格](evidence/table-next.png)使用合成收据。回放确认起手位置命中表格的内层滚动视图，检查横向手势、正文滚到底的落点和之后的纵向拉动距离，并核对松手打开下一条的标题。

[顶部玻璃覆盖关闭按钮](evidence/top-overlay.png) · [短页底部持续拖动](evidence/short-next.png) · [初始阅读页](evidence/reading.png) · [底部开始拖动](evidence/next.png) · [底部达到阈值](evidence/release.png) · [下一条的标题落点](evidence/destination.png) · [短内容顶部返回](evidence/previous.png)
