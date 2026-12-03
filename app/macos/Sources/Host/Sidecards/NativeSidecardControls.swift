import ChiefPluginUI
import SwiftUI
import AppKit

struct NativeSidecardDivider: NSViewRepresentable {
    let width: CGFloat
    let maximumWidth: CGFloat
    let edge: NativeSidecardDividerEdge
    let active: Bool
    var label = "Sidecard width"
    let onWidthChange: (CGFloat) -> Void
    let onDraggingChange: (Bool) -> Void

    func makeNSView(context: Context) -> SidecardDividerView { SidecardDividerView() }

    func updateNSView(_ view: SidecardDividerView, context: Context) {
        view.configure(self)
    }

    static func dismantleNSView(_ view: SidecardDividerView, coordinator: Void) {
        view.detach()
    }
}

final class SidecardDividerView: NSView {
    private weak var edge: NativeSidecardDividerEdge?
    private let ink = CALayer()
    private var width: CGFloat = 320
    private var maximumWidth: CGFloat = 320
    private var active = false
    private var onWidthChange: (CGFloat) -> Void = { _ in }
    private var onDraggingChange: (Bool) -> Void = { _ in }
    private var dragStart: (width: CGFloat, x: CGFloat)?
    private var hoverTracking: NSTrackingArea?
    private var hovering = false

    override var acceptsFirstResponder: Bool { draggableWidth != nil }
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        ink.cornerRadius = 1
        ink.isHidden = true
        setAccessibilityRole(.splitter)
        setAccessibilityOrientation(.vertical)
        setAccessibilityHelp("Use Left Arrow to widen the sidecard and Right Arrow to narrow it.")
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ divider: NativeSidecardDivider) {
        let geometryUpdated = edge !== divider.edge || width != divider.width
            || maximumWidth != divider.maximumWidth || active != divider.active
        if edge !== divider.edge {
            detach()
            edge = divider.edge
            layer?.addSublayer(divider.edge.layer)
            divider.edge.layer.addSublayer(ink)
            divider.edge.onGeometryChange = { [weak self] in self?.geometryChanged() }
        }
        let resignsFocus = active && !divider.active && window?.firstResponder === self
        width = divider.width
        maximumWidth = max(320, divider.maximumWidth)
        active = divider.active
        if !active { finishDragging(deferred: true) }
        if resignsFocus {
            // The retained hit surface leaves the keyboard loop when folded.
            Task { @MainActor [weak self] in
                guard let self, !self.active, let window = self.window, window.firstResponder === self else { return }
                window.makeFirstResponder(nil)
            }
        }
        onWidthChange = divider.onWidthChange
        onDraggingChange = divider.onDraggingChange
        setAccessibilityLabel(divider.label)
        setAccessibilityMinValue(320)
        setAccessibilityMaxValue(Int(maximumWidth.rounded()))
        if geometryUpdated { geometryChanged() }
    }

    func detach() {
        finishDragging(deferred: true)
        edge?.onGeometryChange = nil
        edge?.layer.removeFromSuperlayer()
        ink.removeFromSuperlayer()
        edge = nil
    }

    // A full-to-split opening starts with less than the minimum card width.
    // Admit the handle once a press can take over at the displayed width.
    private var draggableWidth: CGFloat? {
        guard active, let mainWidth = edge?.presentedWidth else { return nil }
        let visible = bounds.width - mainWidth - 16
        guard visible >= 320 - 0.01, visible <= maximumWidth + 0.01 else { return nil }
        return min(max(visible, 320), maximumWidth)
    }

    private var strip: CGRect? {
        guard let card = draggableWidth else { return nil }
        return CGRect(x: bounds.width - card - 11, y: 0, width: 6, height: bounds.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        strip?.contains(convert(point, from: superview)) == true ? self : nil
    }

    override func isAccessibilityElement() -> Bool { draggableWidth != nil }

    override func accessibilityFrame() -> NSRect {
        guard let window, let strip else { return .zero }
        return window.convertToScreen(convert(strip, to: nil))
    }

    override func accessibilityValue() -> Any? { draggableWidth.map { Int($0.rounded()) } }

    override func layout() {
        super.layout()
        geometryChanged()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateInk()
    }

    private func geometryChanged() {
        guard let window else { return }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        hovering = strip?.contains(pointer) == true
        window.invalidateCursorRects(for: self)
        updateInk()
    }

    private func updateInk() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The edge owns the horizontal CA track. The grip is centered 8pt
        // beyond the moving paper, halfway across the inter-column gap.
        ink.frame = CGRect(x: 7, y: bounds.midY - 18, width: 2, height: 36)
        ink.backgroundColor = NativeAppKitPalette.thread.accent.cgColor
        ink.isHidden = draggableWidth == nil || !(hovering || dragStart != nil || window?.firstResponder === self)
        CATransaction.commit()
    }

    override func resetCursorRects() {
        // During travel the static NSWindow cursor rect would remain behind
        // the edge. Actual pointer samples own the resize cursor until settle.
        if edge?.layer.animationKeys()?.isEmpty != false, let strip {
            addCursorRect(strip, cursor: .resizeLeftRight)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let tracking = NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(tracking)
        hoverTracking = tracking
    }

    private func updateHover(_ event: NSEvent) {
        let inside = strip?.contains(convert(event.locationInWindow, from: nil)) == true
        if inside { NSCursor.resizeLeftRight.set() }
        guard inside != hovering else { return }
        hovering = inside
        window?.invalidateCursorRects(for: self)
        updateInk()
    }

    override func mouseMoved(with event: NSEvent) { updateHover(event) }
    override func mouseEntered(with event: NSEvent) { updateHover(event) }
    override func mouseExited(with event: NSEvent) { hovering = false; updateInk() }

    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.updateInk() }
        return true
    }

    override func resignFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.updateInk() }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard let visible = draggableWidth else { return }
        window?.makeFirstResponder(self)
        dragStart = (visible, convert(event.locationInWindow, from: nil).x)
        onDraggingChange(true)
        changeWidth(visible)
        updateInk()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return }
        changeWidth(dragStart.width - (convert(event.locationInWindow, from: nil).x - dragStart.x))
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        finishDragging()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { finishDragging(deferred: true) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 124:
            if !adjustWidth(by: event.keyCode == 123 ? 24 : -24) { super.keyDown(with: event) }
        case 53 where dragStart != nil: finishDragging()
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool { adjustWidth(by: 24) }
    override func accessibilityPerformDecrement() -> Bool { adjustWidth(by: -24) }

    private func adjustWidth(by delta: CGFloat) -> Bool {
        guard let visible = draggableWidth else { return false }
        changeWidth(visible + delta)
        return true
    }

    private func finishDragging(deferred: Bool = false) {
        guard dragStart != nil else { return }
        dragStart = nil
        let callback = onDraggingChange
        if deferred { Task { @MainActor in callback(false) } }
        else { callback(false) }
        updateInk()
    }

    private func changeWidth(_ proposed: CGFloat) {
        let next = min(max(320, proposed), maximumWidth)
        guard next != width else { return }
        width = next
        onWidthChange(next)
    }
}

