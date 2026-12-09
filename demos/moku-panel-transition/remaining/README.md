# Compact Chief eyes and input replay

Run on macOS 26 with Xcode, the resolved SwiftPM dependencies, a graphical session
and current-process ScreenCaptureKit access. Use a fresh output directory.

```sh
python3 demos/moku-panel-transition/remaining/run.py .build/compact-eyes routes routes-reduced
```

The runner acquires the shared performance and native-window leases, builds the
current Debug product and mounts the production eye layers and Dock in isolated,
non-key panels. Each visit records its PID, the foreground application and the
collector and executable fingerprints.

## Reading identity during a second hold

```sh
python3 demos/moku-panel-transition/remaining/run.py .build/identity-hold identity-hold
```

A nonactivating panel mounts the [production identity flip](../../../app/macos/Sources/Host/MokuScene/NativeMokuDockIdentity.swift).
Its six-point edge stays on the display so WindowServer presents the turn.
After the Harness mark starts turning to the eyes, the fixture issues a second
hold and keeps it active. The incoming eyes must finish the turn and release the
Harness seat while the hold is still active. A second visit reopens the Harness
during the same turn and checks that the replacement composer receives admission
with the seat occupied. `identity-hold.json` records the active animation,
plane opacities, seat ownership and admission at these transitions.
The [workspace return replay](../README.md#right-column-identity-return)
measures the whole Bar’s travel back to the center.

## Notice exits

Record the production Dock in a 720 × 360-point Overview window and analyze
the movies with Python, OpenCV and NumPy. Capture requests up to 120 samples
per second so the recorder can accept consecutive display updates.

```sh
python3 demos/moku-panel-transition/remaining/run.py .build/notice-exits notice-exit
python3 demos/moku-panel-transition/remaining/check_notice_exit.py .build/notice-exits/notice-exit
```

The fixture posts an outside click over a multiline Talk, lets a started dispatch
reach its ten-second deadline, and opens the editor over each kind of notice.
It also replaces Talk with a dispatch, opens Settings,
and redirects a folding notice into the editor or Settings. The operation data comes from local fixtures.

The checker measures the shell and the resident eyes in every recorded frame.
It requires eye pairs in at least 85% of frames and steps below 45 points on
each axis. The three colored running dots must appear below the Bar during the
expiry fold.
Each leg with a change
in size needs at least six distinct sizes and no step of half its travel. A
single-line Talk and the editor must fit the same shell. The outgoing lettering
must pass through intermediate contrast at its original position. On entry to
the editor, the old and new text must each fade through that seat with no
overlap above 15% of their settled contrast. The movies and `notice-exit.json`
retain the window images, bounds and contrast samples.

## Other visits

- `eyes` compares the compact expression layers with the original renderer at matched phases
  and during main-thread holds. It also holds the main thread across a three-expression
  reversal and an expression that overlaps a scheduled blink, and checks for distinct
  on-screen eye shapes throughout each hold.
- `routes` and `routes-reduced` mount a reply and use a fixture-scoped AX client to open the editor. The visits check first-key
  delivery, a Command-Return newline, Escape folding the default-mode editor,
  UTF-16 selection, marked-text commit and draft restoration across
  reversal and retirement. A Talk visit opens Settings, interrupts its close and uses the restored close control. `routes-offscreen` runs the same normal-motion
  interaction checks entirely beyond the desktop and records AppKit view
  bitmaps. These images document layout and do not measure composited glass.

- `settings-reveal` clicks the real Overview gear and Settings close button,
  checks that the mounted General page, native theme control and its menu stay
  dark as the replay window switches from Aqua to Dark Aqua and back,
  verifies the composing draft gate through the mounted role purpose editor,
  checks that **Save changes** transfers the committed text into the Settings
  draft, redirects a return without replacing the form, resizes during return
  and reopens a short window with Reduce Motion.
  In a tall window the replay grows the mounted Harness form and then opens General.
  `settings-heights.json` records the 1,352-point shell and its return to 900 points.
  The runner requires begin and end markers in the replay PID’s unified log
  and rejects repeated writes per frame to the Settings height preference.
  `settings-holds.json` records WindowServer display and receipt times and
  leading, center and trailing dark-pixel counts during separate 310 ms
  main-thread holds. The two outer regions must show at least three different
  counts, growing on open and falling on return. Pixels below 128/255 green
  separate the dark shell from the light backdrop throughout its 8% shade. The static white fixture
  backdrop separates the dark shell from other animation. The run retains the
  fully expanded image and measured close-button coordinates.
- `settings-return` records two normal-speed closes through the mounted gear and
  close button. One uses an 820 × 640-point window. The other opens at that size
  and resizes to 1280 × 1060 before closing. Each has a reference image of the
  idle Bar at the destination size. A corner marker changes color when Settings
  releases the modal. Recording includes the frames on both sides of that change.
  Run both commands on macOS with OpenCV and NumPy available to the analysis script.

  ```sh
  python3 demos/moku-panel-transition/remaining/run.py .build/settings-return settings-return
  python3 demos/moku-panel-transition/remaining/check_settings_return.py .build/settings-return/settings-return
  ```

  The check measures every window frame at one pixel per point. Each return needs
  a single dark shell, two eyes at least 13 points tall with four points of vertical
  clearance, and at least eight distinct widths along the fold. The last compact
  frames must match the reference bounds and eye center within three points and
  its two charcoal samples within eight gray levels. Shell and eye position may
  move by at most one point across modal release. The movies, per-frame CSV files
  and `return.json` accompany the [Settings contract](../../../app/macos/Sources/Host/Settings/README.md).
- `orbit-fade` mounts the production 168 × 44-point Dock entirely offscreen.
  Catalog fixtures start, interrupt, reverse, replace and complete executions.
  The replay advances the paused production clock by 25ms and renders the mounted orbit layers. Every visible
  sample must match the authored compact geometry, stay in phase with an
  uninterrupted peer and paint the three dots at their faded pulse opacity.
  The full-cycle visit checks the top of the lap, the landing row, the
  recovery squint and the next relay. The evidence includes
  intermediate Dock images, 1-pixel-per-point decoration rasters and
  `orbit-frames.json`. This fixture checks drawing and state, not display pacing.
- `orbit-gaze` records a 2× nonactivating window through tool replacement, a
  500ms main-thread hold, a 750ms visibility pause, interrupted retirement and rapid editor reopening.
  The catalog fixture supplies execution changes. The native visibility gate
  pauses the display clock while the window remains recordable. The movie
  and event times are in `orbit-gaze/window.mp4` and `orbit-gaze/events.json`.
  Run `python3 demos/moku-panel-transition/remaining/check_orbit_gaze.py <output>/orbit-gaze`
  to measure the dot and eye centroids. After the eye handoff, both axes must correlate
  above 0.8 in the lap, resumed, reversed and folded intervals. The check requires
  three dots and two eyes in at least 85% of each interval, within one pixel of drift
  during the visibility pause, at least three distinct eye and dot positions while the main thread is held, and no dot ink in the settled editor or idle bar.
- `tool-feedback` mounts the production Dock and delivers Codex catalog fixtures
  to its workspace presentation. The check observes painted dots, the mounted
  character and its animation input across consecutive named calls and reasoning.
  It checks the foreground call IDs and names, retirement on completion, failure and interruption, the compact waiting face for permissions and questions and the pending dispatch notification. Results are in
  `tool-feedback/tool-feedback.json`; no model or external tool runs.

The [transition study](../../../design/research/chief-bar-remaining.md) records
the separate onboarding, route lifetime, mask, Talk, Collection and identity
experiments and their limitations. Their collectors and rejected candidates are
available in Git object `9979d53b15b04243d87000e390d1d90d39d0ac6a` under
`demos/moku-panel-transition/remaining/`.

The `tag-unread` case mounts the production Overview in an offscreen panel with isolated read history. It selects Project from the header and Work from the left column. Project starts with two unread tasks, one tagged Work and one tagged Reading. The replay checks both counts with Work selected and saves the window image before reading, after a receipt, after rereading the same version and after the final receipt.

The `tag-activity` and `tag-activity-reduced` cases deny IP traffic and sample
the real Overview running and interrupted card in Work. They exercise 😂, 🧭
and the mixed-tone handshake. The foreground moves only when admitted. The rim
and upper card lip stay still. Selecting Reading retires card playback.
They locate the perforation surfaces inside Project's folder button and Work's emoji button using the controls’ production layout anchors. Once the glyph positions have settled, the replay captures fourteen frames. Every visit requires sweeping Core Animation layers and changes in the captured pixels behind both glyphs. Completing the active task removes both decorations. The nonactivating panel leaves an edge on screen for WindowServer composition. The evidence contains window images, the glyph crops, `tag-activity.json` and the button, AX and native-surface frames in `tag-activity-geometry.json`.

The `overview-badge-entries` visit selects a covered Super Thread, a completed
Codex card and an interrupted Codex card through their Overview tags. It waits
for each card to decode its own still on demand, then saves the resting bitmap
and its composited window image.

```sh
python3 demos/moku-panel-transition/remaining/run.py .build/overview-tag-activity tag-unread tag-activity tag-activity-reduced overview-badge-entries
```
