import AppKit
import JournalCore
import SwiftUI

extension NSAttributedString.Key {
    /// The kind of a paragraph, on all its letters and the line feed at its end; and what is bold or italic.
    static let kind = NSAttributedString.Key("org.novrin.journal.kind"), style = NSAttributedString.Key("org.novrin.journal.style")
}

/// The page to write on. Bullets, numbers and the line beside a quote are drawn in the margin and are no letters of the text.
final class PageView: QuietTextView {
    typealias Kind = Writing.Kind
    var question: String?
    var onChange: (Writing) -> Void = { _ in }
    var onPhotos: ([JournalModel.Incoming]) -> Void = { _ in }
    /// The kind of the last paragraph while it is empty and has no letter to carry it.
    private var tail = Kind.plain
    private var isLoading = false
    var ink = NSColor.labelColor, soft = NSColor.secondaryLabelColor
    private static let margin = 26.0

    static func make() -> PageView {
        let s = NSTextStorage(), l = NSLayoutManager(), c = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        l.allowsNonContiguousLayout = true
        s.addLayoutManager(l)
        l.addTextContainer(c)
        c.widthTracksTextView = true
        let v = PageView(frame: NSRect(x: 0, y: 0, width: 400, height: 200), textContainer: c)
        v.quieten()
        (v.isRichText, v.isVerticallyResizable, v.isHorizontallyResizable, v.autoresizingMask, v.drawsBackground) = (true, true, false, [.width], false)
        (v.minSize, v.maxSize) = (.zero, NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        v.textContainerInset = NSSize(width: 0, height: 6)
        v.setAccessibilityLabel("Entry")
        v.registerForDraggedTypes([.fileURL, .string])
        return v
    }

    // MARK: Between the words and the page

    static let size = 16.5
    static func font(_ k: Kind, _ s: Writing.Style) -> NSFont {
        let isBold = k == .heading || s.contains(.bold), size = k == .heading ? 20 : Self.size
        var d = NSFont.systemFont(ofSize: size, weight: isBold ? .semibold : .regular).fontDescriptor
        d = d.withDesign(.serif) ?? d
        if s.contains(.italic) { d = d.withSymbolicTraits(d.symbolicTraits.union(.italic)) }
        return NSFont(descriptor: d, size: size) ?? .systemFont(ofSize: size)
    }
    private static let layouts: [Kind: NSParagraphStyle] = Dictionary(uniqueKeysWithValues: Kind.allCases.map { k in
        let p = NSMutableParagraphStyle()
        (p.lineSpacing, p.paragraphSpacing) = (4, k == .bullet || k == .number ? 3 : 8)
        p.paragraphSpacingBefore = k == .heading ? 8 : 0
        let x = k == .plain || k == .heading ? 0 : margin
        (p.firstLineHeadIndent, p.headIndent) = (x, x)
        return (k, p)
    })
    private func look(_ k: Kind, _ s: Writing.Style) -> [NSAttributedString.Key: Any] {
        [.kind: String(k.rawValue), .style: s.rawValue, .font: Self.font(k, s), .paragraphStyle: Self.layouts[k]!, .foregroundColor: k == .quote ? soft : ink]
    }
    func load(_ w: Writing) {
        isLoading = true
        defer { isLoading = false }
        unmarkText()
        let all = NSMutableAttributedString(), last = w.kinds.count - 1
        for (n, p) in w.paragraphs.enumerated() {
            for x in p.pieces { all.append(NSAttributedString(string: x.text, attributes: look(p.kind, x.style))) }
            if n < last { all.append(NSAttributedString(string: "\n", attributes: look(p.kind, []))) }
        }
        tail = w.kinds[last]
        textStorage!.setAttributedString(all)
        forgetSteps()
        touched = nil
        setSelectedRange(NSRange(location: all.length, length: 0))
        fitTyping()
        needsDisplay = true
    }
    func colours(_ ink: NSColor, _ soft: NSColor) {
        (self.ink, self.soft, insertionPointColor) = (ink, soft, ink)
        dress(NSRange(location: 0, length: textStorage!.length))
        fitTyping()
        needsDisplay = true
    }
    var writing: Writing {
        let s = textStorage!, t = s.string as NSString
        var kinds: [Kind] = [], marks: [Writing.Mark] = [], at = 0
        while at < t.length { let r = t.paragraphRange(for: NSRange(location: at, length: 0)); kinds.append(kind(r)); at = r.upperBound }
        if t.length == 0 || t.character(at: t.length - 1) == 10 { kinds.append(tail) }
        s.enumerateAttribute(.style, in: NSRange(location: 0, length: t.length)) { v, r, _ in
            guard let v = v as? Int, (1...3).contains(v) else { return }
            if let l = marks.last, l.from + l.length == r.location, l.style.rawValue == v { marks[marks.count - 1].length += r.length } else { marks.append(.init(r.location, r.length, .init(rawValue: v))) }
        }
        return Writing(s.string, kinds: kinds, marks: marks)
    }
    private func kind(_ paragraph: NSRange) -> Kind {
        guard paragraph.length > 0, let v = textStorage!.attribute(.kind, at: paragraph.location, effectiveRange: nil) as? String else { return paragraph.length > 0 ? .plain : tail }
        return Kind(rawValue: Character(v)) ?? .plain
    }
    /// One paragraph has one kind, that of its first letter. Changes no letter.
    private func dress(_ range: NSRange) {
        let s = textStorage!, t = s.string as NSString
        guard t.length > 0 else { return }
        var at = t.paragraphRange(for: NSRange(location: min(range.location, t.length), length: 0)).location
        let end = min(t.length, max(range.upperBound, at + 1))
        s.beginEditing()
        while at < end {
            let p = t.paragraphRange(for: NSRange(location: at, length: 0)), k = kind(p)
            var pieces: [(NSRange, Writing.Style)] = []
            s.enumerateAttribute(.style, in: p) { v, r, _ in pieces.append((r, .init(rawValue: (v as? Int).map { (0...3).contains($0) ? $0 : 0 } ?? 0))) }
            for (r, y) in pieces { s.setAttributes(look(k, y), range: r) }
            at = p.upperBound
            if p.length == 0 { break }
        }
        s.endEditing()
    }
    private var paragraph: NSRange { (string as NSString).paragraphRange(for: NSRange(location: selectedRange().location, length: 0)) }
    /// The next letter looks like its paragraph.
    private func fitTyping(_ style: Writing.Style? = nil) {
        let p = paragraph, at = selectedRange().location
        var y = Writing.Style()
        if let style { y = style } else if at > p.location, let v = textStorage!.attribute(.style, at: at - 1, effectiveRange: nil) as? Int { y = .init(rawValue: v & 3) }
        typingAttributes = look(kind(p), y)
    }
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting, !hasMarkedText() { fitTyping() }
    }
    override func didChangeText() {
        super.didChangeText()
        guard !isLoading else { return }
        let t = string as NSString
        if !hasMarkedText() {
            let p = t.paragraphRange(for: NSRange(location: selectedRange().location, length: 0))
            // Around the place of the change; pasted text can be long
            dress(touched.map { NSUnionRange($0, p) } ?? p)
            touched = nil
        }
        if t.length > 0, t.character(at: t.length - 1) != 10 { tail = kind(t.paragraphRange(for: NSRange(location: t.length - 1, length: 0))) }
        needsDisplay = true
        onChange(writing)
    }
    private var touched: NSRange?
    var onFull: () -> Void = {}
    override func shouldChangeText(in r: NSRange, replacementString s: String?) -> Bool {
        // More than one entry can hold would never be saved
        if let s, (string as NSString).length - r.length + (s as NSString).length > Limits.text, (s as NSString).length > r.length { NSSound.beep(); onFull(); return false }
        let ok = super.shouldChangeText(in: r, replacementString: s)
        if ok { let n = NSRange(location: r.location, length: s.map { ($0 as NSString).length } ?? r.length); touched = touched.map { NSUnionRange($0, n) } ?? n }
        return ok
    }

