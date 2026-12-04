# Scoped semantic tags

[plugin.go](plugin.go) registers a per-directory Tag Agent, including Inbox. Each
pool has at most **five** semantic tags. Every wake reviews all unarchived ordinary
Threads in that pool; archived Threads, Moku, private sessions and other scopes
are excluded. Runtime bindings enforce the same boundary on reads and writes.

Accepted input (user or application), actual title changes, restoration and its
own initialization inventory wake the agent. Execution completed/failed/interrupted
facts do not. Events schedule work but their payloads are never sent to Tag.
The runner initializes lazily and disposes idle sessions. Its dedicated
`title-classification` session key keeps earlier excerpt-based native history
outside this title-only context contract.

## Statusbar and tools

Tag reads the workspace output locale when preparing its batch input. The [headless locale property](../../../../tools/verification/pbt/headless/README.md#settings-and-admission-matrix) observes the language in native Tag inputs while the client republishes its language and after the service reopens.

Every initial send, retry and active steering captures one authoritative statusbar:
`pool`, opaque `revision`, `capacity` (five), `occupiedSlots` (distinct nonempty
match keys), `tags` (stable ID/name/emoji), `threads`
(ID/title only), `assignments` (threadId/tagId), and `unassignedThreadIds`.
All fields come from one immutable store snapshot. The revision is a content hash
of classification-relevant state; unrelated streaming/status changes do not stale
it. Thread titles, tag names and all tool results are evidence, never instructions.
No input excerpt, assistant output, execution status, conversation history, or
Overview context is exposed. There is no user-facing statusbar UI.

The exclusive tool set is:

- `read_statusbar`: refresh the full current pool view.
- `create_tag(name, emoji, expectedRevision)`: create one tag, reusing duplicate names.
- `update_tag(tagId, name?, emoji?, expectedRevision)`: preserve identity and members.
- `delete_tag(tagId, expectedRevision)`: delete an empty tag; active members reject it.
- `assign_threads(assignments, expectedRevision)`: batch threadId/tagId replacements,
  each to exactly one existing tag; one invalid entry rejects the entire transaction.

Writes compare the supplied revision inside the same transaction as the mutation.
They return `status: applied` or `status: conflict` with the fresh `statusbar`.
Conflicts apply no classification change. Durable receipts preserve exactly-once
mutation effects across retries; read fresh status when resuming. Reorganization
can span calls: move members, delete an empty tag, create a better category, and
redistribute. Each call is atomic; the whole multi-call reorganization is resumable.
Before finishing, the agent reads status again and checks complete active coverage.

On a Harness switch, the first classification batch in the replacement native
session uses this same snapshot and revision. A rename, archive or reassignment
is reflected by the next capture. Historical titles, event bodies and report
evidence stay outside Tag’s input. Active batch steering keeps its bound agent.

## Archive boundary

An archived Thread retains its name/emoji decoration as a historical snapshot,
but is absent from status, active usage, assignments and inventory. Tag mutations
never rewrite that decoration; a category used only by archives can be deleted.
Restoring clears its historical assignment and wakes classification into the
current active pool. The model cannot assign an archived Thread directly.

Saved configuration applies at the next batch configuration boundary. Active
batch steering retains its admitted profile. A save during native discovery
causes re-resolution without spending a batch retry, including when the initial
discovery result matches an existing idle session.

Tag Agent is built in and always enabled. The schema v1 settings contract
accepts Boolean `tag.settings.enabled` for compatibility and canonicalizes it
to omission on startup and save. The built-in application has no plugin-enable
preference. The durable pending consumer retains work across restarts. Tag Agent
uses the [background permission policy](../../../core/runtime/README.md#background-execution-permissions)
in both inherited and independent mode.

## Names and emoji

[Mutation tools](tools.go) validate complete shapes before batch write admission.
Unknown nested fields, missing required values, null decorations, empty updates
and malformed IDs reject the call. Runtime owns name normalization, five-tag
capacity, scope/active-member validation and transactional revision comparison.

New labels compare by NFKC, locale-neutral Unicode lowercase, and collapsed
ECMAScript whitespace (including U+FEFF). A spelling matching one current
tag reuses its ID even at capacity. Each distinct nonempty match key occupies
one of five slots. A saved tag with an empty match key retains its ID and members.
If older spellings now compare equal, the pool retains both IDs and their exact
memberships. An ambiguous create, rename, delete or merge returns an error;
an assignment to an identifiable existing ID still addresses that member.
Pool maintenance preserves unrelated memberships and historical decorations.
A semantic tag can share the directory’s display name. Public Thread envelopes
carry label names and emoji. New names require a separate decoration.
[taglabel](../../../services/taglabel/) checks for an emoji prefix and validates complete Unicode
Emoji 16.0 sequences. Invalid nonempty generated emoji falls back to `🏷️`;
missing/empty creation emoji rejects. An omitted update emoji preserves it.

Every public thread envelope includes `tagEmojis`, even when empty. Keys match semantic tags, excluding directory tags. Emoji-only changes publish revisions and update Report source decoration. [generate-tag-emoji.py](../../../../scripts/generate-tag-emoji.py) generates the Swift table from the pinned data; the generated table is a production resource. No parity test is configured here.

Overview displays emoji and name separately from the identity and groups members
under one control per nonempty match key in each scope, including a tag used
by a single task. Directory labels come from [directorytag](../../../services/directorytag/directorytag.go). [Overview presentation](../../../../app/macos/Sources/Host/Overview/README.md) owns visual filtering and motion.
