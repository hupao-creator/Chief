import AppKit
import ChiefComposition
import ChiefPluginUI
import QuartzCore
import ScreenCaptureKit
import SwiftUI
@testable import ChiefUI

private struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

private final class Finish: NSObject, SCRecordingOutputDelegate, @unchecked Sendable {
    let continuation: AsyncThrowingStream<Void, Error>.Continuation
    init(_ continuation: AsyncThrowingStream<Void, Error>.Continuation) { self.continuation = continuation }
    func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) { continuation.finish() }
    func recordingOutput(_ output: SCRecordingOutput, didFailWithError error: Error) { continuation.finish(throwing: error) }
}

private struct Cue: Codable {
    var name: String
    var input: Double
    var starts = [Double]()
    var scenes = [String]()
    var holdStart: Double?
    var holdEnd: Double?
    var secondInput: Double?
    var settled: Double?
    var before: [String: CGRect]
    var after: [String: CGRect] = [:]
}

@MainActor
private final class Replay {
    let controls = NativeOverviewChromeInteractions()
    let canvas = NativeOverviewCanvasState()
    let marker = NSView()
    var events = [Cue]()
    var observer: NSObjectProtocol?
    var activeIndex: Int?
    let isComposited: Bool

    init(composited: Bool) { isComposited = composited }

    func observe() {
        observer = NotificationCenter.default.addObserver(forName: .init("OverviewDemoMotionStart"), object: nil, queue: .main) { [weak self] note in
            let scene = note.userInfo?["scene"] as? String ?? ""
            MainActor.assumeIsolated { self?.started(scene: scene) }
        }
    }

