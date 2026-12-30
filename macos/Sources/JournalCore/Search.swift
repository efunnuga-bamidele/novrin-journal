import Foundation

/// Searching in the memory. Nothing of it is ever on the disk.
public enum Search {
    public static func fold(_ s: String) -> [UInt8] { Array(s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf8) }
    /// Everything in an entry that can be found.
    public static func hay(_ e: Entry, _ s: Shelf) -> [UInt8] {
        var all = [e.title, e.writing.text] + e.tags + e.photos.map(\.caption)
        for (id, v) in e.things where !v.isEmpty { if let t = s.things.first(where: { $0.id == id }) { all.append("\(t.name) \(v) \(t.unit)") } else { all.append(v) } }
        return fold(all.joined(separator: "\n"))
    }
    public struct Question: Sendable {
        let words: [[UInt8]]
        public init(_ s: String) { words = s.split(whereSeparator: \.isWhitespace).prefix(20).map { Search.fold(String($0)) }.filter { !$0.isEmpty } }
        public var isEmpty: Bool { words.isEmpty }
        /// Each word, anywhere.
        public func fits(_ hay: [UInt8]) -> Bool {
            words.allSatisfy { w in w.withUnsafeBufferPointer { n in hay.withUnsafeBufferPointer { h in h.count >= n.count && memmem(h.baseAddress!, h.count, n.baseAddress!, n.count) != nil } } }
        }
    }
}

/// Averages of what was noted. They claim nothing.
public enum Statistics {
    public enum Step: String, CaseIterable, Sendable { case week, month }
    public struct Point: Equatable, Sendable, Identifiable {
        /// The first day of the week or month.
        public let start: Day, mean: Double, count: Int
        public var id: Day { start }
    }
    public static func start(_ d: Day, _ s: Step) -> Day { s == .month ? d.firstOfMonth : d.adding(1 - d.weekday) }
    /// The first value counts per entry; several entries of one day count as one day, so that a day with many words weighs no more.
    public static func points(_ values: [(Day, Double)], _ step: Step) -> [Point] {
        var days: [Day: (Double, Int)] = [:]
        for (d, v) in values where v.isFinite { let o = days[d] ?? (0, 0); days[d] = (o.0 + v, o.1 + 1) }
        var all: [Day: (Double, Int)] = [:]
        for (d, v) in days { let s = start(d, step), o = all[s] ?? (0, 0); all[s] = (o.0 + v.0 / Double(v.1), o.1 + 1) }
        return all.map { Point(start: $0, mean: $1.0 / Double($1.1), count: $1.1) }.sorted { $0.start < $1.start }
    }
    /// “7,5”, “7.5 h”, “7:30” (as seven and a half). Nil when there is no number at the start.
    public static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).prefix(20)
        let head = t.prefix { $0.isASCII && ($0.isNumber || ".,:".contains($0)) }
        if head.contains(":") {
            let p = head.split(separator: ":", omittingEmptySubsequences: false)
            guard p.count == 2, let h = Double(p[0]), let m = Double(p[1]), m < 60 else { return nil }
            return h + m / 60
        }
        return Double(head.replacingOccurrences(of: ",", with: ".")).flatMap { $0.isFinite && $0 < 1e6 ? $0 : nil }
    }
    public static func moods(_ all: [Entry]) -> [(Mood, Int)] { let n = Dictionary(grouping: all.compactMap(\.mood)) { $0 }.mapValues(\.count); return Mood.allCases.map { ($0, n[$0] ?? 0) } }
}
