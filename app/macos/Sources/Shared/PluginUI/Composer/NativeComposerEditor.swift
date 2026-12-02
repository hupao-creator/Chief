import AppKit
import SwiftUI

/// The native input session owns text and selection while marked text exists.
struct NativeComposerEditor: NSViewRepresentable {
    struct FocusRequest: Equatable {
        let key: Int
        let context: String
    }

    @Environment(\.nativeVimNavigation) private var vim
    @Binding var value: String
    var draft: NativeComposerDraft?
    @Binding var selection: NSRange?
    @Binding var focused: Bool
    var focusRequest: FocusRequest?
    var onFocusRequestAcquired: ((Int, NSTextView) -> Void)?
    var selectionRequest: NativeComposerSelectionRequest?
    var initialSelection: NSRange?
    var preservesSelection = false
    var focusEnabled: Bool
    var unavailable: Bool
    var fontSize: CGFloat
    var spacing: CGFloat
    var showsScroller: Bool
    var onState: ((NativeComposerEditorState) -> Void)?
    var onKeyDown: ((NativeComposerKeyEvent) -> Bool)?
    var onSubmit: () -> Void
    var onEscape: (() -> Void)?
    var onTypingKey: ((NativeComposerTypingKey) -> Void)?
    var submitOnReturn = false
    var emphasizedInsertionPoint = false
    var onPaste: (([NSItemProvider], NSRange) -> Void)? = nil
    var textInsets = EdgeInsets()
    var onEditorHold: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NativeStyledScrollView()
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        let editor = ComposerTextView()
        editor.isRichText = false
        editor.drawsBackground = false
        editor.allowsUndo = true
        editor.focusRingType = .none
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 5
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.layoutManager?.allowsNonContiguousLayout = false
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.delegate = context.coordinator
        editor.changed = { [weak coordinator = context.coordinator] edited in
            coordinator?.publish(synchronizeText: true, nativeEdit: edited)
        }
        editor.focusChanged = { [weak coordinator = context.coordinator] in coordinator?.schedulePublish() }
        editor.windowChanged = { [weak coordinator = context.coordinator] in coordinator?.applyFocusRequest() }
        editor.handleKey = { [weak coordinator = context.coordinator] event in coordinator?.handle(event) ?? false }
        scroll.documentView = editor
        context.coordinator.editor = editor
        context.coordinator.pendingSelection = initialSelection
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.updateEditorHold(enabled: false)
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        // A render of the submitting scope can arrive after its focused editor
        // moved. Its empty draft and completion requests belong to that old scope.
        if let source = coordinator.continuedFrom, draft === source { return }
        if coordinator.parent.draft !== draft {
            coordinator.updateEditorHold(enabled: false)
            coordinator.editor?.discardDraftUndo()
            coordinator.parent.draft?.editors.remove(coordinator)
            coordinator.continuedFrom = nil
        }
        draft?.editors.add(coordinator)
        coordinator.parent = self
        guard let editor = scroll.documentView as? ComposerTextView else { return }
        coordinator.updating = true
        defer {
            coordinator.updating = false
            coordinator.schedulePublish()
        }
        let active = focusEnabled && !unavailable
        // A queued destination binding can predate the first native keystroke
        // after the move. Use its live draft while the continued editor is active.
        let modelText = active && coordinator.continuedFrom != nil ? draft?.inputText ?? value : value
        // Closing keeps the native view alive during travel. Capture before
        // AppKit disables selection or resigns focus, not from a later report.
        if preservesSelection, coordinator.active == true, !active, !editor.hasMarkedText() {
            coordinator.suspendedSelection = (editor.string, editor.selectedRange())
        }
        if preservesSelection, coordinator.active == false, active,
           let saved = coordinator.suspendedSelection {
            coordinator.pendingSelection = saved.text.utf16.elementsEqual(modelText.utf16)
                ? saved.range : NSRange(location: modelText.utf16.count, length: 0)
            coordinator.suspendedSelection = nil
        }
        coordinator.active = active
        var restoredSelection = false
        var replacedText = false
        // Remember ignored model updates too: they must not be replayed after commit.
        if coordinator.lastModel?.utf16.elementsEqual(modelText.utf16) != true {
            coordinator.lastModel = modelText
            if !editor.hasMarkedText(), !editor.string.utf16.elementsEqual(modelText.utf16) {
                let oldSelection = editor.selectedRange()
                editor.discardDraftUndo()
                editor.string = modelText
                replacedText = true
                editor.setSelectedRange(coordinator.clamped(oldSelection))
            }
        }
        editor.onTypingKey = active ? onTypingKey : nil
        editor.isEditable = !unavailable
        editor.isSelectable = !unavailable
        // A remounted editor restores the draft before applying the caret saved
        // by the previous surface. Completion requests below still take priority.
        if let pending = coordinator.pendingSelection, !editor.hasMarkedText(), !preservesSelection || active {
            coordinator.pendingSelection = nil
            editor.setSelectedRange(coordinator.clamped(pending))
            restoredSelection = true
        }
        // Caret/focus rerenders must not invalidate glyph layout after scrolling.
        if !editor.hasMarkedText(), replacedText || coordinator.fontSize != fontSize || coordinator.spacing != spacing {
            coordinator.fontSize = fontSize; coordinator.spacing = spacing
            let font = NSFont.systemFont(ofSize: fontSize)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = spacing
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
            ]
            editor.font = font
            editor.defaultParagraphStyle = paragraph
            editor.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: editor.string.utf16.count))
            editor.typingAttributes = attributes
            editor.textColor = .labelColor
            editor.insertionPointColor = .labelColor
        }
        editor.composerTextInsets = textInsets
        editor.pasteAttachments = unavailable ? nil : onPaste
        editor.emphasizedInsertionPoint = emphasizedInsertionPoint
        coordinator.updateEditorHold(enabled: active && onEditorHold != nil)
        scroll.hasVerticalScroller = showsScroller
        coordinator.applySelectionRequest()
        if active { coordinator.applyFocusRequest() }
        // Availability can end editing. The focus binding reports AppKit's
        // responder and stays out of the acquisition path.
        else if let window = editor.window, window.firstResponder === editor {
            window.makeFirstResponder(nil)
        }
        if restoredSelection { editor.scrollRangeToVisible(editor.selectedRange()) }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate, NSGestureRecognizerDelegate {
        var parent: NativeComposerEditor
        weak var editor: ComposerTextView?
        private var editorHold: NativeComposerHoldGesture?
        weak var continuedFrom: NativeComposerDraft?
        var updating = false
        var lastModel: String?
        var fontSize: CGFloat?
        var spacing: CGFloat?
        var pendingSelection: NSRange?
        var active: Bool?
        var suspendedSelection: (text: String, range: NSRange)?
        private var lastRequest: UUID?
        private var appliedFocusRequest: FocusRequest?
        private var lastState: NativeComposerEditorState?
        private var publishScheduled = false
        init(_ parent: NativeComposerEditor) { self.parent = parent }

        func updateEditorHold(enabled: Bool) {
            if let press = editorHold {
                if press.isEnabled != enabled { press.isEnabled = enabled }
            } else if enabled, let editor {
                let press = NativeComposerHoldGesture(target: self, action: #selector(editorHeld(_:)))
                press.delaysPrimaryMouseButtonEvents = true
                press.delegate = self
                editor.addGestureRecognizer(press)
                editorHold = press
            }
        }

        private var canHoldEditor: Bool {
            guard let editor, let window = editor.window else { return false }
            return active == true && parent.onEditorHold != nil && !editor.hasMarkedText()
                && window.isKeyWindow && window.attachedSheet == nil && NSApp.modalWindow == nil
                && !editor.isHiddenOrHasHiddenAncestor
        }

        func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
            event.type == .leftMouseDown && event.clickCount == 1
                && event.modifierFlags.intersection([.control, .shift, .option, .command]).isEmpty
                && canHoldEditor
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: NSGestureRecognizer) -> Bool {
            canHoldEditor
        }

        @objc private func editorHeld(_ press: NSGestureRecognizer) {
            guard press.isEnabled, press.state == .ended, canHoldEditor else { return }
            parent.onEditorHold?()
        }

        var isEditingDraft: Bool {
            guard active == true, let editor, let window = editor.window else { return false }
            return window.firstResponder === editor && !editor.hasMarkedText()
        }

        func continueEditing(in draft: NativeComposerDraft) {
            applySelectionRequest()
            continuedFrom = parent.draft
            continuedFrom?.editors.remove(self)
            parent.draft = draft
            parent._value = Binding(get: { draft.inputText }, set: { draft.inputText = $0 })
            draft.editors.add(self)
            // The next native text event can precede SwiftUI's updateNSView.
            // Only its editable text is bound early. Actions need the new visit.
            parent.selectionRequest = nil; parent.focusRequest = nil
            parent.onKeyDown = nil; parent.onSubmit = {}; parent.onEscape = nil; parent.onState = nil
            parent.onEditorHold = nil
            updateEditorHold(enabled: false)
            lastState = nil
            editor?.pasteAttachments = nil
            applyDraft(draft)
        }

        /// Sends and receipts change the editing buffer between AppKit events.
        /// Install the projection before another native edit can publish stale text.
        func applyDraft(_ draft: NativeComposerDraft, restoredPrefix: String? = nil, replacedTextIdentity: Bool = false) {
            guard parent.draft === draft, !parent.unavailable, parent.focusEnabled,
                  let editor, !editor.hasMarkedText() else { return }
            let old = editor.string as NSString, value = draft.inputText as NSString
            guard !editor.string.utf16.elementsEqual(draft.inputText.utf16) else {
                if replacedTextIdentity { editor.discardDraftUndo() }
                return
            }
            let wasUpdating = updating
            updating = true
            var selection = editor.selectedRange()
            let offset = value.length - old.length
            if offset >= 0, value.compare(old as String, options: .literal,
                    range: NSRange(location: offset, length: old.length)) == .orderedSame {
                selection.location += offset
            }
            // Capture the successor before replacing NSTextView's backing string. An IME
            // commit may have already closed the native typing group for that suffix.
            let undoPrefix = restoredPrefix.flatMap { prefix -> String? in
                guard editor.window?.firstResponder === editor, !prefix.isEmpty, old.length > 0,
                      draft.inputText.utf16.elementsEqual(NativeComposerDraftPersistence.Contents.recoveredText(
                        submitted: prefix, next: old as String).utf16) else { return nil }
                return prefix
            }
            editor.discardDraftUndo()
            lastModel = draft.inputText
            editor.string = draft.inputText
            editor.setSelectedRange(clamped(selection))
            if let undoPrefix {
                editor.registerDraftUndo(undoPrefix, selection: NSRange(location: undoPrefix.utf16.count, length: 0))
            }
            // Invalidate native checking/completion for the previous buffer.
            editor.didChangeText()
            updating = wasUpdating
            schedulePublish()
        }

        func clamped(_ range: NSRange) -> NSRange {
            let length = editor?.string.utf16.count ?? 0
            let location = min(max(0, range.location), length)
            return NSRange(location: location, length: min(max(0, range.length), length - location))
        }
        func applySelectionRequest() {
            guard let editor, !editor.hasMarkedText(),
                  let request = parent.selectionRequest, request.id != lastRequest else { return }
            lastRequest = request.id
            editor.setSelectedRange(clamped(request.range))
            if request.focus && parent.focusEnabled && !parent.unavailable { editor.window?.makeFirstResponder(editor) }
        }
        func applyFocusRequest() {
            guard active == true, let editor, let window = editor.window,
                  let request = parent.focusRequest, request != appliedFocusRequest else { return }
            // A request made before attachment waits for this editor's window.
            // A non-key window can set its own responder without taking foreground.
            // Respect AppKit's refusal and any later user focus change.
            appliedFocusRequest = request
            if window.firstResponder !== editor { window.makeFirstResponder(editor) }
            if window.firstResponder === editor { parent.onFocusRequestAcquired?(request.key, editor) }
            schedulePublish()
        }
        func schedulePublish() {
            guard !publishScheduled else { return }
            publishScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                publishScheduled = false
                publish()
            }
        }
        func publish(synchronizeText: Bool = false, nativeEdit: Bool = false) {
            guard let editor, editor.operationDepth == 0 else { return }
            guard !updating else { schedulePublish(); return }
            applySelectionRequest()
            let state = NativeComposerEditorState(text: editor.string, selection: editor.selectedRange(),
                focused: editor.window?.firstResponder === editor, composing: editor.hasMarkedText())
            // Passive rerenders/focus reports must not overwrite a model update
            // that arrived before SwiftUI has applied it to the native editor.
            if synchronizeText {
                lastModel = state.text
                if (nativeEdit && parent.draft != nil) || !parent.value.utf16.elementsEqual(state.text.utf16) {
                    parent.value = state.text
                }
            }
            if parent.selection != state.selection { parent.selection = state.selection }
            if parent.focused != state.focused { parent.focused = state.focused }
            if let onState = parent.onState, state != lastState { lastState = state; onState(state) }
        }
        func textDidChange(_ notification: Notification) { publish(synchronizeText: true, nativeEdit: true) }
        func textViewDidChangeSelection(_ notification: Notification) { publish() }
        func textDidBeginEditing(_ notification: Notification) { publish() }
        func textDidEndEditing(_ notification: Notification) { publish() }
        func handle(_ event: NSEvent) -> Bool {
            guard !parent.unavailable, let editor, !editor.hasMarkedText() else { return false }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let returnModifiers = flags.intersection([.command, .shift, .option, .control])
            let key: NativeComposerKeyEvent.Key
            switch event.keyCode {
            case 126: key = .up
            case 125: key = .down
            case 48: key = .tab
            case 53: key = .escape
            case 36, 76:
                if parent.submitOnReturn, returnModifiers == .command {
                    editor.insertText("\n", replacementRange: editor.selectedRange())
                    return true
                }
                // Shift-Return and macOS Control/Option bindings remain native.
                guard returnModifiers.isEmpty || returnModifiers == .command else { return false }
                key = .enter
            default: return false
            }
            // Submit the editor's current storage even if a SwiftUI update is still pending.
            publish(synchronizeText: key == .enter)
            if parent.vim != nil {
                if key == .enter && returnModifiers == .command {
                    if !event.isARepeat { parent.onSubmit() }
                    return true
                }
                guard returnModifiers.isEmpty else { return false }
            }
            if parent.onKeyDown?(.init(key: key, shift: flags.contains(.shift), command: flags.contains(.command),
                option: flags.contains(.option), control: flags.contains(.control))) == true { return true }
            if key == .enter {
                guard parent.submitOnReturn || returnModifiers == .command else { return false }
                guard !event.isARepeat else { return true }
                parent.onSubmit()
                return true
            }
            if key == .escape, let escape = parent.onEscape { escape(); return true }
            if key == .escape, let vim = parent.vim {
                vim.leaveComposer(in: editor.window)
                return true
            }
            return false
        }
    }
}

