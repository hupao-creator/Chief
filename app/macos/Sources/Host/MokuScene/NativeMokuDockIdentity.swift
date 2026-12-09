import ChiefCore
import ChiefPluginAPI
import ChiefPluginUI
import QuartzCore
import SwiftUI

/// Only the passive mark flips. The editor, its layout seat and native input
/// lifecycle are independent of Thread/Harness identity changes.
struct NativeMokuDockIdentity<Face: View>: View {
    let state: NativeMokuSceneState
    let harness: AnyHarnessPlugin?
    let showsHarness: Bool
    let holdsMark: Bool
    let entranceReady: Bool
    let generation: UUID
    let animation: Animation?
    let onSettled: () -> Void
    @ViewBuilder var face: Face
    @Environment(\.scenePhase) private var scenePhase
    @State private var front: Mark?
    @State private var back: Mark?
    @State private var showingBack = false
    @State private var turning = false
    @State private var snapGeneration = 0
    @State private var transitionGeneration = 0
    @State private var nextMark: Mark?
    @State private var pendingCompletion: (() -> Void)?
    @State private var seat = UUID()

    private enum Identity: Equatable { case moku, harness(JSONText?) }
    private struct Mark {
        let identity: Identity
        let harness: AnyHarnessPlugin?
        static var eyes: Self { Self(identity: .moku, harness: nil) }
    }
    private struct Request: Equatable {
        let identity: Identity
        let holdsMark: Bool
        let entranceReady: Bool
        let generation: UUID
        let immediate: Bool
    }
    private var identity: Identity { showsHarness ? .harness(harness?.descriptor.id) : .moku }
    private var destination: Mark? { showingBack ? back : front }
    private var initialMark: Mark {
        showsHarness && entranceReady ? Mark(identity: identity, harness: harness) : .eyes
    }

    var body: some View {
        let turnGeneration = transitionGeneration
        NativeMokuIdentityFlip(showingBack: showingBack, animated: turning && animation != nil, onSettled: { didTurn(turnGeneration) },
            front: artwork(front ?? (back == nil ? initialMark : nil)), back: artwork(back))
            .id(snapGeneration)
            .frame(width: NativeMokuFaceLayout.seat.width, height: NativeMokuFaceLayout.seat.height)
            .onChange(of: Request(identity: identity, holdsMark: holdsMark, entranceReady: entranceReady, generation: generation,
                immediate: animation == nil || scenePhase != .active), initial: true) { _, request in
                update(request)
            }
            .onDisappear {
                releaseSeat()
                transitionGeneration &+= 1
                pendingCompletion = nil
                nextMark = nil
                turning = false
                showingBack = false
                front = nil
                back = nil
            }
            .environment(\.colorScheme, .dark)
            .foregroundStyle(.white)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func artwork(_ mark: Mark?) -> some View {
        if let mark {
            Group {
                switch mark.identity {
                case .moku: face
                case .harness:
                    if let logo = mark.harness { logo.logo(size: 24) }
                    else { Image(systemName: "terminal").font(.system(size: 22)) }
                }
            }
            .frame(width: NativeMokuFaceLayout.seat.width, height: NativeMokuFaceLayout.seat.height)
            .transition(.identity)
        }
    }

    private func update(_ request: Request) {
        // A new visit can borrow a flip to the same mark. Only its waiter may
        // admit the editor, and only after the angle has reached its endpoint.
        pendingCompletion = nil
        nextMark = nil
        // Keep the actual outgoing artwork even if Report withdraws its Thread
        // while the glass is still folding around the execution column.
        if request.holdsMark && !request.immediate { return }
        let target = showsHarness && !request.entranceReady ? destination ?? .eyes : initialMark
        if target.identity != .moku {
            state.harnessSeat = seat
            if showsHarness && request.entranceReady { pendingCompletion = onSettled }
        }
        if destination == nil || request.immediate {
            transitionGeneration &+= 1
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                // Keep the settled side to avoid remounting the resident face.
                if turning { snapGeneration &+= 1 }
                if showingBack { back = target; front = nil }
                else { front = target; back = nil }
                turning = false
            }
            complete()
        } else if destination?.identity == target.identity {
            if !turning { complete() }
        } else {
            turn(to: target)
        }
    }

    private func turn(to target: Mark) {
        let other = showingBack ? front : back
        if turning && other?.identity != target.identity {
            // Both sides still have visible work. Install a third Harness in
            // the hidden seat only once the current turn has landed.
            nextMark = target
            return
        }
        if showingBack { front = target } else { back = target }
        turning = true
        transitionGeneration &+= 1
        showingBack.toggle()
    }

    private func didTurn(_ generation: Int) {
        guard generation == transitionGeneration, turning else { return }
        turning = false
        if let next = nextMark {
            nextMark = nil
            turn(to: next)
        } else {
            if showingBack { front = nil } else { back = nil }
            complete()
        }
    }

