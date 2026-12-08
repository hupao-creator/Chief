# Git worktree extensions

Git is built into agent thread cards. It has no separate overview card, archived
thread, directory-filter member, or plugin switch. Implementation lives in [monitor.go](monitor.go), [client.go](client.go), [domain.go](domain.go) and [line_stats.go](line_stats.go).

The runtime reads current ordinary thread execution directories (managed
`worktree.cwd` when present, otherwise `cwd`), including archived threads, about
every five seconds. The project base directory is not used for a managed-worktree
thread. It resolves each directory to its canonical
Git worktree, deduplicates worktree status reads, and shares the complete state
with every thread in that worktree. Subdirectories and symlinks resolve to the
same identity; linked worktrees remain independent. The directory inventory tracks task additions, moves and removals from the current store snapshot. Each distinct execution path is checked once per cycle, even when many tasks share it. A missing directory is checked again on the next cycle. Only worktrees referenced by
current thread directories are observed. Directory changes, task deletion and
confirmed missing/non-Git paths remove obsolete associations. There are no retained
discovery seeds or automatic sibling-worktree scans.

Each reconciliation uses an attempt timestamp after the latest persisted
attempt, including after a monitor restart or wall-clock rollback. This keeps
fresh observations and deletions moving forward while rejecting late batches
from earlier attempts. Each poll submits a fresh observation without a retry ID.
Worktree membership, Git facts and polling error transitions commit with their
entity lifecycle events. While facts and errors are stable, polls inside the
60-second refresh window leave the store revision unchanged. At or beyond the
window the host persists the latest attempt time and, on success, the latest
observation time. This advances the record and collection revisions without
appending an entity update to history. Calls that supply a stable request
ID retain their durable replay result, including receipts already on disk.
Clearing history retires those receipts.

The extension displays changed-file count, signed added/deleted line totals,
branch name and up to three recent files with their own line counts. Aggregate
numbers reuse the token count's rolling-digit animation. Health is available
through opacity and accessible help.

Line counts use a net tracked diff against the observed HEAD plus current
untracked text. Binary files contribute no text lines; submodule contents are
excluded. Unborn worktrees compare current files against an empty baseline.
Statistics use numstat rather than patches, a three-second shared deadline and at
most 256 individual untracked/unborn paths. Unavailable, bounded-out or ambiguous
index-deleted/untracked replacements retain null totals and a `lineStatsError`
(`too-large`, `timeout`, `unavailable` or `inaccessible`), rather than partial or
repeated totals. Added/deleted counts are always both known or both unknown;
an error cannot accompany numeric totals. File counts remain fresh if only line
statistics fail. Each monitor observation publishes status and the completed
statistics attempt together, so missing totals are unknown/failed, not pending.
The native card shows the failure reason or an explicit unknown label when
changed files have unknown totals. Known zero added/deleted totals hide the
entire extension, including binary-only, pure rename, empty-file and mode-only
changes; there are no file-type exceptions.

The same numstat read supplies nonzero text line counts for recent files. The
destination path represents a rename. Present worktree entries sort by descending
filesystem modification time. Entries without a readable timestamp, including
missing deleted files, sort after dated paths. Path order breaks ties. At most
1,024 distinct candidate paths are retained for ranking, with at most 4,096 UTF-8
bytes per displayed path. Ranking runs within the remaining statistics deadline.
One optional ranking worker can be active across worktrees. If filesystem
metadata blocks past the deadline, the monitor publishes the completed totals.
Other observations keep their totals while that worker drains. The candidate
bound also falls back to totals alone. The monitor stores at most three rows and reads no patch
text for cards.

File membership follows Git's ignore rules; generated files are not heuristically
filtered by the monitor. This repository ignores root `.scratch/`, where native
replays and local compiler caches write disposable artifacts. Other untracked
files and already tracked paths under ignored directories still count normally.

The extension appears for positive added or deleted line totals, independently
of file counts, HEAD or locally known ahead/behind commits. With unknown/failed
line statistics, changed files retain the existing error/unknown presentation.
Known zero totals, clean worktrees, non-Git directories and initial failures do
not create extensions or reserve card space. A transient read
error retains the last successful status and marks it stale. Git results do not
change thread order, tags, filter counts or archive state. Visibility changes use
the same card composition and overview layout transitions as other extensions.

The extension presents read-only status with no diff-panel action. The native
host has no dedicated Git reading route. File and diff queries remain available
on demand through the application domain; no historical patches are retained.

The service uses internal application-domain collection/query infrastructure,
without registering a Git thread type. Its built-in manifest is always enabled
and excluded from the user plugin catalog. Current observations are stored in
`git.worktrees`; the native host polls bounded metadata pages and injects typed
Git facts into every shipped Harness's shared card composer. Diffs remain
on-demand external queries rather than catalog contents.

`git.list` includes recent files when requested via `includeRecentFiles`. The
field is optional in stored snapshots, so a saved summary is readable before its
next successful observation. Callers without the option receive the summary
shape.

Git commands remain read-only, cancellable, timeout/output limited, with a shared
concurrency limit of two. No fetch, index write, commit, checkout or reset feature
is exposed. Paths are authorized against fresh NUL-framed status, use literal
pathspecs, and disable external diff, text conversion and fsmonitor hooks.

See the [native card extension](../../../../app/macos/Sources/Host/Git/README.md).

`PBT-GIT-RANKING-BUDGET` exercises the statistics reader with generated
tracked-file numstat rows and a real temporary directory. A held metadata
operation simulates a stalled mount and checks cancellation, totals and
recovery after the operation completes. Native Git output, actual mount
latency and mounted card interaction are outside the generated domain.
