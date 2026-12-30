import AppKit
import CoreText
import Foundation

/// Copies that are no longer protected. The user has agreed to that. All of it is slow.
public enum Export {
    public enum Form: String, CaseIterable, Sendable {
        case pdf, markdown, text
        public var title: String { switch self { case .pdf: "PDF"; case .markdown: "Markdown with photos"; case .text: "Plain text" } }
    }
    public struct Job: Sendable {
        /// Oldest first.
        public var entries: [Entry], shelf: Shelf, form: Form
        /// “Wednesday, 30 December 2026”
        public var words: @Sendable (Day) -> String
        public init(entries: [Entry], shelf: Shelf, form: Form, words: @escaping @Sendable (Day) -> String) { (self.entries, self.shelf, self.form, self.words) = (entries.sorted { $0.order > $1.order }, shelf, form, words) }
        func journal(_ e: Entry) -> String { shelf.journals.first { $0.id == e.journal }?.name ?? "Journal" }
        func things(_ e: Entry) -> [(String, String)] {
            shelf.things.compactMap { t in e.things[t.id].flatMap { $0.allSatisfy(\.isWhitespace) ? nil : (t.name, t.unit.isEmpty ? $0 : "\($0) \(t.unit)") } }
        }
    }

    /// Gives back where it lies and how many photos could not be read.
    public static func write(_ job: Job, to target: URL, photo: (ID) throws -> Data, pictures: Pictures, disk: Disk = Disk(), stop: @escaping () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws -> (URL, missing: Int) {
        var missing = 0
        let all = Double(max(1, job.entries.count))
        // Also after the last entry: a photo that is missing because the diary locked must not count as unreadable
        func tick(_ n: Int) throws { if stop() { throw Trouble.stopped }; if n % 10 == 0 { progress(Double(n) / all) } }
        switch job.form {
        case .text:
            try disk.write(to: target, under: Disk.unfinished(), { put in
                for (n, e) in job.entries.enumerated() { try tick(n); try put(Data(((n > 0 ? "\n\n" : "") + plain(e, job)).utf8)) }
                try tick(job.entries.count)
            }, check: { _ in })
            return (target, 0)
        case .markdown:
            let work = target.deletingLastPathComponent().appendingPathComponent(Disk.unfinished())
            do {
                try disk.folder(work)
                var used = Set<String>(), hasPhotos = false
                for (n, e) in job.entries.enumerated() {
                    try tick(n)
                    try autoreleasepool {
                        let base = fileName(e)
                        var name = base, k = 1
                        while !used.insert(name.lowercased()).inserted { k += 1; name = "\(base) \(k)" }
                        var named: [(Photo, String)] = []
                        for (m, p) in e.photos.enumerated() {
                            guard let d = try? photo(p.id) else { missing += 1; continue }
                            if !hasPhotos { try disk.folder(work.appendingPathComponent("photos")); hasPhotos = true }
                            let f = "\(e.day.text) \(e.id.prefix(8)) \(m + 1).jpg"
                            try d.write(to: work.appendingPathComponent("photos/\(f)"), options: .withoutOverwriting)
                            named.append((p, f))
                        }
                        try Data(markdown(e, job, named).utf8).write(to: work.appendingPathComponent(name + ".md"), options: .withoutOverwriting)
                    }
                }
                try tick(job.entries.count)
                // Never over a folder that is there
                for k in 1...10_000 {
                    let u = k == 1 ? target : target.deletingLastPathComponent().appendingPathComponent("\(target.lastPathComponent) \(k)")
                    if renamex_np(work.path, u.path, UInt32(RENAME_EXCL)) == 0 { return (u, missing) }
                    guard errno == EEXIST else { throw Disk.fault("The folder cannot be written") }
                }
                throw Trouble.exists
            } catch { try? FileManager.default.removeItem(at: work); throw error }
        case .pdf:
            var pages = 0
            try disk.write(to: target, under: Disk.unfinished(), { put in
                try withoutActuallyEscaping(put) { put in
                    let to = PDFTarget(put)
                    defer { to.end() }
                    (missing, pages) = try PDFMaker(to).make(job, photo, pictures, tick)
                    if let e = to.trouble { throw e }
                }
            }, check: { u in
                // Opened again before it may take the place of an older one
                guard let d = CGPDFDocument(u as CFURL), d.numberOfPages == pages else { throw Trouble.unreadable("The PDF cannot be written.") }
            })
            return (target, missing)
        }
    }

    public static func fileName(_ e: Entry) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?*\"<>|").union(.controlCharacters).union(.newlines)
        let t = String(String.UnicodeScalarView(e.title.unicodeScalars.map { bad.contains($0) ? "-" : $0 }).prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        var s = "\(e.day.text) \(e.time.replacingOccurrences(of: ":", with: "."))" + (t.isEmpty ? "" : " " + t)
        while s.utf8.count > 200 { s.removeLast() }
        return s.trimmingCharacters(in: .whitespaces)
    }
    static func plain(_ e: Entry, _ j: Job) -> String {
        var out = "\(j.words(e.day)), \(e.time)\n"
        if !e.title.isEmpty { out += e.title + "\n" }
        out += "\n"
        var number = 0
        for p in e.writing.paragraphs {
            number = p.kind == .number ? number + 1 : 0
            out += (p.kind == .bullet ? "• " : p.kind == .number ? "\(number). " : p.kind == .quote ? "    " : "") + p.pieces.map(\.text).joined() + "\n"
        }
        let small = notes(e, j)
        if !small.isEmpty { out += "\n" + small.map { "\($0.0): \($0.1)" }.joined(separator: "\n") + "\n" }
        return out
    }
    static func notes(_ e: Entry, _ j: Job) -> [(String, String)] {
        (e.mood.map { [("Mood", $0.title)] } ?? []) + j.things(e) + (e.tags.isEmpty ? [] : [("Tags", e.tags.joined(separator: ", "))]) + (e.photos.isEmpty || j.form != .text ? [] : [("Photos", "\(e.photos.count), not in this text")])
    }
    static func markdown(_ e: Entry, _ j: Job, _ photos: [(Photo, String)]) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: " ") + "\"" }
        var out = "---\ndate: \(e.day.text) \(e.time)\n"
        out += "title: \(q(e.title))\njournal: \(q(j.journal(e)))\n"
        if let m = e.mood { out += "mood: \(m.title)\n" }
        if e.isFavourite { out += "favourite: true\n" }
        if !e.tags.isEmpty { out += "tags:\n" + e.tags.map { "  - \(q($0))\n" }.joined() }
        for (k, v) in j.things(e) { out += "\(q(k)): \(q(v))\n" }
        out += "---\n\n" + e.writing.markdown
        for (p, f) in photos { out += "\n![\(p.caption.filter { !"[]\\\n".contains($0) })](photos/\(f.replacingOccurrences(of: " ", with: "%20")))\n" }
        return out
    }
}

