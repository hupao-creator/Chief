import AppKit
import ChiefCore
import QuartzCore
import SwiftUI

struct NotoThreadBadge: NSViewRepresentable {
    let emoji: String
    let entry: NotoBadgeEntry
    let running: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.threadCardAnimationVisibility) private var visibility
    @Environment(\.threadCardCloudAnimationsEnabled) private var enabled
    @Environment(\.scenePhase) private var scenePhase

    func makeNSView(context: Context) -> NotoThreadBadgeSurface { NotoThreadBadgeSurface() }

    func updateNSView(_ view: NotoThreadBadgeSurface, context: Context) {
        view.update(emoji, entry, running: running, motion: running && enabled && !reduceMotion
                    && scenePhase != .background && (visibility?.isVisible ?? true))
    }

    static func dismantleNSView(_ view: NotoThreadBadgeSurface, coordinator: ()) { view.retire() }
}

private enum BadgeMovement {
    case turn, sway, write, lift

    init(subgroup: String) {
        switch subgroup {
        case "place-map", "time": self = .turn
        case "writing": self = .write
        case "plant-flower", "plant-other", "flag", "country-flag", "subdivision-flag": self = .sway
        default: self = .lift
        }
    }

    func transform(at phase: CGFloat) -> CATransform3D {
        switch self {
        case .turn: CATransform3DMakeRotation(phase * 8 * .pi / 180, 0, 0, 1)
        case .sway: CATransform3DMakeRotation(phase * 5 * .pi / 180, 0, 0, 1)
        case .write: CATransform3DMakeTranslation(1.5 * phase, 0.75 * phase, 0)
        case .lift: CATransform3DMakeTranslation(0, phase, 0)
        }
    }
}

final class NotoThreadBadgeSurface: NSView {
    private let ink = CALayer()
    private var emoji = ""
    private var entry: NotoBadgeEntry?
    private var wantsMotion = false
    private var admitted = false
    private var side: CGFloat = 22
    private var load: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        ink.actions = ["contents": NSNull(), "anchorPoint": NSNull()]
        ink.contentsGravity = .resizeAspect
        layer?.addSublayer(ink)
    }
    required init?(coder: NSCoder) { nil }
    isolated deinit {
        load?.cancel()
        NotificationCenter.default.removeObserver(self)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func update(_ emoji: String, _ entry: NotoBadgeEntry, running: Bool, motion: Bool) {
        if self.entry != entry || self.emoji != emoji {
            stopPlayback()
            self.entry = entry
            self.emoji = emoji
            let still = NotoBadgeCatalog.still(entry.still)
            ink.contents = still
            if still == nil {
                DevDiagnostics.emojiUsage(surface: "badge", branch: "still_failed", emoji: emoji, subgroup: entry.subgroup)
            }
        }
        identifier = NSUserInterfaceItemIdentifier(running ? "NotoRunningBadge" : "NotoRestingBadge")
        wantsMotion = motion
        synchronize()
    }

    func retire() {
        wantsMotion = false
        stopPlayback()
    }

    override func layout() { super.layout(); placeInk(); synchronize() }
    override func viewDidHide() { super.viewDidHide(); synchronize() }
    override func viewDidUnhide() { super.viewDidUnhide(); synchronize() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(synchronize),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        synchronize()
    }

    private func placeInk() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ink.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        ink.position = CGPoint(x: bounds.midX, y: bounds.midY + (ink.anchorPoint.y - 0.5) * side)
        CATransaction.commit()
    }

    private func stopPlayback() {
        load?.cancel()
        load = nil
        admitted = false
        ink.removeAllAnimations()
        side = 22
        ink.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        placeInk()
    }

    @objc private func synchronize() {
        let visible = wantsMotion && !bounds.isEmpty && !isHiddenOrHasHiddenAncestor
            && window?.occlusionState.contains(.visible) == true
        guard visible != admitted, let entry else { return }
        guard visible else { stopPlayback(); return }
        admitted = true
        if let image = entry.animation {
            let shownEmoji = emoji, subgroup = entry.subgroup
            load = Task { [weak self] in
                guard let self else { return }
                guard let loop = await NotoBadgeLoops.shared.load(image) else {
                    if !Task.isCancelled {
                        DevDiagnostics.emojiUsage(surface: "badge", branch: "official_failed", emoji: shownEmoji, subgroup: subgroup)
                    }
                    return
                }
                guard !Task.isCancelled else { return }
                self.side = image.side ?? 22
                self.placeInk()
                let animation = CAKeyframeAnimation(keyPath: "contents")
                animation.values = loop.frames + [loop.frames[0]]
                animation.keyTimes = (loop.times + [1]).map(NSNumber.init(value:))
                animation.calculationMode = .discrete
                animation.duration = loop.duration
                animation.repeatCount = .infinity
                self.ink.add(animation, forKey: "noto.frames")
                DevDiagnostics.emojiUsage(surface: "badge", branch: "official_playing", emoji: shownEmoji, subgroup: subgroup)
            }
        } else {
            let movement = BadgeMovement(subgroup: entry.subgroup)
            ink.anchorPoint = CGPoint(x: 0.5, y: movement == .sway ? 0 : 0.5)
            placeInk()
            let motion = CAKeyframeAnimation(keyPath: "transform")
            motion.values = [0, 1, -0.4, 0, 0].map { NSValue(caTransform3D: movement.transform(at: $0)) }
            motion.keyTimes = [0, 0.46 / 2.1, 1.04 / 2.1, 1.34 / 2.1, 1].map(NSNumber.init(value:))
            motion.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
            motion.duration = 2.1
            motion.repeatCount = .infinity
            ink.add(motion, forKey: "noto.movement")
            DevDiagnostics.emojiUsage(surface: "badge", branch: "micro_playing", emoji: emoji, subgroup: entry.subgroup)
        }
    }
}
