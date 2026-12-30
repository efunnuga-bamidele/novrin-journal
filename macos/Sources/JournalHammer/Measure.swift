import Foundation
import JournalCore

/// Invented entries of about 1,200 letters, and photos of 300 KB. Prints milliseconds.
func measure(_ u: URL, _ entries: Int, _ photos: Int) throws {
    let word = "a lamp in the harbour 9", start = ContinuousClock.now
    func time(_ what: String, _ body: () throws -> Void) rethrows {
        let s = ContinuousClock.now
        try autoreleasepool { try body() }
        var r = rusage()
        getrusage(RUSAGE_SELF, &r)
        print(what, Int((ContinuousClock.now - s) / .milliseconds(1)), "ms; most memory so far", r.ru_maxrss >> 20, "MB"); fflush(stdout)
    }
    let words = "river garden soup lamp winter bread letter train music window harbour quiet morning robin chair wind book tea walk snow".split(separator: " ")
    let d = Diary(home: u.appendingPathComponent("home")), o = try d.create(password: word), j = o.shelf.journals[0].id, day = Day(2026, 5, 3)!
    let box = Box()
    time("fill with \(photos) photos") {
        DispatchQueue.concurrentPerform(iterations: photos) { n in
            var b = Data(count: 300_000)
            b.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            box.add(try! d.putPhoto(preview: b.prefix(20_000), photo: b, original: nil))
        }
    }
    func made(_ n: Int) -> Entry {
        var e = Entry(journal: j, day: day.adding(-n / 2), minute: n % 1440, now: 1_798_500_000)
        e.title = "Day \(n)"
        e.writing = Writing((0..<200).map { String(words[($0 &* 7 &+ n &* 13 &+ $0 &* n) % words.count]) }.joined(separator: " ") + (n < entries && n % 1000 == 7 ? " lighthouse" : ""))
        e.mood = Mood(rawValue: n % 5 + 1)
        if n < photos { e.photos = [Photo(id: box.all[n], width: 1200, height: 800)] }
        return e
    }
    try time("fill with \(entries) entries") { for n in 0..<entries { try autoreleasepool { _ = try d.save(made(n)) } } }
    try time("save 20 more") { for n in 0..<20 { var e = made(n + entries); e.title += "!"; _ = try d.save(e) } }
    d.lock()
    var all: [Entry] = [], shelf = Shelf()
    try time("open, with the slow key") { let r = try d.open(.password(word)); (all, shelf) = (r.entries, r.shelf); precondition(all.count == entries + 20 && r.notes.isEmpty) }
    var hays: [[UInt8]] = []
    time("first search") { hays = all.map { Search.hay($0, shelf) } }
    time("next search") { let q = Search.Question("lighthouse"); precondition(hays.filter { q.fits($0) }.count == entries / 1000) }
    try time("20 previews") { for e in all.filter({ !$0.photos.isEmpty }).prefix(20) { _ = try d.readPhoto(e.photos[0].id, .preview) } }
    try time("safe copy, checked") { _ = try d.writeCopy(to: u.appendingPathComponent("copy.novrinjournal"), stop: { false }, progress: { _ in }) }
    print("all", Int((ContinuousClock.now - start) / .seconds(1)), "s")
}
private final class Box: @unchecked Sendable {
    private let turn = NSLock()
    var all: [ID] = []
    func add(_ i: ID) { turn.withLock { all.append(i) } }
}
