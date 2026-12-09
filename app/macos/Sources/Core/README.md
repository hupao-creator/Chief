# Native runtime client

[RuntimeClient.swift](RuntimeClient.swift) owns connection authority and public state. [RuntimeProtocol.swift](RuntimeProtocol.swift), [RuntimeCommands.swift](RuntimeCommands.swift), [RuntimeState.swift](RuntimeState.swift) and [JSONDelta.swift](JSONDelta.swift) mirror the [Go protocol](../../../../internal/platform/transport/README.md). [JSONValue.swift](JSONValue.swift) preserves integer tokens separately from floating-point values, including cursors and revisions sent to Go integer DTOs.

Native consumers share `JSONText` operations for ECMAScript boundary trimming and code-point prefixes. Both operate on the original UTF-16 units, preserving isolated surrogates in opaque state and identities.

The [global voice module](../Voice/README.md) uses [RuntimeVoice](RuntimeVoice.swift) for a call-scoped authenticated SDP stream. The existing live client lease and service epoch fence the operation.

The packaged development client correlates loopback commands, foreground
content and voice with [local diagnostics](../../../../internal/platform/diagnostics/README.md).
Command receipts and content identities remain independent of diagnostic traces.
Each reading subscription inherits its caller's trace or creates one. Its trace
follows the live wire across idle reuse and subsequent subscription attempts.
On an active handle, `runtime.content` distinguishes a first-snapshot timeout
(`snapshot_timed_out`), a failed subscription request (`request_failed`) and
an error event from the Runtime (`remote_error`). A revision gap, an invalid
snapshot or an unusable patch can trigger up to three `resnapshot_requested`
attempts. The first valid snapshot on each replacement wire emits
`resnapshot_received`. A fourth consecutive
inconsistency emits `recovery_exhausted`. An explicit retry emits
`retry_requested` and resets that budget. Ordinary snapshots and patches
remain quiet.

