import Foundation
import QuartzCore

/// The running story and wall-clock blinks have different periods. Queue each
/// short, combined lid contour ahead of its blink, independently of AppKit.
final class NativeMokuOrbitBlinks: @unchecked Sendable {
    private let queue = DispatchQueue(label: "chief.bar.orbit-blinks")
    private let layers: [CAShapeLayer]
    private let eyes: [MokuEye]
    private let scales: [Double]
    private let orbitStart: CFTimeInterval
    private let timer: DispatchSourceTimer
    private var nextBlink: CFTimeInterval
    private var slot = 0
    private let handoffEnd: CFTimeInterval

    init(layers: [CAShapeLayer], eyes: [MokuEye], scales: [Double], orbitStart: CFTimeInterval,
         nextBlink: CFTimeInterval, handoffEnd: CFTimeInterval) {
        self.layers = layers
        self.eyes = eyes
        self.scales = scales
        self.orbitStart = orbitStart
        self.nextBlink = nextBlink
        self.handoffEnd = handoffEnd
        timer = DispatchSource.makeTimerSource(queue: queue)
        // The face owns these layers. Stopping drains this queue before
        // another face plan can install paths on them.
        queue.sync { submitThroughNextBlink() }
        timer.schedule(deadline: .now() + max(0, self.nextBlink - CACurrentMediaTime() - 1),
                       repeating: NativeMokuCapsuleBlinkTiming.interval)
        timer.setEventHandler { [weak self] in self?.submitThroughNextBlink() }
        timer.resume()
    }

    func stop() {
        timer.cancel()
        queue.sync {
            for layer in layers {
                for index in 0..<3 { layer.removeAnimation(forKey: "moku.orbit.blink.\(index)") }
            }
        }
    }

    private func submitThroughNextBlink() {
        let timing = NativeMokuCapsuleBlinkTiming.self
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        repeat {
            let start = max(nextBlink, handoffEnd)
            let end = nextBlink + timing.duration
            if end > max(start, now) {
                let steps = max(1, Int(ceil((end - start) * 150)))
                for (eye, layer) in zip(eyes, layers) {
                    let path = CAKeyframeAnimation(keyPath: "path")
                    path.values = (0...steps).map { index in
                        let time = start + (end - start) * Double(index) / Double(steps)
                        let period = NativeMokuOrbitCycle.milliseconds / 1000
                        let phase = (time - orbitStart).truncatingRemainder(dividingBy: period) / period
                        let position = max(0, phase) * Double(scales.count - 1)
                        let i = min(Int(position), scales.count - 2)
                        var current = eye
                        current.h *= scales[i] + (scales[i + 1] - scales[i]) * (position - Double(i))
                        let blink = timing.factor(progress: (time - nextBlink) / timing.duration)
                        return NativeMokuCapsuleEyes.contour(current, blink: blink).cgPath
                    }
                    path.duration = end - start
                    path.beginTime = layer.convertTime(start, from: nil)
                    layer.add(path, forKey: "moku.orbit.blink.\(slot)")
                }
                slot = (slot + 1) % 3
            }
            nextBlink += timing.interval
        } while nextBlink <= now + timing.interval
    }
}
