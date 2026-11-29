import AppKit
import SwiftUI
import ChiefCore
import ChiefPluginUI

struct ScrollMarker: NSViewRepresentable {
    let reader: Reader
    let id: JSONText
    @Environment(\.nativeReadingInteractionActive) private var active

    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        reader.markers.add(marker)
        return marker
    }
    func updateNSView(_ view: Marker, context: Context) { view.id = id; view.active = active }
    final class Marker: NSView {
        var id: JSONText?
        var active = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Records mounted viewport and preview observations for the window replay.
@MainActor final class Reader: ObservableObject {
    @Published var locale = Locale(identifier: "zh-Hans")
    let markers = NSHashTable<ScrollMarker.Marker>.weakObjects()
    let controls = NativeReadingInteractions()
    let visit = UUID()
    let request = ThreadConversationReadingTarget(requestId: "initial", mode: .history,
        executionId: Execution.history[2].id, position: .executionStart)

    struct Preview {
        let index: Int
        let distance: Double
        let armed: Bool
    }
    var pull: Preview? {
        let state = controls.snapshot(visit: visit).first { $0["role"] == .text("history.edgePreview") }?["value"]
        guard let state, let index = Execution.history.firstIndex(where: { state["row"] == .string($0.id) }),
              let distance = state["distance"]?.numberValue else { return nil }
        return Preview(index: index, distance: distance, armed: state["armed"] == .bool(true))
    }

    static func limits(of clip: NSClipView) -> ClosedRange<CGFloat> {
        // The replay derives the ordinary document range from its laid-out size.
        let insets = (clip.superview as? NSScrollView)?.contentInsets ?? NSEdgeInsets()
        let top = -insets.top
        let bottom = (clip.documentView?.frame.maxY ?? 0) - clip.bounds.height + insets.bottom
        return top...max(top, bottom)
    }
}
@MainActor final class ReaderWindow: NSWindow {
    let reader = Reader()
}
