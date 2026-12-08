# Application host

模块实现：

```go
type Application interface {
    Manifest() plugin.ApplicationManifest
    Register(plugin.Registry) error
}
```

Manifest 声明 collections、settings、queries、commands、threadTypes 和 backgroundAgents。每个贡献 ID 使用 `<plugin-id>.` 前缀。宿主在启动前检查实际注册和 manifest 完全一致、贡献 ID 不重复、collection 和 settings 归属正确。

Register 只注册纯定义。创建网络客户端、原生 Handle、定时器或后台进程应放到 participant 的生命周期中。宿主仍注册禁用模块的声明以保留 settings schema，但固定的启动期 Enabled 决策控制调用、catalog 和后台 agent。保存启停偏好后重启生效。

每次注册会复制声明中的可变数据（schema、默认值、能力清单）；宿主保存的 manifest 也独立持有各项贡献的 ID 列表。Register 返回后立即关闭该 Registry，保留的引用不能再改变已验证的定义或增加能力。

启动时，宿主按当前注册的 settings 声明补充默认配置，并移除已不再注册的配置项，避免已删除插件的残留项阻断整份设置保存。仍已注册但被禁用的模块保留用户配置；保存请求仍严格拒绝未知配置项。

相同清理也覆盖 Moku 已应用配置快照，但不改变其应用版本或补入尚未应用的新默认值。已移除应用或后台 agent 的命令回执在启动事务中清除；已注册应用、agent 及其目录实例的回执继续保留，包含禁用模块。

组合层的 [plugin_preferences.go](../../core/composition/plugin_preferences.go) 同时对照当前完整插件目录清理当前设置及 Moku 快照里的过期启停偏好，避免移除 Provider、Context、Harness 或 Sidecard 后被旧偏好阻断启动。

### 记录与事务

CollectionDefinition 包含 ID、OwnerPluginID、Retention（history/settings）和 ValueContract。ValueContract 同时验证输入和输出，必须返回独立且有效的 JSON；SchemaVersion 是公开版本，不依赖某一验证库。

CommandDefinition 分成 Plan 和 Reduce：

1. 宿主验证 input、调用者 audience 和后台 batch fence。
2. Plan 在一次已提交 snapshot 上读取记录，并返回 `Records.Scope` 或 snapshot capability 发出的 MutationScope。空 record ID 表示整 collection，覆盖插入/删除导致的 membership 变化。
3. 宿主验证每个 scope token 确实由本次 planner 发出，且全部已读取依赖都被声明。
4. Reduce 在同一 SQLite 写入事务内运行，使用限定到这些 scope 的 RecordsWriter。任何未规划的读取或写入被拒绝。Reduce 不执行 I/O、不读取当前时钟、不生成随机数，通过 `AllocateID(localKey)` 获取稳定 ID。宿主为记录变更与命令回执写入同一提交时间。
5. 输出验证、record writes、顺序、collection revision、entity lifecycle facts 和 receipt 一次提交；错误整体回滚。

`Put` 的 ExpectedRevision 为 nil 表示必须不存在，非 nil 表示精确 CAS；TouchUpdatedAt=false 保留业务时间。宿主独立增加 record revision。已存在记录的 `ObservationRefresh` 写入只刷新观察元数据，提交时推进记录与集合版本。创建、删除和普通更新仍产生对应的生命周期事件。业务命令不得直接改写 conversation session；只能由 Core 使用 Conversation 扩展嵌入已授权会话。

`Records.List` 保留 collection 的持久顺序；未列入顺序的记录按 key 排序追加，已不存在的记录跳过。枚举以一次 membership set 合并顺序与现存记录，避免 collection 增长时反复线性查找；返回值仍由同一 snapshot 解码。

