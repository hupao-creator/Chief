# 如何新增 Harness plugin

接入一个新的 coding agent，需要为同一个 Harness ID 提供两份实现。Go 适配器驱动用户安装的原生 CLI，Swift 插件把该适配器的投影呈现在 macOS 上。两者都随 Chief 编译，通过源码静态注册。设置里的“发现”检查外部引擎及其配置。仓库没有扫描工作区 `plugins/` 或读取第三方 Harness manifest 的加载器。[Go 组装入口](../../core/composition/bootstrap.go) · [macOS 组装入口](../../../app/macos/Sources/Composition/NativePlugins.swift)

直接用户追加输入时，`SendRequest.FollowUpRowID` 由已准入的 HTTP 命令提供。
各 Harness 把它用作当前执行的用户消息行或时间线条目标识，原生请求与 checkpoint 仍使用各自的 ID。
没有该标识的输入沿用 Harness 自己的标识。[输入归属](../../../design/composer.md#send-identity-and-ownership)

受管 Thread 的发送请求通过 `ContextEntries` 告知 Agent 已在准备好的 worktree 中。各适配器使用同一 Thread 的执行目录和原生权限设置。[工作区准入](../../services/workspaces/README.md#continuing-a-task)

## 1. 选定 ID 和参照实现

选一个唯一、稳定的 ID。沿用同一个值作为 Go 注册键、Go descriptor 的 `ID`、Swift descriptor 的 `id`、设置键和 Thread 的 `harnessId`。按新引擎的原生协议选一个参照，先从它的 `Open` 跟到第一条输入和终态，再看 Swift 如何读取同一条执行。

| 原生引擎 | 适合参考的路径 |
| --- | --- |
| Antigravity | 普通任务派发、ACP stdio、原生工具授权、恢复与停止。[适配器说明](agy/README.md) |
| Pi Agent | RPC 子进程、仅独占工具注入、外部安装说明。可沿 [Go 适配器](pi/adapter.go) → [Thread](pi/thread.go) → [Swift 插件](../../../app/macos/Sources/Plugins/Harnesses/Pi/PiHarnessPlugin.swift) 走完整条路径。 |
| Codex | app-server JSON-RPC、分页模型目录，以及只能送给活动执行的追加输入。[适配器说明](codex/README.md) |
| Claude Code | stream-json 会话、原生权限交互和注入工具的 MCP 桥。[适配器说明](claude/README.md) |
| OpenCode | 原生服务的 HTTP/SSE、事件重连、原生历史与已提交输入的核对。[适配器说明](opencode/README.md) |

## 2. 实现 Go 适配器

在 `internal/plugins/harness/<id>/` 建包，用 `New(host plugin.HostContext)` 构造实例。参照 Pi 的 `var _ plugin.Harness = (*Adapter)(nil)` 在编译期检查接口。用宿主提供的环境、可执行文件解析器和目录启动引擎。账号、凭据、模型及其配置归原生引擎管理。Runtime 持有工作区准入、执行身份和持久化权限。适配器通过 `OpenContext` 使用当前 Thread 的授权，无需导入 Runtime 或打开宿主数据库。[接口定义](../../core/plugin/harness.go) · [Go 模块边界](../../README.md)

| `plugin.Harness` 必需入口 | 实现要点 |
| --- | --- |
| `Descriptor`、`Detect(ctx, cwd)` | 返回身份、显示名和实际具备的能力。检测用户安装的 CLI，参照现有适配器返回 `installed` 和可执行路径，或 `missing`。区分缺失、探测失败和调用取消。[Pi 检测](pi/adapter.go) |
| `DefaultSettings`、`Settings` | 提供能被 `Normalize` 接受的默认 JSON。`DefaultThread` 从 Harness 配置提取 Thread 默认值，`ResolveThread` 收到的 `Merged` 已是该默认值。`SnapshotExecution` 固定执行配置，`Describe` 给出创建选项，`Presentation` 给设置页数据。实现 `HasThreadContent`、`ApplyThreadUpdate` 和 `PromptSettings`，覆盖有内容的会话更新及独立 prompt 所需的配置。[Pi 设置实现](pi/settings.go) |
| `SessionState` | 从插件自己的状态实现 `Project`（公开执行与交互）、`ProjectRenderer`（按 scope 取显示数据）、`ResolveExecution`（按精确 ID 查找）和 `Settle`（指定执行失败或中断）。读投影可跨 Thread 并发。保持 `overview` 有界，正文由 `thread`、`turn`、`execution` 按需读取。[公开观察类型](../../core/model/observation.go) · [Pi 状态投影](pi/state.go) |
| `Metadata` | 实现 `Initialize`、`Project`、`Fork`。需要模型生成标题和 emoji 时，可配对复用 `GeneratedThreadMetadata{}` 和 `WithGeneratedThreadMetadata`。元数据用独立 revision 的 CAS 提交。[元数据契约](../../core/plugin/README.md#generated-metadata) |
| `Open(ctx, OpenContext)` | 用 `ReadThread` 和 `SessionState.Read()` 打开这个 Thread，返回实现 `Send`、`Interrupt`、`Respond`、`Read`、`Close` 的 `plugin.Handle`。`Read` 回答针对会话历史的问题。需要恢复的原生状态通过 `SessionState.Commit` 发布，瞬时活动走 `PublishActivity`。[Runtime 打开和持久化路径](../../core/runtime/threads.go) |

`Send` 使用这次请求的 `ExecutionID`。持久保留本次输入后，如提供了 `Admitted`，恰好调用一次。新执行先准入再发给引擎，追加输入可等原生接受后确认。引擎自主发起新执行时，用 `ExecutionAdmission.Accept` 分配身份并投影 running 状态。只有原执行已有持久化终态、本次输入尚未保留或分派时，才可原样返回 `plugin.ErrExecutionEnded` 让 Runtime 重新预留一次。结果不明时保留错误，避免重复分派。[发送契约](../../core/plugin/harness.go) · [准入属性](../../../tools/verification/pbt/runtime/send_property_test.go)

把回答绑定到待处理的交互。`Respond` 只有在该回答尚未开始原生 I/O 时才能返回 `InteractionResponseNotSentError`，以便 Core 释放回答权。中断要取消当前执行和它的工具调用。`Close` 可重复调用，返回前等待进行中的工作结束并回收所属子进程。适配器级探测、缓存等资源可通过可选的 `plugin.Closer` 随 composition 关闭。[Handle 与生命周期契约](../../core/plugin/README.md)

## 3. 声明可用角色和能力

在 Go 插件的 `HarnessDescriptor.Roles` 声明可参与的角色。普通 Agent Thread 派发使用 `plugin.AgentThreadRole`，Chief Host 使用 `plugin.ChiefHostRole`，后台角色使用应用的执行设置 ID（如 `plugin.TagAgentRole`、`plugin.SuperThreadRole`）。`plugin.StandardHarnessRoles()` 包含这四项。插件可单独声明任意适用子集。内部角色还要求 `Instructions`、`ThreadContext`、`SendContext` 和独占工具模式。Runtime 发布各 Harness 的有效 `harnessRoles`，Swift 设置、首次设置和图示均按当前角色读取。可用性、原生模型和执行配置在各自的运行入口检查。[Go 声明](../../core/plugin/harness.go) · [Runtime 发布](../../core/composition/bootstrap.go) · [Swift 设置模型](../../../app/macos/Sources/Host/Settings/NativeSettingsModel.swift)

| Go `ThreadCapabilities` | 开启时引擎必须能做到什么 |
| --- | --- |
| `Instructions` | 会话接收宿主的 `OpenContext.Injection.Instructions`，作为执行指令生效。 |
| `ThreadContext` | 会话打开时能带入 `Injection.ContextEntries`。如有 `Seed`，保留其历史数据语义。[Pi 注入实现](pi/bridge.go) |
| `SendContext` | 每次发送都能带入当次 `SendRequest.ContextEntries`，包括已打开会话的后续输入。 |
| `ToolModes` | 独占模式只允许宿主注入的工具，追加模式保留可用的原生工具。通过 `ToolBinding.Execute(ctx, ToolCall)` 分派调用并传播取消。Codex 和 OpenCode 在 Go 声明 `extend`，Claude 声明 `additive`，Swift 将追加模式写为 `.extend`。Pi 仅支持 `exclusive`。按实际引擎验证隔离行为。[Claude Go](claude/harness.go) · [Claude Swift](../../../app/macos/Sources/Plugins/Harnesses/Claude/ClaudeHarnessPlugin.swift) · [OpenCode 工具桥](opencode/bridge.go) |
| `FollowUpOnly` | Go 端对活动执行的保证。即使目标恰好在分派时结束，追加输入也不能启动下一次执行。遇到已结束的目标，在保留或发送前返回 `plugin.ErrFollowUpUnavailable`。目前只有 Codex 声明这项能力。其他插件仍能接收普通输入，延迟通知随下一次独立输入投递。[投递判定](../../services/moku/delivery.go) |

**要让 Chief 向它派发任务**，在 Settings adapter 上实现 `plugin.DispatchOptions`，声明创建普通 Thread 的字段。可见模型和原生控制值通过配置发布提供。真实派发由目标 adapter 编码，并从原生响应获取结果。目录获取失败时，Chief 仍可派发。 [配置模块](../../services/dispatchconfig/README.md)

## 原生历史与团队建议

`NativeTaskHistory` 在用户主动请求团队建议时读取原生历史。每个来源在当前七天窗口按用户消息时间读取主会话，依照原生格式排除子会话、工具输入输出和元消息。适配器用 Runtime 提供的回调检查 Chief 归属，并检查可用的原生归属标记。Chief 会话正文不参与采样。

| Harness | 原生边界 |
| --- | --- |
| Codex | 使用当前环境和已配置的可执行文件调用原生 app-server `thread/list` 与 `thread/turns/list`。查阅近期交互、编辑器和直接执行会话，包括归档。仅使用文本型 `userMessage`。识别 VS Code 的自动 IDE 上下文及手动选区包装，从最后一个请求标题后提取任务。桌面的附件封装只取请求正文，问答控件只取用户的回答。纯文本保留。识别到元数据但无法确认请求边界，或原生用户消息有多个非空文本块时，省略该消息。用原生 originator 和来源筛除 Chief 和子代理。按页读取原生会话和轮次。通过同轮同文的原始用户项确认消息时间，首条输入也可用原生轮次开始时间。已回复的轮次按 turn ID 匹配 rollout 末尾 8 MiB 中记录的模型、努力程度和服务档位。 [适配器](codex/native_history.go) |
| Claude Code | 在有效 `CLAUDE_CONFIG_DIR` 的 `projects` 下读取主 JSONL；默认目录是 `~/.claude`。读取带匹配 session ID 的用户消息，检查 entrypoint、sidechain 和元消息标记。使用 Chief 保留的主会话 ID、逐轮原生 ID 和 fork 来源 ID 作排除。按用户行时间采样。使用经 UUID 关联的主线助手回复中的模型与推理强度，优先使用逐轮设置，允许中间经过原生 attachment 记录。 [适配器](claude/native_history.go) |
| Pi | 读取 `PI_CODING_AGENT_SESSION_DIR`，或当前目录的项目 `sessionDir` 与有效 agent 配置的 `sessionDir`。未配置的全局目录使用有效 agent 目录下的 `sessions`。从持久化叶子沿父节点读取用户消息，旧版线性文件按记录顺序读取。跳过 Chief 的私有原生会话目录。原生 `@file` 与 `/skill:` 展开中的正文和路径在截取前移除。存在残留或无法分隔的展开标记时省略该消息。按原生用户消息时间采样。模型与提供方取自同一分支该请求后的助手回复，沿用回复记录或该分支当时的思考级别。 [适配器](pi/native_history.go) |
| OpenCode | 使用有效 `OPENCODE_DB` 或原生 XDG 数据路径，只读打开 SQLite。在新表读取根会话的 `user` 消息，在旧表按消息读取普通文本 part。识别原生用户消息上的 Chief 执行元数据。按原生用户消息创建时间分页。新表按消息序列、旧表按父子关系关联回复中记录的提供方、模型、variant 和 agent。 [适配器](opencode/native_history.go) |
| Antigravity | 通过 ACP `session/list` 与 `session/load` 观察主会话的 `user_message_chunk`。仅收集匹配被加载 session ID 的文本，不发送 prompt。仅收录回放携带原始时间戳的用户消息。仅有会话更新时间时无法确认消息所属周。历史配置可确认的字段为 Harness。 [适配器](agy/native_history.go) |

JSONL 只遍历根和一层项目目录，检查至多 8,192 项，文件上限为 8 MiB。各来源限量考虑近期候选会话，无安装日期截断。当前配置之外的一次性 CLI 目录、未知原生格式和超出预算的历史不在采样范围。 [Runtime 契约](../../core/runtime/README.md#team-recommendations-from-native-history)

## 4. 注册 runtime 并检查配置

1. 在 `bootstrap.go` 导入新包，在 `Bootstrap.open` 的 `constructors` 增加 ID 对应的构造函数，**同时把 ID 加入 `ids`**。启动循环按这份列表创建适配器和每个引擎的 telemetry ledger，将适配器传入 `core.Config.Harnesses`。活动插件目录中的键为 `harness:<id>`，默认启用。composition 在启动时读取 `settings.pluginEnabled`，保存偏好不会改变当前实例的启用状态。[bootstrap.go](../../core/composition/bootstrap.go) · [启用状态](../../core/runtime/README.md#settings)
2. 在架构检查器的 `allowed` 为新包声明实际导入的内部包，并在校验 `bootstrap.go` 构造调用的 ID 列表加入新包。检查器识别包的 `New` / `NewWithOptions` 调用。Pi 和 OpenCode 嵌入的四份 JS 是供外部引擎加载的单独白名单资源。[架构检查器](../../tooling/architecture/check.go)
3. 如需向 Chief 贡献原生账号或使用情况等上下文，可实现 `MokuContextContributor`。如需向 Context 插件提供参考模型目录，在设置页投影中通过 `SettingsRequest.ModelReferences` 发布模型参考数据，并把 Harness ID 加入 `CollectContext` 的列表。Context 插件通过 `DispatchBenchmarks` 读取发布结果。协调器从配置模块读取已发布的目标选项。协调者和后台执行的自动排序都把额外注册的 ID 接在内建优先项之后。[Context 组装](../../core/composition/moku.go) · [后台执行选择](../../core/runtime/background.go)
4. 从新的隔离 profile 检查 `state:load`。在 `plugins` 找到 `harness:<id>`，在 `settings.harnesses[id]` 核对默认配置。`moku.hostHarnessPreference` 选择协调者，`moku.executionHarnesses` 保存其执行配置，`moku.targetHarnessIds` 选择可派发的目标。首次创建或新注册 Harness 时，Runtime 补齐缺少的默认配置；派发目标按已保存选择和角色声明恢复。[初始化](../../core/runtime/runtime.go) · [设置校验](../../core/runtime/settings.go)

## 5. 接入 macOS

1. 在 `app/macos/Sources/Plugins/Harnesses/<Name>/` 实现 `HarnessPlugin`。用相同 ID 和对应能力建立 descriptor，提供 logo、三种 codec（Thread 设置更新、Harness 设置、settings presentation）、阅读视图、Overview 投影与卡片、Thread 和 Harness 设置视图。可按引擎提供 `settingsPresentationIssue` 报告 CLI 或目录问题，支持协调者时参考 `projectMokuDock`。首次设置页的 **Install** 打开 descriptor 的可选 `installationGuide`。Runtime 的 `harness:install` 单独要求实现 Go `Installer`。[Swift 契约与默认实现](../../../app/macos/Sources/Shared/PluginAPI/HarnessPlugin.swift) · [Pi 插件](../../../app/macos/Sources/Plugins/Harnesses/Pi/PiHarnessPlugin.swift)
2. 在 SwiftPM 增加 `ChiefHarness<Name>` target，按需依赖 `ChiefCore`、`ChiefPluginAPI`、`ChiefPluginUI`，加入 `ChiefComposition` 的 dependencies。然后在 `NativePlugins.swift` 导入模块，把具体插件用 `AnyHarnessPlugin` 包装后加入 `NativePlugins.make()` 的 `harnesses` 数组。[Package.swift](../../../app/macos/Package.swift) · [NativePlugins.swift](../../../app/macos/Sources/Composition/NativePlugins.swift)
3. 让插件解码 Go 生成的私有 renderer 投影，按 execution ID 关联卡片、交互和正文。共享 Host 通过 `HarnessPluginRegistry` 按 ID 找插件，并通过已认证的 HTTP/NDJSON 获取状态、订阅内容和发命令。阅读视图使用 `HarnessThreadActions`，Overview 卡片只收到回答已有交互和打开 Thread 的回调。[注册表与渲染检查](../../../app/macos/Sources/Shared/PluginAPI/HarnessRegistry.swift) · [原生宿主](../../../app/macos/Sources/Host/HarnessHost/NativeHarnessHost.swift) · [传输与 scope](../../platform/transport/README.md)

### Thread Markdown

各注册项分别实现 Go `SessionStateAdapter` 和 macOS `HarnessPlugin`。以下路径既用于实时更新，也用于打开已存执行。宿主以 `harnessId` 选择插件，先取 `thread` 目录，再按行键取 `turn`。使用轻量行的适配器以 `nonempty` 标记折叠内容，展开详情按需取 `execution`。Antigravity 的 `turn` 已含该次执行的完整块。

| Harness ID | 协议和历史入口 | 状态、显示投影和语义转换 |
| --- | --- | --- |
| `agy` · Antigravity | [原生 ACP](agy/acp.go) 通过 stdio 新建或重开原会话。[执行](agy/thread.go) 保留 Chief 的执行及用户行 ID。 | [状态投影](agy/state.go) 为目录保留摘要，按执行返回有序文本、思考和工具块。[阅读器](../../../app/macos/Sources/Plugins/Harnesses/Agy/AgyThread.swift) 展示结果和当前授权。 |
| `codex` · Codex | [app-server JSON-RPC](codex/native.go) 处理带 item ID 的增量、完成帧和请求。重开读取保存的 turns，原生 `thread/read` 用于校验分支历史。 | [ReduceEvent](codex/state.go) 保存消息、活动和按顺序排列的引用，[阅读投影](codex/presentation.go) 选择目录回复，[CodexTurn](../../../app/macos/Sources/Plugins/Harnesses/Codex/CodexTurnRows.swift) 解析引用。保存格式为 `mokusei.harness.codex.thread.v1`。 |
| `claude` · Claude Code | [stream-json](claude/parser.go) 按 message ID 和 block index 合并流与完整消息。[分支读取](claude/session.go) 用 checkpoint 对应原生会话并把继承记录存为只读快照。 | [v2 turn](claude/state.go) 保存 timeline 与实体表，[目录投影](claude/projection.go) 选择已结束的回复，[Claude timeline](../../../app/macos/Sources/Plugins/Harnesses/Claude/ClaudeTimeline.swift) 读取实体引用或继承快照。 |
| `pi` · Pi Agent | [RPC frame decoder](pi/protocol.go) 接收完整消息和增量，[Thread reducer](pi/thread.go) 按执行、消息和工具调用归并。原生 JSONL 保存恢复或分支所需的历史。 | [v1 状态投影](pi/state.go) 从保存的消息生成阅读数据，[Pi transcript](../../../app/macos/Sources/Plugins/Harnesses/Pi/PiTranscript.swift) 按原生块次序恢复文本、思考和工具。 |
| `opencode` · OpenCode | [HTTP/SSE 会话](opencode/thread.go) 消费事件并从原生消息接口补齐历史，[Reduce 与 MergeMessages](opencode/state.go) 按 durable cursor、消息、part 和调用 ID 对齐重复数据。 | [v2 状态到 v1 显示投影](opencode/renderer.go) 保留有序 parts 和独立工具结果，[OpenCode transcript](../../../app/macos/Sources/Plugins/Harnesses/OpenCode/OpenCodeTranscript.swift) 把父子会话放入同一执行的阅读顺序。 |

Swift adapter 在校验自己的 wire 格式后交出普通输入、回复、思考、活动、请求及诊断。共用阅读层按执行状态和定位目标选行，工具按出现位置归组，回复经 `ThreadMessage` 进入原生 Markdown。原生响应、鉴权、会话续接和工具执行由各 adapter 按协议处理。[阅读规则](../../../design/reading.md#content-and-execution-identity) · [共享消息布局](../../../app/macos/Sources/Shared/PluginUI/Conversation/ThreadTranscript.swift) · [离线回放](../../../tools/e2e/README.md#harness-thread-markdown)

## 6. 从发现走到一次真实执行

从仓库根目录运行 `make lint` 检查 Go 注册、依赖、格式及 vet，在 macOS 构建环境运行 `make typecheck` 编译 Go 和 Swift。改动触及 Runtime 准入时，可运行 `make pbt-go PBT_ARGS='--property PBT-RUNTIME-ADMISSION'`。该属性使用可控 Harness 驱动真实 Runtime 与 SQLite。现有 Codex 终态和目录属性只覆盖各自生成的输入域。[检查入口](../../../Makefile) · [属性清单](../../../tools/verification/pbt/README.md)

用本次构建和单独的 `--data-dir` 启动回放。服务就绪后，从仓库根目录执行下面的只读检查。将路径换成本次回放的 profile，将 `pi` 换成新插件 ID，即可分别观察静态注册与 CLI 检测结果。[隔离启动与 UI 操作](../../../tools/native-interaction/README.md) · [公共 HTTP 客户端示例](../../../tools/benchmarks/adapter.py)

```sh
python3 - /absolute/path/to/test-profile pi <<'PYTHON'
from pathlib import Path
import sys
from tools.benchmarks.adapter import Runtime

profile, harness_id = sys.argv[1:]
runtime = Runtime(Path(profile))
catalog = runtime.state()["plugins"]
print([entry for entry in catalog if entry["key"] == "harness:" + harness_id])
print(runtime.invoke("harness:detect-installation", [harness_id]))
PYTHON
```

| 操作与预期 | 未达到时先查 |
| --- | --- |
| 首次设置列出新引擎，单项检测返回 `installed`。 | Runtime 报 `unknown harness` 时对照构造表和 ID 列表。原生端报 `Harness is not registered` 时对照 SwiftPM 依赖、注册数组及 ID。检测报 `missing` 时核对 Runtime 看到的可执行路径和环境。`harness:detect-installation` 接收单个 ID，`harness:detect-installations` 刷新环境再检测全部。[发现命令](../../core/runtime/commands.go) · [环境解析](../../platform/environment/resolver.go) |
| 设置页能加载、保存该引擎的配置，重新打开仍显示所选值。声明支持协调时能选择它担任 Chief。 | 已安装但首次设置仍未就绪时，检查 `harness:settings-presentation` 的 `value`、Swift codec 和 `settingsPresentationIssue`。核对两侧的协调者能力以及 Go `Probe` 的结果。[首次设置判定](../../../app/macos/Sources/Host/Onboarding/NativeOnboardingState.swift) |
| 选择新引擎为派发目标，让 Chief 在测试目录创建任务。观察 `create_thread` 选中该 ID，卡片出现，阅读页能从运行中更新至终态。 | 准备阶段失败时先检查每个选中目标的目录。已准入但卡片或正文为空时，对照同一 Thread、execution ID 下的 `Project`、对应 scope 的 `ProjectRenderer` 和 Swift 解码。工具返回成功只说明任务已获准启动。[创建工具](../../services/moku/tool_schema.go) · [Runtime 投影](../../core/runtime/README.md#threads-and-content) |
| 在隔离会话送入后续指令并中断一次运行。按声明的能力回放独占工具、回答原生交互或分叉，再打开历史检查结果。 | 对齐输入回执、原生接受事件和持久终态。遇到重复输入或停止影响后继执行，先检查 `Admitted` 的调用点、工具取消及执行身份。[生命周期契约](../../core/plugin/README.md) |

产品 e2e 的现有桌面场景使用 Codex 和确定性模型 peer。新增引擎的安装、真实认证及交互需要该引擎自己的证据。在新包的 README 写明原生协议、配置、能力限制和验证入口。将新的交互场景或有独立判据的属性登记到对应清单，记录提交 SHA、CLI 版本、配置、命令、可观察结果与未覆盖项。体验时延用性能 benchmark 衡量。用户可见的安装、选择或会话操作有变化时，同步更新英文产品指南。[e2e 清单](../../../tools/e2e/README.md) · [验证策略](../../../scripts/ci/verification-policy.md) · [产品指南](../../../docs/README.md)
