import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Owned by one window. The original desktop Space is still current at willEnterFullScreen.
@MainActor @Observable
final class NativeDesktopWallpaperSession {
    private struct Source {
        let url: URL
        let display: CGDirectDisplayID
        let scale: CGFloat
        let pixelLimit: Int
        let scaling: NSImageScaling
        let clips: Bool
        let fill: Color?
    }

    private var image: NativeDesktopWallpaper?
    private var source: Source?
    private var windowDisplay: CGDirectDisplayID?
    private let remembersAccess: Bool
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var enabled: Bool
    @ObservationIgnored private var accessRequested = false
    @ObservationIgnored private var wallpaperVisible = false
    @ObservationIgnored private var load: Task<Void, Never>?

    init(enabled: Bool, remembersAccess: Bool) {
        self.enabled = enabled
        self.remembersAccess = remembersAccess
    }

    func attach(to window: NSWindow) {
        if self.window !== window {
            end()
            self.window = window
            if window.styleMask.contains(.fullScreen) { begin(on: window.screen) }
        }
        requestAccessIfPossible()
    }

    func detach() {
        window = nil
        end()
    }

    var visibleImage: NativeDesktopWallpaper? {
        source?.display == windowDisplay ? image : nil
    }

    func setWallpaperVisible(_ visible: Bool) {
        wallpaperVisible = visible
        loadIfNeeded()
    }

    func updateDisplay(_ screen: NSScreen?) {
        windowDisplay = screen?.cgDirectDisplayID
        requestAccessIfPossible()
        loadIfNeeded()
    }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        cancelRead()
        accessRequested = enabled
        requestAccessIfPossible()
    }

    private func requestAccessIfPossible() {
        guard accessRequested, let window, let screen = window.screen else { return }
        accessRequested = false
        if source != nil || window.styleMask.contains(.fullScreen) {
            // The full-screen Space can report a different picture. Keep using
            // the original desktop captured at entry, including after an off/on toggle.
            if source == nil { begin(on: screen) }
            loadIfNeeded(requestAccess: true)
        } else if let display = screen.cgDirectDisplayID, let url = desktopURL(for: screen) {
            read(url, on: display, for: nil)
        }
    }

    private func desktopURL(for screen: NSScreen) -> URL? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen), url.isFileURL,
              ["", "localhost"].contains(url.host(percentEncoded: false) ?? "") else { return nil }
        return url
    }

    func begin(on screen: NSScreen?) {
        end()
        windowDisplay = screen?.cgDirectDisplayID
        guard let screen, let windowDisplay, let url = desktopURL(for: screen) else { return }
        let options = NSWorkspace.shared.desktopImageOptions(for: screen)
        let scaling = (options?[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) }
        let scale = screen.backingScaleFactor
        source = Source(url: url, display: windowDisplay, scale: scale,
            pixelLimit: min(4096, Int(ceil(max(screen.frame.width, screen.frame.height) * scale))),
            scaling: scaling ?? .scaleProportionallyUpOrDown,
            clips: (options?[.allowClipping] as? NSNumber)?.boolValue ?? false,
            fill: (options?[.fillColor] as? NSColor)?.usingColorSpace(.sRGB).map(Color.init(nsColor:)))
        loadIfNeeded()
    }

    private func loadIfNeeded(requestAccess: Bool = false) {
        guard enabled, wallpaperVisible || requestAccess, load == nil, let source, source.display == windowDisplay else { return }
        read(source.url, on: source.display, for: source)
    }

    private func read(_ url: URL, on display: CGDirectDisplayID, for source: Source?) {
        let key = "Chief.fullScreenWallpaper.\(display)"
        let bookmark = remembersAccess ? UserDefaults.standard.data(forKey: key) : nil
        load = Task { [weak self] in
            guard let result = await WallpaperDecoder().read(url, bookmark: bookmark, pixelLimit: source?.pixelLimit),
                  let self, !Task.isCancelled else { return }
            if let source, let pixels = result.pixels {
                image = NativeDesktopWallpaper(pixels: pixels.thumbnail,
                    naturalSize: CGSize(width: pixels.sourceSize.width / source.scale, height: pixels.sourceSize.height / source.scale),
                    scaling: source.scaling, clips: source.clips, fill: source.fill)
            }
            if let renewed = result.renewedBookmark { UserDefaults.standard.set(renewed, forKey: key) }
        }
    }

    private func cancelRead() {
        load?.cancel()
        load = nil
        image = nil
    }

    func end() {
        cancelRead()
        source = nil
    }
}

