import Foundation
import Testing
@testable import JournalCore

@Suite struct WritingTests {
    private func w(_ p: [(Writing.Kind, [(String, Int)])]) -> Writing { Writing(paragraphs: p.map { ($0.0, $0.1.map { .init(text: $0.0, style: .init(rawValue: $0.1)) }) }) }

    @Test func partsAndBack() {
        let a = w([(.heading, [("A day", 0)]), (.plain, [("We ", 0), ("walked", 1), (" far", 2), ("!", 3)]), (.plain, []), (.bullet, [("one", 0)]), (.quote, [("said 🙂 he", 2)])])
        #expect(a.text == "A day\nWe walked far!\n\none\nsaid 🙂 he")
        #expect(Writing(paragraphs: a.paragraphs) == a)
        #expect(a.marks.count == 4)
    }
    /// A mark over the end of a paragraph, as the editor can make it.
    @Test func markOverLines() {
        let a = Writing("ab\ncd", kinds: [.plain, .plain], marks: [.init(1, 3, .bold)]), p = a.paragraphs
        #expect(p[0].pieces == [.init(text: "a", style: []), .init(text: "b", style: .bold)])
        #expect(p[1].pieces == [.init(text: "c", style: .bold), .init(text: "d", style: [])])
    }
    /// Formatting that does not fit is dropped; the words stay.
    @Test func badFormattingNeverCostsWords() {
        for m in [[Writing.Mark(0, 99, .bold)], [.init(-1, 2, .bold)], [.init(2, 1, .bold), .init(0, 1, .bold)], [.init(0, 0, .bold)], [.init(0, 1, .init(rawValue: 9))], [.init(1, Int.max, .bold)], [.init(Int.max, 1, .bold)]] { let a = Writing("hello", marks: m); #expect(a.text == "hello" && a.marks.isEmpty) }
        #expect(Writing("a\nb", kinds: [.quote]).kinds == [.plain, .plain])
        #expect(Writing("a\r\nb\rc\u{2028}d").text == "a\nb\nc\nd")
    }
    @Test func markdownThereAndBack() {
        let all = [
            w([(.heading, [("A *day* #1", 0)]), (.plain, [("We ", 0), ("walked", 1), (" far ", 0), ("and wide", 2), (" ", 0), ("both", 3)]), (.plain, []), (.bullet, [("one", 0)]), (.bullet, [("two_three_four", 0)]), (.number, [("x", 0)]), (.number, [("y", 1)]), (.quote, [("said he", 0)]), (.quote, [("twice", 0)]), (.plain, [("12. May was a [day] <b> & more", 0)]), (.plain, [("# no heading", 0)]), (.plain, [("- no list \\ `", 0)])]),
            w([(.plain, [("just this", 0)])]), Writing(), w([(.plain, []), (.plain, []), (.plain, [("late", 0)])]),
        ]
        for a in all { #expect(Writing(markdown: a.markdown) == a, "\(a.markdown)") }
        // Spaces at the edge of bold words move out of the signs
        #expect(w([(.plain, [("a", 0), (" b ", 1), ("c", 0)])]).markdown == "a **b** c\n")
    }
    @Test func foreignMarkdown() {
        let a = Writing(markdown: "Setup line one\nstill one\n\n* star\n+ plus\n- [ ] to do\n\n3) three\n> a\n> b\n\n__bold__ _it_ snake_case 2 * 3 * 4\n```\n# code *x*\n```\nline  \nbreak\n#hash")
        #expect(a.text == "Setup line one still one\nstar\nplus\n☐ to do\nthree\na b\nbold it snake_case 2 * 3 * 4\n# code *x*\nline\nbreak #hash")
        #expect(a.kinds == [.plain, .bullet, .bullet, .bullet, .number, .quote, .plain, .plain, .plain, .plain])
        #expect(a.marks.map(\.style) == [.bold, .italic])
    }
    /// The work grows with the length only.
    @Test(arguments: ["*", "**a ", "_", "[", "![", "> ", "\\", "`", "* ", "*a_b", "1. ", "a\n", "\n", "> a\n", "- a\n", "é*a* ", "**é**\n"]) func hostileMarkdownIsQuick(_ t: String) {
        let s = ContinuousClock.now, long = String(repeating: t, count: 1_000_000 / t.count), a = Writing(markdown: long)
        _ = a.markdown
        _ = Import.pictures(long) { _, _ in true }
        // Under two seconds here; one copy for each line would take half a minute
        #expect(ContinuousClock.now - s < .seconds(20))
    }
    @Test func numbers() {
        #expect(["7,5", "7.5 h", "7:30", " 8", "", "x", "1.2.3", "7:75", "1e9"].map(Statistics.number) == [7.5, 7.5, 7.5, 8, nil, nil, nil, nil, 1])
    }
    @Test func averages() {
        let mon = Day(2026, 12, 28)!
        #expect(mon.weekday == 1 && Statistics.start(Day(2027, 1, 3)!, .week) == mon && Statistics.start(Day(2027, 1, 4)!, .week) != mon)
        let p = Statistics.points([(mon, 1), (mon, 3), (mon.adding(1), 5), (mon.adding(7), 4), (mon, .nan)], .week)
        // Monday counts as one day with 2
        #expect(p == [.init(start: mon, mean: 3.5, count: 2), .init(start: mon.adding(7), mean: 4, count: 1)])
    }
    @Test func searching() {
        var s = Shelf(), e = entry("Café in Köln", "We saw a HERON")
        e.things[s.things[0].id] = "7"
        e.add(tag: "#Birds "); e.add(tag: "birds")
        #expect(e.tags == ["Birds"])
        let h = Search.hay(e, s)
        for q in ["cafe", "KOLN heron", "sleep 7", "birds", ""] { #expect(Search.Question(q).fits(h), "\(q)") }
        for q in ["heron stork", "x"] { #expect(!Search.Question(q).fits(h)) }
        s.things = []
        #expect(Search.Question("7").fits(Search.hay(e, s)))
    }
    @Test func questionsOfTheDay() {
        #expect(Questions.pick([], day: may, 0) == nil && Questions.pick(["", " "], day: may, 3) == nil)
        #expect(Questions.pick(Questions.own, day: may, 0) != Questions.pick(Questions.own, day: may, 1))
        #expect(Questions.pick(["a"], day: may, -5) == "a")
    }
    @Test func entryIsStoredWhole() throws {
        var e = entry("T", "a\nb")
        e.writing = Writing("a\nb", kinds: [.heading, .quote], marks: [.init(0, 1, [.bold, .italic])])
        (e.mood, e.deleted, e.isFavourite) = (.good, 5, true)
        e.photos = [Photo(id: newID(), width: 2, height: 3), Photo(id: newID(), width: 2, height: 3)]
        e.take(out: e.photos[0].id, now: 9)
        #expect(e.photos.count == 1 && e.removed.count == 1 && e.files.count == 2)
        #expect(try JSONDecoder().decode(Entry.self, from: JSONEncoder().encode(e)) == e)
    }
}
