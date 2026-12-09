import AppKit
import Darwin
import ScreenCaptureKit

/// Sample an entire sweep at the two glyphs. Preserve window pixels before
/// testing them so a hidden layer or a compositing regression can be inspected.
@MainActor func captureActivity(in panel: Panel, regions: [String: CGRect], reduced: Bool, card: String? = nil, expectsMotion: Bool = true) async throws -> [String: Int] {
    let filter = try await panel.filter()
    let config = panel.configuration()
    config.ignoreGlobalClipSingleWindow = true
    let scale = CGFloat(config.width) / panel.frame.width
    var minima = [String: [UInt8]](), maxima = [String: [UInt8]]()
    for index in 0..<14 {
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        if index == 0 { try savePNG(image, card.map { "card-\($0).png" } ?? "running-filter-activity.png") }
        for (name, frame) in regions {
            let rect = CGRect(x: frame.minX * scale, y: (panel.frame.height - frame.maxY) * scale,
                              width: frame.width * scale, height: frame.height * scale).integral
            guard let crop = image.cropping(to: rect) else { throw ReplayFailure("Missing pixels for " + name) }
            try savePNG(crop, (card.map { $0 + "-" } ?? "") + "\(name)-\(index).png")
            let w = crop.width, h = crop.height
            guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                  let data = context.data else { throw ReplayFailure("Cannot read captured pixels") }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
            let rgba = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
            if var low = minima.removeValue(forKey: name), var high = maxima.removeValue(forKey: name) {
                for i in rgba.indices {
                    low[i] = min(low[i], rgba[i])
                    high[i] = max(high[i], rgba[i])
                }
                minima[name] = low
                maxima[name] = high
            } else {
                minima[name] = rgba
                maxima[name] = rgba
            }
        }
        if index < 13 { try await pause(225) }
    }
    var counts = [String: Int]()
    for (name, low) in minima {
        let high = maxima[name]!
        let changed = stride(from: 0, to: low.count, by: 4).filter { pixel in
            (0..<3).contains { channel in high[pixel + channel] - low[pixel + channel] > 18 }
        }.count
        counts[name] = changed
    }
    if let card {
        try save(counts, card + "-pixels.json")
        try check(counts["rim"] == 0 && counts["lip"] == 0,
                  "Running decoration reached the badge glass or card rim: \(counts)")
        try check(expectsMotion ? (counts["glyph"] ?? 0) > 1 : counts["glyph"] == 0,
                  "Unexpected \(card) foreground motion: \(counts)")
    } else {
        try save(counts, "pixel-spans.json")
        try check(counts.count == 2 && counts.values.allSatisfy { $0 > 1 },
                  "Filter perforations stopped animating with Reduce Motion \(reduced): \(counts)")
    }
    return counts
}

// A closed port normally returns ECONNREFUSED. EPERM proves the replay process
// itself is denied IP connections while WindowServer captures its own window.
func checkOfflineBadgeReplay() throws {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw ReplayFailure("Cannot open offline-check socket") }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(9).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    let error = errno
    try check(result == -1 && (error == EPERM || error == EACCES), "Expected OS network denial, got \(result)/\(error)")
    try save(["connectResult": result, "errno": error], "offline.json")
}