/// Takes the bytes of a PDF. The system says nothing when a file of its own cannot be written, for example on a full disk.
private final class PDFTarget {
    private var put: ((Data) throws -> Void)?
    private(set) var trouble: (any Error)?
    init(_ put: @escaping (Data) throws -> Void) { self.put = put }
    fileprivate func take(_ p: UnsafeRawPointer, _ n: Int) -> Int {
        guard trouble == nil, let put else { return 0 }
        do { try put(Data(bytes: p, count: n)); return n } catch { trouble = error; return 0 }
    }
    /// The system may keep the consumer a little longer.
    func end() { put = nil }
    var consumer: CGDataConsumer? {
        var calls = CGDataConsumerCallbacks(putBytes: { me, p, n in Unmanaged<PDFTarget>.fromOpaque(me!).takeUnretainedValue().take(p, n) }, releaseConsumer: { Unmanaged<PDFTarget>.fromOpaque($0!).release() })
        return CGDataConsumer(info: Unmanaged.passRetained(self).toOpaque(), cbks: &calls)
    }
}
/// A5-like calm pages on A4 or Letter, one entry after the other.
private final class PDFMaker {
    private let c: CGContext, page: CGRect, left = 72.0, top = 64.0
    private var y = 0.0, isOn = false, pages = 0
    private var width: Double { page.width - 2 * left }

