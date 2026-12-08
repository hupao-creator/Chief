import AppKit
import ChiefLayoutDiagnostics
import OSLog
import SwiftUI

@objc(ChiefLayoutFixtureContainer)
private final class FixtureContainer: NSView {}

@objc(ChiefLayoutFixtureDriver)
private final class FixtureDriver: NSView {
    var duringUpdate: (() -> Void)?
    override func updateConstraints() {
        let run = duringUpdate
        duringUpdate = nil
        run?()
        super.updateConstraints()
    }
}

@MainActor private final class Reentry: ObservableObject {
    weak var receiver: NSView?
    weak var host: NSView?
    @Published var armed = false
    var entered = false
    var requestFittingSize = false

    func requestDuringUpdate() {
        guard armed, !entered, let receiver, let host else { return }
        entered = true
        if requestFittingSize {
            _ = host.fittingSize
        } else if let driver = receiver as? FixtureDriver {
            driver.duringUpdate = {
                host.needsUpdateConstraints = true
                host.updateConstraintsForSubtreeIfNeeded()
            }
            driver.needsUpdateConstraints = true
            driver.updateConstraintsForSubtreeIfNeeded()
        } else {
            host.needsUpdateConstraints = true
            receiver.needsUpdateConstraints = true
            receiver.updateConstraintsForSubtreeIfNeeded()
        }
    }
}

private struct NativeChild: NSViewRepresentable {
    let armed: Bool
    let reentry: Reentry
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        if armed { reentry.requestDuringUpdate() }
    }
}

private struct Content: View {
    @ObservedObject var reentry: Reentry
    var body: some View {
        VStack {
            Text(reentry.armed ? "Updated" : "Ready")
            NativeChild(armed: reentry.armed, reentry: reentry).frame(width: 80, height: 30)
        }
    }
}

@main private struct LayoutReentry {
    @MainActor static func main() {
        let options = CommandLine.arguments
        precondition(options.count == 2)
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        ChiefLayoutDiagnosticsInstall()
        let model = Reentry()
        model.requestFittingSize = options[1] == "fitting"
        let container = FixtureContainer(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        let host = NSHostingView(rootView: Content(reentry: model))
        host.frame = container.bounds
        container.addSubview(host)
        model.receiver = container
        model.host = host
        if options[1] == "ambiguous" || options[1] == "ambiguous-second" {
            let sibling = NSHostingView(rootView: Text("Second host"))
            sibling.frame = NSRect(x: 150, y: 90, width: 120, height: 30)
            if options[1] == "ambiguous-second" {
                container.addSubview(sibling, positioned: .below, relativeTo: host)
            } else {
                container.addSubview(sibling)
            }
        }
        let hosts = container.subviews.count
        if options[1] == "nested" {
            let driver = FixtureDriver(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
            container.addSubview(driver)
            model.receiver = driver
        }
        let panel = NSPanel(contentRect: container.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        panel.contentView = container
        panel.orderBack(nil)
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            if options[1] == "quiet" {
                host.needsUpdateConstraints = true
                container.updateConstraintsForSubtreeIfNeeded()
            } else {
                model.armed = true
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while options[1] != "quiet" && !model.entered && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(15))
            }
            guard options[1] == "quiet" || model.entered else { exit(2) }
            print(#"{"window":\#(panel.windowNumber),"hosts":\#(hosts),"invoked":\#(model.entered)}"#)
            Logger(subsystem: "dev.chief.replay.layout", category: "fixture").notice("layout replay finished")
            panel.orderOut(nil)
            application.terminate(nil)
        }
        application.run()
    }
}
