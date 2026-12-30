import Foundation
import JournalCore

// Opens the diary in the given folder and saves without end. The tests kill it at random points.
// It prints a number only when that state is on the disk.
// For the tests of the core, also the program that opens pictures
if CommandLine.arguments.dropFirst().first == PictureHelper.word { PictureHelper.serve() }
// `JournalHammer <empty folder> measure <entries> <photos>` fills a diary and says how long things take
if CommandLine.arguments.count == 5, CommandLine.arguments[2] == "measure", let entries = Int(CommandLine.arguments[3]), let photos = Int(CommandLine.arguments[4]) { try measure(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true), entries, photos); exit(0) }
guard CommandLine.arguments.count == 2 else { exit(2) }
let diary = Diary(home: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true), rounds: 10_000)
do {
    guard try diary.claim() else { exit(3) }
    // The password is changed too; one of the two always opens
    let words = ["hammer and nail 7", "anvil and tongs 8"]
    var o: Diary.Opened?, last = 0
    for (n, w) in words.enumerated() where o == nil { do { o = try diary.open(.password(w)); last = n } catch Trouble.wrong {} catch Trouble.onlyOlder {} }
    guard let o else { print("shut"); exit(4) }
    var all = o.entries.sorted { $0.order > $1.order }, n = all.compactMap { Int($0.title) }.max() ?? 0
    print("open \(n)"); fflush(stdout)
    let day = Day(2026, 5, 3)!
    while true {
        n += 1
        var e = n % 3 == 0 && !all.isEmpty ? all.removeLast() : Entry(journal: o.shelf.journals[0].id, day: day, minute: 0, now: n)
        e.title = "\(n)"
        e.writing = Writing(String(repeating: "word \(n) ", count: n * 7919 % 3_000))
        if n % 4 == 0 { e.photos.append(Photo(id: try diary.putPhoto(preview: Data([1]), photo: Data(repeating: UInt8(n % 251), count: n * 131 % 90_000), original: nil), width: 1, height: 1)) }
        try diary.save(e)
        all.append(e)
        print("saved \(n)"); fflush(stdout)
        if n % 5 == 0, all.count > 3 { let old = all.removeFirst(); try diary.deleteForever([old.id], photos: old.files) }
        if n % 7 == 0 { last = 1 - last; _ = try diary.change(password: words[last]) }
    }
} catch { print("failed \(error)"); exit(1) }
