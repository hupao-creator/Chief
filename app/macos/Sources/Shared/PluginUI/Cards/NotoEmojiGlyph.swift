import SwiftUI

/// A standalone emoji rendered from the bundled Noto artwork.
///
/// The system glyph stays in the layout and remains visible until the shared
/// loader has decoded this sequence, so tag chips, headings and report covers
/// never reflow around an asynchronous image swap. Failures and unsupported
/// sequences keep that system fallback.
public struct NotoEmojiGlyph: View {
    public let emoji: String
    public let size: CGFloat
    private let loadsWhenDisplayed: Bool
    @State private var loaded: NotoBadgeArtwork?

    public init(emoji: String, size: CGFloat) {
        self.emoji = emoji
        self.size = size
        loadsWhenDisplayed = true
    }

    /// The identity flight renders a frozen compositor copy. It may use an
    /// artwork the visible surfaces already decoded, but must not start I/O.
    init(emoji: String, size: CGFloat, loadsWhenDisplayed: Bool) {
        self.emoji = emoji
        self.size = size
        self.loadsWhenDisplayed = loadsWhenDisplayed
    }

    public var body: some View {
        let artwork = displayedArtwork
        Text(verbatim: emoji)
            .font(.system(size: size))
            .opacity(artwork == nil ? 1 : 0)
            .overlay {
                if let still = artwork?.still {
                    Image(decorative: still, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .allowsHitTesting(false)
                }
            }
            .task(id: emoji) {
                guard loadsWhenDisplayed, !emoji.isEmpty else { return }
                guard let artwork = await NotoBadgeCatalog.shared.artwork(for: emoji),
                      !Task.isCancelled, artwork.emoji == emoji else { return }
                loaded = artwork
            }
    }

    private var displayedArtwork: NotoBadgeArtwork? {
        if let loaded, loaded.emoji == emoji { return loaded }
        return NotoBadgeCatalog.cachedArtwork(for: emoji)
    }
}
