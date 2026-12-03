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
    private var needsSelection = false
    private let remembersAccess: Bool
    @ObservationIgnored private var bookmarks: [CGDirectDisplayID: Data] = [:]
    @ObservationIgnored private var load: Task<Void, Never>?
    @ObservationIgnored private var panel: NSOpenPanel?

    init(remembersAccess: Bool = false) { self.remembersAccess = remembersAccess }

    var visibleImage: NativeDesktopWallpaper? {
        source?.display == windowDisplay ? image : nil
    }

    var canSelectWallpaper: Bool { needsSelection && source?.display == windowDisplay }

    func updateDisplay(_ screen: NSScreen?) {
        windowDisplay = screen?.cgDirectDisplayID
    }

    func begin(on screen: NSScreen?) {
        end()
        updateDisplay(screen)
        guard let screen, let windowDisplay, let url = NSWorkspace.shared.desktopImageURL(for: screen),
              url.isFileURL, ["", "localhost"].contains(url.host(percentEncoded: false) ?? "") else { return }
        let options = NSWorkspace.shared.desktopImageOptions(for: screen)
        let scaling = (options?[.imageScaling] as? NSNumber).flatMap { NSImageScaling(rawValue: $0.uintValue) }
        let scale = screen.backingScaleFactor
        let source = Source(url: url, display: windowDisplay, scale: scale,
            pixelLimit: min(4096, Int(ceil(max(screen.frame.width, screen.frame.height) * scale))),
            scaling: scaling ?? .scaleProportionallyUpOrDown,
            clips: (options?[.allowClipping] as? NSNumber)?.boolValue ?? false,
            fill: (options?[.fillColor] as? NSColor)?.usingColorSpace(.sRGB).map(Color.init(nsColor:)))
        self.source = source
        read(source)
    }

    private func read(_ source: Source, selected: URL? = nil) {
        let key = "Chief.fullScreenWallpaper.\(source.display)"
        let bookmark = bookmarks[source.display] ?? (remembersAccess ? UserDefaults.standard.data(forKey: key) : nil)
        load?.cancel()
        load = Task { [weak self] in
            let result = await WallpaperDecoder.shared.read(source.url, selected: selected, bookmark: bookmark,
                pixelLimit: source.pixelLimit)
            guard let self, !Task.isCancelled else { return }
            needsSelection = false
            switch result {
            case .selectionRequired:
                needsSelection = true
            case .unavailable:
                break
            case .image(let pixels, let renewedBookmark):
                image = NativeDesktopWallpaper(pixels: pixels.thumbnail,
                    naturalSize: CGSize(width: pixels.sourceSize.width / source.scale, height: pixels.sourceSize.height / source.scale),
                    scaling: source.scaling, clips: source.clips, fill: source.fill)
                if let renewedBookmark {
                    bookmarks[source.display] = renewedBookmark
                    if remembersAccess { UserDefaults.standard.set(renewedBookmark, forKey: key) }
                }
            }
        }
    }

    func chooseWallpaper() {
        guard canSelectWallpaper, let source, let window = NSApp.keyWindow,
              window.screen?.cgDirectDisplayID == source.display, panel == nil else { return }
        let picker = NSOpenPanel()
        let locale = DesktopLocale.system
        let name = source.url.lastPathComponent
        picker.message = locale.text("选择“\(name)”以使用当前桌面壁纸。", "Select “\(name)” to use your current desktop picture.")
        picker.directoryURL = source.url.deletingLastPathComponent()
        picker.nameFieldStringValue = name
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = false
        picker.canChooseDirectories = false
        self.panel = picker
        picker.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.panel === picker else { return }
            self.panel = nil
            guard response == .OK, let selected = picker.url, self.canSelectWallpaper else { return }
            guard selected.standardizedFileURL.path == source.url.standardizedFileURL.path else {
                let alert = NSAlert()
                alert.messageText = locale.text("请选择当前桌面壁纸", "Choose the current desktop picture")
                alert.informativeText = source.url.lastPathComponent
                alert.beginSheetModal(for: window)
                return
            }
            self.read(source, selected: selected)
        }
    }

    func end() {
        let picker = panel
        panel = nil
        picker?.cancel(nil)
        load?.cancel()
        load = nil
        image = nil
        source = nil
        needsSelection = false
    }
}

private actor WallpaperDecoder {
    static let shared = WallpaperDecoder()

    enum Result {
        case image(Pixels, Data?)
        case selectionRequired
        case unavailable
    }

    struct Pixels {
        let thumbnail: CGImage
        let sourceSize: CGSize
    }

    func read(_ url: URL, selected: URL?, bookmark: Data?, pixelLimit: Int) -> Result {
        // Keep cloud placeholders offline throughout this synchronous read on the worker thread.
        let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(policy, IOPOL_SCOPE_THREAD)
        guard !Task.isCancelled, previous >= 0,
              setiopolicy_np(policy, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else { return .unavailable }
        defer { _ = setiopolicy_np(policy, IOPOL_SCOPE_THREAD, previous) }

        switch Self.location(of: url) {
        case .excluded:
            return .unavailable
        case .automatic:
            guard let resolved = realpath(url.path, nil) else { return .unavailable }
            defer { free(resolved) }
            let file = URL(fileURLWithFileSystemRepresentation: resolved, isDirectory: false, relativeTo: nil)
            guard Self.location(of: file) == .automatic, let pixels = decode(file, pixelLimit: pixelLimit) else { return .unavailable }
            return .image(pixels, nil)
        case .userSelected:
            var stale = false
            let approved = selected ?? bookmark.flatMap {
                try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                    relativeTo: nil, bookmarkDataIsStale: &stale)
            }
            guard let approved, approved.standardizedFileURL.path == url.standardizedFileURL.path,
                  approved.startAccessingSecurityScopedResource() else { return .selectionRequired }
            defer { approved.stopAccessingSecurityScopedResource() }
            guard let pixels = decode(approved, pixelLimit: pixelLimit) else {
                return selected == nil ? .selectionRequired : .unavailable
            }
            let renewed = selected != nil || stale
                ? try? approved.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]) : nil
            return .image(pixels, renewed)
        }
    }

    private func decode(_ fileURL: URL, pixelLimit: Int) -> Pixels? {
        guard let attributes = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .volumeIsLocalKey, .volumeIsInternalKey]),
              attributes.isRegularFile == true, attributes.volumeIsLocal == true,
              attributes.volumeIsInternal == true else { return nil }
        let fd = open(fileURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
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
    private enum Location { case automatic, userSelected, excluded }

    private static func location(of file: URL) -> Location {
        var path = file.standardizedFileURL.path.lowercased()
        // The writable volume can also be addressed below its APFS mount point.
        let dataVolume = "/system/volumes/data"
        if path.hasPrefix(dataVolume + "/") { path.removeFirst(dataVolume.count) }
        if path.split(separator: "/").contains(where: { $0.hasSuffix(".photoslibrary") || $0.hasSuffix(".musiclibrary") }) {
            return .excluded
        }
        func inside(_ directory: FileManager.SearchPathDirectory) -> Bool {
            FileManager.default.urls(for: directory, in: .userDomainMask).contains {
                path.hasPrefix($0.standardizedFileURL.path.lowercased() + "/")
            }
        }
        if inside(.libraryDirectory) || inside(.trashDirectory) { return .excluded }
        if inside(.desktopDirectory) || inside(.documentDirectory) || inside(.downloadsDirectory) { return .userSelected }
        return .automatic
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
