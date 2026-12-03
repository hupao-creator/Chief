import AppKit
import Observation
import ChiefPluginUI
import SwiftUI

/// Collects silhouettes from one character paint pass. The inverse canvas CTM
/// keeps Retina scaling and the flipped view out of material geometry. Bitmap
/// callers omit this sink and retain the original vector fill.
public final class MokuBodyMaterial {
    struct Surface: Equatable {
        var path: Path
        var frame: CGRect
    }
    private let canvasInverse: CGAffineTransform
    private(set) var surface: Surface?

    init(in context: CGContext) { canvasInverse = context.ctm.inverted() }

    static func fill(_ path: CGPath, in context: CGContext, material: MokuBodyMaterial?) {
        guard let material else {
            context.saveGState()
            context.setAlpha(1)
            context.setFillColor(MokuGeometry.bodyColor.cgColor)
            context.addPath(path); context.fillPath()
            context.restoreGState()
            return
        }
        // Leave the body transparent in the foreground so the glass below shows through.
        context.saveGState()
        context.setBlendMode(.destinationOut); context.setAlpha(1)
        context.setFillColor(NativePlatformColor.black.cgColor)
        context.addPath(path); context.fillPath()
        context.restoreGState()
        var transform = context.ctm.concatenating(material.canvasInverse)
        guard let transformed = path.copy(using: &transform) else { return }
        let frame = transformed.boundingBoxOfPath
        guard !frame.isEmpty, !frame.isInfinite, !frame.isNull else { return }
        var local = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
        guard let localPath = transformed.copy(using: &local) else { return }
        material.surface = Surface(path: Path(localPath), frame: frame)
    }
}

/// Identical body frames, including settled-idle blinks, never invalidate this
/// isolated SwiftUI tree. Foreground rendering stays in the native canvas above.
@MainActor final class MokuGlassBodyView: NativePlatformView {
    private let state: MokuGlassBodyState
    private let hosting: NSHostingView<MokuGlassBodyContent>
    override var isFlipped: Bool { true }

    init() {
        let state = MokuGlassBodyState()
        self.state = state
        hosting = NSHostingView(rootView: MokuGlassBodyContent(state: state))
        super.init(frame: .zero)
        wantsLayer = true; clipsToBounds = false; layer?.masksToBounds = false
        hosting.sizingOptions = []; hosting.safeAreaRegions = []
        hosting.frame = bounds; hosting.autoresizingMask = [.width, .height]
        hosting.clipsToBounds = false
        addSubview(hosting)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(_ material: MokuBodyMaterial) {
        guard state.surface != material.surface else { return }
        withTransaction(Transaction(animation: nil)) {
            state.surface = material.surface
            hosting.layoutSubtreeIfNeeded()
        }
    }
}

@MainActor @Observable final class MokuGlassBodyState {
    var surface: MokuBodyMaterial.Surface?
}

struct MokuGlassBodyContent: View {
    var state: MokuGlassBodyState

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            ZStack(alignment: .topLeading) {
                if let surface = state.surface {
                    Color.clear
                        .frame(width: surface.frame.width, height: surface.frame.height)
                        .glassEffect(.regular.tint(MokuGeometry.bodyColor.swiftUI), in: MokuGlassOutline(path: surface.path))
                        .position(x: surface.frame.midX, y: surface.frame.midY)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct MokuGlassOutline: Shape {
    var path: Path
    func path(in rect: CGRect) -> Path { path }
}
