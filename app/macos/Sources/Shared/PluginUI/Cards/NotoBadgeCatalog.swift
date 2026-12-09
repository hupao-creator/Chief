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

enum NotoBadgeCatalog {
    private static func resource(_ name: String, _ ext: String) -> URL? {
        NativeResources.bundle.url(forResource: name, withExtension: ext, subdirectory: "NotoBadges")
    }

    static let entries: [String: NotoBadgeEntry] = {
        guard let url = resource("index", "json"), let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([String: NotoBadgeEntry].self, from: data)
        else { return [:] }
        return entries
    }()

    // A selected slice faults in its own pages. Merely opening Overview never reads every image.
    private static let stills = resource("stills", "pack").flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }
    private static let animations = resource("animations", "pack").flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }
    private static func source(_ image: NotoBadgeImage, in pack: Data?) -> CGImageSource? {
        guard let pack, image.offset >= 0, image.length > 0, image.offset <= pack.count - image.length else { return nil }
        let bytes = pack.subdata(in: image.offset..<(image.offset + image.length))
        return CGImageSourceCreateWithData(bytes as CFData, nil)
    }

    @MainActor private static let stillCache: NSCache<NSNumber, CGImage> = {
        let cache = NSCache<NSNumber, CGImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    @MainActor static func still(_ image: NotoBadgeImage) -> CGImage? {
        let key = NSNumber(value: image.offset)
        if let cached = stillCache.object(forKey: key) { return cached }
        guard let source = source(image, in: stills),
              let bitmap = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        stillCache.setObject(bitmap, forKey: key, cost: bitmap.bytesPerRow * bitmap.height)
        return bitmap
    }

    static func animationSource(_ image: NotoBadgeImage) -> CGImageSource? {
        source(image, in: animations)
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

// Serial admission coalesces simultaneous misses for the same visible emoji.
// Playing layers own their frames independently of this bounded reuse cache.
actor NotoBadgeLoops {
    static let shared = NotoBadgeLoops()
    private let cache = NSCache<NSNumber, NotoBadgeLoop>()
    private init() {
        cache.countLimit = 32
        cache.totalCostLimit = 16 * 1024 * 1024
    }

    func load(_ image: NotoBadgeImage) -> NotoBadgeLoop? {
        guard !Task.isCancelled else { return nil }
        let key = NSNumber(value: image.offset)
        if let loop = cache.object(forKey: key) { return loop }
        guard let source = NotoBadgeCatalog.animationSource(image),
              let loop = NotoBadgeLoop(source: source) else { return nil }
        cache.setObject(loop, forKey: key, cost: loop.cost)
        return loop
    }
}
