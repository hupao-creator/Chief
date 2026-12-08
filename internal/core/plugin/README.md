# Harness contracts

[Harness definitions](harness.go) describe the execution boundary; concrete implementations are composed in [bootstrap.go](../composition/bootstrap.go). Plugins receive scoped capabilities and do not import Runtime or the database implementation.

`plugin.Harness` 必须提供 Descriptor、DefaultSettings、Detect、Settings、SessionState、Metadata 和 Open。可选功能使用独立接口，包括 Installer、Forker、PromptCompleter、AvailabilityProbe、Extension；未实现的能力不能以空成功响应冒充支持。

`HarnessDescriptor.Roles` 声明插件可参与的角色。普通派发使用 `agent`，Chief Host 使用 `moku`，后台角色使用应用自己的执行设置绑定 ID。内部角色还需要独占执行与注入能力。Runtime 将有效角色发布在 `state:load` 的 `plugins[].harnessRoles`，供客户端绘图和配置选择使用。[Harness 接入](../../plugins/harness/README.md)

`OpenContext` 将会话限定到一个 Thread：

- `ReadThread` 返回会话快照。
- `SessionState.Read/Commit` 是原生状态的唯一发布入口。Commit 返回时，原生状态和公共投影均已持久化。所有者重送完全相同的快照时沿用现有版本。[Runtime 的快照契约](../runtime/README.md#repeated-harness-snapshots)
- `ExecutionAdmission.Accept` 为插件主动产生的执行分配身份并先完成工作目录和状态准入。
- `MetadataStore` 使用独立 revision 的 CAS，不与流式 session revision 混用。
- `PublishActivity` 提供有序、短暂的前台活动；它不取代持久化状态。
- `Injection` 携带 instructions、context、seed 和 tool bindings。ToolBinding 通过 `Execute(ctx, ToolCall)` 返回 JSON；取消必须沿 context 传播。

后台私有会话失败时，宿主可从实现 `BackgroundRetrySchedule` 的状态适配器读取最近执行的供应商额度恢复时间（Unix 毫秒）。该时间属于原生持久状态和后台调度。公开执行和阅读器投影保留既有字段。

Handle.Send 接收 `SendRequest`。存在 `Admitted` 回调时，适配器在本次输入持久保留后调用一次；新执行在 native dispatch 前准入，follow-up 可等待原生接受后确认，避免把被拒绝的 steering 标记为已送达；旧输入的流式更新不能为新 steering 输入代办准入。Interrupt 和 Close 必须撤销接纳并排空本 Handle 的 native 工作和子进程。

`Handle.Respond` may return `InteractionResponseNotSentError` only when no native
I/O for that answer began. This explicit guarantee permits Core to release the
answer claim for a corrected retry. Transport errors or an unknown native outcome
retain their claim. Validated public-form values supplied by Core are already
native typed values, including defaults and conditional omission.

共享 `GeneratedThreadMetadata{}` 与 `WithGeneratedThreadMetadata` 提供真实的模型命名策略：保留已接受输入、异步请求 title/emoji、45 秒超时、CAS、防止旧结果覆盖新输入，以及中断和恢复。命名失败不把已经接受的用户发送改成失败。包装器保留底层 CompletedReply 能力。

模型服务、账号和凭据由各 Harness 的原生配置管理。Core 不注册模型服务插件，不发现或注入跨 Harness 凭据；Thread 只保存 Harness 自己的 settings。

模型和 thinking/effort 能力以原生 CLI 的明确声明为准，不以是否属于原生订阅账户作为准入条件。账户归因检查仍用于订阅额度和模型身份来源；普通会话不额外探测账户来覆盖原生模型目录。

The call-scoped [global voice port](voice.go) connects one authenticated media relay to the selected Chief through destination admission and terminal failure reporting. Each Harness uses its ordinary input and tool contracts. [Relay ownership](../../plugins/harness/codex/voice/README.md)

The Runtime supplies `OpenContext.PublicThread` from thread record ownership. Harnesses can use it to declare a public native session when creating a user-facing thread.

## Generated metadata

[metadata.go](metadata.go) and [metadata_completion.go](metadata_completion.go) own the optional generated title/emoji policy. Successful input admission updates bounded initial/recent intent even if later native dispatch fails or the caller releases its request context. Rejected admission does not update metadata, and metadata persistence failures do not reject accepted input. Existing metadata stays visible until a replacement succeeds. Completion can steer to newer accepted input; results are fenced by metadata revision.

`MetadataStore.Commit` carries an execution ID only for a successful naming result whose accepted intent supplies
that identity. Runtime stores the title for that execution in the same commit,
even if a successor already exists. Intent retention and legacy pending intent
without an execution ID do not claim historical title ownership.

Generated titles prefer 8–12 Chinese characters or 3–6 English words; mixed
Chinese/English titles should stay similarly compact. These are style targets,
not validation limits. Titles lead with a concrete task object and action and
avoid generic filler. The generated title remains subject to the 60 Unicode
code point output limit. The shared Overview card gives its one-line 15pt title
about 232pt after card padding and the upper-right badge clearance, so concise
titles reduce visible truncation.

Transient failures retry after 2, 5 and 15 seconds; exhausted or invalid results remain pending for another input or reopen. Interrupt and Close cancel and drain completion and backoff. An admission racing with Interrupt remains pending in admission order without resuming naming.

Background execution settings share optional `enabled` control. The owner validates
Boolean input; `BackgroundExecutionEnabled` treats omitted values as enabled, and
`RequireBackgroundExecution` checks a saved settings snapshot at native/write
admission. A disabled execution binding does not disable its application reader
or remove retained settings and history.

[tag_statusbar.go](tag_statusbar.go) defines the scoped title-only Tag status and revision-fenced mutation contract, alongside the semantic-tag read/write capabilities.

`OrdinaryTaskInventorySnapshotCapability` supplies only IDs and titles of
unarchived ordinary Threads in a trusted directory scope. It has no execution,
history or write API. Report's background-only wake snapshot combines it with
record binding lookups from the same host snapshot, without exposing a task-enumeration tool to the model.

## Other plugin categories

Application collections may declare pure `RecordIndex` extractors. Thread tag extensions name the collection index keyed by ordinary source Thread ID. Incremental effects supply changed live sources and explicit removals. A full effect supplies all live sources. The host
maintains these against exact immutable snapshots; `Records.LookupIDs` and
`Records.Count` share the collection-level authority of `Records.List`, while
avoiding unrelated record-body reads. They add no database or cross-plugin access.

- [Application host](../../hosts/applicationhost/README.md): records, transactions, projections and background participants, declared in [application.go](application.go) and [capabilities.go](capabilities.go).
- [Context host](../../hosts/contexthost/README.md): Moku-only context collection, declared in [context.go](context.go).
- [Native Plugin API](../../../app/macos/Sources/Shared/PluginAPI/README.md): Swift presentation and Sidecard contracts.

The interfaces and generated-metadata policy above are implemented contracts.
No metadata or complete native-Harness interaction replay is configured here.
The Codex terminal-state property covers only its declared reducer domain.
See the [verification index](../../../tools/verification/facts.md).

`MokuDelivery` represents either a wake-producing terminal fact or a lazy internal
system notification. `Lazy` forbids starting an execution solely for that delivery;
`Notification` is its text, and `Sequence` preserves committed order. Core's exact
`ErrMokuIdle` guarantees no input consumption at an idle/ended admission boundary.
An interrupted terminal can carry its acknowledged `UserAction` lifecycle event.
Chief receives that event alongside its thread observation. The notification text
is carried independently of the triggering user message.
The shared direct-to-thread formatter in [moku_notification.go](moku_notification.go)
preserves admission-only semantics and bounded previews for both durable and live
notification consumers.

`SendRequest.FollowUpOnly` forbids a Harness from creating a new execution if the
captured target ends before its own admission lock. An exact
`ErrFollowUpUnavailable` proves no input retention or dispatch, without asserting
durable terminal settlement. Core keeps that lazy notification queued instead of
reserving a successor. The default is false, preserving other input sources.

`ThreadCapabilities.FollowUpOnly` advertises safe native active-only steering.
Codex advertises it; Claude, Pi and OpenCode defer lazy-only sends because their
native input paths cannot prove that a finishing race will not start more work.
They still receive queued notices with the next independent input.

`SearchPassageAdapter` optionally exposes exact public completed-execution text
with execution IDs for the Agent `grep_threads` capability. Only public text
from completed executions is disclosed; internal inputs and tool payloads are excluded.
Unavailable passages carry no text and require an explicit retrieval coverage
issue. Core never interprets opaque Harness state to infer locators. Empty IDs
remain unavailable.

`DispatchOptions.DispatchSchema` declares an adapter's static ordinary creation
arguments. `ResolveSettingsRequest.Dispatch` identifies conversion of an explicit
request for native execution. [Published configurations](../../services/dispatchconfig/README.md)
supply available values to the settings panel and coordinator. Settings adapters
implement `ThreadModelSource` so Core can compare resolved native settings
against a task role's exact provider/model choice before committing its Thread.
`ExplicitThreadModel` reads the selector for adapters that store `model` and
optional `provider` at the top level.

`SettingsPresentationRequest.ExecutionProfile` identifies Chief and background execution editors, including independent previews. These editors can depend on model availability filtering to finish before the returned choices become actionable.

`SettingsRequest.RoutingCatalog` selects the adapters' complete-enumeration
diagnostic path. Its source evidence describes native acquisition.

`Injection.AdmitNewExecution` is an in-process, non-serialized authority callback
used at Runtime's final Moku execution reservation boundary. It must not reopen
handles or acquire coordinator queues from that boundary. Source evidence
in `CompleteModelCatalog` is distinct from its enumeration marker. A true source
assertion requires an authoritative native completion/provenance contract, never
only a nonempty list. Each native snapshot retains its own evidence; ordinary
model validation may use enumeration data without asserting remote completeness.
Moku routing also accepts successful nonempty native enumeration under the current
policy; source evidence remains informational, not an admission prerequisite.

`AccountUsageReader` lets a Harness handle an explicit Chief account-usage query.
The call receives the execution’s context and Chief workspace directory. The
returned JSON enters the tool transcript, so the adapter must select only the
quota fields intended for Chief. [Tool contract](../../services/moku/README.md#tools-and-creation)

`MokuMessageTelemetrySource` supplies account evidence scoped to an outgoing
message. Its send-time read must validate local identity and keep remote I/O
in the background. Moku can warm the provider through `MokuContextContributor`
and requests the message-scoped text when composing each send.

## Role history on a native input

`SendRequest.Handoff` carries quoted business records alongside one native
user input. Codex encodes them in the input to its turn RPC, Claude in a user
content block, Pi in its prompt message, and OpenCode in the POSTed prompt
text. The host prepares trusted instructions, scoped tools and current context
independently. The four role-capable adapters retain the original input for
their local user rows. Antigravity supports ordinary tasks.

`InputDelivery.BeforeWrite` fences the actual native write.
`InputDelivery.Accepted` identifies the input the target accepted. Codex uses
the turn RPC reply, Pi the prompt RPC response, OpenCode the prompt request
response, and Claude the UUID of the replayed user message or matching root
command start. `SendRequest.Admitted`
identifies a locally retained input. A process or transport failure can leave a
durable local admission and an unknown delivery outcome.

The [encoder](role_history.go) selects recent records by stable identity and
preserves their order. The escaped history block has a 16 KiB ceiling and
holds up to 32 records. The current input and context have priority. The
attachment allowance covers the base64 size of each known local file and
keeps a minimum reserve for each attachment. The host omits history when
the current input consumes the budget. A clipped text field carries a truncation
flag. These byte limits are conservative transport budgets, independent of a
provider tokenizer.