`Records.Count` 直接读取 collection 前缀索引的数量。Collection 可声明纯函数
`RecordIndex`；`Records.LookupIDs` 查询该 snapshot 中匹配的 record IDs，不加载
记录正文。宿主首次使用时建立索引，之后只对 bytes 变化的记录调用索引函数；
旧 snapshot、事务中的 staged writes 和回滚后的读取都以各自的 immutable
snapshot 为准。索引读取与 List 一样需要 collection scope，不扩展插件权限。

查询、Plan 与 Reduce 的 context 携带宿主复制的 `Owner`（BackgroundAgentRef）；用户调用为零值。后台 DomainClient 的 owner 不来自 input。scope 型应用使用该身份约束自己的记录读写；任务 snapshot 的 `Scope` 由 Runtime 解析，应用不自行访问文件系统来决定归属。

后台命令的 options 带 `RequestID` 和 `BatchWriteContext{ConsumerID,BatchID,InvocationID}`。宿主检查 agent namespace 和当前活动 batch，按该 batch 的 invocation 保留原子结果。相同调用重放得到同一结果；复用身份但改变参数失败。不同 batch 不共享幂等身份。

声明 `reconcile` 的后台命令可以在无 batch 的单次观察中省略 RequestID。宿主仍为
新记录与事件分配调用身份，并原子保存 reducer 的业务改动。调用方需要重试结果时必须
提供稳定 RequestID，已有和新的带 ID 回执均可重放。工作树轮询使用单次观察。

### 查询、投影和线程扩展

QueryDefinition.Read 是纯 snapshot 查询。ExternalQueryDefinition.Read 在事务外执行按需 I/O，接收固定 Snapshot 和明确声明的 runtime 能力。大 HTML、diff 和文件内容属于 query，不能放进 catalog。

ThreadTypeDefinition 通过 Project 返回 title/view 和可选的稳定 Scope；宿主附加身份、版本、时间及以下可选扩展：

| 扩展 | 职责 |
|---|---|
| Tags | 投影标签、声明来源、在同一 tag 事务内变换快照 |
| Archive | 更改展示隐藏状态并声明持久关联的普通 Thread 身份（不比较最新执行） |
| Overview | 声明可见性、directory filter 和覆盖的 execution |
| Conversation | 读取、初始化配置和嵌回宿主授权的 Harness session |

`Host.CatalogSnapshot` 支持整个 runtime aggregate 使用同一 store snapshot。Conversation catalog 由宿主的 ProjectSession 回调进行 Harness overview 投影，不能直接泄露持久会话全文。

`Host.CatalogChanges` 使用 snapshot 的结构差异，只投影发生变化的记录；完整
ordering 仅在增删或顺序变化时生成。精确 source hash 缓存每条应用投影，返回
的 JSON 与缓存独立持有。普通 telemetry、lifecycle outcome 或其他 collection
写入不会重新解码或调用无关应用的 projector。

标签改动按来源 Thread ID 查询 Application 声明的反向索引。同一事务命中同一份 Report 多次，只更新一次修订。新增、改写或完整刷新时从手中的记录取得索引键，并与实际记录哈希配对。启动后的首轮完整刷新涵盖没有绑定和已经失联的来源。

### 后台能力与生命周期

设置校验如声明了运行时能力，宿主会告知 Runtime 在配置准入门内执行校验。只依赖提交内容的设置项可以在 Chief 正在准入时完成同值保存。

能力 key 包含 ID、APIVersion 和 Phase。宿主只发放定义的 Requires 清单中的能力；snapshot 能力只在纯查询/事务中使用。现有 keys 覆盖 lifecycle、background configuration/sessions/environment、ordinary tasks read/snapshot、semantic tags read/write/snapshot 和受控 process。

BackgroundAgentDefinition 必须显式声明 Global 或 PerDirectoryScope。Runtime 的 DirectoryScopes 只提供持久目录身份与名称；Host 根据注册定义派生稳定实例 ID。目录在 task 生命周期事务中记录，来源删除或事件类型不会影响恢复。