[Development emoji diagnostics](../Shared/PluginUI/README.md#native-overview-decorations)
admit sequences from the same pinned tables as Thread metadata and semantic
tag decorations. Admission precedes scalar formatting, and a supported
presentation variant retains its own code points.

Connection epochs and host identities fence callbacks. The client hydrates from a complete snapshot, applies valid deltas, and obtains a fresh snapshot after gaps. Catalog data is separate from [RuntimeContent](RuntimeContent.swift) subscriptions for full conversations, turns and execution bodies. A released ready subscription may remain live for 30 seconds in the bounded
[reading retention cache](RuntimeReadingRetention.swift) (four entries, 8MiB
accounting budget); the consumer ID retires immediately and its live wire can
transfer to a fresh reader. Idle entries continue receiving patches and expire on
stream retirement/reset, errors, gaps or budget pressure. Pending reads never
transfer. Connected reads await fresh snapshots; persisted content is an offline
fallback. The cached catalog has a distinct authority from live hydration.
Route-owned prefetch uses the same production subscription path; opening a reading view does not start an agent process.
The Chief conversation reader observes connection changes and its own content
handle. The client filters catalog and unrelated page events before delivering
to that observer, including while the fitted reader is idle in Overview.

Catalog arrays are admitted once into [persistent ordered records](RuntimeRecordCollection.swift).
An ordinary upsert copies logarithmic index paths and retains earlier event
snapshots without copying unrelated records. `JSONValue.catalog` is an internal
representation: equality, hashing and wire/cache encoding retain ordinary JSON
array semantics. A remove and upsert for the same ID in one mutation preserves
its order slot and resets the revision fence only for the first upsert. Deleting
an ID in one transaction and recreating it later appends a new slot. Explicit
ordering remains authoritative and validates the supplied complete order; full
snapshots/reconnects still validate every identity. Whole-array readers materialize
only when they request the collection. Native catalog preparation consumes the
accepted mutation identities and decodes only changed envelopes. Activity-only
mutations advance the stream revision without rewriting the offline state cache.
Mutations drained during hydration, including a pending delta reapplied after
gap recovery, carry a replay flag so consumers can update their catalog
without triggering live-only navigation.

[RuntimeSettingsReads](RuntimeSettingsReads.swift) admits settings presentation
and single-Harness installation reads before they open HTTP connections. At most
four discovery reads run per client, with one per global Harness (or Thread
editor) and FIFO admission among eligible keys. Cold defaults/Moku/application
prefetch therefore leaves room in the host's unchanged 16-request pool for ordinary commands.
Reads of an already-published ordinary presentation use the store directly and bypass native discovery admission. Cancelled queued reads never reach HTTP; active reads cancel their HTTP request.
Single-Harness detection is read-only and retains no uncertain write receipt.

Role identity generation uses a cancellable read. Each attempt can consume
model service resources, so a failed `role:generate-identity` or `role:recommend-team` call surfaces
in the editor and another attempt requires an explicit retry. [Command delivery](RuntimeCommands.swift)

A failed content release retires its owning stream so server demand cannot leak;
the reported failure retains the underlying transport code and message.

[RuntimeProcessManager](RuntimeProcessManager.swift) manages a local profile and its owned service. Start waits for an already-stopping owner to retire (up to two minutes), then reuses normal exclusive launch admission; a completed cleanup error does not permanently block reopening. [RuntimeTransport](RuntimeTransport.swift) authenticates the client over loopback.

Discovery retains private-file and profile identity checks. A failed health
probe for a dead recorded owner is stale discovery, including typed HTTP errors
from a reused port. Live-owner errors and task cancellation remain visible.
Profiles selected before directory creation compare discovery against the
directory's current canonical spelling.

[RuntimeProfileClientLease](RuntimeProfileClientLease.swift) admits a native
client before it reads retained preferences, drafts, caches or window state.
A private OS-user lock directory lives outside the selected profile and is
independent of `HOME`, `TMPDIR` and Foundation home overrides. A short exclusive
admission lock serializes path creation/canonicalization with fresh rotation;
the client then retains a shared canonical-profile lock for its whole lifetime.
Fresh takes exclusive locks for current and previous while holding admission.
All acquisitions are nonblocking, so a competing startup fails before reading
old state rather than waiting while holding another authority.

App startup retains this lease through process exit, including asynchronous
work and atexit cleanup. The exit helper and Probe acquire their own leases;
failed helper admission returns without profile-local writes. All
retained paths come from the lease's canonical profile. Multiple clients may
share a profile normally. Kernel descriptor locks release on abnormal exit;
the lock files themselves are never removed or replaced during cleanup.

[RuntimeOfflineStore](RuntimeOfflineStore.swift) and [RuntimeOfflineRecovery](RuntimeOfflineRecovery.swift) keep profile-local cached reading data, drafts and uncertain command identity. Offline reading/editing does not queue automatic sends or cancellations. On reconnect, a mutation with an uncertain response is checked by its original receipt identity; a newer draft cannot be consumed by an older completion.

Reading content uses a version 1 envelope with an optional `sourceRevision`.
All writers lock the cache directory through version comparison, atomic
replacement and eviction. A versioned entry accepts only a strictly newer
source revision for the same host, thread and scope. Entries without a
revision remain readable and accept both unversioned and versioned updates.

The client coalesces dirty catalog and reading entries for 400 ms and flushes
pending entries on close. For a private regular cache file and replacement
of at least 64 KiB, the writer can stage a filesystem clone. It compares the
encoded v1 bytes in 16 KiB blocks, updates changed ranges and resizes the
staged file. Both the file and its parent directory are synchronized around
atomic replacement. Smaller files, first writes, entries with extra
metadata such as resource forks, and filesystems without cloning use a full
atomic write. An edit that changes a field’s length can
shift subsequent bytes and increase the number of changed blocks.
The [headless cache replay](../../../../tools/verification/reading-cache/README.md)
checks the published JSON and measures process-attributed disk writes.

Draft document version 2 publishes `attachmentIDs` beside the opaque `value` in
the same atomic file replacement. Composer saves and accepted-receipt consumption
supply the exact ready attachment identities; text-only stores supply an empty
array. The Go attachment repository can retain saved input without interpreting
the native value schema. Unreadable ownership records stop collection.

The native composer keeps PNG previews in private files named by draft scope and
content digest. It synchronizes new bytes before replacing the version 2
manifest, and releases unused previews after publication under the ownership
lock. A text edit synchronously replaces that manifest with a new revision and
keeps the current attachment IDs, pending send and preview references. Inline
previews in installed Alpha drafts remain readable and migrate on a save.
Missing thumbnail bytes do not prevent recovery of text or staged files.

A same-Thread execution continuation can move an editable draft between exact
execution scopes under the same exclusive ownership lock. Publishing the
destination commits the move. If the client exits during the transfer, readers
can still locate the draft in the source or the committed destination. Its
attachment references remain visible to collection throughout. The move pins
the merged attachments for the destination editor before releasing the lock,
so another process can replace its saved draft immediately.

`loadRetainingAttachments` reads and pins saved files under the shared
`ownership.lock` gate. Each restored draft and pending submission holds an
independent token; a process reference file aggregates only its live tokens.
Another client's saved-draft replacement cannot revoke an in-memory owner.
Token updates take the shared gate. Composer revision checks and atomic draft
replacements take the exclusive gate, as does collection. The draft envelope
retains ready IDs for both the submitted input and the editable successor.
A separate nonblocking lock per draft scope spans dispatch and receipt
consumption. Local review of an interrupted send acquires that same lock.
Process exit releases the lock while the original input remains on disk.
A saved Composer handoff names its initial command before dispatch. After a
lost response, a fresh Host can look up that ID or its continuation phases.
A completed fork alone still requires the original continuation context.
Normal disposal and send completion release their tokens. Failed final persistence conservatively retains its token until process exit.

Equal keys in different scope kinds and different keys in
the same kind remain distinct; a missing scope stays absent.

[RuntimeCommandJournal](RuntimeCommandJournal.swift) serializes command identity
changes across clients and processes with the same exclusive ownership gate
used by Go attachment collection. Every
insert, status update, acknowledgement and handoff reads the current journal
inside that lock; restored client snapshots never replace the whole file.
Recovery only updates an existing matching identity, and an older pending or
unknown response cannot overwrite an accepted/rejected outcome. Admission and
outcome reads refresh each client's derived maps. Invalid storage, lock failures
and failed writes stop new mutations, including when a write may have reached
disk before reporting failure. The lock file is never removed during cleanup.

Command-journal version 1 records always include canonical `attachmentIDs`,
persisted before a draft command is submitted, including a fork handoff's new
follow-up. An uncertain command can still be waiting before Thread retention, so
its receipt owns the files through the existing forget or acknowledgement
boundary, including after client process exit. A handoff publishes the successor's
exact file references and its `forkReceiptID` in the same transaction.
Only a new admission can create a record; late lookups or results cannot recreate
a receipt another client has consumed. The transaction also decides whether an
identity was already admitted, so a concurrent insertion cannot bypass receipt
lookup. Missing or malformed ownership fields block new writes and collection.

Execution continuation uses `invoke(... retainingReceipt: true)` with an explicit
command ID. A successful result remains in the durable command journal until
its caller consumes the matching draft. Acknowledgement waits only for that
receipt's own active command; unrelated reads/writes do not prevent cleanup.
Composer writes the settled draft and its receipt cleanup ID in the same
transaction. A live or reopened owner can finish journal acknowledgement and
remove that marker. Both operations are idempotent. The next draft stays editable
throughout cleanup. `resolveCommandReceipt` is query-only:
unknown, pending, expired and indeterminate outcomes never fall back to invoke.
This is deliberately distinct from explicit same-ID invoke retries, which the
general client API can admit after an unknown receipt.
Unconsumed fork/follow-up identities block different fork/follow-up request keys,
including while the first command is active. Moku submissions have an independent
barrier. The same admission rule runs synchronously on the client actor and again
inside the journal transaction, so another client cannot pass a stale check.
These are conservative profile-wide barriers; unrelated continuation work on
that profile can be paused too. An accepted fork hands ownership to its follow-up
by replacing the predecessor receipt with the successor in one transaction,
before the follow-up reaches HTTP. The successor retains the original accepted
fork's receipt identity. Even a definitely rejected follow-up still protects
that fork; only a caller holding its original continuation context can replace
the rejected attempt with a new follow-up. Reopening never treats that rejection
as permission to fork again. Default outcome acknowledgement also preserves an
accepted fork and its successor lineage; dismissing either requires explicit
resubmission permission. A failed replacement retains its predecessor and
cannot transmit the follow-up.
Reopening without the original continuation context never guesses a new target
from catalog state. Receipt lookup/retention cannot establish exactly-once native
effects after a host crash or expired outcome; the UI keeps the draft and blocks.

[RuntimeHostFiles](RuntimeHostFiles.swift) owns authenticated upload/download and host-file capabilities. Files are selected on the Mac or transferred through the local service. Arbitrary client filesystem paths are not interchangeable with approved host references.

[RuntimeAttachmentLease](RuntimeAttachmentLease.swift) retains one exclusive
`client-attachment-leases/<uuid>.lock` per local profile and native process.
Connections carry its identity through the authenticated transport, protecting
completed staging before a draft is saved. Client close and reconnect keep the
process lease; normal or abnormal process exit releases the kernel lock. An
import requires client draft storage and the runtime's canonical profile to
match. A collector racing lock creation cannot make a detached inode a valid
owner. Accepted sends release staging only after durable draft consumption;
Thread, fork and private-session references remain independently retained.

Uploads open without blocking and validate the file descriptor before copying,
so special files cannot trap a cancelled import. Regular-file symlinks remain
supported; identity and modification checks reject replacement during copying.
Downloads retain the validated host basename, including `.partial`.
Directory-list entries use their own host, target and entry name for UI identity,
so distinct symlinks to the same target retain stable labels after redraws.

Native navigation and drafts belong to the workspace. [Desktop preferences](../Host/Shell/DesktopPreferences.swift)
serialize writers on the profile directory. Each writer reads the current
`desktop-preferences.json` under that lock, edits the requested field, then
atomically replaces the file. General preferences, interactive navigation, onboarding and report visits
try the lock immediately. During contention the window continues to handle
input while a background task waits. Queued edits run in order against the
latest durable state when the lock becomes available. A report visit edits its
own report key. Choosing Running clears the remembered semantic tag for that folder, and choosing a tag
clears its Running choice. Returning to Overview clears the saved Thread ID.
An existing file with no onboarding field establishes prior use. Explicit
pending setup and legacy application opening times survive unrelated edits.
An unreadable preference file surfaces an error and retains its contents.

The native app [derives its interface settings from macOS](../../README.md#system-appearance-and-language) and publishes the resolved language for generated output through profile metadata.
Before connection, reconnection and commands (including installation discovery),
the language publisher compares the private file with its canonical JSON under
an exclusive lock on the runtime directory. Matching bytes require only a read.
A missing, different or invalid file goes through the synced atomic replacement.
Each publisher checks disk again on the next call, including after failure or
another client’s language change. The [headless output language property](../../../../tools/verification/pbt/headless/README.md#settings-and-admission-matrix) checks file identity on repeated publications and reads the language instruction actually received by Tag across batch and service boundaries.

HTTP and command rejections after handoff retain the original fork identity;
an explicit replacement preserves it until the accepted draft is consumed.
Handoff and replacement publish their exact attachment references before HTTP,
and replacing a rejected predecessor retains the successor's files with the
original fork lineage.

The [Host receipt replay](../../../../demos/moku-panel-transition/README.md#host-receipt-replay)
exercises the native timestamped ID and historical phase IDs against the Go HTTP
executor and durable ReceiptStore in an isolated profile. It drops admitted HTTP
responses and verifies lookup and same-ID deduplication. It also checks collector contention and durable attachment ownership.
Real model execution and full service recovery are outside that replay.