    // MARK: Keys

    override func insertNewline(_ sender: Any?) {
        let p = paragraph, k = kind(p), t = string as NSString, isEmpty = p.length == 0 || (p.length == 1 && t.character(at: p.location) == 10)
        // Return in an empty line of a list ends the list
        if isEmpty, k != .plain { set(.plain); return }
        let isEnd = selectedRange().location == t.length || t.character(at: selectedRange().location) == 10
        super.insertNewline(sender)
        if k == .heading, isEnd { set(.plain) } else if selectedRange().location == (string as NSString).length { tail = k; fitTyping(); onChange(writing) }
    }
    override func deleteBackward(_ sender: Any?) {
        // At the start of a list line, the first press takes only the bullet away
        let p = paragraph
        if selectedRange() == NSRange(location: p.location, length: 0), kind(p) != .plain { set(.plain); return }
        super.deleteBackward(sender)
    }
    // Tabs and plain line breaks inside a paragraph would not come back from Markdown
    override func insertTab(_ sender: Any?) { insertText("    ", replacementRange: selectedRange()) }
    override func insertLineBreak(_ sender: Any?) { insertNewline(sender) }
    override func insertText(_ s: Any, replacementRange r: NSRange) {
        let plain = (s as? NSAttributedString)?.string ?? s as? String ?? ""
        // Every way to end a line is the same one here
        super.insertText(plain.contains { $0.isNewline } ? Writing(plain).text : plain, replacementRange: r)
    }

