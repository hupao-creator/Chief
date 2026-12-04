import AppKit
import ChiefPluginUI
import QuartzCore
import SwiftUI

/// All frames use the Dock host's flipped coordinate space. The reader and
/// composer already have their measured destination layout when a visit opens.
struct NativeMokuHistorySeat: Equatable {
    enum Row: Equatable {
        case compact, input
        case notice(CGSize)
    }
    var visit: UUID?
    var row: Row
    var reading: Bool
    var compact: Bool  // Measured before the Landing scale is applied.
    var shell: CGRect
    var face: CGPoint
    var viewport: CGSize
    var outsideInk: [CGRect]
    var available: Bool
    var usesBarMaterial: Bool
    var opaque: Bool
    var hovered: Bool

    var pose: NativeSettingsSeat.Pose { .init(shell: shell, face: face) }
}

@MainActor final class NativeMokuHistoryReveal {
    private let material: NativeMokuBarMaterial
    private let travel: NativeMokuHorizontalTravelHandle
    private let aperture = CALayer()
    private let opening = CALayer()
    private let outsideInk = CAShapeLayer()
    private weak var content: CALayer?
    private weak var face: CALayer?
    weak var editorInk: NativeMokuInkMask.Surface?
    private weak var editorLayer: CALayer?
    private let editorAperture = CALayer()
    private var departure: NativeSettingsSeat.Pose?
    private var previous: NativeMokuHistorySeat?
    private var sequence = 0
    private enum Motion { case fold, inputResize }
    private var motion: Motion?
    private let key = "chief.history.reveal"

    init(material: NativeMokuBarMaterial, travel: NativeMokuHorizontalTravelHandle) {
        self.material = material
        self.travel = travel
        aperture.addSublayer(opening)
        aperture.addSublayer(outsideInk)
        opening.backgroundColor = CGColor(gray: 0, alpha: 1)
        opening.cornerCurve = .continuous
    }

    func update(_ next: NativeMokuHistorySeat, hosting: NSView) -> NativeSettingsSeat.Pose? {
        guard previous != next, let rendered = hosting.layer else { return nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit()
            reportCompactShell()
        }
        material.place(in: next.shell, hosting: hosting, enabled: next.usesBarMaterial, opaque: next.opaque, hovered: next.hovered)
        let old = previous
        previous = next
        // The hosting layer also draws the voice orb and running dots outside the shell.
        if old?.outsideInk != next.outsideInk {
            let path = CGMutablePath()
            for rect in next.outsideInk { path.addRect(rect) }
            outsideInk.path = path
        }
        guard let old, old.available && next.available, old.viewport == next.viewport,
              !old.shell.isEmpty, !next.shell.isEmpty else {
            let handoff = old.flatMap { seat in
                seat.available && !next.available && seat.viewport == next.viewport ? displayedPose(for: seat) : nil
            }
            if motion != nil && (old?.viewport != next.viewport || !next.available) { stop() }
            return handoff
        }
        let nextMotion: Motion
        if old.visit != next.visit || old.row != next.row || motion == .fold && old.shell != next.shell {
            nextMotion = .fold
        } else if next.row == .input, next.visit == nil, old.reading == next.reading,
                  old.usesBarMaterial && next.usesBarMaterial, old.shell.width == next.shell.width,
                  old.shell.height != next.shell.height {
            nextMotion = .inputResize
        } else {
            if motion == .inputResize && (old.shell != next.shell || !next.usesBarMaterial) { stop() }
            return nil
        }
        // The previous track can still be on screen when Escape or another
        // secondary press arrives. Start the next leg at its displayed bounds.
        let pose = displayedPose(for: old)
        let source = pose.shell
        let sourceFace = pose.face
        stop()
        guard source != next.shell else { return nil }

        departure = pose
        let token = sequence
        let spring = Spring.smooth(duration: NativeMokuCapsuleLayout.overviewExpansionDuration)
        let duration = next.reading ? NativeReadingPageTiming.duration : max(NativeMokuCapsuleLayout.overviewExpansionDuration, spring.settlingDuration)
        let intervals = Int(ceil(duration * 120))
        let progress = (0...intervals).map { index in
            next.reading ? Double(index) / Double(intervals) : index == intervals ? 1 : spring.value(target: 1.0, time: duration * Double(index) / Double(intervals))
        }
        func interpolate(_ a: CGFloat, _ b: CGFloat, _ p: Double) -> CGFloat { a + (b - a) * p }
        let frames = progress.map { p in
            CGRect(x: interpolate(source.minX, next.shell.minX, p), y: interpolate(source.minY, next.shell.minY, p),
                   width: interpolate(source.width, next.shell.width, p), height: interpolate(source.height, next.shell.height, p))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.sequence == token else { return }
                self.stop()
                self.reportCompactShell()
            }
        }
        let animation = NativeMokuShellAnimation(key: key, duration: duration,
            timingFunction: next.reading ? NativeReadingPageTiming.emphasizedOpening : nil)