每个实例携带显式 ScopeBinding：Global 与 Directory 不同，Inbox 是有效 Directory，零值和非法绑定被拒绝。生命周期订阅、历史（包括显式事件 ID）和普通任务读取自动与绑定取交集；冲突的事件 scope 匹配空集合。观察私有 session 也必须属于同一实例。Global 仍受 Requires 和普通来源校验约束。实例划分不决定 lazy/idle 会话资源策略。

`ExecutionSettingsID` 绑定可定义 `enabled` 来控制后台执行，缺省为开启。Report 提供停用选项。内建 Tag 的契约将兼容字段归一为缺省。Settings
提交后，Host 同步通知支持 `RefreshSettings` 的参与者撤销当前 attempt；参与者
自行串行排空和恢复，避免快速关开丢失停用事实。DomainClient 携带宿主绑定的
settings ID，在命令写事务内拒绝已停用 agent 的写入。此控制不撤销 Application
注册，已有文档的用户读取和归档仍可使用。

BackgroundAgentDefinition.Create 接收独立 owner、DomainClient、SettingsReader 和 capability access。私有 session 按 owner/sessionKey 隔离。Lifecycle consumer 的 local ID 由宿主加 owner namespace；durable work 保留 event IDs、attempts、retry time、execution identity 和 receipts。普通任务、Moku、其他 agent 的私有会话不能因为注册订阅而混为一个可见集合。

Host.Start 在全部定义冻结后创建一代 participants。Stop 先撤销工作并取消 generation，然后等待创建中的工作、participants 和领域操作排空；清历史只在成功停止后执行，保留 settings-retention collections，再创建新一代。

启动失败时，清理携带本次启动的完成通道作为代次身份。宿主在停止锁内核对当前代次，只有匹配时才取消并排空该代。Bootstrap 关闭仍等待初始化结束，Runtime 的历史重置仍持有生命周期锁。

共享后台 runner 的 native Handle 清理失败会保留失败状态；重复 Stop 不能把未确认关闭的资源报告为已排空，也不能允许启动下一代。

后台配置解析与设置保存发生竞争时，runner 在本次批次内重新解析，不增加执行重试次数或进入失败退避。复用相同配置的空闲 session 也需要通过保存版本检查，避免发现期间刚保存的新配置被旧 key 掩盖。已准入批次、追加事件及该批次的重试仍保持原执行配置；后续新批次重新读取继承或独立配置。

新批次遇到不属于自己的遗留执行时，先通过原有配置完成清理。冷启动原生 Open 自行结算了旧执行，也不代表新批次已经选好配置；清理后仍重新解析。Interrupt 后仍有后台工作时，必须等待 Close 排空后才能开始新批次。关闭时持久化原生状态产生的 session revision 变化同样只触发重新解析，不消耗业务重试。

批次取消保留原生 Handle 的清理、回执与执行身份。一般执行失败按三次预算与退避重试。

开发包的[本地诊断](../../platform/diagnostics/README.md)按每次已准入的后台批次尝试记录结果。
成功保存下次尝试时间后记为 `retry_scheduled`，耗尽尝试并成功结算失败后记为
`attempts_exhausted`，成功结算已处理的批次记为 `completed`。服务排空、取消或批次被替换时，
已结束且未结算的尝试记为 `interrupted`；返回错误的尝试沿用通用失败、超时或取消标签。

后台批次与工具读取 lifecycle 历史时，每一页开始前检查调用取消。已进入的单页读取仍由无 context 的 snapshot 能力完成；取消后不再继续读取后续页。

### Lifecycle batch delivery

已接纳执行的原生私有状态若提供有效的额度恢复时间，同一 consumer 原子保存下次尝试时间并退还这次额度失败占用的尝试次数。
下次尝试距原生失败至少十秒，且须达到供应商给出的绝对时间。等待保留该批次的原始执行配置、事件和回执。
在失败已持久化但等待尚未保存时重启，可用原执行 ID 恢复此步骤。同一 consumer 收到的新事件保留在自己的队列中；
其他 consumer 独立运行，后续新批次采用新保存的角色设置。

