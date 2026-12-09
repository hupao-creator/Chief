import Foundation
import ImageIO

struct NotoBadgeImage: Decodable, Equatable, Sendable {
    let offset: Int
    let length: Int
    let side: CGFloat?
}

struct NotoBadgeEntry: Decodable, Equatable, Sendable {
    let still: NotoBadgeImage
    let animation: NotoBadgeImage?
    let subgroup: String
}

/// Exact resource spellings plus FE0F-free aliases. The catalog accepts more
/// presentation-selector spellings than the packaged artwork names. A missing
/// exact spelling may use its selector-free alias, but callers keep the
/// original sequence for display, accessibility, identity and cache keys.
struct NotoBadgeIndex: Sendable {
    let entries: [String: NotoBadgeEntry]
    let aliases: [String: NotoBadgeEntry]
}

/// One decoded still and the index metadata needed by animated badges. Shared
/// by every standalone emoji surface so browsing a tag or a heading can reuse
/// artwork already decoded for a card.
final class NotoBadgeArtwork: Sendable {
    let emoji: String
    let entry: NotoBadgeEntry
    let still: CGImage

    init(emoji: String, entry: NotoBadgeEntry, still: CGImage) {
        self.emoji = emoji
        self.entry = entry
        self.still = still
    }
}

/// NSCache is thread-safe. The wrapper only gives the shared instance a
/// Sendable type so a view can consult the hot cache without awaiting.
private final class NotoArtworkCache: @unchecked Sendable {
    private let cache = NSCache<NSString, NotoBadgeArtwork>()

    init(countLimit: Int, totalCostLimit: Int) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    func artwork(for emoji: String) -> NotoBadgeArtwork? {
        cache.object(forKey: emoji as NSString)
    }

    func insert(_ artwork: NotoBadgeArtwork) {
        cache.setObject(artwork, forKey: artwork.emoji as NSString,
                        cost: artwork.still.bytesPerRow * artwork.still.height)
    }
}

enum NotoBadgeCatalog {
    static let shared = NotoBadgeLoader()

    /// Opening Overview or refreshing a catalog must not read either pack.
    /// Each surface consults this hot cache before starting an asynchronous
    /// lookup; the loader fills it only after a requested decode succeeds.
    private static let artworks = NotoArtworkCache(countLimit: 128, totalCostLimit: 4 * 1024 * 1024)

    static func cachedArtwork(for emoji: String) -> NotoBadgeArtwork? {
        artworks.artwork(for: emoji)
    }

    fileprivate static func store(_ artwork: NotoBadgeArtwork) {
        artworks.insert(artwork)
    }

    fileprivate static func loadIndex() -> NotoBadgeIndex? {
        guard let url = resource("index", "json"), let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([String: NotoBadgeEntry].self, from: data) else { return nil }
        var aliases: [String: NotoBadgeEntry] = [:]
        var ambiguous = Set<String>()
        for (sequence, entry) in entries {
            let key = aliasKey(sequence)
            if let existing = aliases[key] {
                if existing != entry { ambiguous.insert(key) }
            } else {
                aliases[key] = entry
            }
        }
        for key in ambiguous { aliases.removeValue(forKey: key) }
        return NotoBadgeIndex(entries: entries, aliases: aliases)
    }

    /// Only the lookup key drops presentation selectors. The requested emoji
    /// string is never rewritten, so ordinary text and accessibility values
    /// retain their original spelling.
    fileprivate static func aliasKey(_ sequence: String) -> String {
        // Scalar removal also handles keycap clusters, where replacing the
        // variation-selector character directly would not split the grapheme.
        sequence.unicodeScalars.filter { $0.value != 0xFE0F }.map { String($0) }.joined()
    }

    fileprivate static func pack(_ name: String) -> Data? {
        guard let url = resource(name, "pack") else { return nil }
        return try? Data(contentsOf: url, options: .alwaysMapped)
    }

    private static func resource(_ name: String, _ ext: String) -> URL? {
        NativeResources.bundle.url(forResource: name, withExtension: ext, subdirectory: "NotoBadges")
    }
}