    init(_ to: PDFTarget) throws {
        let isLetter = Locale.current.measurementSystem == .us
        page = CGRect(x: 0, y: 0, width: isLetter ? 612 : 595, height: isLetter ? 792 : 842)
        var box = page
        // The title of the file says nothing; the system would put nothing else in
        guard let to = to.consumer, let c = CGContext(consumer: to, mediaBox: &box, [kCGPDFContextCreator: "Novrin Journal"] as CFDictionary) else { throw Trouble.unreadable("The PDF cannot be written.") }
        self.c = c
    }
    private func newPage() { if isOn { c.endPDFPage() }; c.beginPDFPage(nil); isOn = true; pages += 1; y = page.height - top }
    private func font(_ size: Double, _ s: Writing.Style = [], serif: Bool = true) -> NSFont {
        var d = NSFont.systemFont(ofSize: size, weight: s.contains(.bold) ? .bold : .regular).fontDescriptor
        if serif { d = d.withDesign(.serif) ?? d }
        if s.contains(.italic) { d = d.withSymbolicTraits(d.symbolicTraits.union(.italic)) }
        return NSFont(descriptor: d, size: size) ?? .systemFont(ofSize: size)
    }
    /// Text over as many pages as it needs. Each step takes at least one line, so it ends.
    private func draw(_ s: NSAttributedString, indent: Double = 0, gap: Double = 6, keep: Double = 0) {
        let f = CTFramesetterCreateWithAttributedString(s)
        var at = 0
        while at < s.length {
            let room = y - top
            if room < 24 + keep { newPage() }
            let r = CGRect(x: left + indent, y: top, width: width - indent, height: y - top)
            let frame = CTFramesetterCreateFrame(f, CFRange(location: at, length: 0), CGPath(rect: r, transform: nil), nil), seen = CTFrameGetVisibleStringRange(frame).length
            if seen == 0 { if y < page.height - top - 1 { newPage(); continue }; break }
            CTFrameDraw(frame, c)
            let used = CTFramesetterSuggestFrameSizeWithConstraints(f, CFRange(location: at, length: seen), nil, CGSize(width: r.width, height: .greatestFiniteMagnitude), nil)
            at += seen
            y -= min(r.height, used.height)
            if at < s.length { newPage() }
        }
        y -= gap
    }
    private func text(_ s: String, _ f: NSFont, _ grey: Double = 0, spacing: Double = 3) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = spacing
        return NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: NSColor(white: grey, alpha: 1), .paragraphStyle: p])
    }
    func make(_ j: Export.Job, _ photo: (ID) throws -> Data, _ pictures: Pictures, _ tick: (Int) throws -> Void) throws -> (missing: Int, pages: Int) {
        var missing = 0
        newPage()
        for (n, e) in j.entries.enumerated() {
            try tick(n)
            try autoreleasepool {
                if n > 0 { y -= 22; if y - top < 120 { newPage() } }
                draw(text("\(j.words(e.day)), \(e.time)", font(10, serif: false), 0.4), gap: 4, keep: 60)
                if !e.title.isEmpty { draw(text(e.title, font(19, .bold)), gap: 8, keep: 30) }
                var number = 0
                for p in e.writing.paragraphs {
                    number = p.kind == .number ? number + 1 : 0
                    let s = NSMutableAttributedString(), isHead = p.kind == .heading
                    for x in p.pieces { s.append(text(x.text, font(isHead ? 14 : 11.5, isHead ? x.style.union(.bold) : x.style), p.kind == .quote ? 0.3 : 0)) }
                    if s.length == 0 { y -= 9; continue }
                    let indent = switch p.kind { case .plain, .heading: 0.0; case .quote: 18.0; case .bullet, .number: 22.0 }
                    if p.kind == .bullet || p.kind == .number {
                        if y - top < 24 { newPage() }
                        let mark = CTLineCreateWithAttributedString(text(p.kind == .bullet ? "•" : "\(number).", font(11.5)))
                        c.textPosition = CGPoint(x: left + 4, y: y - 11.5)
                        CTLineDraw(mark, c)
                    }
                    draw(s, indent: indent, gap: isHead ? 5 : 6)
                }
                for p in e.photos {
                    try tick(n)
                    // Opened by the helper, and made new for the page
                    guard let d = try? photo(p.id), let small = try? pictures.open(d, side: 1_800), let jpeg = small.jpeg(0.85), let give = CGDataProvider(data: jpeg as CFData), let i = CGImage(jpegDataProviderSource: give, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { missing += 1; continue }
                    let k = min(width / Double(i.width), 380 / Double(i.height), 1), w = Double(i.width) * k, h = Double(i.height) * k
                    if y - top < h + 20 { newPage() }
                    c.draw(i, in: CGRect(x: left, y: y - h, width: w, height: h))
                    y -= h + 6
                    if !p.caption.isEmpty { draw(text(p.caption, font(9.5, .italic), 0.35), gap: 6) }
                }
                let small = Export.notes(e, j)
                if !small.isEmpty { draw(text(small.map { "\($0.0): \($0.1)" }.joined(separator: "   ·   "), font(9.5, serif: false), 0.4), gap: 4) }
            }
        }
        c.endPDFPage()
        c.closePDF()
        try tick(j.entries.count)
        return (missing, pages)
    }
}
