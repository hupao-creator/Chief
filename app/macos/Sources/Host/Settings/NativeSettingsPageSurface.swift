import AppKit
import Observation
import SwiftUI

/// Keep the interactive page at its fitted size while its opacity has a
/// separate compositor clock. The named workspace remains at the scene origin.
struct NativeSettingsPageSurface: NSViewRepresentable {
    let content: AnyView
    let seat: CGRect
    let viewport: CGSize
    let reveal: NativeSettingsReveal
    let expanded: Bool
    let onHeight: (CGFloat) -> Void
    let onHeaderScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> NativeSettingsPageView {
        let view = NativeSettingsPageView()
        reveal.page = view
        view.settle(expanded: expanded)
        return view
    }
    func updateNSView(_ view: NativeSettingsPageView, context: Context) {
        let page = content
            .onPreferenceChange(NativeSettingsPreferredHeightKey.self, perform: onHeight)
            .onPreferenceChange(NativeSettingsHeaderScrollKey.self, perform: onHeaderScroll)
            .frame(width: seat.width, height: seat.height)
            .position(x: seat.midX, y: seat.midY)
            .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
            .coordinateSpace(name: "workspace")
            .offset(x: -seat.minX, y: -seat.minY)
            .frame(width: seat.width, height: seat.height, alignment: .topLeading)
            .nativeMokuHostEnvironment(context.environment)
        view.update(AnyView(page), transaction: context.transaction)
    }
}

@MainActor @Observable private final class SettingsPageContent {
    var view: AnyView
    init(_ view: AnyView) { self.view = view }
}
private struct SettingsPageRoot: View {
    let content: SettingsPageContent
    var body: some View { content.view }
}

@MainActor final class NativeSettingsPageView: NSView {
    private var content: SettingsPageContent?
    private var hosting: NSHostingView<SettingsPageRoot>?
    let fill = CALayer()
    var ink: CALayer? { hosting?.layer }
    private var expanded = false
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.addSublayer(fill)
        updateColor()
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }
    private func updateColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            fill.backgroundColor = NSColor.windowBackgroundColor.cgColor
            CATransaction.commit()
        }
    }
    func update(_ view: AnyView, transaction: Transaction) {
        if let content { withTransaction(transaction) { content.view = view } }
        else {
            let content = SettingsPageContent(view)
            self.content = content
            let host = NSHostingView(rootView: SettingsPageRoot(content: content))
            host.sizingOptions = []; host.safeAreaRegions = []; host.wantsLayer = true
            hosting = host
            addSubview(host)
            host.frame = bounds
            settle(expanded: expanded)
        }
    }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fill.frame = bounds
        if hosting?.frame != bounds { hosting?.frame = bounds }
        CATransaction.commit()
    }
    func settle(expanded: Bool) {
        self.expanded = expanded
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fill.opacity = expanded ? 1 : 0
        ink?.opacity = expanded ? 1 : 0
        CATransaction.commit()
    }
}
