import Foundation

/// Words with simple formatting. The words stand alone, the formatting beside them: when it does not fit, it is dropped and never a word.
public struct Writing: Equatable, Sendable {
    public enum Kind: Character, CaseIterable, Sendable { case plain = "p", heading = "h", bullet = "b", number = "n", quote = "q" }
    public struct Style: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let bold = Style(rawValue: 1), italic = Style(rawValue: 2)
    }
    public struct Mark: Equatable, Sendable {
        public var from: Int, length: Int, style: Style
        public init(_ from: Int, _ length: Int, _ style: Style) { (self.from, self.length, self.style) = (from, length, style) }
        var end: Int { from + length }
    }
    /// Paragraphs are parted by a line feed and nothing else.
    public private(set) var text = ""
    /// One for each paragraph.
    public private(set) var kinds: [Kind] = [.plain]
    /// In order, without overlaps, in UTF-16 units.
    public private(set) var marks: [Mark] = []

    public init() {}
    public init(_ text: String, kinds: [Kind] = [], marks: [Mark] = []) {
        var t = text
        // Every other way to end a line becomes a line feed; its length in UTF-16 units must not change under the marks
        let isOdd = t.utf16.contains { $0 == 13 || $0 == 0x2028 || $0 == 0x2029 || $0 == 0x85 || $0 == 0 }
        if isOdd {
            t = t.replacingOccurrences(of: "\r\n", with: "\n")
            t = String(String.UnicodeScalarView(t.unicodeScalars.map { [13, 0x2028, 0x2029, 0x85].contains($0.value) ? "\n" : $0.value == 0 ? "\u{FFFD}" : $0 }))
        }
        self.text = t
        let count = t.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
        self.kinds = kinds.count == count ? kinds : Array(repeating: .plain, count: count)
        guard !marks.isEmpty, !isOdd else { return }
        let whole = t.utf16.count
        var at = 0
        for m in marks {
            guard m.from >= at, m.length > 0, m.from <= whole, m.length <= whole - m.from, (1...3).contains(m.style.rawValue) else { self.marks = []; return }
            at = m.end
        }
        self.marks = marks
    }
    public var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }
    public var length: Int { text.utf16.count }

    /// Each paragraph with its kind and its pieces.
    public struct Piece: Equatable, Sendable { public var text: String, style: Style }
    public var paragraphs: [(kind: Kind, pieces: [Piece])] {
        var out: [(kind: Kind, pieces: [Piece])] = [], next = marks[...], at = 0
        for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let u = line.utf16, end = at + u.count
            var pieces: [Piece] = [], done = at
            func piece(_ a: Int, _ b: Int, _ s: Style) {
                guard b > a else { return }
                pieces.append(Piece(text: String(decoding: Array(u.dropFirst(a - at).prefix(b - a)), as: UTF16.self), style: s))
            }
            if marks.isEmpty { if !line.isEmpty { pieces = [Piece(text: String(line), style: [])] } } else {
                while let m = next.first, m.from < end {
                    let a = max(m.from, at), b = min(m.end, end)
                    piece(done, a, []); piece(a, b, m.style)
                    done = max(done, b)
                    if m.end > end { break }
                    next.removeFirst()
                }
                piece(done, end, [])
            }
            out.append((kinds[n], pieces))
            at = end + 1
        }
        return out
    }
    public init(paragraphs: [(kind: Kind, pieces: [Piece])]) {
        var t = "", at = 0, marks: [Mark] = []
        for (n, p) in paragraphs.enumerated() {
            if n > 0 { t += "\n"; at += 1 }
            for x in p.pieces {
                let clean = x.text.replacingOccurrences(of: "\n", with: " "), l = clean.utf16.count
                t += clean
                if !x.style.isEmpty, l > 0 { if let last = marks.last, last.end == at, last.style == x.style { marks[marks.count - 1].length += l } else { marks.append(Mark(at, l, x.style)) } }
                at += l
            }
        }
        self.init(t, kinds: paragraphs.map(\.kind), marks: marks)
    }
    /// The first line with words, for lists.
    public func firstLine(most: Int = 120) -> String {
        for l in text.split(separator: "\n", maxSplits: 200) { let t = l.trimmingCharacters(in: .whitespaces); if !t.isEmpty { return String(t.prefix(most)) } }
        return ""
    }
    var kindLetters: String { String(kinds.map(\.rawValue)) }

    // MARK: Markdown

    public var markdown: String {
        var out = "", number = 0, last: Kind?
        for p in paragraphs {
            let isEmpty = p.pieces.allSatisfy { $0.text.allSatisfy(\.isWhitespace) }
            // A paragraph of its own, but list lines stay together
            if let l = last { out += l == p.kind && [.bullet, .number].contains(p.kind) ? "\n" : l == .quote && p.kind == .quote ? "\n>\n" : "\n\n" }
            number = p.kind == .number ? number + 1 : 0
            last = p.kind
            // An empty line of the diary: a line with only a hard space survives
            if isEmpty, p.kind == .plain { out += "&nbsp;"; continue }
            switch p.kind { case .plain: break; case .heading: out += "## "; case .bullet: out += "- "; case .number: out += "\(number). "; case .quote: out += "> " }
            out += Self.inline(p.pieces)
        }
        return out + "\n"
    }
    private static func inline(_ all: [Piece]) -> String {
        var out = ""
        for (n, p) in all.enumerated() {
            var core = Substring(p.text), before = "", after = ""
            if !p.style.isEmpty {
                // Signs beside a space do not count in Markdown
                while let c = core.first, c.isWhitespace { before.append(core.removeFirst()) }
                while let c = core.last, c.isWhitespace { after.insert(core.removeLast(), at: after.startIndex) }
            }
            let sign = core.isEmpty ? "" : p.style == [.bold, .italic] ? "***" : p.style == .bold ? "**" : p.style == .italic ? "*" : ""
            out += before + sign + escape(String(core), isStart: n == 0) + sign + after
        }
        return out
    }
    private static func escape(_ s: String, isStart: Bool) -> String {
        var out = "", isFirst = isStart
        for c in s {
            if "\\*_`[]<&".contains(c) || (isFirst && "#>-+~|!=".contains(c)) { out.append("\\") }
            if !c.isWhitespace { isFirst = false }
            out.append(c)
        }
        // "12. May" would become a list
        if isStart, let r = out.range(of: #"^\s*\d{1,9}[.)](?=\s|$)"#, options: .regularExpression) { out.insert("\\", at: out.index(before: r.upperBound)) }
        return out
    }

    /// Reads simple Markdown. What it does not know stays as it is written. The work grows only with the length.
    public init(markdown: String) {
        var out: [(kind: Kind, pieces: [Piece])] = [], code: Character?
        // The paragraph being read. Two variables, so that a line more never copies all lines before it
        var open: Kind?, words = "", isBroken = false
        func close() { if let k = open { out.append((k, Self.pieces(words))) }; (open, words, isBroken) = (nil, "", false) }
        func start(_ k: Kind, _ t: String) { close(); open = k; words = t }
        func more(_ t: String) { words += " "; words += t }
        for raw in Writing(markdown).text.split(separator: "\n", omittingEmptySubsequences: false) {
            let l = raw.trimmingCharacters(in: .whitespaces)
            // Three or more of one sign begin code, and alone in a line they end it. Other words in such a line are kept
            if let c = l.first, c == "`" || c == "~", l.hasPrefix(String(repeating: c, count: 3)), code == nil || code == c {
                let words = l.drop { $0 == c }.trimmingCharacters(in: .whitespaces)
                if code != nil, words.isEmpty { code = nil; continue }
                if code == nil, c == "~" || !words.contains("`") { close(); code = c; if !words.isEmpty { out.append((.plain, [Piece(text: words, style: [])])) }; continue }
            }
            if code != nil { out.append((.plain, raw.isEmpty ? [] : [Piece(text: String(raw), style: [])])); continue }
            if l.isEmpty { close(); continue }
            if l == "&nbsp;" { close(); out.append((.plain, [])); continue }
            if l.first == "#" {
                let h = l.prefix { $0 == "#" }
                if h.count <= 6, l.dropFirst(h.count).first.map({ $0 == " " || $0 == "\t" }) ?? false { close(); out.append((.heading, Self.pieces(l.dropFirst(h.count).trimmingCharacters(in: .whitespaces)))); continue }
            }
            if l.first == ">" { let t = l.dropFirst().trimmingCharacters(in: .whitespaces); if t.isEmpty { close() } else if open == .quote { more(t) } else { start(.quote, t) }; continue }
            if let c = l.first, "-*+".contains(c), l.dropFirst().first == " " {
                var t = l.dropFirst(2).trimmingCharacters(in: .whitespaces)
                for (a, b) in [("[ ] ", "☐ "), ("[x] ", "☑ "), ("[X] ", "☑ ")] where t.hasPrefix(a) { t = b + t.dropFirst(4) }
                start(.bullet, t); continue
            }
            let digits = l.prefix { $0.isASCII && $0.isNumber }
            if (1...9).contains(digits.count), let c = l.dropFirst(digits.count).first, c == "." || c == ")", l.dropFirst(digits.count + 1).first == " " { start(.number, l.dropFirst(digits.count + 2).trimmingCharacters(in: .whitespaces)); continue }
            // A line that goes on. Two spaces or a backslash at the end of the one before keep the break
            if let k = open { if isBroken { start(k, l) } else { more(l) } } else { start(.plain, l) }
            isBroken = raw.hasSuffix("  ")
            if !isBroken, l.hasSuffix("\\"), !l.hasSuffix("\\\\") { words.removeLast(); isBroken = true }
        }
        close()
        self.init(paragraphs: out.isEmpty ? [(.plain, [])] : out.map { p in (p.kind, p.pieces.filter { !$0.text.isEmpty }) })
    }
    /// Stars and underscores in one line: first the signs are paired, each one once, then the pieces are cut.
    private static func pieces(_ s: String) -> [Piece] {
        struct Token { var text: String, sign: Character?, count = 0, opens = false, closes = false }
        var all: [Token] = [], plain = ""
        let c = Array(s)
        func flush() { if !plain.isEmpty { all.append(Token(text: plain, sign: nil)); plain = "" } }
        var i = 0
        while i < c.count {
            if c[i] == "\\", i + 1 < c.count, c[i + 1].isASCII, c[i + 1].isPunctuation || c[i + 1].isSymbol { plain.append(c[i + 1]); i += 2; continue }
            if c[i] == "*" || c[i] == "_" {
                var n = 1
                while i + n < c.count, c[i + n] == c[i] { n += 1 }
                let a = i > 0 ? c[i - 1] : " ", b = i + n < c.count ? c[i + n] : " "
                var opens = !b.isWhitespace, closes = !a.isWhitespace
                // snake_case stays as it is
                if c[i] == "_", a.isLetter || a.isNumber, b.isLetter || b.isNumber { (opens, closes) = (false, false) }
                if n <= 3, opens || closes { flush(); all.append(Token(text: String(repeating: c[i], count: n), sign: c[i], count: n, opens: opens, closes: closes)) } else { plain += String(repeating: c[i], count: n) }
                i += n
                continue
            }
            plain.append(c[i])
            i += 1
        }
        flush()
        // The last open sign of each sort; a closing one looks only at that, so the work stays small
        var waiting: [String: Int] = [:], pair: [Int: Bool] = [:]
        for (n, t) in all.enumerated() where t.sign != nil {
            if t.closes, let o = waiting[t.text] { waiting[t.text] = nil; pair[o] = true; pair[n] = false } else if t.opens { waiting[t.text] = n }
        }
        var out: [Piece] = [], bold = 0, italic = 0
        for (n, t) in all.enumerated() {
            if let isStart = pair[n] {
                let d = isStart ? 1 : -1
                if t.count >= 2 { bold += d }
                if t.count != 2 { italic += d }
                continue
            }
            let s: Style = (bold > 0 ? .bold : Style()).union(bold >= 0 && italic > 0 ? .italic : Style())
            if let l = out.last, l.style == s { out[out.count - 1].text += t.text } else { out.append(Piece(text: t.text, style: s)) }
        }
        return out
    }
}
extension Writing: Hashable { public func hash(into h: inout Hasher) { h.combine(text) } }
