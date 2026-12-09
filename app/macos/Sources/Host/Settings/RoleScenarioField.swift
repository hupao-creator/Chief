import AppKit
import ChiefPluginUI
import SwiftUI

enum RoleInk {
    // Use solid ink so the legibility of small text doesn't depend on what the glass samples.
    static let supporting = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(srgbRed: dark ? 0.83 : 0.24, green: dark ? 0.85 : 0.25,
                       blue: dark ? 0.87 : 0.27, alpha: 1)
    }
    static var secondary: Color { Color(nsColor: supporting) }
}

/// The placeholder, insertion point and input all draw in the same NSTextView above the glass.
struct RoleScenarioField: NSViewRepresentable {
    @Binding var text: String
    @Binding var composing: Bool
    let autofocus: Bool
    let locale: DesktopLocale
    var interaction = NativeSettingsEditorInteraction()
    @Environment(\.nativeSettingsTextEditing) private var editing
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.autofocus = autofocus
        field.editor.delegate = context.coordinator
        return field
    }
    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        let label = locale.text("使用场景", "When to use")
        field.editor.hint = locale.text("例如，合并代码前，检查改动可能引入的回归。", "For example, check for regressions before merging a change.")
        field.editor.setAccessibilityLabel(label)
        field.editor.isEditable = isEnabled
        field.editor.isSelectable = isEnabled
        field.editor.compositionChanged = { [weak editor = field.editor, weak coordinator = context.coordinator] in
            guard let editor else { return }
            coordinator?.updateComposition(editor)
        }
        if field.editor.string != text, !field.editor.hasMarkedText() {
            field.editor.undoManager?.removeAllActions(withTarget: field.editor)
            field.editor.string = text
            field.editor.needsDisplay = true
        }
        field.usesOpaqueSurface = opaque
        field.installInteraction = { [weak field] in
            guard let field else { return }
            let value = field.editor.string
            interaction.install(field.lease, editor: field.editor, label: label, value: value,
                                invalid: value.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > 2000)
        }
        field.installInteraction?()
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    static func dismantleNSView(_ field: Field, coordinator: Coordinator) {
        field.lease.remove()
        field.installInteraction = nil
        field.editor.compositionChanged = nil
        coordinator.parent.editing?.compositionChanged(false, editor: field.editor)
        if coordinator.parent.composing { coordinator.parent.composing = false }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RoleScenarioField
        init(_ parent: RoleScenarioField) { self.parent = parent }

        func updateComposition(_ editor: NSTextView) {
            let marked = editor.hasMarkedText()
            parent.editing?.compositionChanged(marked, editor: editor)
            if parent.composing != marked { parent.composing = marked }
        }
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            updateComposition(editor)
            parent.text = editor.string
            editor.needsDisplay = true
        }
        func textDidEndEditing(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.editing?.editingEnded(editor)
            if parent.composing { parent.composing = false }
        }
    }

    final class Field: NSView {
        let editor = Editor(frame: .zero)
        let lease = NativeSettingsControlLease()
        var installInteraction: (() -> Void)?
        var autofocus = false
        var usesOpaqueSurface = false {
            didSet { if oldValue != usesOpaqueSurface { installSurface() } }
        }
        private let glass = NSGlassEffectView()
        private let scroll = NSScrollView()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            glass.style = .regular
            glass.cornerRadius = 15
            layer?.cornerRadius = 15
            scroll.drawsBackground = false
            scroll.contentView.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.borderType = .noBorder
            editor.configure()
            scroll.documentView = editor
            addSubview(glass)
            addSubview(scroll, positioned: .above, relativeTo: glass)
            editor.onFocus = { [weak self] focused in
                self?.layer?.borderColor = NSColor.controlAccentColor.cgColor
                self?.layer?.borderWidth = focused ? 1 : 0
            }
            installSurface()
        }
        required init?(coder: NSCoder) { nil }

        private func installSurface() {
            glass.isHidden = usesOpaqueSurface
            layer?.backgroundColor = usesOpaqueSurface ? NSColor.textBackgroundColor.cgColor : nil
            needsLayout = true
        }
        override func layout() {
            super.layout()
            glass.frame = bounds
            scroll.frame = bounds.insetBy(dx: 1, dy: 1)
            editor.setFrameSize(NSSize(width: scroll.contentSize.width,
                                       height: max(scroll.contentSize.height, editor.frame.height)))
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { lease.remove(); return }
            installInteraction?()
            guard autofocus else { return }
            autofocus = false
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                window.makeFirstResponder(editor)
            }
        }
    }

    final class Editor: NativeCaretTextView {
        var hint = "" {
            didSet {
                if oldValue != hint { setAccessibilityPlaceholderValue(hint); needsDisplay = true }
            }
        }
        var compositionChanged: (() -> Void)?
        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            compositionChanged?()
        }
        override func unmarkText() {
            super.unmarkText()
            compositionChanged?()
        }
        override func insertText(_ string: Any, replacementRange: NSRange) {
            super.insertText(string, replacementRange: replacementRange)
            compositionChanged?()
        }
        var onFocus: ((Bool) -> Void)?
        override var allowsVibrancy: Bool { false }

        func configure() {
            isRichText = false
            importsGraphics = false
            drawsBackground = false
            allowsUndo = true
            isVerticallyResizable = true
            isHorizontallyResizable = false
            minSize = .zero
            maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            autoresizingMask = [.width]
            textContainer?.widthTracksTextView = true
            textContainer?.lineFragmentPadding = 0
            textContainerInset = NSSize(width: 13, height: 10)
            font = .systemFont(ofSize: 14)
            textColor = .labelColor
            insertionPointColor = .labelColor
            setAccessibilityIdentifier("roles.purpose")
            emphasizedInsertionPoint = true
            emphasizedInsertionPointColor = .labelColor
        }
        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard string.isEmpty, !hasMarkedText() else { return }
            let origin = textContainerOrigin
            (hint as NSString).draw(in: CGRect(x: origin.x, y: origin.y, width: max(0, bounds.width - 2 * origin.x),
                                               height: max(0, bounds.height - origin.y)),
                                    withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 14),
                                                     .foregroundColor: RoleInk.supporting])
        }
        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { onFocus?(true) }
            return accepted
        }
        override func resignFirstResponder() -> Bool {
            let released = super.resignFirstResponder()
            if released { onFocus?(false) }
            return released
        }
    }
}
