import AppKit
import QuartzCore
import SwiftUI

@testable import ChiefUI

@Observable @MainActor final class ProbeModel {
  var mode = 0
  var turned = false
}
struct Paired: View {
  let model: ProbeModel
  let work: [Workspace]
  var body: some View {
    HStack(spacing: 0) {
      ForEach(0..<2) { i in
        Lane(workspace: work[i], before: i == 0, mode: model.mode, turned: model.turned).frame(
          width: 575, height: 480
        ).clipped()
      }
    }.frame(width: 1150, height: 480)
  }
}
@main struct Probe {
  @MainActor static func main() async throws {
    _ = NSApp ?? NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let window = NSPanel(
      contentRect: .init(x: NSScreen.main!.frame.maxX - 6, y: 50, width: 1150, height: 480),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let work = try [Workspace(), Workspace()]
    let m = ProbeModel()
    let content = NSHostingView(rootView: Paired(model: m, work: work))
    window.contentView = content
    window.orderFrontRegardless()
    func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    try await pause(1000)
    let recorder = try await DockMovieCapture(
      window: window, folder: "samples", pixels: .init(width: 2300, height: 960), continuousSamples: true)
    let start = CACurrentMediaTime()
    var events = [[String: Any]]()
    func record(_ label: String) {
      events.append([
        "event": label, "t": CACurrentMediaTime() - start,
        "shell": work.map { NSStringFromRect($0.host.scene.capsuleFrame) },
        "history": work.map { $0.host.scene.conversation?.presented == true },
      ])
    }
    for mode in 0..<3 {
      m.mode = mode
      m.turned = false
      try await pause(750)
      for (step, open) in [true, false, true, false].enumerated() {
        record("m\(mode)-\(step)")
        m.turned = open
        if mode < 2 { for w in work { w.change(mode, open) } }
        try await pause(100)
        record("first\(mode)-\(step)")
        try await pause(step == 2 ? 60 : 1150)
        record("done\(mode)-\(step)")
      }
    }
    for mode in 0..<3 {
      m.mode = mode
      try await pause(650)
      m.turned = true
      if mode < 2 { for w in work { w.change(mode, true) } }
      if mode == 0 {
        let deadline = CACurrentMediaTime() + 3
        while work.contains(where: { $0.host.scene.conversation?.presented != true }) {
          guard CACurrentMediaTime() < deadline else { throw CocoaError(.coderValueNotFound) }
          try await pause(5)
        }
      }
      try await pause(70)
      record("hold-\(mode)")
      usleep(230_000)
      record("release-\(mode)")
      try await pause(550)
      m.turned = false
      if mode < 2 { for w in work { w.change(mode, false) } }
      try await pause(650)
    }
    try await recorder.finish()
    try JSONSerialization.data(withJSONObject: events).write(
      to: recorder.directory.appendingPathComponent("events.json"))
    window.orderOut(nil)
  }
}
