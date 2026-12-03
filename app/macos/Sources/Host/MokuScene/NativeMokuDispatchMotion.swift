import QuartzCore
import SwiftUI

/// Both the face and the receipt sample the same operation clock in capsule coordinates.
private struct DispatchCue {
    struct Receipt {
        var message: NativeMokuTalkMessage
        let time: CFTimeInterval
        var started: Bool { message.dispatch?.phase == .started }
        func duration(reduced: Bool) -> Double { started ? (reduced ? 0.65 : 1.62) : 0.20 }
    }

    var pending: NativeMokuTalkMessage
    let began: CFTimeInterval
    let handoff: NativeMokuDispatchFrame?
    var receipt: Receipt?

    func frame(at now: CFTimeInterval, reduced: Bool, blink: Double = 1) -> NativeMokuDispatchFrame {
        let age = now - began
        let elapsed = receipt.map { max(0, now - $0.time) } ?? 0
        let duration = receipt?.duration(reduced: reduced) ?? .infinity
        let progress = receipt.map { $0.started ? min(1, elapsed / duration) : 1 } ?? 0
        let release = 1 - MokuRunningStory.smooth(elapsed / 0.18)
        let breath = reduced ? 0 : (0.5 - 0.5 * cos(age * 2 * .pi / 1.85)) * release
        // The eyes follow the crest only after acceptance, then settle before it leaves the capsule.
        let glance = receipt?.started == true && !reduced
            ? MokuRunningStory.smooth((progress - 0.22) / 0.18) * (1 - MokuRunningStory.smooth((progress - 0.59) / 0.23))
            : 0
        let ownership = reduced ? 1 : MokuRunningStory.smooth(min(age, duration - elapsed) / 0.14)
        let previous = age < 0.14 ? handoff : nil
        return NativeMokuDispatchFrame(pending: pending, receipt: receipt?.message, progress: progress, breath: breath,
            eyeOpening: MokuRunningStory.mix(previous?.eyeOpening ?? blink, 1 - 0.18 * breath + 0.04 * glance, ownership),
            gaze: MokuRunningStory.mix(previous?.gaze ?? 0, 3.2 * glance, ownership))
    }
}

struct NativeMokuDispatchFrame {
    let pending: NativeMokuTalkMessage
    let receipt: NativeMokuTalkMessage?
    let progress, breath, eyeOpening, gaze: Double
}

private extension EnvironmentValues {
    @Entry var dispatchCue: DispatchCue? = nil
}

struct NativeMokuDispatchMotion: ViewModifier {
    let message: NativeMokuTalkMessage?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var cue: DispatchCue?
    @State private var lastStarted: NativeMokuTalkMessage.ID?

    func body(content: Content) -> some View {
        content.environment(\.dispatchCue, cue)
            .onChange(of: message, initial: true) { previous, next in
                guard let next, let dispatch = next.dispatch else { cue = nil; return }
                let now = CACurrentMediaTime()
                let sameOperation = cue?.pending.id == next.id
                let waiting = sameOperation && cue?.receipt == nil
                if dispatch.phase == .dispatching {
                    if waiting {
                        cue?.pending = next
                    } else {
                        cue = DispatchCue(pending: next, began: now, handoff: cue?.frame(at: now, reduced: reduced))
                    }
                } else if sameOperation, cue?.receipt?.message.dispatch?.phase == dispatch.phase {
                    cue?.receipt?.message = next
                } else if dispatch.phase == .started {
                    guard lastStarted != next.id else { cue = nil; return }
                    lastStarted = next.id
                    // A fast peer can deliver its receipt before SwiftUI ever draws the pending notice.
                    if !waiting {
                        let outgoing = previous.flatMap { $0.id == next.id ? $0 : nil } ?? next
                        cue = DispatchCue(pending: outgoing, began: now, handoff: cue?.frame(at: now, reduced: reduced))
                    }
                    cue?.receipt = .init(message: next, time: now)
                } else if waiting {
                    cue?.receipt = .init(message: next, time: now)
                } else {
                    cue = nil
                }
            }
            .task(id: cue?.receipt.map { $0.time + $0.duration(reduced: reduced) }) {
                guard let receipt = cue?.receipt else { return }
                let remaining = receipt.time + receipt.duration(reduced: reduced) - CACurrentMediaTime()
                if remaining > 0 {
                    do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                }
                if !Task.isCancelled, cue?.receipt?.time == receipt.time { cue = nil }
            }
    }
}

/// Only these two small surfaces redraw per frame. The host and the rest of the Dock stay outside the timeline.
struct NativeMokuDispatchTimeline<Content: View>: View {
    let messageID: NativeMokuTalkMessage.ID?
    var blink: () -> Double = { 1 }
    @ViewBuilder var content: (NativeMokuDispatchFrame?) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dispatchCue) private var cue

    var body: some View {
        let active = cue?.pending.id == messageID ? cue : nil
        TimelineView(.animation(minimumInterval: active?.receipt?.started == true ? 1.0 / 60 : 1.0 / 30,
                                paused: active == nil || reduced || scenePhase != .active)) { _ in
            content(active?.frame(at: CACurrentMediaTime(), reduced: reduced, blink: blink()))
        }
    }
}

struct NativeMokuDispatchEyes: ViewModifier {
    let controller: NativeMokuCharacterMotion
    let input: NativeMokuCharacterInput
    let messageID: NativeMokuTalkMessage.ID?

    func body(content: Content) -> some View {
        NativeMokuDispatchTimeline(messageID: messageID, blink: { controller.blinkOpening(at: .now) }) { frame in
            let controlled = frame != nil && input.motion && controller.input != nil
            content.opacity(controlled ? 0 : 1)
                .overlay {
                    if let frame, controlled {
                        let pose = controller.pose
                        NativeMokuCapsuleEyes(left: pose.eye("l"), right: pose.eye("r"), blink: frame.eyeOpening)
                            .fill(input.dark ? Color.white : .black)
                            .offset(x: frame.gaze)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .transaction { $0.animation = nil }
        }
    }
}
