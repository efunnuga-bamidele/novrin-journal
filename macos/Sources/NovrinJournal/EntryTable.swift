import AppKit
import JournalCore
import NovrinUI
import SwiftUI

/// The list of entries, with a head for each month. A table of AppKit: it stays quick with 20,000 entries.
struct EntryTable: NSViewRepresentable {
    let model: JournalModel, entries: [Entry], chosen: ID?, version: Int
    @Environment(\.skin) private var skin

    @MainActor final class Keeper: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        enum Row { case month(Day), entry(Int) }
        var model: JournalModel?, entries: [Entry] = [], rows: [Row] = [], at: [ID: Int] = [:], skin = Skin.dark, isQuiet = false, version = -1, count = -1
        func numberOfRows(in t: NSTableView) -> Int { rows.count }
        func tableView(_ t: NSTableView, isGroupRow r: Int) -> Bool { if case .month = rows[r] { true } else { false } }
        func tableView(_ t: NSTableView, shouldSelectRow r: Int) -> Bool { if case .entry = rows[r] { true } else { false } }
        func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat { if case .month = rows[r] { 30 } else { 66 } }
        func tableView(_ t: NSTableView, rowViewForRow r: Int) -> NSTableRowView? { let v = RowView(); v.skin = skin; return v }
        func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
            switch rows[r] {
            case .month(let d):
                let v = t.makeView(withIdentifier: .init("month"), owner: nil) as? MonthCell ?? MonthCell()
                v.set(JournalModel.say(d, "MMMMyyyy"), skin)
                return v
            case .entry(let n):
                let v = t.makeView(withIdentifier: .init("entry"), owner: nil) as? EntryCell ?? EntryCell(), e = entries[n]
                // A day with several entries says its number only once
                var isFirst = true
                if r > 0, case .entry(let k) = rows[r - 1], entries[k].day == e.day { isFirst = false }
                v.set(e, isFirst: isFirst, colour: model.flatMap { m in m.shelf.journals.count > 1 ? m.shelf.journals.first { $0.id == e.journal }?.colour : nil }, journal: model?.name(of: e.journal) ?? "", skin)
                return v
            }
        }
        func tableViewSelectionDidChange(_ n: Notification) {
            guard !isQuiet, let t = n.object as? NSTableView, t.selectedRow >= 0, case .entry(let k) = rows[t.selectedRow] else { return }
            // With the arrows the list keeps the keys
            model?.show(entries[k].id, takesKeys: NSApp.currentEvent?.type != .keyDown)
        }
        func fill(_ e: [Entry]) {
            entries = e
            (rows, at) = ([], [:])
            rows.reserveCapacity(e.count + 100)
            var month: Day?
            for (n, x) in e.enumerated() {
                if x.day.year != month?.year || x.day.month != month?.month { month = x.day.firstOfMonth; rows.append(.month(month!)) }
                at[x.id] = rows.count
                rows.append(.entry(n))
            }
        }
    }
    func makeCoordinator() -> Keeper { Keeper() }
    func makeNSView(context c: Context) -> NSScrollView {
        let s = NSScrollView(), t = NSTableView(), k = c.coordinator
        let col = NSTableColumn(identifier: .init("all"))
        col.resizingMask = .autoresizingMask
        t.addTableColumn(col)
        (t.headerView, t.backgroundColor, t.style, t.intercellSpacing, t.floatsGroupRows, t.allowsEmptySelection, t.focusRingType) = (nil, .clear, .plain, .zero, false, true, .none)
        t.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        t.setAccessibilityLabel("Entries")
        (t.dataSource, t.delegate) = (k, k)
        (s.documentView, s.drawsBackground, s.hasVerticalScroller, s.autohidesScrollers) = (t, false, true, true)
        return s
    }
    func updateNSView(_ s: NSScrollView, context c: Context) {
        let k = c.coordinator, t = s.documentView as! NSTableView
        k.model = model
        k.isQuiet = true
        if k.version != version || k.skin != skin || k.count != entries.count || k.entries.first?.id != entries.first?.id || k.entries.last?.id != entries.last?.id {
            (k.version, k.skin, k.count) = (version, skin, entries.count)
            let y = s.contentView.bounds.origin
            k.fill(entries)
            t.reloadData()
            s.contentView.scroll(to: NSPoint(x: 0, y: min(y.y, max(0, t.frame.height - s.contentView.bounds.height))))
        }
        if let i = chosen, let r = k.at[i] {
            if t.selectedRow != r { t.selectRowIndexes([r], byExtendingSelection: false); if r == 1 { t.scrollRowToVisible(0) }; t.scrollRowToVisible(r) }
        } else if t.selectedRow >= 0 { t.deselectAll(nil) }
        k.isQuiet = false
    }
}
private final class RowView: NSTableRowView {
    var skin = Skin.dark
    override func drawSelection(in r: NSRect) {
        NSColor(skin.isLight ? Color(hex: 0xB84A66, opacity: 0.14) : .white.opacity(0.13)).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 2), xRadius: 10, yRadius: 10).fill()
    }
    override func drawBackground(in r: NSRect) {}
    override func drawSeparator(in r: NSRect) {}
    override var isEmphasized: Bool { get { false } set {} }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}