    func started(scene: String) {
        guard let index = activeIndex else { return }
        events[index].starts.append(CACurrentMediaTime())
        events[index].scenes.append(scene)
        guard events[index].name == "load", events[index].starts.count == 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.105) {
            guard self.activeIndex == index else { return }
            self.events[index].holdStart = CACurrentMediaTime()
            Thread.sleep(forTimeInterval: 0.130)
            self.events[index].holdEnd = CACurrentMediaTime()
        }
    }

    func wait(_ label: String, _ ready: () -> Bool) async throws {
        let start = CACurrentMediaTime()
        while !ready() {
            if CACurrentMediaTime() - start > 12 {
                throw Failure("Timed out waiting for \(label). Controls: \(controls.mountedIDs(in: .directory)), \(controls.mountedIDs(in: .semantic)); cards: \(canvas.mountedCardIDs)")
            }
            try await Task.sleep(for: .milliseconds(8))
        }
    }

    func cards() -> [String: CGRect] {
        Dictionary(uniqueKeysWithValues: canvas.presentedPlacements.compactMap { p in
            canvas.displayedFrame(for: p.id).map { (p.id, $0) }
        })
    }

    func showMarker(_ on: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        marker.layer?.backgroundColor = (on ? NSColor.white : .black).cgColor
        CATransaction.commit(); CATransaction.flush()
    }

    func perform(_ name: String, group: NativeOverviewControlGroup, id: String, reverse: String? = nil) async throws {
        try await Task.sleep(for: .milliseconds(330))
        let index = events.count
        events.append(Cue(name: name, input: CACurrentMediaTime(), before: cards()))
        activeIndex = index
        showMarker(true)
        events[index].input = CACurrentMediaTime()
        try controls.activate(group, id: id)
        try await wait("transition start") { !events[index].starts.isEmpty }
        if let reverse {
            try await Task.sleep(for: .milliseconds(170))
            events[index].secondInput = CACurrentMediaTime()
            try controls.activate(.semantic, id: reverse)
            try await wait("reverse start") { events[index].starts.count == 2 }
        }
        try await wait("active cards") {
            !canvas.isLayingOut && !canvas.presentedPlacements.isEmpty &&
                canvas.mountedCardIDs == Set(canvas.presentedPlacements.map(\.id))
        }
        let after = cards()
        if name != "reverse", Set(after.keys) == Set(events[index].before.keys) {
            throw Failure("The mounted filter did not change the cards for \(name)")
        }
        if name == "reverse", Set(after.keys) != Set(events[index].before.keys) {
            throw Failure("Reversal did not return to the source cards")
        }
        events[index].settled = CACurrentMediaTime()
        events[index].after = after
        activeIndex = nil
        try await Task.sleep(for: .milliseconds(550))
        showMarker(false)
    }

    func run() async throws {
        try prepareIsolatedNativeReplay()
        guard let screenID = ProcessInfo.processInfo.environment["CHIEF_DEMO_DISPLAY"].flatMap(UInt32.init),
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == screenID
              }) else { throw Failure("The recording display is missing") }
        let size = CGSize(width: 1920, height: 1080)
        let displayBounds = CGDisplayBounds(screenID)
        let stageFrame = CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2,
                                width: size.width, height: size.height)
        let stage = NSWindow(contentRect: stageFrame, styleMask: .borderless, backing: .buffered, defer: false, screen: nil)
        stage.setFrame(stageFrame, display: false)
        stage.isReleasedWhenClosed = false
        stage.hasShadow = false
        stage.ignoresMouseEvents = true
        let wallpaper = NSView(frame: CGRect(origin: .zero, size: size))
        wallpaper.wantsLayer = true
        guard let wallpaperURL = Bundle.main.url(forResource: "wallpaper", withExtension: "jpg"),
              let picture = NSImage(contentsOf: wallpaperURL) else { throw Failure("The stage wallpaper is missing") }
        wallpaper.layer?.contents = picture
        wallpaper.layer?.contentsGravity = .resizeAspectFill
        wallpaper.layer?.masksToBounds = true
        stage.contentView = wallpaper
        marker.frame = CGRect(x: 30, y: size.height - 48, width: 20, height: 20)
        marker.wantsLayer = true
        wallpaper.addSubview(marker)
        showMarker(false)
        stage.orderFrontRegardless()

        let frame = CGRect(x: stageFrame.midX - 640, y: stageFrame.midY - 430, width: 1280, height: 860)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false, screen: nil)
        window.setFrame(frame, display: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .aqua)
        window.title = "Chief Overview preview"
        let scene = DemoWorkspace(controls: controls, canvas: canvas)
            .environment(\.overviewDemoTimeline, !isComposited)
            .modifier(NativeWorkspaceWindowSurface())
            .preferredColorScheme(.light)
        let host = NSHostingView(rootView: scene)
        host.sizingOptions = []
        host.safeAreaRegions = []
        let glass = NSVisualEffectView()
        glass.material = .underWindowBackground
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.addSubview(host)
        window.contentView = glass
        host.frame = glass.bounds
        host.autoresizingMask = [.width, .height]
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        defer { window.orderOut(nil); stage.orderOut(nil) }
        observe()
        defer { if let observer { NotificationCenter.default.removeObserver(observer) } }
        let checkout = NativeOverviewFilter(tag: "Checkout", scope: "/Demo/Checkout", count: 0, isDirectory: true).id
        let api = NativeOverviewFilter(tag: "API Platform", scope: "/Demo/API Platform", count: 0, isDirectory: true).id
        let payments = NativeOverviewFilter(tag: "Payments", scope: "/Demo/Checkout", count: 0).id
        try await wait("mounted Checkout controls") {
            controls.mountedIDs(in: .semantic).contains(payments) && controls.mountedIDs(in: .directory).contains(api)
                && !canvas.isLayingOut && canvas.mountedCardIDs.count >= 5
        }
        // Warm both versions with the same complete traversal before recording.
        for (name, group, id) in [("warm-filter", NativeOverviewControlGroup.semantic, payments),
                                  ("warm-return", .directory, checkout), ("warm-folder", .directory, api),
                                  ("warm-checkout", .directory, checkout)] {
            try await perform(name, group: group, id: id)
        }
        events.removeAll()
        let out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: "capture", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let available = try await SCShareableContent.currentProcess
        guard let display = available.displays.first(where: { $0.displayID == screenID }),
              let foreground = available.windows.first(where: { $0.windowID == window.windowNumber }),
              let background = available.windows.first(where: { $0.windowID == stage.windowNumber }) else {
            throw Failure("The two owned capture windows are not available on the recording display")
        }
        let filter = SCContentFilter(display: display, including: [background, foreground])
        let config = SCStreamConfiguration()
        config.width = 3840; config.height = 2160
        config.captureResolution = .best
        config.sourceRect = CGRect(x: (displayBounds.width - size.width) / 2, y: (displayBounds.height - size.height) / 2,
                                   width: size.width, height: size.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 5
        config.showsCursor = false
        let still = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let thumb = NSBitmapImageRep(cgImage: still)
        try thumb.representation(using: .jpeg, properties: [.compressionFactor: 0.86])!.write(to: out.appending(path: "opening.jpg"))
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        let (done, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        let delegate = Finish(continuation)
        let recording = SCRecordingOutputConfiguration()
        recording.outputURL = out.appending(path: "source.mp4")
        recording.outputFileType = .mp4
        recording.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: recording, delegate: delegate)
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        try await Task.sleep(for: .milliseconds(550))
        try await perform("filter", group: .semantic, id: payments)
        try await perform("restore", group: .directory, id: checkout)
        try await perform("directory", group: .directory, id: api)
        try await perform("back", group: .directory, id: checkout)
        try await perform("load", group: .semantic, id: payments)
        try await perform("reverse", group: .directory, id: checkout, reverse: payments)
        try await Task.sleep(for: .milliseconds(400))
        try await stream.stopCapture()
        for try await _ in done {}
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(events).write(to: out.appending(path: "cues.json"))
        let meta: [String: Any] = ["driver": isComposited ? "Core Animation" : "TimelineView",
            "screenScale": screen.backingScaleFactor, "window": NSStringFromRect(window.frame),
            "stage": NSStringFromRect(stage.frame), "screen": NSStringFromRect(screen.frame),
            "size": [config.width,config.height], "filter": "display; only two owned windows",
            "source": "DemoWorkspace / Checkout, Payments, API Platform"]
        try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted,.sortedKeys]).write(to: out.appending(path: "capture.json"))
    }
}

@main struct OverviewComparison {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .aqua)
        NativeTypography.registerFonts()
        Task { @MainActor in
            do {
                let replay = Replay(composited: CommandLine.arguments.contains("--composited"))
                try await replay.run()
                exit(0)
            } catch { print("Capture failed:", error.localizedDescription); exit(1) }
        }
        app.run()
    }
}
