import AppKit
import SwiftUI

struct NativeNumberKey: Hashable {
    let layer: NativeNumberLayer
    let id: AnyHashable
}

/// A mounted card supplies its own action and identity. Snapshots retain the
/// seat only for one hold and recheck it before invoking the current action.
@MainActor final class NativeVimRegion: NSView {
    var key: NativeNumberKey?
    var page: NativeVimPage?
    var available: () -> Bool = { false }
    var open: () -> Void = {}
    var perform: (NativeVimCommand) -> Bool = { _ in false }
    weak var navigation: NativeVimNavigation?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { navigation?.register(self) }
    }
    func visibleFrame(in owner: NSWindow) -> CGRect? {
        guard window === owner, !isHiddenOrHasHiddenAncestor, let root = owner.contentView else { return nil }
        let rect = convert(bounds.intersection(visibleRect), to: nil)
            .intersection(root.convert(root.bounds, to: nil))
        return rect.isEmpty ? nil : rect
    }
}

private struct VimRegion: NSViewRepresentable {
    let navigation: NativeVimNavigation
    var key: NativeNumberKey?
    var page: NativeVimPage?
    var available: () -> Bool = { true }
    var open: () -> Void = {}
    var perform: (NativeVimCommand) -> Bool = { _ in false }
    func makeNSView(context: Context) -> NativeVimRegion { NativeVimRegion() }
    func updateNSView(_ view: NativeVimRegion, context: Context) {
        view.key = key; view.page = page; view.available = available
        view.open = open; view.perform = perform; view.navigation = navigation
        navigation.register(view)
    }
    static func dismantleNSView(_ view: NativeVimRegion, coordinator: ()) {
        view.key = nil; view.page = nil; view.open = {}; view.available = { false }
        view.perform = { _ in false }; view.navigation = nil
    }
}

private struct VimNumberTarget: ViewModifier {
    let key: NativeNumberKey
    let title: String
    let available: () -> Bool
    let open: () -> Void
    @Environment(\.nativeVimNavigation) private var navigation
    func body(content: Content) -> some View {
        let number = navigation?.label(for: key)
        content.environment(\.nativeCardNumber, number)
            .background {
                if let navigation { VimRegion(navigation: navigation, key: key, available: available, open: open) }
            }
            .overlay {
                if let number, let navigation {
                    Button { navigation.choose(key) } label: { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain).focusable(false)
                        .accessibilityLabel(title).accessibilityValue(number)
                        .accessibilityIdentifier("vim-number-" + number)
                }
            }
    }
}
private struct VimCommands: ViewModifier {
    let page: NativeVimPage
    let active: Bool
    let perform: (NativeVimCommand) -> Bool
    @Environment(\.nativeVimNavigation) private var navigation
    func body(content: Content) -> some View {
        content.background {
            if active, let navigation { VimRegion(navigation: navigation, page: page, perform: perform) }
        }
    }
}
public extension View {
    func nativeNumberTarget(_ layer: NativeNumberLayer, id: AnyHashable, title: String,
                            available: @escaping () -> Bool = { true }, open: @escaping () -> Void) -> some View {
        modifier(VimNumberTarget(key: .init(layer: layer, id: id), title: title, available: available, open: open))
    }
    func nativeVimCommands(_ page: NativeVimPage, active: Bool = true,
                           perform: @escaping (NativeVimCommand) -> Bool) -> some View {
        modifier(VimCommands(page: page, active: active, perform: perform))
    }
}
