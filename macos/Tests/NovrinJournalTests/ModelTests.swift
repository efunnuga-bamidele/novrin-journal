import AppKit
import Testing
@testable import JournalCore
@testable import NovrinJournal

private let right = "a lamp in the harbour 9", other = "quiet otters read maps 4"

/// The app's side of the promises, with a folder, a clock and a clipboard of its own.
@MainActor final class Bench {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("novrin-journal-model-\(UUID().uuidString)", isDirectory: true)
    var home: URL { url.appendingPathComponent("home", isDirectory: true) }
    let watch = Clock()
    lazy var world = World(now: { [watch] in watch.now }, zone: { TimeZone(identifier: "UTC")! }, rounds: 10_000, reader: Bench.reader)
    nonisolated static let reader: URL = {
        // The hammer of the core's tests opens pictures too
        var u = Bundle(for: Clock.self).bundleURL
        while u.path.count > 1, !FileManager.default.fileExists(atPath: u.appendingPathComponent("JournalHammer").path) { u.deleteLastPathComponent() }
        return u.appendingPathComponent("JournalHammer")
    }()
    init() { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    func model() -> JournalModel { JournalModel(diary: Diary(home: home, rounds: 10_000, now: world.now), world: world) }
    func opened() async -> JournalModel { let m = model(); await m.create(right); m.laterKey(); return m }
    /// What somebody else finds who opens a copy of the folder.
    func disk(_ password: String = right) throws -> Diary.Opened {
        let u = url.appendingPathComponent("reader-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: home, to: u)
        defer { try? FileManager.default.removeItem(at: u) }
        let d = Diary(home: u, rounds: 10_000, now: world.now)
        defer { d.lock() }
        return try d.open(.password(password))
    }
    func freeze(_ m: JournalModel, _ on: Bool) { for u in [m.diary.folder, m.diary.entryFolder] { try! FileManager.default.setAttributes([.posixPermissions: on ? 0o500 : 0o700], ofItemAtPath: u.path) } }
    func picture(_ n: Int = 0) -> Data { Demo.picture(n, 300, 200) }
    func end() { try? FileManager.default.removeItem(at: url) }
}
final class Clock: @unchecked Sendable {
    private let turn = NSLock()
    private var d = Date(timeIntervalSince1970: 1_798_500_000)
    var now: Date { get { turn.withLock { d } } set { turn.withLock { d = newValue } } }
}
private final class Counter: @unchecked Sendable { private var n = 0; private let turn = NSLock(); func next() -> Int { turn.withLock { n += 1; return n } } }
@MainActor private func wait(_ s: Double = 30, _ check: () -> Bool) async -> Bool {
    let end = Date.now + s
    while Date.now < end { if check() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return check()
}
extension JournalModel {
    /// A new entry, written like on the page.
    func put(_ title: String, _ words: String = "") -> ID { new(); write { $0.title = title; $0.writing = Writing(words) }; return current!.id }
}

@MainActor @Suite struct ModelTests {
    @Test func anEmptyPageIsNoEntry() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        #expect(m.current != nil && m.isNew && m.entries.isEmpty)
        m.new(); m.show(nil)
        await m.save()
        #expect(m.entries.isEmpty)
        #expect(try b.disk().entries.isEmpty)
    }
    @Test func whatIsTypedSavesItself() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        m.write { $0.writing = Writing("The river was high") }
        #expect(!m.isSaved)
        #expect(await wait { m.isSaved })
        #expect(try b.disk().entries.map(\.writing.text) == ["The river was high"] && m.entries.count == 1)
    }
    @Test func turningThePageLosesNothing() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        let one = m.put("One", "first"), two = m.put("Two")
        m.show(one)
        m.write { $0.writing = Writing("first and more") }
        m.halfTag = "river, sea"
        m.show(two)
        #expect(m.entry(one)?.writing.text == "first and more" && m.entry(one)?.tags == ["river", "sea"] && m.entry(two)?.tags == [])
        // A field that is one key behind still writes to its own entry
        m.write(one) { $0.title = "One!" }
        #expect(m.entry(one)?.title == "One!" && m.current?.title == "Two")
        m.section = .calendar
        #expect(m.current == nil)
        #expect(await m.save())
        #expect(try Set(b.disk().entries.map(\.title)) == ["One!", "Two"])
    }
    @Test func lockingSavesAndLeavesNothingBehind() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        var closed = 0
        m.onLock = { closed += 1 }
        // Letters that are still being composed are handed over when the page turns
        m.onTurn = { [weak m] in if m?.current?.title == "Kept" { m?.write { $0.writing = Writing("composed") } } }
        let id = m.put("Kept")
        m.write { $0.tags = ["sea"] }
        (m.query, m.question, m.tag) = ("kept", .forever([id]), "sea")
        m.lock()
        #expect(m.phase == .locked(hasRecovery: false) && closed == 1 && !m.diary.isOpen)
        #expect(m.entries.isEmpty && m.shown.isEmpty && m.tags.isEmpty && m.current == nil && m.question == nil && m.query == "" && m.tag == nil && m.messages.isEmpty && m.unsaved.isEmpty)
        #expect(m.shelf.questions.isEmpty)
        #expect(try b.disk().entries.map(\.writing.text) == ["composed"])
        m.write { $0.title = "x" }; m.edit { $0.questions = ["x"] }
        #expect(m.current == nil && m.shelf.questions.isEmpty)
        await m.open(.password(other))
        #expect(!m.isOpen && m.openProblem != nil)
        await m.open(.password(right))
        // Shortly after, the same page again
        #expect(m.isOpen && m.openProblem == nil && m.current?.id == id)
        m.lock()
    }
    @Test func locksWhenNobodyIsThere() async {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        m.edit { $0.settings.lockAfter = 2 }
        m.used()
        m.tick(.now + .seconds(110)); #expect(m.isOpen)
        m.tick(.now + .seconds(125)); #expect(!m.isOpen)
    }
    @Test func photosOnTheirWayHoldTheLockOnlyWhileTheyMove() async {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        m.pretend(arriving: 3)
        m.tick(.now + .seconds(400)); #expect(m.isOpen)
        m.tick(.now + .seconds(800)); #expect(!m.isOpen)
        #expect(m.messages.contains { $0.text.contains("photos") })
    }
    @Test func aFailedSaveIsToldAndTriedAgain() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.freeze(m, false); m.lock(); b.end() }
        let id = m.put("Before")
        #expect(await m.save())
        b.freeze(m, true)
        m.write { $0.title = "After" }
        #expect(await !m.save())
        #expect(m.saveProblem != nil && m.current?.title == "After" && !m.isSaved)
        b.freeze(m, false)
        #expect(await wait { m.isSaved && m.saveProblem == nil })
        #expect(try b.disk().entries.map(\.title) == ["After"] && m.entry(id)?.title == "After")
    }
    @Test func lockingWithAFullDiskKeepsTheWords() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.freeze(m, false); m.lock(); b.end() }
        let id = m.put("Before")
        await m.save()
        b.freeze(m, true)
        m.write { $0.title = "Under way" }
        m.lock()
        #expect(!m.isOpen && m.unsaved.count == 1 && m.saveProblem != nil)
        // Encrypted, also in the memory
        #expect(m.unsaved[id]!.range(of: Data("Under way".utf8)) == nil)
        await m.create(other, replacing: true)
        #expect(!m.isOpen && m.openProblem != nil)
        b.freeze(m, false)
        m.tick(.now + .seconds(11))
        #expect(m.unsaved.isEmpty && m.saveProblem == nil)
        #expect(try b.disk().entries.map(\.title) == ["Under way"])
        // And when it is opened before that
        await m.open(.password(right))
        m.show(id); b.freeze(m, true)
        m.write { $0.title = "Again" }
        m.lock(); b.freeze(m, false)
        await m.open(.password(right))
        #expect(m.entry(id)?.title == "Again" && m.unsaved.isEmpty)
        #expect(await m.save())
        #expect(try b.disk().entries.map(\.title) == ["Again"])
    }
    @Test func searchFindsEverything() async {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        _ = m.put("Harbour", "Blue chairs and wind"); _ = m.put("Garden", "Tulips")
        m.write { $0.tags = ["spring"]; $0.isFavourite = true }
        await m.save()
        for (q, t) in [("chairs", "Harbour"), ("SPRING tul", "Garden"), ("harbour wind", "Harbour")] { m.query = q; #expect(await wait { m.shown.map(\.title) == [t] }, "\(q)") }
        m.query = "nothing like it"; #expect(await wait { m.shown.isEmpty })
        m.query = ""; #expect(m.shown.count == 2)
        m.onlyFavourites = true; #expect(m.shown.map(\.title) == ["Garden"])
        let id = m.entries.first { $0.title == "Harbour" }!.id
        m.go(to: id)
        #expect(!m.onlyFavourites && m.current?.id == id && m.shown.count == 2)
    }
    @Test func trashAndForever() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        let one = m.put("One"), two = m.put("Two")
        m.delete(two)
        #expect(m.current?.id != two && m.shown.map(\.id) == [one] && m.trash.map(\.id) == [two])
        m.bringBack(two); m.delete(two); m.delete(one)
        m.bringBack(one)
        await m.save()
        await m.deleteForever([two, one])
        // Only what lies in the trash
        #expect(m.entries.map(\.id) == [one])
        #expect(try b.disk().entries.map(\.id) == [one])
        m.delete(one)
        m.lock()
        b.watch.now += 31 * 86_400
        // The clock may be wrong: after a long time away nothing goes at once
        await m.open(.password(right))
        await m.save()
        #expect(m.entries.map(\.id) == [one] && m.messages.contains { $0.text.contains("goes for ever tomorrow") })
        // Also not at the next unlocking, some minutes later
        m.lock()
        b.watch.now += 600
        await m.open(.password(right))
        await m.save()
        #expect(m.entries.map(\.id) == [one])
        m.lock()
        b.watch.now += 86_400
        await m.open(.password(right))
        #expect(await wait { m.entries.isEmpty })
        #expect(await wait { (try? b.disk().entries.isEmpty) == true })
    }
    @Test func photosGoInAndOutAndBack() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        let u = b.url.appendingPathComponent("away.jpg")
        try b.picture().write(to: u)
        let id = m.put("With")
        await m.add([.file(u), .bytes(b.picture(1)), .bytes(Data("no picture".utf8))])
        #expect(m.current?.photos.count == 2 && m.arriving == 0 && m.messages.count == 1)
        let first = m.current!.photos[0]
        let thumb = await m.album.large(first.id, side: 100)
        #expect(thumb != nil)
        m.takeOut(first.id)
        #expect(m.current?.photos.count == 1 && m.current?.removed.count == 1 && m.diary.hasPhoto(first.id))
        m.write { $0.putBack(first.id) }
        #expect(m.current?.photos.count == 2 && m.current?.removed.isEmpty == true)
        m.takeOut(first.id)
        m.lock()
        // Opened now and then
        b.watch.now += 16 * 86_400
        await m.open(.password(right))
        await m.save()
        #expect(m.diary.hasPhoto(first.id))
        m.lock()
        b.watch.now += 16 * 86_400
        await m.open(.password(right))
        #expect(await wait { !m.diary.hasPhoto(first.id) })
        #expect(m.entry(id)?.photos.count == 1 && m.entry(id)?.removed.isEmpty == true)
        #expect(FileManager.default.fileExists(atPath: u.path))
    }
    @Test func aPhotoForAPageThatWasLeft() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        let id = m.put("Other")
        m.new()
        let p = b.picture()
        async let adding: Void = m.add([.bytes(p)])
        #expect(await wait { m.arriving == 1 })
        m.show(id)
        await adding
        #expect(m.entry(id)?.photos.isEmpty == true && m.entries.filter { $0.photos.count == 1 }.count == 1)
    }
    /// An empty page of another day, left while its photos are still being read.
    @Test func severalPhotosForAPageThatWasLeft() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        let id = m.put("Other"), day = m.today.adding(-40)
        m.edit { $0.journals.append(.init("Second")) }
        m.journal = m.shelf.journals[1].id
        m.new(day: day)
        let page = try #require(m.current), p = (0..<3).map { JournalModel.Incoming.bytes(b.picture($0)) }
        #expect(page.day == day && page.journal == m.shelf.journals[1].id)
        async let adding: Void = m.add(p)
        #expect(await wait { m.arriving == 3 })
        m.show(id)
        await adding
        #expect(m.entries.count == 2 && m.entry(page.id)?.photos.count == 3 && m.entry(page.id)?.day == day && m.entry(page.id)?.journal == page.journal)
    }
    /// A change of the settings is on its way to the disk, and fails, just when somebody locks.
    @Test func settingsThatFailWhileLocking() async throws {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        await m.save()
        let isIn = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0), n = Counter()
        m.diary.disk.before = { _ in if n.next() == 1 { isIn.signal(); go.wait() }; throw Trouble.unreadable("full") }
        m.edit { $0.journals.append(.init("Second")) }
        async let saving = m.save()
        #expect(await wait { isIn.wait(timeout: .now()) == .success })
        Thread { Thread.sleep(forTimeInterval: 0.2); go.signal() }.start()
        #expect(!m.saveNow())
        m.lock()
        _ = await saving
        #expect(m.messages.contains { $0.text.contains("settings could not be saved") })
    }
    /// The settings cannot be written, and that does not hold back what was written on the page.
    @Test func settingsThatFailHoldNothingBack() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.diary.disk.before = nil; m.lock(); b.end() }
        await m.save()
        let n = Counter()
        m.diary.disk.goesOn = true
        // The first write is that of the settings
        m.diary.disk.before = { s in if s == "begin", n.next() == 1 { throw Trouble.unreadable("full") } }
        m.edit { $0.journals.append(.init("Second")) }
        m.write { $0.writing = Writing("still written") }
        #expect(await m.save() == false)
        #expect(m.saveProblem != nil && !m.isSaved)
        #expect(try b.disk().entries.map(\.writing.text) == ["still written"])
        #expect(await m.save() && m.isSaved && m.saveProblem == nil)
        #expect(try b.disk().shelf.journals.count == 2)
    }
    /// The new journal gets another name while the entries still come in.
    @Test func renamedWhileImporting() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        await m.save()
        let u = b.url.appendingPathComponent("in")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        for n in 0..<60 { try Data("---\ntitle: T\(n)\nSleep: \"6.5 hours\"\nplace: Harbour\n---\nwords \(n)".utf8).write(to: u.appendingPathComponent("\(n).md")) }
        await m.readImport([u])
        guard case .imported(let r)? = m.question else { Issue.record("nothing read"); return }
        async let coming: Void = m.bringIn(r)
        #expect(await wait { m.shelf.journals.count == 2 && m.progress != nil })
        m.edit { $0.journals[1].name = "Renamed" }
        await coming
        #expect(m.entries.count == 60 && m.messages.contains { $0.text.contains("“Renamed”") } && m.journal == m.shelf.journals[1].id)
        // What this diary also notes goes there, the rest into the text
        let sleep = m.shelf.things[0].id
        #expect(m.entries.allSatisfy { $0.things[sleep] == "6.5" && $0.writing.text.hasSuffix("place: Harbour") })
    }
    /// Deleted for ever while its photo is still being read: it does not come back.
    @Test func aPhotoForAnEntryThatIsGone() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        let id = m.put("Gone", "words"), p = b.picture()
        await m.save()
        async let adding: Void = m.add([.bytes(p)])
        #expect(await wait { m.arriving == 1 })
        m.delete(id)
        await m.deleteForever([id])
        await adding
        #expect(m.entry(id) == nil && m.entries.isEmpty)
    }
    /// Locking while the diary opens does not hold up the window, and the diary is shut afterwards.
    @Test func lockingWhileItOpens() async throws {
        let b = Bench(), first = await b.opened()
        defer { b.end() }
        first.lock()
        let slow = JournalModel(diary: Diary(home: b.home, rounds: 10_000, now: b.world.now), world: b.world), isIn = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0)
        // Opening writes the second shelf again, and stands still there
        try FileManager.default.removeItem(at: slow.diary.folder.appendingPathComponent("shelf-2.nje"))
        slow.diary.disk.before = { _ in isIn.signal(); go.wait(); go.signal() }
        async let opening: Void = slow.open(.password(right))
        #expect(await wait { isIn.wait(timeout: .now()) == .success })
        slow.lock()
        // Only reached when lock() did not wait
        #expect(!slow.isOpen && slow.busy != nil)
        go.signal()
        await opening
        #expect(!slow.isOpen && slow.busy == nil && !slow.diary.isOpen)
        guard case .locked = slow.phase else { Issue.record("\(slow.phase)"); return }
    }
    @Test func anEarlierStateComesBack() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        let id = m.put("Letter", "old words")
        await m.save()
        b.watch.now += 3_600
        await m.add([.bytes(b.picture())])
        m.write { $0.writing = Writing("new words") }
        await m.save()
        await m.showEarlier(id)
        guard case .earlier(_, let all)? = m.question, let old = all.first(where: { $0.entry.writing.text == "old words" }) else { Issue.record("no earlier state"); return }
        m.question = nil
        // Composed letters must not come over the older words
        m.onTurn = { [weak m] in m?.write { $0.writing = Writing("new words composed") } }
        let pages = m.pages
        m.use(old.entry)
        m.onTurn = {}
        #expect(m.current?.writing.text == "old words" && m.pages > pages && m.current?.removed.count == 1)
        await m.save()
        await m.showEarlier(id)
        guard case .earlier(_, let more)? = m.question else { Issue.record("no earlier states"); return }
        #expect(more.contains { $0.entry.writing.text.hasPrefix("new words") })
    }
    @Test func passwordAndKey() async throws {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        _ = m.put("Mine")
        #expect(await m.problem(with: other) != nil)
        #expect(await m.problem(with: right) == nil)
        m.makeKey()
        guard case .recovery(let k)? = m.question else { Issue.record("no key"); return }
        #expect(!m.hasRecovery)
        await m.finishKey()
        #expect(m.hasRecovery && m.question == nil)
        #expect(await m.change(password: other))
        #expect(throws: (any Error).self) { try b.disk(right) }
        #expect(try b.disk(other).entries.count == 1)
        m.lock()
        await m.open(.recovery(k))
        #expect(m.isOpen && m.needsPassword)
        #expect(await m.change(password: right))
        #expect(!m.needsPassword)
        #expect(try b.disk(right).entries.count == 1)
    }
    @Test func lockingBeforeTheKeyIsDoneIsTold() async {
        let b = Bench(), m = await b.opened()
        defer { b.end() }
        m.makeKey()
        m.lock()
        #expect(m.messages.contains { $0.text.contains("That key does not work") })
    }
    @Test func safeCopyAndBack() async throws {
        let b = Bench(), m = await b.opened(), u = b.url.appendingPathComponent("copy.novrinjournal")
        defer { m.lock(); b.end() }
        _ = m.put("In the copy")
        await m.writeCopy(to: u)
        #expect(m.settings.lastCopy != nil && m.progress == nil)
        _ = m.put("Later")
        await m.restore(from: u, .password(right))
        #expect(m.isOpen && m.entries.map(\.title) == ["In the copy"] && m.diary.earlierDiaries.count == 1)
        await m.restore(from: u, .password(other))
        #expect(!m.isOpen && m.openProblem != nil)
        await m.open(.password(right))
        #expect(m.entries.count == 1)
    }
    @Test func outAndInAgain() async throws {
        let b = Bench(), m = await b.opened(), u = b.url.appendingPathComponent("out")
        defer { m.lock(); b.end() }
        _ = m.put("Sea", "Wind **and** chairs")
        await m.add([.bytes(b.picture())])
        _ = m.put("Garden", "Tulips")
        await m.export(.everything, .markdown, to: u)
        #expect(m.messages.isEmpty)
        await m.readImport([u])
        guard case .imported(let r)? = m.question else { Issue.record("nothing read"); return }
        m.question = nil
        await m.bringIn(r)
        #expect(m.entries.count == 4 && m.shelf.journals.count == 2 && m.shown.count == 2)
        #expect(m.entries.filter { $0.title == "Sea" }.allSatisfy { $0.photos.count == 1 })
        #expect(try b.disk().entries.count == 4)
        let p = b.url.appendingPathComponent("out.pdf")
        await m.export(.everything, .pdf, to: p)
        #expect(try Data(contentsOf: p).starts(with: Data("%PDF".utf8)))
    }
    @Test func twoAppsDoNotShareADiary() async {
        let b = Bench(), m = await b.opened()
        defer { m.lock(); b.end() }
        let n = b.model()
        n.refuse(.unreadable("busy"))
        await n.open(.password(right))
        #expect(!n.isOpen)
    }
}

