import AppKit
import ChiefCore
import Observation
import QuartzCore
import SwiftUI

struct HistoryPageReplacement: Equatable {
    let generation: Int
    let direction: CGFloat
    let duration: TimeInterval
}

@Observable private final class HistoryDocumentAdmission {
    var active = true
}

private struct HistoryDocumentGate: ViewModifier {
    let admission: HistoryDocumentAdmission
    func body(content: Content) -> some View {
        content.nativeReadingActive(admission.active)
            .allowsHitTesting(admission.active)
            .accessibilityHidden(!admission.active)
    }
}

private final class HistoryDocumentSeat: HistoryPageSeat {
    let document: JSONText
    let admission = HistoryDocumentAdmission()
    var startY: CGFloat = 0

    init(document: JSONText) {
        self.document = document
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
}

/// The outer history carrier travels against the retained current document.
/// These inner seats exchange only the history reader, in the same viewport.
final class NativeHistoryReplacementViewport: NSView {
    private var selected: HistoryDocumentSeat?
    private var outgoing: [HistoryDocumentSeat] = []
    private var visit: JSONText?
    private var command: HistoryPageReplacement?
    private var completion: ((HistoryPageReplacement) -> Void)?
    private var reported: HistoryPageReplacement?
    private var travelSize = CGSize.zero
    private let key = "history.document.travel"

    override var isFlipped: Bool { true }
    var replacing: Bool { command != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }

    func show<Content: View>(_ visit: JSONText?, document: JSONText, content: Content,
                             environment: EnvironmentValues, replacement: HistoryPageReplacement?,
                             onCompletion: @escaping (HistoryPageReplacement) -> Void,
                             onMargin: @escaping (CGFloat?) -> Void,
                             onStatus: @escaping (NativeReadingContentStatus) -> Void) {
        guard let visit else { if selected != nil { retire() }; return }
        completion = onCompletion
        if visit != self.visit {
            self.visit = visit
            install(document: document, replacement: replacement)
        } else if replacement == nil, replacing {
            settle()
        } else if let replacement, command == nil {
            // A direct mount can already be displaying this identity when the
            // stack admits it. An immediate landing still releases its input.
            notify(replacement)
        }
        guard let seat = selected else { return }
        seat.show(AnyView(content
            .onPreferenceChange(ThreadDocumentLeadingMargin.self) { [weak self, weak seat] in
                if self?.visit == visit, self?.selected === seat { onMargin($0) }
            }
            .onPreferenceChange(NativeReadingContentStatusKey.self) { [weak self, weak seat] in
                if self?.visit == visit, self?.selected === seat { onStatus($0) }
            }
            .id(visit)
            .modifier(HistoryDocumentGate(admission: seat.admission))
            .environment(\.self, environment)))
    }

    private func install(document: JSONText, replacement: HistoryPageReplacement?) {
        let previous = selected
        let oldSeats = outgoing + [previous].compactMap { $0 }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // Read all visible poses before replacing any track. During reversal the
        // returning document keeps its carrier and the two edges share one delta.
        for seat in oldSeats {
            if seat.layer?.animation(forKey: key) != nil {
                seat.startY = seat.layer?.presentation()?.affineTransform().ty ?? seat.startY
            } else {
                seat.startY = seat.layer?.affineTransform().ty ?? 0
            }
            seat.layer?.removeAnimation(forKey: key)
        }
        let incoming = oldSeats.first { $0.document == document } ?? HistoryDocumentSeat(document: document)
        let isNew = incoming.superview == nil
        if isNew {
            // A new AppKit host can commit its first layout at the resting
            // origin before its compositor track is submitted.
            incoming.alphaValue = 0
            addSubview(incoming)
            incoming.frame = bounds
        }
        selected = incoming
        outgoing = oldSeats.filter { $0 !== incoming }
        guard let replacement, previous != nil, window != nil,
              bounds.width > 0, bounds.height > 0 else {
            settle()
            if let replacement { notify(replacement) }
            return
        }

        // A third selection may arrive while two histories share the screen.
        // Keep those visible seats adjacent until the new document covers them.
        outgoing.removeAll { seat in
            if seat !== previous && abs(seat.startY) >= bounds.height {
                seat.removeFromSuperview()
                return true
            }
            return false
        }
        if isNew {
            let edges = outgoing.map(\.startY)
            incoming.startY = replacement.direction > 0
                ? (edges.max() ?? 0) + bounds.height : (edges.min() ?? 0) - bounds.height
        }
        command = replacement
        travelSize = bounds.size
        for seat in outgoing + [incoming] {
            seat.admission.active = false
            seat.layer?.setAffineTransform(.init(translationX: 0, y: seat.startY))
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, command == replacement, let selected else { return }
            // Finish the new hosting view's first layout outside updateNSView.
            // The two live documents then travel without SwiftUI frame callbacks.
            selected.layoutSubtreeIfNeeded()
            guard command == replacement else { return }
            let travel = selected.startY
            guard travel != 0, window != nil, bounds.size == travelSize else {
                settle(); notify(replacement); return
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, command == replacement else { return }
                    settle(); notify(replacement)
                }
            }
            selected.alphaValue = 1
            for seat in outgoing + [selected] {
                let end = seat.startY - travel
                seat.layer?.setAffineTransform(.init(translationX: 0, y: end))
                let animation = CABasicAnimation(keyPath: "transform.translation.y")
                animation.fromValue = seat.startY
                animation.toValue = end
                animation.duration = replacement.duration
                animation.timingFunction = NativeReadingPageTiming.replacementTimingFunction
                seat.layer?.add(animation, forKey: key)
            }
            CATransaction.commit()
        }
    }

    override func layout() {
        super.layout()
        if let command, bounds.size != travelSize {
            settle()
            notify(command)
        }
        for seat in outgoing + [selected].compactMap({ $0 }) where seat.frame.size != bounds.size {
            seat.setFrameSize(bounds.size)
        }
    }

    func paint(_ paper: NativeAgentReadingPaper, moving: Bool) {
        for seat in outgoing + [selected].compactMap({ $0 }) {
            seat.paint(paper, moving: moving)
        }
    }

    private func notify(_ finished: HistoryPageReplacement) {
        guard reported != finished else { return }
        reported = finished
        let callback = completion
        DispatchQueue.main.async { callback?(finished) }
    }

    private func settle() {
        command = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for seat in outgoing {
            seat.layer?.removeAnimation(forKey: key)
            seat.removeFromSuperview()
        }
        outgoing = []
        selected?.layer?.removeAnimation(forKey: key)
        selected?.layer?.setAffineTransform(.identity)
        selected?.alphaValue = 1
        selected?.startY = 0
        selected?.admission.active = true
        CATransaction.commit()
    }

    func retire() {
        settle()
        selected?.removeFromSuperview()
        selected = nil
        completion = nil
        visit = nil
    }
}
