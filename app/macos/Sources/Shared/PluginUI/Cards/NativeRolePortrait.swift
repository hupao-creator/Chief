import ChiefCore
import ImageIO
import SwiftUI

/// The gallery and Agent Thread card draw the same transparent, nearest-neighbor sprite.
public struct NativeRolePortrait: View {
    let role: JSONValue
    public init(role: JSONValue) { self.role = role }

    public var body: some View {
        if let image = Self.image(for: role) {
            Image(decorative: image, scale: 1).interpolation(.none).resizable().aspectRatio(1, contentMode: .fit)
                .accessibilityHidden(true)
        }
    }

    // Legacy roles have a stable kitchen portrait until they have a generated identity.
    private static let legacy = ["saucier", "baker", "market", "pastry", "wok", "pasta"].map { name -> CGImage? in
        guard let url = NativeResources.bundle.url(forResource: "role-" + name, withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 128
        return cache
    }()

    private static func image(for role: JSONValue) -> CGImage? {
        let id = role["id"]?.stringValue ?? ""
        if let avatar = role["avatar"], let colors = avatar["palette"]?.arrayValue?.compactMap(\.stringValue),
           let rows = avatar["rows"]?.arrayValue?.compactMap(\.stringValue), rows.count == 32, (1...16).contains(colors.count) {
            let key = (colors + rows).joined(separator: "|") as NSString
            if let previous = cache.object(forKey: key) { return previous }
            let palette = colors.compactMap { UInt32($0.dropFirst(), radix: 16) }
            guard palette.count == colors.count else { return nil }
            var bytes = [UInt8]()
            bytes.reserveCapacity(4096)
            for row in rows {
                guard row.utf8.count == 32 else { return nil }
                for pixel in row.utf8 {
                    if pixel == 46 { bytes.append(contentsOf: [0, 0, 0, 0]); continue }
                    let index = Int(pixel) - (pixel >= 97 ? 87 : 48)
                    guard palette.indices.contains(index) else { return nil }
                    let rgb = palette[index]
                    bytes.append(contentsOf: [UInt8(truncatingIfNeeded: rgb >> 16), UInt8(truncatingIfNeeded: rgb >> 8),
                                              UInt8(truncatingIfNeeded: rgb), 255])
                }
            }
            guard let provider = CGDataProvider(data: Data(bytes) as CFData),
                  let image = CGImage(width: 32, height: 32, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 128,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: .init(rawValue: CGImageAlphaInfo.last.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
            cache.setObject(image, forKey: key)
            return image
        }
        return legacy[id.utf8.reduce(0) { ($0 * 31 + Int($1)) % legacy.count }]
    }
}
