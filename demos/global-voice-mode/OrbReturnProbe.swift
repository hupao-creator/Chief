import AppKit

/// Record the window's actual mouse target alongside its pixels. These layers
/// sit above the trajectory and cannot receive an AppKit event.
@MainActor final class OrbReturnProbe {
    private let window: NSWindow
    private let orb: CGRect
    private let reference = CALayer()
    private let hits = CALayer()
    private(set) var contiguous = true

    init(window: NSWindow, orb: CGRect) {
        self.window = window
        self.orb = orb
        guard let content = window.contentView else { return }
        content.wantsLayer = true
        for layer in [reference, hits] {
            layer.zPosition = 1000
            content.layer?.addSublayer(layer)
        }
        reference.backgroundColor = NSColor.magenta.cgColor
        hits.backgroundColor = NSColor.green.cgColor
        reference.frame = lane(x: orb.maxX + 8, width: 4)
    }

    func sample(hit: (CGPoint) -> Bool) -> CGPoint? {
        // Probe both sides of the whole path, including the original seat and
        // the cap once the disk overlaps the editor. Two points per sample.
        let xs = stride(from: orb.minX - 2 * orb.width + 1, through: orb.maxX + 5, by: 2)
            .filter { hit(CGPoint(x: $0, y: orb.midY)) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let first = xs.first, let last = xs.last else {
            hits.isHidden = true
            return nil
        }
        if Int((last - first) / 2) + 1 != xs.count { contiguous = false }
        hits.isHidden = false
        hits.frame = lane(x: first - 1, width: last - first + 2)
        return CGPoint(x: (first + last) / 2, y: orb.midY)
    }

    func remove() {
        reference.removeFromSuperlayer()
        hits.removeFromSuperlayer()
    }

    private func lane(x: CGFloat, width: CGFloat) -> CGRect {
        let screen = CGRect(x: x, y: orb.maxY + 7, width: width, height: 4)
        return window.contentView?.convert(window.convertFromScreen(screen), from: nil) ?? .zero
    }
}
