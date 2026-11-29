import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Owned by one window. The original desktop Space is still current at willEnterFullScreen.
@MainActor @Observable
final class NativeDesktopWallpaperSession {
    private var image: NativeDesktopWallpaper?
    private var sourceDisplay: CGDirectDisplayID?
    private var windowDisplay: CGDirectDisplayID?
    @ObservationIgnored private var load: Task<Void, Never>?

    var visibleImage: NativeDesktopWallpaper? {
        sourceDisplay == windowDisplay ? image : nil
    }

    func updateDisplay(_ screen: NSScreen?) {
        windowDisplay = screen?.cgDirectDisplayID
    }

    func begin(on screen: NSScreen?) {
        end()
        updateDisplay(screen)
        guard let screen, let windowDisplay, let url = NSWorkspace.shared.desktopImageURL(for: screen),
              url.isFileURL, ["", "localhost"].contains(url.host(percentEncoded: false) ?? "") else { return }
        sourceDisplay = windowDisplay
        let options = NSWorkspace.shared.desktopImageOptions(for: screen)
        let scaling = (options?[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) }
        let clips = (options?[.allowClipping] as? NSNumber)?.boolValue ?? false
        let fill = (options?[.fillColor] as? NSColor)?.usingColorSpace(.sRGB)
        let scale = screen.backingScaleFactor
        let pixelLimit = min(4096, Int(ceil(max(screen.frame.width, screen.frame.height) * scale)))
        load = Task { [weak self] in
            guard let pixels = await WallpaperDecoder.shared.read(url, pixelLimit: pixelLimit),
                  !Task.isCancelled else { return }
            self?.image = NativeDesktopWallpaper(pixels: pixels.thumbnail,
                naturalSize: CGSize(width: pixels.sourceSize.width / scale, height: pixels.sourceSize.height / scale),
                scaling: scaling ?? .scaleProportionallyUpOrDown, clips: clips, fill: fill.map(Color.init(nsColor:)))
        }
    }

    func end() {
        load?.cancel()
        load = nil
        image = nil
        sourceDisplay = nil
    }
}

private actor WallpaperDecoder {
    static let shared = WallpaperDecoder()

    struct Pixels {
        let thumbnail: CGImage
        let sourceSize: CGSize
    }

    func read(_ url: URL, pixelLimit: Int) -> Pixels? {
        // Keep cloud placeholders offline throughout this synchronous read on the worker thread.
        let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(policy, IOPOL_SCOPE_THREAD)
        guard !Task.isCancelled, previous >= 0,
              setiopolicy_np(policy, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else { return nil }
        defer { _ = setiopolicy_np(policy, IOPOL_SCOPE_THREAD, previous) }

        guard Self.canReadWithoutConsent(url), let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        let fileURL = URL(fileURLWithFileSystemRepresentation: resolved, isDirectory: false, relativeTo: nil)
        guard Self.canReadWithoutConsent(fileURL),
              let attributes = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .volumeIsLocalKey, .volumeIsInternalKey]),
              attributes.isRegularFile == true, attributes.volumeIsLocal == true,
              attributes.volumeIsInternal == true else { return nil }
        let fd = open(resolved, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        var volume = statfs()
        let sizeLimit = 64 * 1024 * 1024
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              info.st_size > 0, info.st_size <= sizeLimit,
              let data = try? file.read(upToCount: Int(info.st_size)), data.count == info.st_size,
              !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.jpeg, .png, .heic, .heif, .tiff, .gif, .bmp, .webP].contains(where: { $0.identifier == type })
        else { return nil }

        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 100_000_000 / height, !Task.isCancelled,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixelLimit
              ] as CFDictionary), CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { return nil }
        let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        return Pixels(thumbnail: thumbnail, sourceSize: CGSize(width: rotated ? height : width, height: rotated ? width : height))
    }

    // Readability metadata also succeeds for TCC-protected files. Opening one can
    // prompt for folder access and block the decoder across full-screen sessions.
    private static func canReadWithoutConsent(_ file: URL) -> Bool {
        let path = file.standardizedFileURL.path.lowercased()
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path.lowercased() + "/"
        guard path.hasPrefix(home) else {
            return ["/system/library/", "/library/desktop pictures/", "/library/wallpaper/",
                    "/library/application support/com.apple.idleassetsd/", "/users/shared/",
                    FileManager.default.temporaryDirectory.standardizedFileURL.path.lowercased() + "/",
                    "/tmp/"].contains(where: path.hasPrefix)
        }
        let parts = path.dropFirst(home.count).split(separator: "/")
        guard let folder = parts.first,
              !["desktop", "documents", "downloads", "library", ".trash"].contains(folder),
              !parts.contains(where: { $0.hasSuffix(".photoslibrary") || $0.hasSuffix(".musiclibrary") }) else { return false }
        return true
    }
}

struct NativeDesktopWallpaper: View {
    let pixels: CGImage
    let naturalSize: CGSize
    let scaling: NSImageScaling
    let clips: Bool
    let fill: Color?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let image = Image(decorative: pixels, scale: 1).resizable()
            ZStack {
                fill ?? .clear
                switch scaling {
                case .scaleAxesIndependently: image.frame(width: size.width, height: size.height)
                case .scaleNone: image.frame(width: naturalSize.width, height: naturalSize.height)
                default:
                    let fit = min(size.width / naturalSize.width, size.height / naturalSize.height)
                    let cover = max(size.width / naturalSize.width, size.height / naturalSize.height)
                    let ratio = min(clips ? cover : fit, scaling == .scaleProportionallyDown ? 1 : .infinity)
                    image.frame(width: naturalSize.width * ratio, height: naturalSize.height * ratio)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }
}