Runtime records lifecycle facts in the same store transaction as the business
change. Execution status facts carry that execution's `PublicExecution` snapshot
as `data`. Store pending/history reads retain the persisted event content and
order (ascending `createdAt`, then event ID for ties). The lifecycle capability
clones the raw data into `plugin.LifecycleEvent`; the scoped wrapper intersects
both subscriptions and history with the instance's Directory Scope authority.

The shared [background runner](../../plugins/applications/background/runner.go)
loads initial/retried work through consumer history and additional steering
through pending events. Both reach the same `BatchRequest.MarshalEvents`
delivery contract: serialize complete `LifecycleEvent` records, including raw
`data`, source and available scope/interaction identities. JSON escaping may
change the wire spelling, but string values and optional missing fields are
preserved. No body is summarized, truncated, enriched from current thread state,
or written to diagnostic logs by this serializer. Missing data serializes as
`null`; malformed raw JSON fails serialization before native send.

Report uses this complete representation. Tag deliberately retains its existing
metadata plus bounded accepted-input/inventory excerpts through `EventEvidence`;
Moku uses its separate
live input subscription and durable notification outbox. Their model inputs,
filters and confirmation behavior do not change. Report still subscribes only to
application-authored successful completion facts for ordinary Agent Threads in
its own scope, excluding Moku histories and private agent conversations.
Complete event content grants no additional source/history
access, but it does put the already-authorized raw summary into Report's native
conversation/model context on every delivery; it receives no additional redaction.

Initial admission and each steering fetch retain the existing 64-event limit,
not a byte/token budget. Recovered work can include previously admitted steering
and exceed 64 events. There is no delivery-level splitting or truncation fallback.
The existing private-session input validator rejects a text part over 1,000,000
UTF-16 code units or an encoded AgentInput over 8 MiB (including JSON escaping and
the message envelope). Harness/model limits can be lower. Oversized summaries or
accumulated steering follow the existing failure/retry path; exhausting the
three-attempt budget settles admitted work as failed, not processed. This change
does not guarantee model retention of all earlier context. Optional summary/finish
fields are not reconstructed if the producer did not record them.

Steering excludes IDs already in the active work; only native admission appends
new IDs to that work. Batch settlement, outcomes, attempt limits and write
receipts remain authoritative. Retries/recovery can repeat complete event bodies;
delivery is not an exactly-once model-processing guarantee. Serialization errors
do not acknowledge additional events or silently deliver a metadata-only row.

## Composition and implementations

[registry.go](registry.go) validates declarations; [operations.go](operations.go) owns command planning and reduction; [records.go](records.go) restricts record access; [lifecycle.go](lifecycle.go) owns participant generations. The [composition root](../../core/composition/bootstrap.go) supplies Report, Tag and built-in Git explicitly.

- [Report](../../plugins/applications/report/README.md) maintains documents within a directory scope.
- [Tag](../../plugins/applications/tag/README.md) maintains a separate tag pool in each scope.
- [Git](../../plugins/applications/git/README.md) stores observations for ordinary thread card extensions. It declares no Git thread type and is excluded from user enablement controls.

## Verification boundary

[PBT-APPLICATION-START-GENERATION](lifecycle_property_test.go) 用参与者替身生成 1–5 次失败启动，再向已启动的后继重放 1–8 次旧代清理。属性核对原参与者收尾、后继接纳能力，以及正常 Stop 等待参与者和已接纳操作的行为。重放直接调用宿主的代次清理入口。

No Application-host fixture producer or Swift-query correctness replay is
configured in this source tree. [Runtime performance](../../../tools/verification/runtime-performance/README.md)
measures the public collection-list query with isolated SQLite data, not rendered
Report layout or model-written report quality.