    // MARK: Formatting

    /// The chosen paragraphs. The same again takes it back.
    func toggle(_ k: Kind) { set(kind(paragraph) == k ? .plain : k) }
    private func set(_ k: Kind) {
        let t = string as NSString, r = t.paragraphRange(for: selectedRange())
        let hasTail = r.upperBound == t.length && (t.length == 0 || t.character(at: t.length - 1) == 10) && selectedRange().upperBound == t.length
        guard shouldChangeText(in: r, replacementString: nil) else { return }
        if r.length > 0 { textStorage!.addAttribute(.kind, value: String(k.rawValue), range: r); dress(r) }
        if hasTail { tail = k }
        didChangeText()
        fitTyping()
    }
    func toggle(_ y: Writing.Style) {
        let r = selectedRange(), s = textStorage!
        guard r.length > 0 else {
            let now = Writing.Style(rawValue: typingAttributes[.style] as? Int ?? 0)
            fitTyping(now.symmetricDifference(y))
            return
        }
        var isAll = true
        s.enumerateAttribute(.style, in: r) { v, _, _ in if !Writing.Style(rawValue: v as? Int ?? 0).contains(y) { isAll = false } }
        guard shouldChangeText(in: r, replacementString: nil) else { return }
        s.enumerateAttribute(.style, in: r) { v, p, _ in
            let old = Writing.Style(rawValue: v as? Int ?? 0)
            s.addAttribute(.style, value: (isAll ? old.subtracting(y) : old.union(y)).rawValue, range: p)
        }
        didChangeText()
        setSelectedRange(r)
    }
    var kindHere: Kind { kind(paragraph) }

    // MARK: Drawing

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let l = layoutManager, let c = textContainer else { return }
        let t = string as NSString, o = textContainerOrigin
        if t.length == 0 {
            if let q = question { q.draw(with: NSRect(x: o.x + 1, y: o.y, width: bounds.width - 12, height: 200), options: [.usesLineFragmentOrigin], attributes: [.font: Self.font(.plain, .italic), .foregroundColor: soft]) }
            mark(tail, 1, NSRect(x: o.x, y: o.y, width: 0, height: 24))
            return
        }
        let glyphs = l.glyphRange(forBoundingRectWithoutAdditionalLayout: rect.offsetBy(dx: -o.x, dy: -o.y), in: c), letters = l.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var p = t.paragraphRange(for: NSRange(location: min(letters.location, t.length), length: 0)), number = 0
        if kind(p) == .number {
            // The numbers before the first one that is seen
            var back = p
            while back.location > 0 { back = t.paragraphRange(for: NSRange(location: back.location - 1, length: 0)); if kind(back) != .number { break }; number += 1 }
        }
        while p.length > 0, p.location <= letters.upperBound {
            let k = kind(p)
            number = k == .number ? number + 1 : 0
            if k != .plain, k != .heading {
                let g = l.glyphIndexForCharacter(at: p.location)
                var first = l.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil).offsetBy(dx: o.x, dy: o.y)
                if k == .quote { let end = l.lineFragmentUsedRect(forGlyphAt: l.glyphIndexForCharacter(at: p.upperBound - 1), effectiveRange: nil).offsetBy(dx: o.x, dy: o.y); first.size.height = end.maxY - first.minY }
                mark(k, number, first)
            }
            if p.upperBound >= t.length { break }
            p = t.paragraphRange(for: NSRange(location: p.upperBound, length: 0))
        }
        if t.character(at: t.length - 1) == 10, letters.upperBound >= t.length {
            let before = t.paragraphRange(for: NSRange(location: t.length - 1, length: 0))
            mark(tail, kind(before) == .number ? number + 1 : 1, l.extraLineFragmentRect.offsetBy(dx: o.x, dy: o.y))
        }
    }
    private func mark(_ k: Kind, _ n: Int, _ r: NSRect) {
        let x = textContainerOrigin.x + 5
        switch k {
        case .plain, .heading: break
        case .quote: soft.withAlphaComponent(0.45).setFill(); NSRect(x: x + 4, y: r.minY + 2, width: 2.5, height: max(10, r.height - 6)).fill()
        case .bullet, .number:
            let s = NSAttributedString(string: k == .bullet ? "•" : "\(n).", attributes: [.font: Self.font(.plain, []), .foregroundColor: soft])
            s.draw(at: NSPoint(x: k == .bullet ? x + 5 : max(x - 5, x + 16 - s.size().width), y: r.minY))
        }
    }

    // MARK: Pictures and files

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    private static func files(_ b: NSPasteboard) -> [URL] { (b.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? [] }
    override func paste(_ sender: Any?) {
        let b = Clip.shared.board, u = Self.files(b)
        if !u.isEmpty { onPhotos(u.map { .file($0) }); return }
        if b.string(forType: .string) == nil, let d = b.data(forType: .png) ?? b.data(forType: .tiff) { onPhotos([.bytes(d)]); return }
        super.paste(sender)
    }
    override func validateMenuItem(_ m: NSMenuItem) -> Bool {
        if m.action == #selector(paste(_:)) { return isEditable && Clip.shared.board.availableType(from: [.string, .fileURL, .png, .tiff]) != nil }
        return super.validateMenuItem(m)
    }
    override func draggingEntered(_ s: any NSDraggingInfo) -> NSDragOperation { Self.files(s.draggingPasteboard).isEmpty ? super.draggingEntered(s) : .copy }
    override func draggingUpdated(_ s: any NSDraggingInfo) -> NSDragOperation { Self.files(s.draggingPasteboard).isEmpty ? super.draggingUpdated(s) : .copy }
    override func prepareForDragOperation(_ s: any NSDraggingInfo) -> Bool { Self.files(s.draggingPasteboard).isEmpty ? super.prepareForDragOperation(s) : true }
    override func performDragOperation(_ s: any NSDraggingInfo) -> Bool {
        let u = Self.files(s.draggingPasteboard)
        if !u.isEmpty { onPhotos(u.map { .file($0) }); return true }
        guard let t = s.draggingPasteboard.string(forType: .string) else { return false }
        insertText(t, replacementRange: NSRange(location: characterIndexForInsertion(at: convert(s.draggingLocation, from: nil)), length: 0))
        return true
    }
}

