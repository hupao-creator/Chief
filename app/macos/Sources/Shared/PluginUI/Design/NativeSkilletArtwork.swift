import AppKit
import QuartzCore
import SwiftUI

package struct NativeSkilletArrival: Equatable {
    package static let duration: TimeInterval = 0.80
    package let admittedAt: TimeInterval
    let loadingSince: TimeInterval

    package init(loadingSince: TimeInterval) {
        self.admittedAt = CACurrentMediaTime()
        self.loadingSince = loadingSince
    }
}

package enum NativeSkilletPresentation: Equatable {
    case loading(since: TimeInterval, workspace: Bool)
    /// The measured transparent 784 × 272 artwork seat in viewport coordinates.
    case empty(seat: CGRect, arrival: NativeSkilletArrival?)
}

package struct NativeSkilletArtwork: NSViewRepresentable {
    package let presentation: NativeSkilletPresentation
    @Environment(\.scenePhase) private var phase

    package init(presentation: NativeSkilletPresentation) { self.presentation = presentation }

    package func makeNSView(context: Context) -> NativeSkilletView { NativeSkilletView(frame: .zero) }
    package func updateNSView(_ view: NativeSkilletView, context: Context) {
        view.configure(presentation, active: phase != .background,
            ink: NativePalette.overview.ink.swiftUI.resolve(in: context.environment).cgColor,
            paper: NativePalette.overview.surface.swiftUI.resolve(in: context.environment).cgColor)
    }
    package static func dismantleNSView(_ view: NativeSkilletView, coordinator: ()) { view.stop() }
}

/// The toss, handoff and idle all use absolute media time. Submitting a new
/// geometry after a resize or an occlusion rejoins the same authored phase.
@MainActor
package final class NativeSkilletView: NSView {
    private var toss: NativeSkilletToss?
    private var sleep: NativeSkilletSleep?
    private var presentation: NativeSkilletPresentation?
    private var active = false
    private var ink: CGColor = .black
    private var paper: CGColor = .white
    private struct Layout: Equatable {
        let presentation: NativeSkilletPresentation
        let rect: CGRect
        let scale: CGFloat
        let ink: CGColor
        let paper: CGColor
        let visible: Bool
    }
    private var applied: Layout?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    isolated deinit { NotificationCenter.default.removeObserver(self) }
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    fileprivate func configure(_ presentation: NativeSkilletPresentation, active: Bool, ink: CGColor, paper: CGColor) {
        self.presentation = presentation
        self.active = active
        self.ink = ink
        self.paper = paper
        synchronize()
    }

    fileprivate func stop() {
        presentation = nil
        applied = nil
        removeToss()
        removeSleep()
        NotificationCenter.default.removeObserver(self)
    }
    package override func layout() { super.layout(); synchronize() }
    package override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); synchronize() }
    package override func viewDidHide() { super.viewDidHide(); synchronize() }
    package override func viewDidUnhide() { super.viewDidUnhide(); synchronize() }
    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            if let clip = enclosingScrollView?.contentView {
                NotificationCenter.default.addObserver(self, selector: #selector(windowVisibilityChanged),
                    name: NSView.boundsDidChangeNotification, object: clip)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(windowVisibilityChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        synchronize()
    }
    @objc private func windowVisibilityChanged() { synchronize() }

    private func synchronize() {
        guard let presentation else { return }
        let visible = active && !visibleRect.isEmpty && !isHiddenOrHasHiddenAncestor
            && window?.occlusionState.contains(.visible) == true
        let next = Layout(presentation: presentation, rect: bounds, scale: window?.backingScaleFactor ?? 1,
                          ink: ink, paper: paper, visible: visible)
        guard applied != next else { return }
        applied = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let toss { SkilletTrack.remove(from: toss.carrier) }
        sleep?.stop()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let now = CACurrentMediaTime()
        switch presentation {
        case let .loading(since, workspace):
            removeSleep()
            let toss = ensureToss()
            toss.carrier.opacity = 1
            toss.carrier.position = center
            let scale = min(bounds.width / 250, bounds.height / 152)
            toss.carrier.setAffineTransform(.init(scaleX: scale, y: scale))
            toss.configure(workspace: workspace)
            let track = SkilletTrack(start: since, duration: SkilletTossPose.duration, repeats: true)
            if visible {
                toss.play(SkilletTossPose.cycle, track: track)
            } else {
                toss.play([SkilletTossPose.toss(at: now - since)], track: track)
            }
        case let .empty(seat, arrival):
            let frame = CGRect(x: seat.minX, y: bounds.maxY - seat.maxY, width: seat.width, height: seat.height)
            let sleep = ensureSleep()
            let wallTime = Date().timeIntervalSinceReferenceDate
            let phase = wallTime.truncatingRemainder(dividingBy: NativeSkilletSleep.period)
            let bobStart = now - phase
            sleep.present(in: frame, ink: ink, paper: paper, backing: next.scale, bobStart: bobStart, active: visible)
            guard visible, let arrival, now < arrival.admittedAt + NativeSkilletArrival.duration else {
                removeToss()
                return
            }
            let toss = ensureToss()
            toss.configure(workspace: true)
            settle(toss, into: sleep, arrival: arrival, frame: frame, center: center, bobStart: bobStart)
        }
    }

    private func ensureToss() -> NativeSkilletToss {
        if let toss { return toss }
        let result = NativeSkilletToss()
        layer?.addSublayer(result.carrier)
        toss = result
        return result
    }
    private func ensureSleep() -> NativeSkilletSleep {
        if let sleep { return sleep }
        let result = NativeSkilletSleep()
        result.install(in: self)
        sleep = result
        return result
    }
    private func removeToss() {
        toss?.carrier.removeFromSuperlayer()
        toss = nil
    }
    private func removeSleep() {
        sleep?.uninstall()
        sleep = nil
    }

    private func settle(_ toss: NativeSkilletToss, into sleep: NativeSkilletSleep, arrival: NativeSkilletArrival,
                        frame: CGRect, center: CGPoint, bobStart: TimeInterval) {
        let scale = frame.width / 245
        let fromScale = min(1, bounds.width / 250, bounds.height / 152)
        let duration = NativeSkilletArrival.duration
        let track = SkilletTrack(start: arrival.admittedAt, duration: duration)
        let times = SkilletTrack.samples(duration: duration) { $0 }
        let poses = times.map { time in
            let progress = time / duration
            var pose = SkilletTossPose.toss(at: arrival.admittedAt - arrival.loadingSince + time)
            pose.motion = 1 - SkilletTrack.smooth(progress / 0.57)
            pose.tuck = SkilletTrack.smooth((progress - 0.08) / 0.47)
            pose.sleep = SkilletTrack.smooth((progress - 0.45) / 0.50)
            return pose
        }
        let travel = times.map { SkilletTrack.smooth($0 / duration / 0.84) }
        let positions = times.indices.map { index in
            let bob = NativeSkilletSleep.bob(at: arrival.admittedAt + times[index] - bobStart)
            let targetY = frame.midY + 22.5 * scale + poses[index].sleep * bob
            return CGPoint(x: center.x + (frame.midX - center.x) * travel[index],
                           y: center.y + (targetY - center.y) * travel[index])
        }
        track.set("position", on: toss.carrier, values: positions)
        track.set("transform.scale", on: toss.carrier, values: travel.map { fromScale + (scale - fromScale) * $0 })
        toss.play(poses, track: track)
        // Model endpoints decide the handoff even if the SwiftUI owner cannot
        // remove its entrance value until after the main run loop resumes.
        track.holdOpacity(1, until: 0, on: toss.carrier)
        sleep.arrive(with: track, opacity: poses.map(\.sleep))
    }
}

