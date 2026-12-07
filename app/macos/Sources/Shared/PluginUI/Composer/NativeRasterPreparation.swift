import Foundation
import ImageIO
import ChiefPluginAPI
import UniformTypeIdentifiers

/// Independent ImageIO objects belong to this serial worker. AppKit capture and
/// pasteboard access stay on main; no NSImage/NSBitmapImageRep crosses the actor.
public actor NativeRasterPreparation {
    public static let shared = NativeRasterPreparation()

    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func thumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize)
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), data.length > 0 else { return nil }
        return data as Data
    }

    public func png(_ image: CGImage) throws -> Data {
        try Task.checkCancellation()
        guard let data = Self.pngData(image) else { throw PluginContractError("截图失败") }
        try Task.checkCancellation()
        return data
    }

    func prepare(_ files: [NativeComposerFile]) throws -> [NativeComposerFile?] {
        try files.map { file in
            try Task.checkCancellation()
            guard file.clipboardTIFF, case .bytes(let data) = file.source else { return file }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  var image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return nil
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            if (2...8).contains(orientation) {
                // NSBitmapImageRep applies TIFF orientation before its PNG
                // conversion. Apply that same transform at full pixel size;
                // this is not a display thumbnail or a resolution reduction.
                guard let oriented = Self.thumbnail(from: source, maxPixelSize: max(image.width, image.height)) else {
                    return nil
                }
                image = oriented
            }
            do { return NativeComposerFile(data: try png(image), name: "pasted-image.png", mimeType: "image/png") }
            catch is CancellationError { throw CancellationError() }
            catch { return nil }
        }
    }
}