/// Serial admission coalesces simultaneous misses for the same visible emoji.
/// The index, stills pack and animations pack are read on first demand, off the
/// main actor. A still-only surface never opens the animation pack.
actor NotoBadgeLoader {
    private var index: NotoBadgeIndex?
    private var openedIndex = false
    private var stillsPack: Data?
    private var animationsPack: Data?
    private var openedStills = false
    private var openedAnimations = false
    private let loops = NSCache<NSString, NotoBadgeLoop>()

    init() {
        loops.countLimit = 32
        loops.totalCostLimit = 16 * 1024 * 1024
    }

    func artwork(for emoji: String) -> NotoBadgeArtwork? {
        guard !Task.isCancelled else { return nil }
        if let cached = NotoBadgeCatalog.cachedArtwork(for: emoji) { return cached }
        guard let entry = entry(for: emoji) else { return nil }
        guard !Task.isCancelled, let still = decodeStill(entry.still) else { return nil }
        let artwork = NotoBadgeArtwork(emoji: emoji, entry: entry, still: still)
        NotoBadgeCatalog.store(artwork)
        return artwork
    }

    func still(for emoji: String) -> CGImage? {
        artwork(for: emoji)?.still
    }

    /// Called only when a badge actually admits motion. Reduce Motion, hidden
    /// cards and still-only glyphs therefore leave the animations pack closed.
    func loop(for artwork: NotoBadgeArtwork) -> NotoBadgeLoop? {
        guard !Task.isCancelled, let animation = artwork.entry.animation else { return nil }
        let key = artwork.emoji as NSString
        if let loop = loops.object(forKey: key) { return loop }
        guard let source = source(animation, in: animationsData()),
              !Task.isCancelled,
              let loop = NotoBadgeLoop(source: source) else { return nil }
        loops.setObject(loop, forKey: key, cost: loop.cost)
        return loop
    }

    private func entry(for emoji: String) -> NotoBadgeEntry? {
        if !openedIndex {
            index = NotoBadgeCatalog.loadIndex()
            openedIndex = true
        }
        guard let index else { return nil }
        if let exact = index.entries[emoji] { return exact }
        return index.aliases[NotoBadgeCatalog.aliasKey(emoji)]
    }

    private func decodeStill(_ image: NotoBadgeImage) -> CGImage? {
        guard let source = source(image, in: stillsData()), !Task.isCancelled,
              let bitmap = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              bitmap.width > 0, bitmap.height > 0 else { return nil }
        return bitmap
    }

    private func stillsData() -> Data? {
        if !openedStills {
            stillsPack = NotoBadgeCatalog.pack("stills")
            openedStills = true
        }
        return stillsPack
    }

    private func animationsData() -> Data? {
        if !openedAnimations {
            animationsPack = NotoBadgeCatalog.pack("animations")
            openedAnimations = true
        }
        return animationsPack
    }

    private func source(_ image: NotoBadgeImage, in pack: Data?) -> CGImageSource? {
        guard let pack, image.offset >= 0, image.length > 0,
              image.offset <= pack.count - image.length else { return nil }
        let bytes = pack.subdata(in: image.offset..<(image.offset + image.length))
        return CGImageSourceCreateWithData(bytes as CFData, nil)
    }
}

final class NotoBadgeLoop: Sendable {
    let frames: [CGImage]
    let times: [Double]
    let duration: Double
    let cost: Int

    init?(source: CGImageSource) {
        var frames: [CGImage] = [], starts: [Double] = []
        var duration = 0.0, cost = 0
        for index in 0..<CGImageSourceGetCount(source) {
            guard !Task.isCancelled,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let webp = properties[kCGImagePropertyWebPDictionary] as? [CFString: Any],
                  let delay = webp[kCGImagePropertyWebPUnclampedDelayTime] as? Double, delay > 0,
                  let frame = CGImageSourceCreateImageAtIndex(source, index,
                        [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
            starts.append(duration)
            duration += delay
            frames.append(frame)
            cost += frame.bytesPerRow * frame.height
        }
        guard frames.count > 1 else { return nil }
        self.frames = frames
        self.times = starts.map { $0 / duration }
        self.duration = duration
        self.cost = cost
    }
}