struct SkilletTrack {
    let start: TimeInterval
    let duration: TimeInterval
    var repeats = false

    static func smooth(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }
    static func samples<T>(duration: TimeInterval, perSecond: Int = 120, _ value: (TimeInterval) -> T) -> [T] {
        let count = Int(ceil(duration * Double(perSecond)))
        return (0...count).map { value(duration * Double($0) / Double(count)) }
    }

    func set<T: Equatable>(_ property: String, on layer: CALayer, values: [T], discrete: Bool = false) {
        guard let endpoint = values.last else { return }
        layer.setValue(endpoint, forKeyPath: property)
        guard let first = values.first, values.contains(where: { $0 != first }) else { return }
        // Keep the times on both sides of a hold; constant stretches need no intermediate samples.
        let last = values.count - 1
        let keys = values.indices.filter { $0 == 0 || $0 == last || values[$0 - 1] != values[$0] || values[$0] != values[$0 + 1] }
        let animation = CAKeyframeAnimation(keyPath: property)
        animation.values = keys.map { values[$0] }
        animation.keyTimes = keys.map { NSNumber(value: Double($0) / Double(last)) }
        animation.calculationMode = discrete ? .discrete : .linear
        submit(animation, on: layer, key: property)
    }

    func holdOpacity(_ current: Float, until endpoint: Float, on layer: CALayer) {
        layer.opacity = endpoint
        let hold = CABasicAnimation(keyPath: "opacity")
        hold.fromValue = current
        hold.toValue = current
        submit(hold, on: layer, key: "opacity")
    }

    private func submit(_ animation: CAAnimation, on layer: CALayer, key: String) {
        animation.duration = duration
        animation.beginTime = layer.convertTime(start, from: nil)
        if repeats { animation.repeatCount = .infinity }
        layer.add(animation, forKey: key)
    }

    static func remove(from layer: CALayer) {
        layer.removeAllAnimations()
        for child in layer.sublayers ?? [] { remove(from: child) }
    }
}
