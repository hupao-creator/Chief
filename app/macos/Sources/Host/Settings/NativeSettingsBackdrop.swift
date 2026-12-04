import AppKit
import CoreImage
import Observation
import QuartzCore
import SwiftUI

struct NativeSettingsBackdrop<Content: View>: View {
    let expanded: Bool
    let modal: Bool
    let animated: Bool
    let content: Content
    @State private var wallpaper = false

    var body: some View {
        Surface(expanded: expanded, modal: modal, animated: animated,
            content: content.onPreferenceChange(WorkspaceWallpaperPreference.self) { wallpaper = $0 })
            .allowsHitTesting(!modal)
            .accessibilityHidden(modal)
            // Full-screen wallpaper is owned by the window, outside this hosting view.
            .preference(key: WorkspaceWallpaperPreference.self, value: wallpaper)
    }
}

private struct Surface<Content: View>: NSViewRepresentable {
    let expanded: Bool
    let modal: Bool
    let animated: Bool
    let content: Content

    func makeNSView(context: Context) -> BackdropView { BackdropView() }

    func updateNSView(_ view: BackdropView, context: Context) {
        view.update(content: AnyView(content.nativeMokuHostEnvironment(context.environment)),
            transaction: context.transaction, modal: modal)
        view.present(expanded, animated: animated && !context.transaction.disablesAnimations)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BackdropView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
}

@MainActor @Observable private final class BackdropDocument {
    var content: AnyView
    init(_ content: AnyView) { self.content = content }
}

private struct BackdropRoot: View {
    let document: BackdropDocument
    var body: some View { document.content.coordinateSpace(name: "workspace") }
}

@MainActor private final class BackdropView: NSView {
    private let surface = NSView()
    private let shade = CALayer()
    private let radius = "filters.settingsBlur.inputRadius"
    private let animationKey = "settings.backdrop"
    private let blur = CIFilter(name: "CIGaussianBlur")!
    private var host: NSHostingView<BackdropRoot>?
    private var document: BackdropDocument?
    private var expanded: Bool?
    private var modal = false
    private var generation = 0
    private var startingOpacity: Float = 0

    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        surface.wantsLayer = true
        surface.layerUsesCoreImageFilters = true
        addSubview(surface)
        blur.name = "settingsBlur"
        shade.backgroundColor = CGColor(gray: 0, alpha: 1)
        shade.opacity = 0
        shade.zPosition = 1
        layer?.addSublayer(shade)
    }
    required init?(coder: NSCoder) { nil }

    func update(content: AnyView, transaction: Transaction, modal: Bool) {
        self.modal = modal
        if let document {
            withTransaction(transaction) { document.content = content }
        } else {
            let document = BackdropDocument(content)
            self.document = document
            let host = NSHostingView(rootView: BackdropRoot(document: document))
            host.sizingOptions = []
            host.safeAreaRegions = []
            surface.addSubview(host)
            self.host = host
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if surface.frame.size != bounds.size, let expanded { present(expanded, animated: false) }
        surface.frame = bounds
        host?.frame = surface.bounds
        shade.frame = bounds
        CATransaction.commit()
    }

    func present(_ next: Bool, animated: Bool) {
        guard let image = surface.layer else { return }
        let running = shade.animation(forKey: animationKey) != nil
        guard expanded != next || (!animated && running) else { return }
        let from = running ? shade.presentation()?.opacity ?? startingOpacity : shade.opacity
        let to: Float = next ? 0.08 : 0
        let moves = expanded != nil && animated && window != nil && from != to
        expanded = next
        generation &+= 1
        let ticket = generation
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        image.removeAnimation(forKey: animationKey)
        shade.removeAnimation(forKey: animationKey)
        shade.opacity = to
        if next || moves {
            blur.setValue(next ? 12 : 0, forKey: kCIInputRadiusKey)
            image.filters = [blur]
        } else {
            image.filters = nil
        }
        if moves {
            startingOpacity = from
            if !next {
                // A reversed close can complete after the new open has already begun.
                CATransaction.setCompletionBlock { [weak self] in
                    Task { @MainActor in
                        guard let self, self.generation == ticket else { return }
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        self.surface.layer?.filters = nil
                        CATransaction.commit()
                    }
                }
            }
            animate(image, property: radius, from: CGFloat(from / 0.08) * 12, to: next ? 12 : 0)
            animate(shade, property: "opacity", from: CGFloat(from), to: CGFloat(to))
        }
        CATransaction.commit()
    }

    private func animate(_ layer: CALayer, property: String, from: CGFloat, to: CGFloat) {
        let spring = CASpringAnimation(perceptualDuration: NativeMokuCapsuleLayout.overviewExpansionDuration, bounce: 0)
        spring.keyPath = property
        spring.fromValue = from
        spring.toValue = to
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: animationKey)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { modal ? nil : super.hitTest(point) }
    override func accessibilityChildren() -> [Any]? { modal ? [] : super.accessibilityChildren() }
}