@MainActor final class ComposerTextView: NativeCaretTextView {
    // AppKit's native typing actions contain ranges in this editor's current body.
    // An independent manager also keeps a draft replacement out of other fields' history.
    private let draftUndo = UndoManager()
    override var undoManager: UndoManager? { draftUndo }

    @objc(undo:) private func undoDraft(_ sender: Any?) {
        if draftUndo.canUndo { draftUndo.undo() }
    }

    @objc(redo:) private func redoDraft(_ sender: Any?) {
        if draftUndo.canRedo { draftUndo.redo() }
    }

    func discardDraftUndo() {
        breakUndoCoalescing()
        draftUndo.removeAllActions()
    }

    /// A rejected send can move the complete edited successor after a restored
    /// prefix. Keep that successor undoable as one edit in the new coordinates.
    func registerDraftUndo(_ value: String, selection: NSRange) {
        draftUndo.registerUndo(withTarget: self) { editor in
            editor.registerDraftUndo(editor.string, selection: editor.selectedRange())
            editor.string = value
            editor.setSelectedRange(selection)
            editor.didChangeText()
        }
    }

    var changed: ((Bool) -> Void)?
    var focusChanged: (() -> Void)?
    var windowChanged: (() -> Void)?
    var handleKey: ((NSEvent) -> Bool)?
    var onTypingKey: ((NativeComposerTypingKey) -> Void)?
    var pasteAttachments: (([NSItemProvider], NSRange) -> Void)?
    var composerTextInsets = EdgeInsets() {
        didSet {
            guard composerTextInsets != oldValue else { return }
            textContainerInset = NSSize(width: (composerTextInsets.leading + composerTextInsets.trailing) / 2,
                                       height: (composerTextInsets.top + composerTextInsets.bottom) / 2)
            needsDisplay = true
        }
    }
    override var textContainerOrigin: NSPoint {
        // AppKit sizes with symmetric insets; shift the origin to retain the
        // composer's asymmetric line-spacing allowance without changing height.
        let origin = super.textContainerOrigin
        return NSPoint(x: origin.x + (composerTextInsets.leading - composerTextInsets.trailing) / 2,
                       y: origin.y + (composerTextInsets.top - composerTextInsets.bottom) / 2)
    }
    private(set) var operationDepth = 0
    // AppKit may replace selected text with identical characters. Carry its
    // edit notification through the outer input call, including IME callbacks.
    private var editedDuringInput = false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowChanged?()
    }
    override func didChangeText() {
        if operationDepth > 0 { editedDuringInput = true }
        super.didChangeText()
    }
    private func editing(_ operation: () -> Void) {
        operationDepth += 1
        operation()
        operationDepth -= 1
        if operationDepth == 0 {
            let edited = editedDuringInput
            editedDuringInput = false
            changed?(edited)
        }
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        editing { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
    }
    override func insertText(_ string: Any, replacementRange: NSRange) {
        editing { super.insertText(string, replacementRange: replacementRange) }
    }
    override func unmarkText() { editing { super.unmarkText() } }
    override func paste(_ sender: Any?) {
        if !pasteClipboardAttachments() { super.paste(sender) }
    }
    private func pasteClipboardAttachments() -> Bool {
        guard window?.firstResponder === self, isEditable, !hasMarkedText(), let pasteAttachments else { return false }
        let providers = NativeComposerPaste.attachmentProviders(from: .general)
        guard !providers.isEmpty else { return false }
        pasteAttachments(providers, selectedRange())
        return true
    }
    private func handleAttachmentPaste(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers == .command || modifiers == .control,
              event.charactersIgnoringModifiers?.lowercased() == "v" else { return false }
        return pasteClipboardAttachments()
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, window?.firstResponder === self, [36, 76].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == [.command],
           handleKey?(event) == true { return true }
        if event.type == .keyDown, handleAttachmentPaste(event) { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if handleAttachmentPaste(event) || (!hasMarkedText() && handleKey?(event) == true) { return }
        // Count the key here, before AppKit can fan it out into several IME edits.
        if let onTypingKey, let key = NativeComposerTypingKey(event) { onTypingKey(key) }
        super.keyDown(with: event)
    }
    override func viewWillDraw() {
        super.viewWillDraw()
        showInitialComposerCaret()
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            if emphasizedInsertionPoint { needsDisplay = true }
            focusChanged?()
        }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { focusChanged?() }
        return accepted
    }
}

public enum NativeComposerTypingKey: Sendable {
    case character, delete

    init?(_ event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control]).isEmpty else { return nil }
        switch event.keyCode {
        case 51, 117: self = .delete // Backspace and forward Delete (including Fn-Delete).
        default:
            guard let text = event.characters, !text.isEmpty,
                  text.unicodeScalars.allSatisfy({
                      !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
                  }) else { return nil }
            self = .character
        }
    }
}