@MainActor private func label(_ size: Double, _ w: NSFont.Weight = .regular, serif: Bool = false) -> NSTextField {
    let f = NSTextField(labelWithString: "")
    let d = NSFont.systemFont(ofSize: size, weight: w)
    f.font = serif ? d.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? d : d
    (f.lineBreakMode, f.maximumNumberOfLines) = (.byTruncatingTail, 1)
    f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return f
}
private final class MonthCell: NSTableCellView {
    private let text = label(12, .semibold)
    init() { super.init(frame: .zero); identifier = .init("month"); addSubview(text) }
    required init?(coder: NSCoder) { fatalError("not from a file") }
    func set(_ s: String, _ skin: Skin) { text.stringValue = s; text.textColor = NSColor(skin.soft) }
    override func layout() { super.layout(); text.frame = NSRect(x: 14, y: 4, width: bounds.width - 28, height: 17) }
}
private final class EntryCell: NSTableCellView {
    private let number = label(21, .light), week = label(10.5, .medium), title = label(14, .semibold, serif: true), words = label(12.5), small = label(11, .medium)
    private let heart = NSImageView(), photo = NSImageView(), dot = NSView()
    init() {
        super.init(frame: .zero)
        identifier = .init("entry")
        number.alignment = .center; week.alignment = .center; small.alignment = .right
        heart.image = NSImage(systemSymbolName: "heart.fill", accessibilityDescription: nil); photo.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        dot.wantsLayer = true
        for v in [number, week, title, words, small, heart, photo, dot] as [NSView] { addSubview(v); v.setAccessibilityElement(false) }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("not from a file") }
    func set(_ e: Entry, isFirst: Bool, colour: Int?, journal: String, _ s: Skin) {
        (number.stringValue, week.stringValue) = isFirst ? ("\(e.day.day)", JournalModel.say(e.day, "EEE")) : ("", "")
        title.stringValue = e.name
        let first = e.writing.firstLine(most: 160)
        words.stringValue = e.title.isEmpty ? String(e.writing.text.split(separator: "\n", maxSplits: 3).dropFirst().first ?? "").prefix(160).description : first
        small.stringValue = e.time
        (number.textColor, title.textColor, week.textColor, words.textColor, small.textColor) = (NSColor(s.ink), NSColor(s.ink), NSColor(s.soft), NSColor(s.soft), NSColor(s.soft))
        (heart.isHidden, photo.isHidden, dot.isHidden) = (!e.isFavourite, e.photos.isEmpty, colour == nil)
        (heart.contentTintColor, photo.contentTintColor) = (NSColor(s.isLight ? Color(hex: 0xB92A70) : Color(hex: 0xFF9CCB)), NSColor(s.soft))
        if let colour { dot.layer?.backgroundColor = NSColor(JournalColour.colour(colour, s)).cgColor }
        dot.toolTip = journal
        setAccessibilityLabel([JournalModel.long(e.day), e.time, e.name, e.mood?.title, e.isFavourite ? "favourite" : nil, e.photos.isEmpty ? nil : "\(e.photos.count) photos", colour == nil ? nil : journal].compactMap(\.self).joined(separator: ", "))
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        number.frame = NSRect(x: 8, y: 24, width: 42, height: 27); week.frame = NSRect(x: 8, y: 11, width: 42, height: 14)
        small.frame = NSRect(x: w - 56, y: 37, width: 42, height: 15)
        title.frame = NSRect(x: 58, y: 34, width: max(20, w - 58 - 62), height: 20)
        var x = w - 14
        for v in [heart, photo] where !v.isHidden { x -= 15; v.frame = NSRect(x: x, y: 15, width: 14, height: 13); x -= 4 }
        if !dot.isHidden { x -= 9; dot.frame = NSRect(x: x, y: 18, width: 7, height: 7); dot.layer?.cornerRadius = 3.5; x -= 5 }
        words.frame = NSRect(x: 58, y: 13, width: max(20, x - 62), height: 17)
    }
}