private actor WallpaperDecoder {
    // open(2) can wait for a macOS folder-access decision. Give each session its own
    // I/O queue so that wait cannot hold the main actor or the next session’s read.
    private let queue = DispatchSerialQueue(label: "Chief.desktop-wallpaper", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    struct Pixels {
        let thumbnail: CGImage
        let sourceSize: CGSize
    }

    func read(_ url: URL, bookmark: Data?, pixelLimit: Int?) -> (pixels: Pixels?, renewedBookmark: Data?)? {
        // Keep cloud placeholders offline throughout this synchronous read on the worker thread.
        let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(policy, IOPOL_SCOPE_THREAD)
        guard !Task.isCancelled, previous >= 0,
              setiopolicy_np(policy, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else { return nil }
        defer { _ = setiopolicy_np(policy, IOPOL_SCOPE_THREAD, previous) }

        guard !Self.isExcluded(url) else { return nil }
        let access = startAccess(to: url, bookmark: bookmark)
        defer { access?.url.stopAccessingSecurityScopedResource() }

        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        let file = URL(fileURLWithFileSystemRepresentation: resolved, isDirectory: false, relativeTo: nil)
        guard !Self.isExcluded(file), !Task.isCancelled, let (handle, byteCount) = openImage(file) else { return nil }
        let renewed: Data?
        if let access, access.stale {
            renewed = try? access.url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
        } else { renewed = nil }
        return (pixelLimit.flatMap { decode(handle, byteCount: byteCount, pixelLimit: $0) }, renewed)
    }

    private func startAccess(to url: URL, bookmark: Data?) -> (url: URL, stale: Bool)? {
        // An existing grant can cover this one file in a protected folder. The
        // desktop URL is always the source, even if the bookmarked file moved.
        var stale = false
        if let bookmark,
           let saved = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                relativeTo: nil, bookmarkDataIsStale: &stale),
           saved.standardizedFileURL.path == url.standardizedFileURL.path, saved.startAccessingSecurityScopedResource() {
            return (saved, stale)
        }
        return url.startAccessingSecurityScopedResource() ? (url, false) : nil
    }

    private func openImage(_ fileURL: URL) -> (FileHandle, Int)? {
        guard let attributes = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .volumeIsLocalKey, .volumeIsInternalKey]),
              attributes.isRegularFile == true, attributes.volumeIsLocal == true,
              attributes.volumeIsInternal == true else { return nil }
        let fd = open(fileURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        var volume = statfs()
        let sizeLimit = 64 * 1024 * 1024
        guard !Task.isCancelled, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              info.st_size > 0, info.st_size <= sizeLimit else { return nil }
        return (file, Int(info.st_size))
    }

    private func decode(_ file: FileHandle, byteCount: Int, pixelLimit: Int) -> Pixels? {
        guard !Task.isCancelled, let data = try? file.read(upToCount: byteCount), data.count == byteCount,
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

    private static func isExcluded(_ file: URL) -> Bool {
        var path = file.standardizedFileURL.path.lowercased()
        // The writable volume can also be addressed below its APFS mount point.
        let dataVolume = "/system/volumes/data"
        if path.hasPrefix(dataVolume + "/") { path.removeFirst(dataVolume.count) }
        if path.split(separator: "/").contains(where: { $0.hasSuffix(".photoslibrary") || $0.hasSuffix(".musiclibrary") }) {
            return true
        }
        func inside(_ directory: FileManager.SearchPathDirectory) -> Bool {
            FileManager.default.urls(for: directory, in: .userDomainMask).contains {
                path.hasPrefix($0.standardizedFileURL.path.lowercased() + "/")
            }
        }
        return inside(.libraryDirectory) || inside(.trashDirectory)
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
