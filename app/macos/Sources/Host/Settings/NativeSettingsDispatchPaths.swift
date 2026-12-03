import AppKit
import QuartzCore
import SwiftUI

/// The coordinator and every connected target share the same source trajectory.
struct NativeSettingsDispatchPaths: NSViewRepresentable {
    struct Connection {
        let id: String
        let end: CGPoint
        let color: Color
    }

    let source: CGPoint?
    let move: NativeMokuSettingsAnimationState.DispatchMove?
    let connections: [Connection]
    let visible: Bool

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.update(source: source, move: move, routes: connections.map {
            ($0.id, $0.end, $0.color.resolve(in: context.environment).cgColor)
        }, visible: visible)
    }

    final class Surface: NSView {
        private struct Route {
            let line: CAShapeLayer
            let end: CGPoint
            let source: CGPoint
            let moveStart: Double?
        }
        private var routes: [String: Route] = [:]
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for route in routes.values { route.line.frame = bounds }
            CATransaction.commit()
        }

        private func curve(from start: CGPoint, to end: CGPoint) -> CGPath {
            let path = CGMutablePath()
            let bend = (end.y - start.y) * 0.55
            path.move(to: start)
            path.addCurve(to: end, control1: CGPoint(x: start.x, y: start.y + bend),
                          control2: CGPoint(x: end.x, y: end.y - bend))
            return path
        }

        func update(source: CGPoint?, move: NativeMokuSettingsAnimationState.DispatchMove?,
                    routes next: [(String, CGPoint, CGColor)], visible: Bool) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let desired = Set(source == nil ? [] : next.map { $0.0 })
            for id in Set(routes.keys).subtracting(desired) {
                routes.removeValue(forKey: id)?.line.removeFromSuperlayer()
            }
            guard let source else { return }
            for (id, end, color) in next {
                let old = routes[id]
                let line = old?.line ?? CAShapeLayer()
                if old == nil {
                    line.frame = bounds
                    line.fillColor = nil
                    line.lineWidth = 1.5
                    line.lineCap = .round
                    line.lineDashPattern = [5, 7]
                    layer?.addSublayer(line)
                }
                line.strokeColor = color
                if visible, line.animation(forKey: "dispatch.dashes") == nil {
                    let dash = CABasicAnimation(keyPath: "lineDashPhase")
                    dash.fromValue = 0
                    dash.toValue = -24
                    dash.duration = 1.1
                    dash.repeatCount = .infinity
                    dash.timingFunction = CAMediaTimingFunction(name: .linear)
                    // All routes share a global clock, including a target added mid-cycle.
                    dash.beginTime = line.convertTime(CACurrentMediaTime(), from: nil)
                        - NativeMokuSettingsAnimationState.now.truncatingRemainder(dividingBy: 1100) / 1000
                    line.add(dash, forKey: "dispatch.dashes")
                } else if !visible {
                    line.removeAnimation(forKey: "dispatch.dashes")
                }
                let active = visible && move?.moving == true && source == move?.to ? move : nil
                guard old?.end != end || old?.source != source || old?.moveStart != active?.startedAt else { continue }
                line.path = curve(from: source, to: end)
                line.removeAnimation(forKey: "dispatch.source")
                if let active, NativeMokuSettingsAnimationState.now - active.startedAt < NativeMokuSettingsMotion.durationMilliseconds {
                    // The cubics have the same topology. Sample the existing choreography once
                    // on retarget and let the render server interpolate their control points.
                    let track = CAKeyframeAnimation(keyPath: "path")
                    track.duration = NativeMokuSettingsMotion.durationMilliseconds / 1000
                    track.values = (0...64).map { index in
                        let t = NativeMokuSettingsMotion.durationMilliseconds * Double(index) / 64
                        let point = NativeMokuSettingsMotion.dispatchSource(from: active.from, to: active.to,
                            elapsedMilliseconds: t, moving: true)
                        return curve(from: point, to: end)
                    }
                    track.beginTime = line.convertTime(CACurrentMediaTime(), from: nil)
                        - max(0, NativeMokuSettingsAnimationState.now - active.startedAt) / 1000
                    line.add(track, forKey: "dispatch.source")
                }
                routes[id] = Route(line: line, end: end, source: source, moveStart: active?.startedAt)
            }
        }
    }
}
