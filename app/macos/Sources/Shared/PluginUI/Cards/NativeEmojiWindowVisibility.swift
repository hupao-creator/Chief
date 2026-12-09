import AppKit
import Observation
import SwiftUI

extension EnvironmentValues {
    @Entry package var nativeEmojiWindowVisibility: NativeEmojiWindowVisibility? = nil
}

public extension View {
    func nativeEmojiWindowAdmission() -> some View { modifier(NativeEmojiWindowAdmission()) }
}

@MainActor @Observable
package final class NativeEmojiWindowVisibility {
    @ObservationIgnored fileprivate weak var observer: NSView?
    package fileprivate(set) var visible = false

    /// SwiftUI updates may arrive after the native window has become occluded.
    /// Read the attached window again immediately before logging or queuing work.
    package var visibleNow: Bool { observer?.window?.occlusionState.contains(.visible) == true }
}

private struct NativeEmojiWindowAdmission: ViewModifier {
    @State private var visibility = NativeEmojiWindowVisibility()

    func body(content: Content) -> some View {
        content.environment(\.nativeEmojiWindowVisibility, visibility)
            .background(NativeEmojiWindowObserver(visibility: visibility).allowsHitTesting(false).accessibilityHidden(true))
    }
}

private struct NativeEmojiWindowObserver: NSViewRepresentable {
    let visibility: NativeEmojiWindowVisibility

    func makeNSView(context: Context) -> Observer { Observer(visibility: visibility) }
    func updateNSView(_ view: Observer, context: Context) {}
    static func dismantleNSView(_ view: Observer, coordinator: ()) { view.detach() }

    final class Observer: NSView {
        private let visibility: NativeEmojiWindowVisibility

        init(visibility: NativeEmojiWindowVisibility) {
            self.visibility = visibility
            super.init(frame: .zero)
            visibility.observer = self
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(publish),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            publish()
        }

        @objc private func publish() {
            // AppKit can attach during a SwiftUI update. Defer observed state
            // while leaving the live window available to admission checks.
            DispatchQueue.main.async { [visibility] in
                let visible = visibility.visibleNow
                if visibility.visible != visible { visibility.visible = visible }
            }
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            if visibility.observer === self { visibility.observer = nil }
            publish()
        }
    }
}