        content = rendered
        motion = nextMotion
        aperture.frame = rendered.bounds
        opening.frame = next.shell
        opening.cornerRadius = min(NativeMokuCapsuleLayout.cornerRadius, next.shell.height / 2, next.shell.width / 2)
        animation.apply(opening, [
            ("bounds.size", frames.map(\.size)),
            ("position", frames.map { CGPoint(x: $0.midX, y: $0.midY) }),
            ("cornerRadius", frames.map { min(NativeMokuCapsuleLayout.cornerRadius, $0.height / 2, $0.width / 2) })
        ])
        rendered.mask = aperture
        material.animate(frames: frames, fittedTo: next.shell, hosting: hosting, animation: animation)
        // The eyes cross the attachment seat while the editor is already legible.
        // Reveal artwork to their right without delaying the text or the Send seat.
        if nextMotion == .fold, next.row == .input, next.visit == nil, !next.reading,
           let editor = editorInk {
            let layer = editor.fill
            let width = max(editor.bounds.width, next.shell.width)
            editorAperture.anchorPoint = CGPoint(x: 0, y: 0)
            editorAperture.bounds = CGRect(x: 0, y: 0, width: width, height: editor.bounds.height)
            editorAperture.backgroundColor = CGColor(gray: 1, alpha: 1)
            let positions = progress.map { p in
                let x = interpolate(sourceFace.x, next.face.x, p) + 14
                return CGPoint(x: x - next.shell.minX, y: 0)
            }
            editorAperture.position = positions.last ?? .zero
            layer.mask = editorAperture
            editorLayer = layer
            animation.apply(editorAperture, [("position", positions)])
        }
        // During an open editor resize the live row already carries its eyes
        // and controls. Only a fold needs to move the face independently.
        if nextMotion == .fold, let view = characterFace(in: hosting), let eye = view.layer {
            face = eye
            let a = view.convertToLayer(view.convert(sourceFace, from: hosting))
            let b = view.convertToLayer(view.convert(next.face, from: hosting))
            animation.apply(eye, [
                ("transform.translation.x", progress.map { (a.x - b.x) * (1 - $0) }),
                ("transform.translation.y", progress.map { (a.y - b.y) * (1 - $0) })
            ], additive: true)
        }
        CATransaction.commit()
        return nil
    }

    func seat(in viewport: CGSize) -> NativeMokuHistorySeat? {
        previous?.viewport == viewport ? previous : nil
    }

    private func displayedPose(for seat: NativeMokuHistorySeat) -> NativeSettingsSeat.Pose {
        guard motion != nil, let departure else { return seat.pose }
        guard let frame = opening.presentation()?.frame else { return departure }
        let width = seat.shell.width - departure.shell.width
        let height = seat.shell.height - departure.shell.height
        let t = abs(width) >= abs(height) && width != 0 ? (frame.width - departure.shell.width) / width
            : height != 0 ? (frame.height - departure.shell.height) / height : 1
        return .init(shell: frame, face: CGPoint(x: departure.face.x + (seat.face.x - departure.face.x) * t,
                                                 y: departure.face.y + (seat.face.y - departure.face.y) * t))
    }

    private func characterFace(in view: NSView) -> NSView? {
        if let flip = view as? NativeMokuFlipSeat { return flip }
        if let seat = view as? NativeMokuCharacterCanvas, seat.seat == .face { return seat }
        for child in view.subviews {
            if let result = characterFace(in: child) { return result }
        }
        return nil
    }

    private var compactShellPresented: Bool? {
        guard let previous, previous.available else { return nil }
        return motion == nil && previous.compact
    }

    private func reportCompactShell() {
        // The fitted row is already compact while the compositor is still folding.
        // Publish outside the representable update and let a replacement leg win.
        let compact = compactShellPresented
        guard compact != travel.compactShellPresented else { return }
        Task { @MainActor [weak self] in
            guard let self, compact == self.compactShellPresented else { return }
            self.travel.compactShellPresented = compact
        }
    }

    func stop() {
        sequence &+= 1
        guard motion != nil else { return }
        motion = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        material.removeAnimations(forKey: key)
        if editorLayer?.mask === editorAperture { editorLayer?.mask = nil }
        editorAperture.removeAnimation(forKey: key)
        if content?.mask === aperture { content?.mask = nil }
        opening.removeAnimation(forKey: key)
        face?.removeAnimation(forKey: key)
        CATransaction.commit()
    }

    func retire() {
        stop()
        previous = nil
        reportCompactShell()
    }
}
