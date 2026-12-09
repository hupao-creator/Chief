import AppKit
import ScreenCaptureKit

private final class RecordingObserver: NSObject, SCRecordingOutputDelegate, Sendable {
    let completion: AsyncThrowingStream<Void, Error>.Continuation
    init(_ completion: AsyncThrowingStream<Void, Error>.Continuation) { self.completion = completion }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { completion.finish() }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        completion.finish(throwing: error)
    }
}

@MainActor func recordComparison(window: NSWindow, state: ComparisonState) async throws {
    // Keep the sampled window visible so the production badge can admit motion.
    window.level = .floating
    window.orderFrontRegardless()
    window.appearance = NSAppearance(named: state.group == .range ? .aqua : .darkAqua)
    try await Task.sleep(for: .milliseconds(800))
    let available = try await SCShareableContent.currentProcess
    guard let target = available.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) })
    else { throw CocoaError(.fileReadUnknown) }
    let filter = SCContentFilter(desktopIndependentWindow: target)
    let config = SCStreamConfiguration()
    config.width = Int(window.frame.width.rounded(.up)) * 2
    config.height = Int(window.frame.height.rounded(.up)) * 2
    config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
    config.showsCursor = false
    config.ignoreShadowsSingleWindow = true
    let stream = SCStream(filter: filter, configuration: config, delegate: nil)
    let settings = SCRecordingOutputConfiguration()
    settings.outputURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("preview.mp4")
    settings.videoCodecType = .h264
    settings.outputFileType = .mp4
    let (finished, completion) = AsyncThrowingStream<Void, Error>.makeStream()
    let observer = RecordingObserver(completion)
    let output = SCRecordingOutput(configuration: settings, delegate: observer)
    try stream.addRecordingOutput(output)
    try await stream.startCapture()
    if state.group == .sizes {
        let directory = URL(fileURLWithPath: "sizes", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for sample in CardSizeSample.all {
            state.sizeID = sample.id
            state.still = false
            try await Task.sleep(for: .seconds(2.8))
            state.still = true
            try await Task.sleep(for: .milliseconds(350))
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: directory.appendingPathComponent(sample.id + ".png"))
        }
    } else if CommandLine.arguments.contains("--capture-sweep") {
        let cycle = 2.8
        var phases: [String: [String: Double]] = [:]
        for (name, target) in [("before", 2.55), ("during", 1.12), ("after", 2.55)] {
            let now = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
            let wait = (target - now + cycle).truncatingRemainder(dividingBy: cycle)
            try await Task.sleep(for: .seconds(wait))
            let started = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let finished = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: URL(fileURLWithPath: "sweep-" + name + ".png"))
            phases[name] = ["target": target, "started": started, "finished": finished]
        }
        let receipt = try JSONSerialization.data(withJSONObject: phases, options: [.prettyPrinted, .sortedKeys])
        try receipt.write(to: URL(fileURLWithPath: "sweep-phases.json"))
    } else if state.group == .range {
        try await Task.sleep(for: .seconds(4))
        state.still = true
        try await Task.sleep(for: .seconds(1))
        let still = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let png = NSBitmapImageRep(cgImage: still).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: URL(fileURLWithPath: "range.png"))
        state.showBaseline = true
        try await Task.sleep(for: .seconds(1))
        state.showBaseline = false
        state.still = false
        try await Task.sleep(for: .seconds(3))
    } else {
        try await Task.sleep(for: .seconds(4))
        state.status = .idle
        try await Task.sleep(for: .seconds(2))
        window.appearance = NSAppearance(named: .aqua)
        state.status = .running
        try await Task.sleep(for: .seconds(4))
        state.harness = .claude
        state.group = .dots
        try await Task.sleep(for: .seconds(3))
        state.group = .colors
        state.status = .completed
        try await Task.sleep(for: .seconds(2))
    }
    try await stream.stopCapture()
    for try await _ in finished {}
}
