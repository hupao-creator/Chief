import ChiefPluginUI
import AppKit

public enum MokuExpression: String, CaseIterable, Sendable { case idle, focus, deliberating, happy, curious }
public struct MokuEye: Equatable, Sendable {
    public var x, y, w, h, radius, rotation, opacity: Double
    public init(x: Double, y: Double, w: Double, h: Double, radius: Double, rotation: Double, opacity: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
        self.radius = radius; self.rotation = rotation; self.opacity = opacity
    }
}

/// Direct numeric port of the production 36-point character, in 640-unit coordinates.
public enum MokuGeometry {
    /// Explicit sRGB components preserve the authored palette on both platforms.
    static func color(red: Double, green: Double, blue: Double, alpha: Double) -> NativePlatformColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
    public static let bodyColor = MokuGeometry.color(red: 16 / 255, green: 17 / 255, blue: 15 / 255, alpha: 1)
    public static let eyeColor = MokuGeometry.color(red: 247 / 255, green: 245 / 255, blue: 238 / 255, alpha: 1)

    // Used by the archived character renderer compiled by the native replay.
    static func colorComponents(_ color: NativePlatformColor) -> (red: Double, green: Double, blue: Double) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let components = color.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              components.count >= 3 else { preconditionFailure("Chief palette must contain sRGB colors") }
        return (components[0], components[1], components[2])
    }

    public static let expressions: [MokuExpression: (left: MokuEye, right: MokuEye)] = [
        .idle: (left: MokuEye(x: -43, y: -70, w: 31, h: 78, radius: 16, rotation: -13, opacity: 1), right: MokuEye(x: 43, y: -78, w: 31, h: 78, radius: 16, rotation: -13, opacity: 1)),
        .focus: (left: MokuEye(x: -36, y: -6, w: 31, h: 82, radius: 16, rotation: -5, opacity: 1), right: MokuEye(x: 36, y: 0, w: 31, h: 82, radius: 16, rotation: 6, opacity: 1)),
        .deliberating: (left: MokuEye(x: -29, y: -5, w: 31, h: 78, radius: 16, rotation: -4, opacity: 1), right: MokuEye(x: 29, y: 1, w: 31, h: 78, radius: 16, rotation: 5, opacity: 1)),
        .happy: (left: MokuEye(x: -43, y: 54, w: 45, h: 102, radius: 23, rotation: 14, opacity: 1), right: MokuEye(x: 45, y: 58, w: 38, h: 96, radius: 20, rotation: 14, opacity: 1)),
        .curious: (left: MokuEye(x: -53, y: 16, w: 60, h: 60, radius: 30, rotation: 0, opacity: 1), right: MokuEye(x: 48, y: -5, w: 78, h: 78, radius: 39, rotation: 0, opacity: 1))
    ]

    /// The original 36-point circular silhouette, with the SVG path's rounding.
    @MainActor public static let bodyPath: CGPath = {
        let points = (0..<36).map { index in
            let theta = -.pi / 2 + Double(index) / 36 * .pi * 2
            return CGPoint(x: 320 + cos(theta) * 164, y: 300 + sin(theta) * 164)
        }
        let tension = 0.82
        let result = CGMutablePath()
        // SVG's path sink rounds at two decimal places; preserve that silhouette.
        func rounded(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x * 100).rounded() / 100, y: (p.y * 100).rounded() / 100) }
        result.move(to: rounded(points[0]))
        for index in points.indices {
            let previous = points[(index - 1 + points.count) % points.count]
            let current = points[index], next = points[(index + 1) % points.count]
            let afterNext = points[(index + 2) % points.count]
            result.addCurve(to: rounded(next),
                control1: rounded(CGPoint(x: current.x + (next.x - previous.x) / 6 * tension,
                                          y: current.y + (next.y - previous.y) / 6 * tension)),
                control2: rounded(CGPoint(x: next.x - (afterNext.x - current.x) / 6 * tension,
                                          y: next.y - (afterNext.y - current.y) / 6 * tension)))
        }
        result.closeSubpath()
        return result
    }()
}
