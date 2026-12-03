# Moku thinking visual study

```sh
python3 demos/moku-thinking-orbit/build.py
open .build/moku-thinking-orbit/MokuThinkingDemo.app
```

`--skip-build` reuses current production objects. `--output` accepts only a
`MokuThinkingDemo.app` path inside this checkout's `.build`; the builder refuses
to replace its running app. It compiles local Swift sources, independent of any
other checkout.

The default Electron study and the native capsule contour study use this
directory's historical renderers and fixture reasoning text. The capsule study
mounts its contour over the production Dock.
Pause-input, pause-animation, short-text, new-paragraph and theme controls operate
fixture clocks. Production geometry, glass, blink and running feedback come from
current modules. No model/runtime correctness or physical-frame claim follows
from viewing the study.

Requires the repository macOS/Xcode toolchain. This preview has no automated
correctness acceptance gate; it does not install or replace the production app.
