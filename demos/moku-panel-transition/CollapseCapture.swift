import AppKit
import AVFoundation
import ChiefPluginUI
import ScreenCaptureKit
@testable import ChiefUI

private struct CollapseCaptureError: Error, CustomStringConvertible {
    let description: String
}

@MainActor func captureCollapse(window: NSWindow, scene: NativeMokuSceneState, selectExecution: () -> Void,
                                returnToReportList: () -> Void,
                                selectOverviewDraft: (NativeComposerDraft) -> Void) async throws {
    let overviewDraft = NativeComposerDraft(services: .init(stageFiles: { _, _ in [] }, discardAttachments: { _ in }))
    let text = "草稿 🦉 stays in Overview.\nThe second line stays too."
    let selection = NSRange(location: 3, length: 2)
    let talk = NativeMokuTalkMessage(id: "collapse-fixture-talk", text: "Moku reply stays readable after closing input.")
    let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
    func pause(_ milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }
    func editors(in view: NSView) -> [NSTextView] {
        (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap { editors(in: $0) }
    }
    func require(_ condition: Bool, _ failure: String) throws {
        guard condition else { throw CollapseCaptureError(description: failure) }
    }

    try await pause(350)
    guard let content = window.contentView else { throw CollapseCaptureError(description: "Replay content unavailable") }
    let movie = try await DockMovieCapture(window: window, folder: "collapse")
    let start = ContinuousClock.now
    var events: [[String: Any]] = []
    func event(_ name: String) {
        let elapsed = start.duration(to: .now).components
        events.append(["event": name, "seconds": Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18,
                       "inputOpen": scene.inputOpen, "inputLeaving": scene.inputLeaving,
                       "editorText": editors(in: content).map(\.string), "editorSelection": editors(in: content).map {
                           NSStringFromRange($0.selectedRange())
                       }, "talkPresented": scene.talkPresentation.presented])
    }

    var failure: String?
    do {
        try await pause(350)
        try require(!scene.inputOpen && editors(in: content).isEmpty, "Report list admitted an editor")
        selectExecution()
        event("report-execution-selected")
        try await pause(160)
        try require(!scene.inputOpen && editors(in: content).isEmpty, "Input opened during column travel")
        event("report-execution-travel")
        try await pause(1050)
        event("report-execution-open")
        let reportEditors = editors(in: content)
        try require(scene.executionDockPlacement.threadID == "fixture-agent" && scene.inputOpen
                    && reportEditors.count == 1
                    && reportEditors.allSatisfy { $0.convert($0.bounds, to: content).midX > content.bounds.midX },
                    "Report execution editor did not mount in its column")
        returnToReportList()
        event("return-to-report-list")
        try await pause(650)
        try require(scene.executionDockPlacement.threadID == nil && !scene.inputOpen && editors(in: content).isEmpty,
                    "Returning to the list retained the execution input")
        selectExecution()
        event("report-execution-reselected")
        try await pause(1210)
        try require(scene.inputOpen && editors(in: content).count == 1, "Reselection did not restore execution input")
        scene.overviewVisible = true
        scene.readingPanelVisible = false
        selectOverviewDraft(overviewDraft)
        scene.setComposerContext(overviewDraft, opensInput: false)
        event("return-to-overview")
        try await pause(650)
        event("overview-closed")
        try require(!scene.inputOpen && !scene.inputLeaving, "Return did not close Agent input")

        scene.toggleInput()
        try await pause(650)
        guard let editor = editors(in: content).first(where: { $0.isEditable }),
              window.makeFirstResponder(editor) else {
            throw CollapseCaptureError(description: "Overview editor unavailable")
        }
        // Exercise NSTextInputClient across a SwiftUI update before closing.
        // The system input-source picker and candidate window are outside this replay.
        let currentSelection = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("cao", selectedRange: NSRange(location: 3, length: 0), replacementRange: currentSelection)
        try await pause(100)
        try require(editor.hasMarkedText() && editor.string == "cao" && scene.inputOpen,
                    "A composer update interrupted native marked text")
        event("marked-text")
        editor.insertText("草稿", replacementRange: currentSelection)
        editor.insertText(" 🦉 stays in Overview.\nThe second line stays too.", replacementRange: currentSelection)
        try require(!editor.hasMarkedText() && editor.string == text && overviewDraft.text == text,
                    "Committing marked text or subsequent typing lost the draft")
        editor.setSelectedRange(selection)
        event("draft-open")
        try require(scene.dismissInputForOutsideClick(), "Outside dismissal was rejected")
        event("draft-close")
        try await pause(85)
        event("draft-leaving")
        try require(scene.inputLeaving && editors(in: content).contains(where: { $0 === editor }) && !editor.isEditable,
                    "Closing did not retain a noneditable editor")
        scene.toggleInput()
        event("draft-reopen")
        try await pause(650)
        event("draft-reopened")
        try require(scene.inputOpen && !scene.inputLeaving && editors(in: content).contains(where: { $0 === editor })
                    && editor.isEditable && editor.string == text && editor.selectedRange() == selection,
                    "Rapid reopening lost the editor, draft or UTF-16 selection")

        scene.receiveTalk(talk)
        try await pause(120)
        try require(!scene.talkPresentation.presented, "Talk covered the open draft")
        try require(scene.dismissInputForOutsideClick(), "Second outside dismissal was rejected")
        event("close-to-talk")
        try await pause(650)
        event("talk-visible")
        try require(!scene.inputOpen && !scene.inputLeaving && overviewDraft.text == text
                    && scene.talkPresentation.presented && scene.talkPresentation.message == talk,
                    "Closing lost the draft or failed to present queued Talk")
    } catch {
        failure = String(describing: error)
    }
    try await movie.finish()
    let foregroundUnchanged = foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier
    if failure == nil && !foregroundUnchanged { failure = "Foreground application changed during capture" }
    try JSONSerialization.data(withJSONObject: ["events": events, "foregroundUnchanged": foregroundUnchanged,
        "failure": failure as Any? ?? NSNull()], options: [.prettyPrinted, .sortedKeys])
        .write(to: movie.directory.appendingPathComponent("observations.json"), options: .atomic)
    if let failure { throw CollapseCaptureError(description: failure) }
}

@MainActor struct DockMovieCapture {
    let directory: URL
    private let stream: SCStream
    private let recording: SCRecordingOutput
    private let delegate: CollapseRecordingDelegate
    private var calibration: NSView?

    init(window: NSWindow, folder: String, pixels: CGSize? = nil, codec: AVVideoCodecType = .h264,
         continuousSamples: Bool = false, framesPerSecond: Int32 = 60) async throws {
        directory = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        delegate = CollapseRecordingDelegate()
        (stream, recording) = try await Self.prepareRecording(
            windowID: CGWindowID(window.windowNumber),
            pixels: pixels ?? CGSize(width: window.frame.width * 2, height: window.frame.height * 2),
            url: directory.appendingPathComponent("window.mp4"), codec: codec, framesPerSecond: framesPerSecond, delegate: delegate)
        if continuousSamples, let content = window.contentView {
            // ScreenCaptureKit coalesces an unchanged window. Animate an unused
            // corner so both lanes have independent samples even after settling.
            let y = content.isFlipped ? 3.0 : content.bounds.height - 7
            let strip = NSView(frame: CGRect(x: 3, y: y, width: 36, height: 4))
            strip.wantsLayer = true
            let mark = CALayer()
            mark.frame = CGRect(x: 0, y: 0, width: 4, height: 4)
            mark.backgroundColor = CGColor(gray: 0.75, alpha: 1)
            strip.layer?.addSublayer(mark)
            content.addSubview(strip)
            let sweep = CABasicAnimation(keyPath: "transform.translation.x")
            sweep.fromValue = 0
            sweep.toValue = 32
            sweep.duration = 0.40
            sweep.autoreverses = true
            sweep.repeatCount = .infinity
            mark.add(sweep, forKey: "sampling")
            calibration = strip
        }
        do { try await stream.startCapture() } catch {
            calibration?.removeFromSuperview()
            throw error
        }
    }

    // ScreenCaptureKit can synchronously evaluate trust while attaching the movie output.
    @concurrent nonisolated private static func prepareRecording(
        windowID: CGWindowID, pixels: CGSize, url: URL, codec: AVVideoCodecType, framesPerSecond: Int32,
        delegate: CollapseRecordingDelegate
    ) async throws -> sending (SCStream, SCRecordingOutput) {
        let shareable = try await SCShareableContent.currentProcess
        guard let ownWindow = shareable.windows.first(where: { $0.windowID == windowID }) else {
            throw CollapseCaptureError(description: "Replay window unavailable")
        }
        let config = SCStreamConfiguration()
        config.width = Int(pixels.width)
        config.height = Int(pixels.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: framesPerSecond)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: ownWindow), configuration: config, delegate: nil)
        let output = SCRecordingOutputConfiguration()
        output.outputURL = url
        output.videoCodecType = codec
        let recording = SCRecordingOutput(configuration: output, delegate: delegate)
        try stream.addRecordingOutput(recording)
        return (stream, recording)
    }

    func finish() async throws {
        defer { calibration?.removeFromSuperview() }
        try stream.removeRecordingOutput(recording)
        for try await _ in delegate.completion {}
        try await stream.stopCapture()
    }
}

private final class CollapseRecordingDelegate: NSObject, SCRecordingOutputDelegate, @unchecked Sendable {
    let (completion, continuation) = AsyncThrowingStream<Void, Error>.makeStream()

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        continuation.finish()
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        continuation.finish(throwing: error)
    }
}
