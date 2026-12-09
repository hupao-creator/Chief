import AppKit
import ChiefCore
import QuartzCore
import SwiftUI

/// Presentation only. `ThreadCardProviderStatus` owns the on-demand lookup and
/// its viewport gate; this view keeps the system fallback until artwork exists.
struct NotoEmojiBadge: View {
    let emoji: String
    let artwork: NotoBadgeArtwork?
    let running: Bool

    var body: some View {
        Group {
            if let artwork, artwork.emoji == emoji {
                NotoThreadBadge(artwork: artwork, running: running)
                    .frame(width: ThreadCardProviderStatus.diameter, height: ThreadCardProviderStatus.diameter)
                    .frame(width: 22, height: 22)
            } else {
                Text(verbatim: emoji).font(.system(size: 21))
            }
        }
    }
}

struct NotoThreadBadge: NSViewRepresentable {
    let artwork: NotoBadgeArtwork
    let running: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.threadCardAnimationVisibility) private var visibility
    @Environment(\.threadCardCloudAnimationsEnabled) private var enabled
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.nativeEmojiDisplayVisible) private var displayVisible

    func makeNSView(context: Context) -> NotoThreadBadgeSurface { NotoThreadBadgeSurface() }

    func updateNSView(_ view: NotoThreadBadgeSurface, context: Context) {
        view.update(artwork, running: running, motion: running && enabled && !reduceMotion
                    && scenePhase != .background && (visibility?.isVisible ?? true),
                    displayVisible: displayVisible && scenePhase != .background
                        && (visibility?.isVisible ?? true))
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
    private struct DisplayState: Equatable {
        let emoji: String
        let running: Bool
    }

    private let ink = CALayer()
    private var artwork: NotoBadgeArtwork?
    private var wantsMotion = false
    private var wantsDisplay = false
    private var running = false
    private var displayedState: DisplayState?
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

    func update(_ artwork: NotoBadgeArtwork, running: Bool, motion: Bool, displayVisible: Bool) {
        if self.artwork !== artwork {
            stopPlayback()
            self.artwork = artwork
            self.displayedState = nil
            ink.contents = artwork.still
        }
        self.running = running
        wantsDisplay = displayVisible
        identifier = NSUserInterfaceItemIdentifier(running ? "NotoRunningBadge" : "NotoRestingBadge")
        wantsMotion = motion
        synchronize()
    }

    func retire() {
        wantsMotion = false
        wantsDisplay = false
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

    private func synchronizeDisplay() {
        let visible = wantsDisplay && !bounds.isEmpty && !isHiddenOrHasHiddenAncestor
            && window?.occlusionState.contains(.visible) == true
        let next = visible
            ? artwork.map { DisplayState(emoji: $0.emoji, running: running) }
            : nil
        guard next != displayedState else { return }
        displayedState = next
        guard let next else { return }
        DevDiagnostics.emojiUsage(surface: "badge", branch: "displayed",
                                  emoji: next.emoji, active: next.running)
    }

    @objc private func synchronize() {
        synchronizeDisplay()
        let visible = wantsMotion && !bounds.isEmpty && !isHiddenOrHasHiddenAncestor
            && window?.occlusionState.contains(.visible) == true
        guard visible != admitted, let artwork else { return }
        guard visible else { stopPlayback(); return }
        admitted = true
        if let image = artwork.entry.animation {
            let shownEmoji = artwork.emoji
            let subgroup = artwork.entry.subgroup
            load = Task { [weak self] in
                guard let loop = await NotoBadgeCatalog.shared.loop(for: artwork) else {
                    if !Task.isCancelled {
                        DevDiagnostics.emojiUsage(surface: "badge", branch: "official_failed",
                                                  emoji: shownEmoji, subgroup: subgroup)
                    }
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.side = image.side ?? 22
                self.placeInk()
                let animation = CAKeyframeAnimation(keyPath: "contents")
                animation.values = loop.frames + [loop.frames[0]]
                animation.keyTimes = (loop.times + [1]).map(NSNumber.init(value:))
                animation.calculationMode = .discrete
                animation.duration = loop.duration
                animation.repeatCount = .infinity
                self.ink.add(animation, forKey: "noto.frames")
                DevDiagnostics.emojiUsage(surface: "badge", branch: "official_playing",
                                          emoji: shownEmoji, subgroup: subgroup)
            }
        } else {
            let movement = BadgeMovement(subgroup: artwork.entry.subgroup)
            ink.anchorPoint = CGPoint(x: 0.5, y: movement == .sway ? 0 : 0.5)
            placeInk()
            let motion = CAKeyframeAnimation(keyPath: "transform")
            motion.values = [0, 1, -0.4, 0, 0].map { NSValue(caTransform3D: movement.transform(at: $0)) }
            motion.keyTimes = [0, 0.46 / 2.1, 1.04 / 2.1, 1.34 / 2.1, 1].map(NSNumber.init(value:))
            motion.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
            motion.duration = 2.1
            motion.repeatCount = .infinity
            ink.add(motion, forKey: "noto.movement")
            DevDiagnostics.emojiUsage(surface: "badge", branch: "micro_playing",
                                      emoji: artwork.emoji, subgroup: artwork.entry.subgroup)
        }
    }
}
