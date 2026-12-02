import AppKit
import SwiftUI

@MainActor
final class NativeSkilletSleep {
    static let period: TimeInterval = 3.6
    private let imageView = IdleImageView()
    private let letters = CALayer()
    private let glyphs = [CALayer(), CALayer(), CALayer()]
    private struct GlyphStyle: Equatable {
        let unit: CGFloat
        let backing: CGFloat
        let ink: CGColor
        let paper: CGColor
    }
    private var glyphStyle: GlyphStyle?

    func install(in view: NSView) {
        imageView.image = NSImage(cgImage: SkilletArtworkImages.image("ChiefOverviewIdle"), size: .init(width: 195, height: 85))
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.setAccessibilityElement(false)
        imageView.setAccessibilityIdentifier("overview.status.empty.logo")
        view.addSubview(imageView)
        view.layer?.addSublayer(letters)
        for glyph in glyphs {
            glyph.setAffineTransform(.init(rotationAngle: 9 * .pi / 180))
            letters.addSublayer(glyph)
        }
    }

    func uninstall() {
        imageView.removeFromSuperview()
        letters.removeFromSuperlayer()
    }
    func stop() {
        imageView.layer?.removeAnimation(forKey: "transform.translation.y")
        imageView.layer?.removeAnimation(forKey: "opacity")
        SkilletTrack.remove(from: letters)
    }
    static func bob(at elapsed: TimeInterval) -> Double { -2 * sin(elapsed * 2 * .pi / period) }

    func present(in frame: CGRect, ink: CGColor, paper: CGColor, backing: CGFloat,
                 bobStart: TimeInterval, active: Bool) {
        let unit = frame.width / 196
        imageView.frame = CGRect(x: frame.maxX - 156 * unit, y: frame.minY, width: 156 * unit, height: frame.height)
        guard let imageLayer = imageView.layer else { return }
        imageLayer.opacity = 1
        letters.frame = frame
        letters.opacity = 1
        let style = GlyphStyle(unit: unit, backing: backing, ink: ink, paper: paper)
        guard unit > 0 else { return }
        if style != glyphStyle {
            for (index, glyph) in glyphs.enumerated() {
                let text = Text(verbatim: "z")
                    .font(.system(size: (11 + 2 * CGFloat(index)) * unit, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(cgColor: ink))
                    .shadow(color: Color(cgColor: paper), radius: unit)
                    .padding(4 * unit)
                let renderer = ImageRenderer(content: text)
                renderer.scale = backing
                if let image = renderer.cgImage {
                    glyph.contents = image
                    glyph.bounds.size = CGSize(width: CGFloat(image.width) / backing, height: CGFloat(image.height) / backing)
                }
            }
            glyphStyle = style
        }
        let times = active ? SkilletTrack.samples(duration: Self.period, perSecond: 30) { $0 } : [0]
        let track = SkilletTrack(start: bobStart, duration: Self.period, repeats: true)
        track.set("transform.translation.y", on: imageLayer, values: times.map(Self.bob))
        for (index, glyph) in glyphs.enumerated() {
            let step = Double(index)
            let positions = times.map { time in
                let drift = sin(time * 2 * .pi / Self.period - step * 0.7)
                return CGPoint(x: (125 + step * 11 + drift) * unit, y: frame.height + (1 + step * 6 + 2 * drift) * unit)
            }
            track.set("position", on: glyph, values: positions)
        }
    }

    func arrive(with track: SkilletTrack, opacity: [Double]) {
        if let layer = imageView.layer { track.holdOpacity(0, until: 1, on: layer) }
        track.set("opacity", on: letters, values: opacity)
    }
}

private final class IdleImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
