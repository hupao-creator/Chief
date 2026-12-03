# Application icon source

The packaged Mac app uses the [Liquid Glass icon artwork](../../../design/chief-app-icon.png),
a 1254 × 1254 PNG generated with OpenAI ImageGen from
[Chief's illustrated logo](../../../design/chief-logo.webp). It shows the black
skillet tossing symbols for Codex, Pi and Claude Code on a warm glass tile.
The agent marks identify their respective products. The README uses the
1024 × 1024 illustrated logo.

The [Overview idle illustration](../Sources/Shared/PluginUI/Resources/ChiefOverviewIdle.png)
was generated with OpenAI ImageGen using the illustrated logo as its image reference.
The three agents rest inside the skillet. A warm ivory outline separates the
dark pan from dark window backgrounds. The cropped 624 × 272 RGBA PNG supplies
the artwork for the Running and Completed filters’ empty states.

The loading skillet uses five transparent PNG layers extracted from the same
1024 × 1024 logo. The pan, Codex, Claude, Pi and the pair of motion strokes
retain their source-resolution paint and have a fine warm outline. The
[native loading view](../Sources/Shared/PluginUI/Design/NativeSurfaceLoading.swift)
composes and animates those layers at the view's display scale. Workspace
startup draws the bowl and handle from the Overview idle illustration. Its rim
separates the tossing and sleeping agents during admission.

[`generate-app-icon.swift`](generate-app-icon.swift) resizes the Liquid Glass PNG with
ImageIO and packages the representations with the macOS `iconutil` tool.

From the repository root, regenerate with the macOS command-line tools:

```sh
mkdir -p .build/app-icon
xcrun swiftc -module-cache-path .build/app-icon/ModuleCache \
  app/macos/build/generate-app-icon.swift -o .build/app-icon/generate
.build/app-icon/generate design/chief-app-icon.png app/macos/build/AppIcon.icns
```

The iconset includes 16, 32, 128, 256 and 512 point images at 1× and 2×. PNG
encoding can vary across macOS toolchains; compare decoded pixels when checking
reproducibility across versions. Development, demo, production and alpha packaging copy
this same `AppIcon.icns` to `Contents/Resources/AppIcon.icns`, referenced by
`CFBundleIconFile=AppIcon`. Alpha packaging copies the bundled icon to
`.VolumeIcon.icns` at the HFS+ volume root, sets its custom-icon flag and applies
the same artwork to the local DMG file through AppKit.

To inspect the encoded representations without launching or replacing an app:

```sh
iconutil --convert iconset --output .build/app-icon/preview.iconset \
  app/macos/build/AppIcon.icns
sips -g pixelWidth -g pixelHeight -g hasAlpha \
  .build/app-icon/preview.iconset/icon_512x512@2x.png
```

Use a fresh output directory for each extraction. Inspect both the 1024-pixel
master and small Dock/Finder sizes; the outer padding must stay transparent.
