# Offline Noto badges

The [Overview Thread badge](../../app/macos/Sources/Shared/PluginUI/Cards/NotoThreadBadge.swift)
and the shared [standalone glyph](../../app/macos/Sources/Shared/PluginUI/Cards/NotoEmojiGlyph.swift)
read the complete [Unicode Emoji 17.0 Thread sequences](../../internal/core/plugin/metadata.go)
from the signed PluginUI resource bundle. Release builds copy the checked-in
index, stills, loops and [credits](../../app/macos/Sources/Shared/PluginUI/NotoBadges/NOTICE.txt).
Super Thread reports, stopped Agent Threads and every standalone UI emoji
(tag chips, the left rail, conversation headings, cited execution rows and
coverless Super Thread covers) share the same resting artwork.
A shared async loader reads the index, stills and animations on first demand;
packs are opened independently, so still-only surfaces never read the animation
pack. The packaged index contains the exact fully-qualified sequences. Additional
accepted tag/report spellings resolve through a unique FE0F-free alias in the
same index; the original text is preserved and no alias assets are packaged.
Missing, unsupported or not-yet-decoded sequences keep the system emoji.

## Packaged inventory

The complete offline directory, including notices, is 68,442,345 bytes.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `index.json` | 381,714 | `1fd32773375f7f463580a7dbcb210eb0d3256851d3154d11ef20f521ab7bd775` |
| `stills.pack` | 10,763,990 | `542cd6104c3a74c86aa4c04b14a6e1773bab7fbce66261070de85834864d2e23` |
| `animations.pack` | 57,257,666 | `b31d483bbf3243d674c9d479d2ef351ee5abc30fd63447f76c75ddaa5e92f736` |

## Inputs

- The 2D Noto Color Emoji v2.057 CBDT strike supplies static artwork for all 3,953 supported sequences. HarfBuzz shapes each full sequence independently, including the nine components. Identical upstream font glyphs share one PNG range. [Pinned Google font](https://github.com/googlefonts/noto-emoji/blob/e20cbc2bbec1926686be9f9bee7d1d2cfa1fea0e/2D/fonts/NotoColorEmoji.ttf)
- The official gallery's 2D animation field selects 881 sequences. Match its RGI names to fully qualified Unicode spellings using the full scalar list, allowing presentation-selector differences. The 881 source hashes pin the files even if the CDN changes. The gallery data at `data/emojis_data.js?v=20260916_v7` has SHA-256 `2a760b4a857ad5c3f42320bf1114d9e225fd4dddc0a514357a591da1e134783d`. [Google gallery](https://googlefonts.github.io/noto-emoji-files/?view=docs) · [Animation source lock](animations.sha256)
- The 3,072 other sequences use their Unicode subgroup for motion. A failure to open an official loop leaves the resting image on screen. [Unicode subgroup data](https://www.unicode.org/Public/17.0.0/emoji/emoji-test.txt)

## Regeneration

Use Python with Pillow, fontTools, HarfBuzz's `hb-shape`, `webpmux`,
libdeflate 1.25 and Xcode.
The input directory contains `NotoColorEmoji.ttf` from the pinned revision,
`emoji-test.txt` from Unicode 17.0 and `gif/<code>.gif` for every row of
the source lock. Fetch each GIF from
`https://fonts.gstatic.com/s/e/notoemoji/latest/<code>/512.gif`. The
copyright and registered-sign GIFs use `00a9` and `00ae` as their CDN
directory names. Keep their fully qualified filenames locally.

```sh
python3 scripts/noto-badges/generate.py /path/to/inputs \
  --libdeflate "$(brew --prefix libdeflate)/lib/libdeflate.dylib"
```

The generator checks the font, Unicode data and GIF hashes. It removes four
transparent font-padding columns on each side of the original 128px square.
Each still uses libdeflate level 12 to recompress PNG image data when that
reduces its size. The filtered scanlines and other PNG chunks remain intact.
For motion, it composites each source frame at full size, averages pixel
coverage to a 64px square, encodes color at WebP quality 78 and verifies
every resulting alpha plane and delay. When the encoder coalesces frames
or alters alpha, it muxes individually encoded frames with the original
delays. Core Animation reads those delays from WebP.

Static art occupies 22pt inside the 44pt badge. The eight preview-calibrated
loops retain their measured canvas sizes. For the other loops the generator
matches their median longest ink extent to a 21pt system glyph measured at
4× with alpha above 64/255. One fixed canvas per loop, rounded to 0.25pt
and bounded to 18–32pt, leaves room for expressions to change shape.
Regeneration was calibrated on arm64 macOS 27.2.1.

## Download verification

Use `make alpha` to build the HFS+ UDZO disk image. Mount it read-only, then run
the verifier against the app on the volume. It checks runtime membership,
exact file hashes, pack bounds, all PNGs and every WebP frame. With the
original inputs, it compares all frame delays and resampled alpha planes.

```sh
python3 scripts/noto-badges/verify.py "/Volumes/Install Chief Alpha/Chief Alpha.app" --inputs /path/to/inputs
```

The [mounted Overview cases](../../tools/e2e/README.md#agent-thread-running-badge)
observe the running and stopped card, its rim and the static image under Reduce Motion.
