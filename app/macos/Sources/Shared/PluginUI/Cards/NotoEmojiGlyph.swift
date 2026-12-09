import ChiefCore
import SwiftUI

public extension EnvironmentValues {
    /// Scrolling tag surfaces clear this while the glyph is outside their
    /// viewport. A hot cached still still renders; only new work is gated.
    @Entry var notoEmojiLoadingVisible = true
    /// Window/workspace exposure. Noto display statistics and new still work
    /// stop while the hosting window is hidden or occluded.
    @Entry var nativeEmojiDisplayVisible = true
}

/// A standalone emoji rendered from the bundled Noto artwork.
///
/// The system glyph stays in the layout and remains visible until the shared
/// loader has decoded this sequence, so tag chips, headings and report covers
/// never reflow around an asynchronous image swap. Failures and unsupported
/// sequences keep that system fallback.
public struct NotoEmojiGlyph: View {
    private struct LoadKey: Equatable {
        let emoji: String
        let visible: Bool
    }

    private struct DisplayKey: Equatable {
        let emoji: String
        let visible: Bool
    }

    public let emoji: String
    public let size: CGFloat
    private let fixedStill: CGImage?
    private let frozen: Bool
    private let loadsWhenDisplayed: Bool
    private let usageSurface: StaticString?
    @State private var loaded: NotoBadgeArtwork?
    @State private var displayedEmoji: String?
    @Environment(\.notoEmojiLoadingVisible) private var loadingVisible
    @Environment(\.nativeEmojiDisplayVisible) private var displayVisible
    @Environment(\.nativeReadingInteractionActive) private var readingActive

    public init(emoji: String, size: CGFloat, usageSurface: StaticString? = nil) {
        self.emoji = emoji
        self.size = size
        fixedStill = nil
        frozen = false
        loadsWhenDisplayed = true
        self.usageSurface = usageSurface
    }

    /// The identity flight renders a frozen compositor copy from the source
    /// card's displayed image, even after the shared artwork cache evicts it.
    /// A nil captured image remains the system glyph; this frozen copy never
    /// consults a cache that may warm up after capture.
    init(emoji: String, size: CGFloat, still: CGImage?, loadsWhenDisplayed: Bool = false,
         usageSurface: StaticString? = nil) {
        self.emoji = emoji
        self.size = size
        fixedStill = still
        frozen = !loadsWhenDisplayed
        self.loadsWhenDisplayed = loadsWhenDisplayed
        self.usageSurface = usageSurface
    }

    public var body: some View {
        let image = displayedStill
        Text(verbatim: emoji)
            .font(.system(size: size))
            .opacity(image == nil ? 1 : 0)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .allowsHitTesting(false)
                }
            }
            .task(id: LoadKey(emoji: emoji, visible: visible)) {
                guard loadsWhenDisplayed, visible, !emoji.isEmpty else { return }
                guard let artwork = await NotoBadgeCatalog.shared.artwork(for: emoji),
                      !Task.isCancelled, artwork.emoji == emoji else { return }
                loaded = artwork
            }
            .onChange(of: DisplayKey(emoji: emoji, visible: visible), initial: true) { _, state in
                guard loadsWhenDisplayed, let usageSurface else { return }
                if state.visible {
                    guard displayedEmoji != state.emoji else { return }
                    displayedEmoji = state.emoji
                    DevDiagnostics.emojiUsage(surface: usageSurface, branch: "displayed", emoji: state.emoji)
                } else {
                    displayedEmoji = nil
                }
            }
    }

    private var visible: Bool {
        loadingVisible && displayVisible && readingActive
    }

    private var displayedStill: CGImage? {
        if frozen { return fixedStill }
        if let loaded, loaded.emoji == emoji { return loaded.still }
        if let fixedStill { return fixedStill }
        return NotoBadgeCatalog.cachedArtwork(for: emoji)?.still
    }
}
