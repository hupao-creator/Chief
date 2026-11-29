# Optical button balance

Design study for icon-bearing buttons. Every sample uses production type, icon,
palette and chip components; only the spacing being compared differs.

```sh
python3 demos/optical-button-balance/build.py --open
python3 demos/optical-button-balance/build.py --capture
```

`--capture` renders the comparison window in isolation and writes
[evidence/optical-balance.png](evidence/optical-balance.png). It is not a test
suite.

The first row compares capsule `Continue` buttons with equal 16/16 layout
padding, an optically trimmed 16/13, and the opposite 16/21. The arrow glyph's
ink is 14/24 of its view box, so equal padding leaves about 19pt of visible air
on the arrow side against about 17pt on the text side; 16/13 brings both to
about 16pt. The second row keeps the Overview filter chips at production
metrics: their folder glyph carries about 1.2pt of bearing, so the equal insets
already read as 17.6pt leading against 16.9pt trailing and a 0.7pt trim is not
visible. The production chip is a Liquid Glass capsule, which does not composite
into an offscreen still, so the captured row uses a static capsule substitute
while the type, glyph, unread badge and metrics stay production. The third row
compares the onboarding primary action's label-to-arrow
gap: 15pt detaches the arrow from the label, while 8pt makes the label and arrow
read as one unit.

Conclusion: only the onboarding primary action changed, from a 15pt to an 8pt
label-to-arrow gap. Icon-only circular controls are centered and stay unchanged,
and the Overview filter capsule keeps its production insets.

Requires the repository macOS/Xcode toolchain. This preview has no automated
correctness acceptance gate; it does not install or replace the production app.