/// Use as the full-size background of the selected sidecard's content.
struct NativeSidecardContentFocus: NSViewRepresentable {
    let request: Int
    let enabled: Bool

    func makeNSView(context: Context) -> SidecardContentFocusView { SidecardContentFocusView() }

    func updateNSView(_ view: SidecardContentFocusView, context: Context) {
        view.update(request: request, enabled: enabled)
    }
}

final class SidecardContentFocusView: NSView {
    private var request = 0
    private var enabled = false
    private var pending = false
    private var focusScheduled = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func update(request: Int, enabled: Bool) {
        let changed = self.request != request
        self.request = request
        self.enabled = enabled
        if changed { pending = true }
        if !enabled { return }
        scheduleFocus()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        scheduleFocus()
    }

    override func layout() {
        super.layout()
        scheduleFocus()
    }

    private func scheduleFocus() {
        guard pending, enabled, !focusScheduled, window != nil, !bounds.isEmpty else { return }
        focusScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.focusScheduled = false
            guard self.enabled, self.pending else { return }
            self.focusContent()
        }
    }

    private func focusContent() {
        guard let window, let root = window.contentView, !bounds.isEmpty else { return }
        // One attempt after valid layout consumes the request. A missing or
        // refusing control must not cause a fresh window scan on every layout.
        pending = false
        // SwiftUI backgrounds need not own their content's AppKit subtree, so
        // restrict the search to controls visibly contained by this marker.
        let scope = convert(bounds, to: root).insetBy(dx: -1, dy: -1)
        if let focused = window.firstResponder as? NSView,
           !focused.visibleRect.isEmpty, scope.contains(focused.convert(focused.visibleRect, to: root)) {
            return
        }
        func focus(in view: NSView) -> Bool {
            guard !view.isHiddenOrHasHiddenAncestor else { return false }
            let visible = view.convert(view.visibleRect, to: root)
            guard !visible.isEmpty, scope.intersects(visible) else { return false }
            let eligible = view !== self && view.window === window && view.canBecomeKeyView
                && (view as? NSControl)?.isEnabled != false && scope.contains(visible)
            if eligible, window.makeFirstResponder(view) { return true }
            for child in view.subviews where focus(in: child) { return true }
            return false
        }
        _ = focus(in: root)
    }
}
