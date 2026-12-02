# Overview card transition comparison

The live macOS app shows two copies of Chief's offline Checkout demo side by side. Shared buttons select Payments, open API Platform, add a 130 ms main-thread stall during the Payments transition, reverse an in-flight selection, or restore all cards. Each pane has its own mounted filter registrations, canvas and card state.

Run this on an Apple silicon Mac with Xcode 26 or later. The builder acquires Chief's shared host and desktop leases and stages a separate app with its own resources in a fresh destination.

~~~sh
python3 demos/overview-card-comparison/live.py /tmp/chief-overview-preview
open /tmp/chief-overview-preview/OverviewMotionDemo.app
~~~

The builder exercises the five action handlers in a nonactivating window. It checks that the two canvases reach the same mounted identities and that the destination counts are 3, 10, 3, 3 and 12. The live preview runs both canvases on the same main thread. Its shared pause starts after both canvases announce the start of the selected transition.

## Recorded comparison

The [recorder](Recorder.swift) runs the two drivers in separate processes with the same Release build, 1280 × 860 point window, appearance, fixture and warmed filter traversal. It invokes the production registrations for each mounted filter. Both drivers receive the [canvas choreography](../../app/macos/Sources/Host/Overview/README.md#layout-motion-and-input). The comparison build flag exposes the original timeline renderer and emits a receipt when the frozen layout starts its clock.

The capture includes the replay's window and its wallpaper on a Retina display. The source requests 60 Hz. During the load scene each process pauses its own main thread for 130 ms approximately 105 ms after the canvas starts. During the reversal the Payments selection follows the return to Checkout by about 170 ms of admitted animation. The recorder retains native video timestamps, control receipts, placements and the interruption boundaries.

~~~sh
python3 demos/overview-card-comparison/record.py /tmp/chief-overview-take \
  --wallpaper /path/to/wallpaper.jpg --display-id 12345
python3 demos/overview-card-comparison/align.py /tmp/chief-overview-take
python3 demos/overview-card-comparison/measure.py /tmp/chief-overview-take
python3 demos/overview-card-comparison/edit.py /tmp/chief-overview-take /tmp/chief-overview-edit
~~~

Supply the ID of an available 2× display with at least 1920 × 1080 logical points, or pass a recording helper with `--virtual-display` in place of `--display-id`. The helper must print the CG display ID and keep the display online until it exits. The recorder restores ownership on exit. The alignment and edit use ffmpeg and ffprobe. Measurement also requires OpenCV and NumPy, and editing uses Pillow.

The editor aligns the first recorded bright marker for each activation. It retains still frames over gaps in the variable-rate source. The quarter-speed segment repeats the original frames. The optical measurement follows the left edge of the blue Wallet report inside the central canvas. Recorded pixels and mounted state describe this fixture. A single before/after take supplies no calibrated population latency or whole-app input guarantee.