    private func complete() {
        // Column ownership ends with the displayed turn. A replacement
        // composer can withdraw its admission callback while the eyes are
        // already turning into view.
        if destination?.identity == .moku { releaseSeat() }
        let completion = pendingCompletion
        pendingCompletion = nil
        completion?()
    }

    private func releaseSeat() {
        if state.harnessSeat == seat { state.harnessSeat = nil }
    }
}

/// The two artworks stay mounted in their original seat. The render server
/// handles the half-turn and hides the reverse side of each plane at the edge.
struct NativeMokuIdentityFlip<Front: View, Back: View>: NSViewRepresentable {
    let showingBack: Bool
    let animated: Bool
    let onSettled: () -> Void
    let front: Front
    let back: Back
    @Environment(\.self) private var environment

    init(showingBack: Bool, animated: Bool, onSettled: @escaping () -> Void, front: Front, back: Back) {
        self.showingBack = showingBack
        self.animated = animated
        self.onSettled = onSettled
        self.front = front
        self.back = back
    }

    func makeNSView(context: Context) -> NativeMokuFlipSeat { NativeMokuFlipSeat() }
    func updateNSView(_ seat: NativeMokuFlipSeat, context: Context) {
        seat.front.rootView = AnyView(front.environment(\.self, environment))
        seat.back.rootView = AnyView(back.environment(\.self, environment))
        seat.turn(back: showingBack, animated: animated, completion: onSettled)
    }
}

@MainActor final class NativeMokuFlipSeat: NSView {
    let front = NSHostingView(rootView: AnyView(EmptyView()))
    let back = NSHostingView(rootView: AnyView(EmptyView()))
    private var destination: Bool?
    private var generation = 0
    private var leg: (start: Double, end: Double, media: Double)?
    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        for view in [front, back] {
            view.sizingOptions = []
            view.safeAreaRegions = []
            view.wantsLayer = true
            view.layer?.isDoubleSided = false
            addSubview(view)
        }
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        for view in [front, back] where view.frame != bounds { view.frame = bounds }

    }
    override func hitTest(_ point: CGPoint) -> NSView? { nil }

    func turn(back showingBack: Bool, animated: Bool, completion: @escaping () -> Void) {
        guard destination != showingBack, let frontLayer = front.layer, let backLayer = back.layer else { return }
        let initial = destination == nil
        let media = CACurrentMediaTime()
        let start: Double
        if let leg {
            let progress = NativeReadingPageTiming.sample(x1: 0.76, x2: 0.24, at: (media - leg.media) / NativeReadingPageTiming.duration)
            start = leg.start + (leg.end - leg.start) * progress
        } else { start = destination == true ? Double.pi : 0 }
        let end = showingBack ? Double.pi : 0
        generation &+= 1
        let token = generation
        destination = showingBack
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if initial && animated {
            Task { @MainActor [weak self] in
                guard self?.generation == token else { return }
                completion()
            }
        }
        let animate = animated && !initial
        if animate {
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated { if self?.generation == token { completion() } }
            }
        }
        leg = animate ? (start, end, media) : nil
        for (plane, isBack) in [(frontLayer, false), (backLayer, true)] {
            let offset = isBack ? Double.pi : 0
            func visible(_ angle: Double) -> Bool { isBack ? angle > .pi / 2 : angle < .pi / 2 }
            func matrix(_ angle: Double) -> CATransform3D {
                // AppKit can anchor a backing layer at its corner. Project
                // around the middle of the mark in its own coordinates.
                let dx = plane.bounds.width * (0.5 - plane.anchorPoint.x)
                let dy = plane.bounds.height * (0.5 - plane.anchorPoint.y)
                var project = CATransform3DIdentity
                project.m34 = -0.5 / max(1, plane.bounds.height)
                let rot = CATransform3DRotate(project, offset - angle, 1, 0, 0)
                return CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-dx, -dy, 0), rot),
                                           CATransform3DMakeTranslation(dx, dy, 0))
            }
            plane.removeAnimation(forKey: "chief.harness.flip")
            plane.opacity = visible(end) ? 1 : 0
            plane.transform = CATransform3DIdentity
            if animate {
                let angles = (0...100).map { start + (end - start) * Double($0) / 100 }
                let rotation = CAKeyframeAnimation(keyPath: "transform")
                rotation.values = angles.map { NSValue(caTransform3D: matrix($0)) }
                let opacity = CAKeyframeAnimation(keyPath: "opacity")
                opacity.values = angles.map { visible($0) ? 1.0 : 0.0 }
                opacity.calculationMode = .discrete
                let group = CAAnimationGroup()
                group.duration = NativeReadingPageTiming.duration
                rotation.duration = group.duration
                opacity.duration = group.duration
                group.animations = [rotation, opacity]
                group.timingFunction = NativeReadingPageTiming.emphasizedOpening
                group.beginTime = plane.convertTime(media, from: nil)
                plane.add(group, forKey: "chief.harness.flip")
            }
        }
        CATransaction.commit()
    }
}
