import AppKit
import SwiftUI

/// The clipboard. What was copied here goes when the diary locks or the app ends.
@MainActor final class Clip {
    /// Clipboard managers that follow nspasteboard.org neither keep nor show it.
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"), transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    let board: NSPasteboard
    private var count: Int?
    init(_ b: NSPasteboard) { board = b }
    func copy(_ s: String) {
        let i = NSPasteboardItem()
        i.setString(s, forType: .string)
        i.setString("", forType: Self.concealed)
        i.setString("", forType: Self.transient)
        // Not to the user's other devices
        board.prepareForNewContents(with: .currentHostOnly)
        board.writeObjects([i])
        count = board.changeCount
    }
    /// Only if nothing else was copied since.
    func clear() {
        if let c = count, board.changeCount == c { board.clearContents() }
        count = nil
    }
    static var shared = Clip(.general)
}

/// A text view that hands nothing to other programs: no spell checker, no completion, no writing tools, no services, no look-up, no dragging out.
class QuietTextView: NSTextView {
    /// One of its own. In the window's, steps of one field stood beside those of another, and no longer fitted a text that was set from outside: undoing them threw.
    private let steps = UndoManager()
    override var undoManager: UndoManager? { steps }
    /// Whenever the words are set from outside. What was typed would also still be in the memory.
    func forgetSteps() { breakUndoCoalescing(); steps.removeAllActions() }
    func quieten() {
        (isRichText, importsGraphics, allowsUndo, usesFontPanel, usesFindPanel) = (false, false, true, false, false)
        (isContinuousSpellCheckingEnabled, isGrammarCheckingEnabled, isAutomaticSpellingCorrectionEnabled, isAutomaticTextReplacementEnabled) = (false, false, false, false)
        (isAutomaticQuoteSubstitutionEnabled, isAutomaticDashSubstitutionEnabled, isAutomaticDataDetectionEnabled, isAutomaticLinkDetectionEnabled) = (false, false, false, false)
        (isAutomaticTextCompletionEnabled, smartInsertDeleteEnabled, inlinePredictionType) = (false, false, .no)
        if #available(macOS 15, *) { (writingToolsBehavior, mathExpressionCompletionType) = (.none, .no) }
    }
    // The window would ask its own history
    @objc func undo(_ sender: Any?) { if steps.canUndo { breakUndoCoalescing(); steps.undo() } }
    @objc func redo(_ sender: Any?) { if steps.canRedo { steps.redo() } }
    override func validateMenuItem(_ m: NSMenuItem) -> Bool {
        if m.action == #selector(undo(_:)) { return steps.canUndo }
        if m.action == #selector(redo(_:)) { return steps.canRedo }
        return super.validateMenuItem(m)
    }
    // The keys that delete to an end or a word (⌃K, ⌘⌫, ⌥⌫) put the words into a store of macOS, one for the whole app, and ⌃Y brings them back anywhere, also after locking. Here they only delete
    private func wipe(_ choose: () -> Void, else one: () -> Void) {
        if selectedRange().length == 0 { choose() }
        if selectedRange().length > 0 { insertText("", replacementRange: selectedRange()) } else { one() }
    }
    private var here: NSRange { (string as NSString).paragraphRange(for: NSRange(location: selectedRange().location, length: 0)) }
    override func deleteToEndOfParagraph(_ sender: Any?) {
        wipe({
            var end = here.upperBound
            if end > here.location, (string as NSString).character(at: end - 1) == 10 { end -= 1 }
            setSelectedRange(NSRange(location: selectedRange().location, length: max(0, end - selectedRange().location)))
        }, else: { deleteForward(sender) })
    }
    override func deleteToBeginningOfParagraph(_ sender: Any?) { wipe({ setSelectedRange(NSRange(location: here.location, length: selectedRange().location - here.location)) }, else: { deleteBackward(sender) }) }
    override func deleteToEndOfLine(_ sender: Any?) { wipe({ moveToEndOfLineAndModifySelection(sender) }, else: { deleteForward(sender) }) }
    override func deleteToBeginningOfLine(_ sender: Any?) { wipe({ moveToBeginningOfLineAndModifySelection(sender) }, else: { deleteBackward(sender) }) }
    override func deleteWordForward(_ sender: Any?) { wipe({ moveWordForwardAndModifySelection(sender) }, else: {}) }
    override func deleteWordBackward(_ sender: Any?) { wipe({ moveWordBackwardAndModifySelection(sender) }, else: {}) }
    override func deleteToMark(_ sender: Any?) {}
    override func yank(_ sender: Any?) {}
    @objc func yankAndSelect(_ sender: Any?) {}
    private var chosen: String { (string as NSString).substring(with: selectedRange()) }
    override func copy(_ sender: Any?) { if selectedRange().length > 0 { Clip.shared.copy(chosen) } }
    override func cut(_ sender: Any?) { if selectedRange().length > 0 { Clip.shared.copy(chosen); insertText("", replacementRange: selectedRange()) } }
    override func paste(_ sender: Any?) { if let s = Clip.shared.board.string(forType: .string) { insertText(s, replacementRange: selectedRange()) } }
    override func dragSelection(with event: NSEvent, offset: NSSize, slideBack: Bool) -> Bool { false }
    override func validRequestor(forSendType s: NSPasteboard.PasteboardType?, returnType r: NSPasteboard.PasteboardType?) -> Any? { nil }
    override func quickLook(with event: NSEvent) {}
    // Also when a menu or a key of macOS asks for them
    override func checkSpelling(_ sender: Any?) {}
    override func showGuessPanel(_ sender: Any?) {}
    override func complete(_ sender: Any?) {}
    override func toggleContinuousSpellChecking(_ sender: Any?) {}
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.allowsContextMenuPlugIns = false
        for (t, a) in [("Cut", #selector(cut(_:))), ("Copy", #selector(copy(_:))), ("Paste", #selector(paste(_:))), ("Select All", #selector(selectAll(_:)))] { m.addItem(withTitle: t, action: a, keyEquivalent: "") }
        return m
    }
}
/// No properties here: AppKit copies cells byte for byte, and the copy would let go of what it never held.
private final class QuietCell: NSTextFieldCell {
    // The cell sets some of them back whenever editing begins
    override func setUpFieldEditorAttributes(_ t: NSText) -> NSText { let s = super.setUpFieldEditorAttributes(t); if let t = s as? QuietTextView { t.quieten(); t.forgetSteps() }; return s }
}
/// The window has one for all its lines, as macOS does it. One for each line could be drawn after its line was gone, and crashed.
extension QuietTextView {
    static func forFields() -> QuietTextView { let e = QuietTextView(frame: .zero); e.isFieldEditor = true; e.quieten(); return e }
}
final class QuietField: NSTextField {
    override class var cellClass: AnyClass? { get { QuietCell.self } set {} }
}

/// One line of text. Every key is handed on.
struct Line: NSViewRepresentable {
    let name: String, text: String
    var example = "", font = NSFont.systemFont(ofSize: 13.5), isFirst = false, focus = 0
    var enter: (() -> Void)?
    let change: (String) -> Void
    init(_ name: String, _ text: String, example: String = "", font: NSFont = .systemFont(ofSize: 13.5), isFirst: Bool = false, focus: Int = 0, enter: (() -> Void)? = nil, change: @escaping (String) -> Void) {
        (self.name, self.text, self.example, self.font, self.isFirst, self.focus, self.enter, self.change) = (name, text, example, font, isFirst, focus, enter, change)
    }
    func makeCoordinator() -> LineKeeper { LineKeeper(focus) }
    func makeNSView(context c: Context) -> QuietField { let f = QuietField(); LineKeeper.dress(f, name, example, font, c.coordinator); if isFirst { c.coordinator.takeFocus(f) }; return f }
    func updateNSView(_ f: QuietField, context c: Context) { c.coordinator.update(f, text, change, enter); if c.coordinator.focus != focus { c.coordinator.focus = focus; c.coordinator.takeFocus(f) } }
    func sizeThatFits(_ p: ProposedViewSize, nsView: QuietField, context: Context) -> CGSize? { CGSize(width: p.width ?? 200, height: ceil(font.ascender - font.descender + font.leading) + 2) }
}
/// Covered text. macOS keeps other programs from reading the keys while it is typed.
struct SecretLine: NSViewRepresentable {
    let name: String, text: String
    var isFirst = false
    var enter: (() -> Void)?
    let change: (String) -> Void
    init(_ name: String, _ text: String, isFirst: Bool = false, enter: (() -> Void)? = nil, change: @escaping (String) -> Void) { (self.name, self.text, self.isFirst, self.enter, self.change) = (name, text, isFirst, enter, change) }
    func makeCoordinator() -> LineKeeper { LineKeeper(0) }
    func makeNSView(context c: Context) -> NSSecureTextField { let f = NSSecureTextField(); LineKeeper.dress(f, name, name, .systemFont(ofSize: 13.5), c.coordinator); f.contentType = nil; if isFirst { c.coordinator.takeFocus(f) }; return f }
    func updateNSView(_ f: NSSecureTextField, context c: Context) { c.coordinator.update(f, text, change, enter) }
    func sizeThatFits(_ p: ProposedViewSize, nsView: NSSecureTextField, context: Context) -> CGSize? { CGSize(width: p.width ?? 200, height: 18) }
}
@MainActor final class LineKeeper: NSObject, NSTextFieldDelegate {
    private var change: (String) -> Void = { _ in }, enter: (() -> Void)?
    var focus: Int
    init(_ f: Int) { focus = f }
    static func dress(_ f: NSTextField, _ name: String, _ example: String, _ font: NSFont, _ k: LineKeeper) {
        (f.isBordered, f.drawsBackground, f.focusRingType, f.usesSingleLineMode, f.delegate, f.font) = (false, false, .none, true, k, font)
        f.placeholderString = example.isEmpty ? name : example
        f.setAccessibilityLabel(name)
        f.cell?.isScrollable = true
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    func takeFocus(_ f: NSTextField) { DispatchQueue.main.async { [weak f] in if let f { f.window?.makeFirstResponder(f) } } }
    func update(_ f: NSTextField, _ text: String, _ change: @escaping (String) -> Void, _ enter: (() -> Void)?) {
        (self.change, self.enter) = (change, enter)
        if f.stringValue != text { f.stringValue = text; (f.currentEditor() as? QuietTextView)?.forgetSteps() }
    }
    func controlTextDidChange(_ n: Notification) { if let f = n.object as? NSTextField { change(f.stringValue) } }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        guard s == #selector(NSResponder.insertNewline(_:)), let enter else { return false }
        enter()
        return true
    }
}
/// Several lines of text.
struct Area: NSViewRepresentable {
    let name: String, text: String
    let change: (String) -> Void
    init(_ name: String, _ text: String, change: @escaping (String) -> Void) { (self.name, self.text, self.change) = (name, text, change) }
    @MainActor final class Keeper: NSObject, NSTextViewDelegate {
        var change: (String) -> Void = { _ in }
        func textDidChange(_ n: Notification) { if let t = n.object as? NSTextView { change(t.string) } }
    }
    func makeCoordinator() -> Keeper { Keeper() }
    func makeNSView(context c: Context) -> NSScrollView {
        let s = NSScrollView(), t = QuietTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        t.quieten()
        (t.isVerticallyResizable, t.isHorizontallyResizable, t.autoresizingMask, t.drawsBackground, t.font, t.delegate) = (true, false, [.width], false, .systemFont(ofSize: 13.5), c.coordinator)
        t.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        t.textContainer?.widthTracksTextView = true
        t.setAccessibilityLabel(name)
        (s.documentView, s.drawsBackground, s.hasVerticalScroller, s.borderType) = (t, false, true, .noBorder)
        return s
    }
    func updateNSView(_ s: NSScrollView, context c: Context) {
        c.coordinator.change = change
        guard let t = s.documentView as? NSTextView else { return }
        t.textColor = .labelColor
        if t.string != text { t.string = text; (t as? QuietTextView)?.forgetSteps() }
    }
}