/// The page view in SwiftUI. `page` says when it has to show other words than were typed into it.
struct PageEditor: NSViewRepresentable {
    let model: JournalModel, page: Int, focus: Int, question: String?
    @Environment(\.skin) private var skin
    @MainActor final class Keeper { var page = -1, focus = -1, id: ID?, isLight: Bool? }
    func makeCoordinator() -> Keeper { Keeper() }
    func makeNSView(context c: Context) -> NSScrollView {
        let s = PageScroll(), v = PageView.make()
        (s.documentView, s.drawsBackground, s.hasVerticalScroller, s.borderType, s.autohidesScrollers) = (v, false, true, .noBorder, true)
        model.pageView = v
        v.onFull = { [weak model] in model?.say("That does not fit. One entry holds up to \(Limits.text.formatted()) letters.") }
        let k = c.coordinator
        v.onChange = { [weak model, weak k] w in
            guard let model, let k, let id = k.id else { return }
            // The model may be a page ahead: then the letter belongs to the entry before
            if k.page == model.pages || model.current?.id != id { model.write(id) { $0.writing = w } }
        }
        v.onPhotos = { [weak model] p in if let model { Task { await model.add(p) } } }
        return s
    }
    func updateNSView(_ s: NSScrollView, context c: Context) {
        guard let v = s.documentView as? PageView else { return }
        if c.coordinator.isLight != skin.isLight { c.coordinator.isLight = skin.isLight; v.colours(NSColor(skin.ink), NSColor(skin.soft)) }
        if c.coordinator.page != page, let e = model.current { (c.coordinator.page, c.coordinator.id) = (page, e.id); v.load(e.writing); v.scroll(.zero) }
        if v.question != question { v.question = question; v.needsDisplay = true }
        if c.coordinator.focus != focus { c.coordinator.focus = focus; DispatchQueue.main.async { [weak v, weak model] in if let v, model?.question == nil { v.window?.makeFirstResponder(v) } } }
    }
}

/// The page is always exactly as wide as the place for it: so lines are broken, never cut.
final class PageScroll: NSScrollView {
    override func tile() {
        super.tile()
        if let v = documentView, v.frame.width != contentSize.width { v.setFrameSize(NSSize(width: contentSize.width, height: max(v.frame.height, contentSize.height))) }
        (documentView as? NSTextView)?.minSize = NSSize(width: 0, height: contentSize.height)
    }
}
