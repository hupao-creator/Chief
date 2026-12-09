import SwiftUI

public extension EnvironmentValues {
    /// Scrolling tag surfaces clear this while the glyph is outside their
    /// viewport. A hot cached still still renders; only new work is gated.
    @Entry var notoEmojiLoadingVisible = true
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

    public let emoji: String
    public let size: CGFloat
    private let fixedStill: CGImage?
    private let loadsWhenDisplayed: Bool
    @State private var loaded: NotoBadgeArtwork?
    @Environment(\.notoEmojiLoadingVisible) private var loadingVisible

    public init(emoji: String, size: CGFloat) {
        self.emoji = emoji
        self.size = size
        fixedStill = nil
        loadsWhenDisplayed = true
    }

    /// The identity flight renders a frozen compositor copy from the source
    /// card's displayed image, even after the shared artwork cache evicts it.
    init(emoji: String, size: CGFloat, still: CGImage?, loadsWhenDisplayed: Bool = false) {
        self.emoji = emoji
        self.size = size
        fixedStill = still
        self.loadsWhenDisplayed = loadsWhenDisplayed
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
            .task(id: LoadKey(emoji: emoji, visible: loadingVisible)) {
                guard loadsWhenDisplayed, loadingVisible, !emoji.isEmpty else { return }
                guard let artwork = await NotoBadgeCatalog.shared.artwork(for: emoji),
                      !Task.isCancelled, artwork.emoji == emoji else { return }
                loaded = artwork
            }
    }

    private var displayedStill: CGImage? {
        if let loaded, loaded.emoji == emoji { return loaded.still }
        if let fixedStill { return fixedStill }
        return NotoBadgeCatalog.cachedArtwork(for: emoji)?.still
    }
}
