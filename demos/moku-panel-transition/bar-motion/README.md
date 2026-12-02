# Chief Bar shell and identity playback

A compositor-driven mark in an unused corner keeps ScreenCaptureKit sampling the settled shell and the main-thread holds. The measurements exclude that corner.

This native replay mounts two Dock seats in one nonactivating macOS window.
The reference compiles the shell and identity from
`909a57d84e23e231eaed583ca4ef89da873cdd67` with the resident character from
`e94904475e145ff6f11f4ebc93664cff40b7aa0c`, the combination used for the
original shell comparison. Both sides use the current
workspace model and isolated offline conversation. The replay drives route
changes directly and omits keyboard shortcut handlers from the reference.
The Harness visit uses the registered Codex mark.

Use a graphical session with current-process ScreenCaptureKit recording.
The analysis requires Python, OpenCV and NumPy.

```sh
python3 demos/moku-panel-transition/bar-motion/run.py .build/bar-motion
python3 demos/moku-panel-transition/bar-motion/check.py .build/bar-motion
```

The recording covers history and input opening, closing and reversal after
160 ms, plus both directions of the identity flip. The final three openings
hold the main thread for 230 ms. The eye centers or edge-on mark must take
at least three different displayed positions or areas during the hold.
The runner saves the paired window movie, event times, fixture revision,
collector digests and executable digest. Optical analysis saves the sample
counts, largest eye steps and editor offsets to `optical.json`.

The capture uses two device pixels per point. For eye tracking the frames are resampled to logical points. The eyes must stay visible during each shell visit
within three samples of the reference. A single step of 45 points or more
exceeds the allowed travel unless the reference itself moves farther in
the same recording. The placeholder and adjacent control are matched to
their settled image as they appear. Their matched position may differ by
at most one point on either axis. The text, attachment and send action must each cross 50% contrast before the reference and complete their 10–90% fade within 140 ms. Across the common capsule interior, median tile brightness after 390 ms may depart from the settled background by two levels or one above the reference excursion. Both the full and interrupted history fold must keep the bottom highlight within the reference’s maximum device-pixel thickness across the central flat section. After 680 ms the collector checks the bottom rim and its shadow across 320 columns. A single row may change by at most two gray levels between frames or one level above the reference peak. The optical comparison exercises an
Overview window with fixed English or Chinese system text geometry, an
offline latest page and the ordinary keyboard input. The
[interaction replay](../remaining/README.md) covers native focus and IME.
The [Dock contract](../../../app/macos/Sources/Host/MokuScene/README.md#dock-and-composer)
describes the visible behavior.