@MainActor @Suite struct PageTests {
    private func page(_ md: String) -> (PageView, () -> Writing) {
        let v = PageView.make()
        final class Box { var w = Writing() }
        let b = Box()
        v.onChange = { b.w = $0 }
        v.load(Writing(markdown: md))
        return (v, { b.w })
    }
    @Test(arguments: ["", "One line", "# Head\n\nWords with **bold**, *slant* and ***both***.\n\n- a\n- b\n\n1. x\n2. y\n\n> quoted", "- only\n- "])
    func showsWhatItWasGiven(_ md: String) {
        let w = Writing(markdown: md), (v, _) = page(md)
        #expect(v.writing == w)
        v.colours(.red, .blue)
        #expect(v.writing == w)
    }
    /// More than one entry can hold is refused on the page. Else it could never be saved, and would be lost at the next locking.
    @Test func tooMuchText() {
        let (v, w) = page("abc")
        var full = 0
        v.onFull = { full += 1 }
        v.setSelectedRange(NSRange(location: 3, length: 0))
        v.insertText(String(repeating: "x", count: Limits.text), replacementRange: v.selectedRange())
        #expect(full == 1 && v.string == "abc")
        v.insertText(String(repeating: "x", count: Limits.text - 3), replacementRange: v.selectedRange())
        #expect(full == 1 && w().length == Limits.text)
        v.insertText("y", replacementRange: v.selectedRange())
        #expect(full == 2 && w().length == Limits.text)
        // Changing and taking away still work
        v.setSelectedRange(NSRange(location: 0, length: 3))
        v.insertText("z", replacementRange: v.selectedRange())
        #expect(full == 2 && w().length == Limits.text - 2)
    }
    /// macOS keeps what ⌃K and its sisters delete in one store for the whole app. Nothing of the diary may get there.
    @Test func deletingToAnEndKeepsNothing() {
        let all: [(Selector, String)] = [(#selector(NSResponder.deleteToEndOfParagraph(_:)), "one \nthree four"), (#selector(NSResponder.deleteToEndOfLine(_:)), "one \nthree four"), (#selector(NSResponder.deleteToBeginningOfParagraph(_:)), "two\nthree four"), (#selector(NSResponder.deleteToBeginningOfLine(_:)), "two\nthree four"), (#selector(NSResponder.deleteWordForward(_:)), "one \nthree four"), (#selector(NSResponder.deleteWordBackward(_:)), "two\nthree four")]
        for (s, left) in all {
            let (v, w) = page("one two\n\nthree four")
            v.setSelectedRange(NSRange(location: 4, length: 0))
            v.doCommand(by: s)
            #expect(v.string == left && w().text == left, "\(s) \(v.string.debugDescription)")
            // A plain view of macOS would get it out of the store
            let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 50)), field = QuietTextView.forFields()
            other.yank(nil); field.yank(nil); field.doCommand(by: #selector(QuietTextView.yankAndSelect(_:)))
            #expect(other.string.isEmpty && field.string.isEmpty, "\(s) \(other.string)")
        }
        // At the end of a paragraph the next one comes up
        let (v, _) = page("one\n\ntwo")
        v.setSelectedRange(NSRange(location: 3, length: 0))
        v.deleteToEndOfParagraph(nil)
        #expect(v.string == "onetwo")
        v.undo(nil)
        #expect(v.string == "one\ntwo")
    }
    @Test func typingAndLists() {
        let (v, w) = page("")
        v.insertText("Milk", replacementRange: v.selectedRange())
        v.toggle(Writing.Kind.bullet)
        v.insertNewline(nil)
        v.insertText("Bread", replacementRange: v.selectedRange())
        #expect(w().kinds == [.bullet, .bullet] && w().text == "Milk\nBread")
        v.insertNewline(nil); #expect(w().kinds.last == .bullet)
        v.insertNewline(nil)
        #expect(w().kinds == [.bullet, .bullet, .plain] && w().text == "Milk\nBread\n")
        v.insertText("After", replacementRange: v.selectedRange())
        #expect(w().markdown == "- Milk\n- Bread\n\nAfter\n")
        v.setSelectedRange(NSRange(location: 5, length: 0))
        v.deleteBackward(nil)
        #expect(w().kinds == [.bullet, .plain, .plain] && w().text == "Milk\nBread\nAfter")
    }
    @Test func boldComesAndGoes() {
        let (v, w) = page("one two three")
        v.setSelectedRange(NSRange(location: 4, length: 3))
        v.toggle(Writing.Style.bold); #expect(w().markdown == "one **two** three\n", "\(w().markdown)")
        v.toggle(Writing.Style.italic); #expect(w().markdown == "one ***two*** three\n")
        v.toggle(Writing.Style.bold); v.toggle(Writing.Style.italic); #expect(w().markdown == "one two three\n")
        v.setSelectedRange(NSRange(location: 13, length: 0))
        v.toggle(Writing.Style.bold)
        v.insertText("!", replacementRange: v.selectedRange())
        #expect(w().markdown == "one two three**!**\n")
    }
    @Test func aHeadingIsOneLine() {
        let (v, w) = page("")
        v.toggle(Writing.Kind.heading)
        v.insertText("Sunday", replacementRange: v.selectedRange())
        v.insertNewline(nil)
        v.insertText("Quiet", replacementRange: v.selectedRange())
        #expect(w().kinds == [.heading, .plain])
    }
    @Test func strangeLineEndsBecomeOne() {
        let (v, w) = page("")
        v.insertText("a\r\nb\u{2028}c\u{85}d", replacementRange: v.selectedRange())
        #expect(w().text == "a\nb\nc\nd" && w().kinds.count == 4)
    }
    @Test func joiningLinesTakesTheFirstKind() {
        let (v, w) = page("# Head\n\nplain")
        v.insertText("", replacementRange: NSRange(location: 4, length: 1))
        #expect(w().text == "Headplain" && w().kinds == [.heading])
    }
    @Test func longLinesAreBrokenNotCut() {
        let s = PageScroll(), v = PageView.make()
        s.documentView = v
        s.setFrameSize(NSSize(width: 300, height: 200)); s.tile()
        #expect(v.frame.width == s.contentSize.width && v.textContainer!.size.width <= s.contentSize.width)
        s.setFrameSize(NSSize(width: 700, height: 200)); s.tile()
        #expect(v.frame.width == s.contentSize.width)
    }
    @Test(arguments: 1...8) func undoingFitsAlways(_ seed: UInt64) {
        var x = seed &* 0x9E37_79B9_7F4A_7C15
        func dice(_ n: Int) -> Int { x = x &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(x >> 33) % n }
        let start = Writing(markdown: "# Head\n\n- one\n- two\n\nwords **bold** end"), v = PageView.make(), u = v.undoManager!
        u.groupsByEvent = false
        v.load(start)
        for _ in 0..<600 {
            let n = (v.string as NSString).length, a = dice(n + 1)
            if dice(4) == 0 { v.setSelectedRange(NSRange(location: a, length: dice(n - a + 1))) }
            switch dice(9) {
            case 0: if u.canUndo { u.undo() }
            case 1: if u.canRedo { u.redo() }
            case let k:
                u.beginUndoGrouping()
                switch k {
                case 2, 3: v.insertText(["a", "né ", "x\ny", "🙂"][dice(4)], replacementRange: v.selectedRange())
                case 4: v.insertNewline(nil)
                case 5: v.deleteBackward(nil)
                case 6: v.toggle(Writing.Kind.allCases[dice(5)])
                default: v.toggle(k == 7 ? Writing.Style.bold : .italic)
                }
                v.breakUndoCoalescing()
                u.endUndoGrouping()
            }
            let w = v.writing
            #expect(w.text == v.string && w.kinds.count == v.string.split(separator: "\n", omittingEmptySubsequences: false).count)
        }
        while u.canUndo { u.undo() }
        #expect(v.string == start.text)
        v.load(Writing("other"))
        #expect(!u.canUndo && !u.canRedo)
    }
    @Test func theMenuFindsTheStepsOfTheField() {
        let v = PageView.make(), w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: .titled, backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        w.contentView!.addSubview(v)
        w.makeFirstResponder(v)
        let undo = NSMenuItem(title: "", action: #selector(QuietTextView.undo(_:)), keyEquivalent: "z"), redo = NSMenuItem(title: "", action: #selector(QuietTextView.redo(_:)), keyEquivalent: "Z")
        v.load(Writing("one"))
        #expect(!v.validateMenuItem(undo))
        v.insertText(" two", replacementRange: v.selectedRange())
        #expect(v.validateMenuItem(undo) && !v.validateMenuItem(redo))
        #expect(w.firstResponder!.tryToPerform(undo.action!, with: nil) && v.string == "one" && v.validateMenuItem(redo))
        #expect(w.firstResponder!.tryToPerform(redo.action!, with: nil) && v.string == "one two")
    }
    @Test func nothingGoesToOtherPrograms() {
        let v = PageView.make()
        #expect(!v.isContinuousSpellCheckingEnabled && !v.isGrammarCheckingEnabled && !v.isAutomaticSpellingCorrectionEnabled && !v.isAutomaticTextCompletionEnabled && !v.isAutomaticDataDetectionEnabled && !v.isAutomaticLinkDetectionEnabled)
        #expect(v.validRequestor(forSendType: .string, returnType: nil) == nil)
    }
    @Test func theClipboardIsClearedOnlyOfItsOwn() {
        let b = NSPasteboard(name: .init("org.novrin.journal.test.\(UUID().uuidString)")), c = Clip(b)
        defer { b.releaseGlobally() }
        c.copy("mine")
        #expect(b.string(forType: .string) == "mine" && b.types?.contains(Clip.concealed) == true)
        c.clear(); #expect(b.string(forType: .string) == nil)
        c.copy("mine")
        b.clearContents(); b.setString("from another program", forType: .string)
        c.clear(); #expect(b.string(forType: .string) == "from another program")
    }
}
