import AppKit
import JournalCore
import Observation

enum Section: String, CaseIterable, Sendable {
    case journal, calendar, memories, charts, trash, settings
    var title: String { switch self { case .journal: "Journal"; case .calendar: "Calendar"; case .memories: "On This Day"; case .charts: "Looking Back"; case .trash: "Trash"; case .settings: "Settings" } }
}
/// Tells work on other threads that nobody wants it any more.
final class Flag: @unchecked Sendable {
    private let turn = NSLock()
    private var on = false
    var isOn: Bool { turn.withLock { on } }
    func set() { turn.withLock { on = true } }
}
/// What the model needs from outside. The tests give their own.
struct World: Sendable {
    var now: @Sendable () -> Date = { Date() }
    var zone: @Sendable () -> TimeZone = { .current }
    var rounds: UInt32 = 2_000_000
    /// The program that opens pictures.
    var reader = PictureHelper.program()
}
/// The folded words of the entries for searching. Only in the memory, and used by one search at a time or more.
final class Hays: @unchecked Sendable {
    private let turn = NSLock()
    private var all: [ID: (Int, [UInt8])] = [:]
    func get(_ e: Entry, _ version: Int, _ s: Shelf) -> [UInt8] {
        if let h = turn.withLock({ all[e.id] }), h.0 == version { return h.1 }
        let h = Search.hay(e, s)
        turn.withLock { all[e.id] = (version, h) }
        return h
    }
    func forget() { turn.withLock { all = [:] } }
}

@MainActor @Observable final class JournalModel {
    enum Phase: Equatable { case fresh, locked(hasRecovery: Bool), open, trouble(Trouble) }
    struct Toast: Identifiable { let id = UUID(); let text: String }
    struct Message: Identifiable { let id = UUID(); let text: String }
    enum Scope: Hashable { case entry(ID), shown, everything }
    enum Why: Equatable { case key, change }
    enum Question: Identifiable {
        case export(Scope), savePhoto(Photo, whole: Bool), forever([ID]), password(Why), recovery(RecoveryKey), restore(URL), older(Secret), startAnew, imported(Import.Result), earlier(ID, [Diary.Earlier])
        var id: String {
            switch self { case .export: "export"; case .savePhoto: "photo"; case .forever: "forever"; case .password(let w): "p\(w)"; case .recovery: "key"; case .restore: "back"; case .older: "older"; case .startAnew: "anew"; case .imported: "import"; case .earlier: "earlier" }
        }
    }

    let diary: Diary
    @ObservationIgnored let world: World
    private(set) var phase = Phase.fresh
    private(set) var shelf = Shelf()
    /// Everything, newest first, the trash too.
    private(set) var entries: [Entry] = []
    /// Counts up with each change of `entries`.
    private(set) var version = 0
    /// The entry on the page, with every letter typed. It gets into `entries` when it is saved or left.
    private(set) var current: Entry?
    /// Counts up when the page has to show other words than were typed into it.
    private(set) var pages = 0
    private(set) var today: Day
    /// The diary was opened with the recovery key: a new password comes first.
    private(set) var needsPassword = false
    /// Right after making a diary.
    private(set) var offersKey = false
    private(set) var hasRecovery = false

    var section = Section.journal { didSet { if section != oldValue { viewing = nil; take(); if section != .journal { drop() } else if current == nil { show(nil) } } } }
    var journal: ID? { didSet { if journal != oldValue { sift() } } }
    var tag: String? { didSet { if tag != oldValue { sift() } } }
    var onlyFavourites = false { didSet { if onlyFavourites != oldValue { sift() } } }
    var query = "" { didSet { if query != oldValue { sift() } } }
    /// What the list shows.
    private(set) var shown: [Entry] = []
    private(set) var tags: [String] = []
    /// The photo that is shown large.
    var viewing: ID?
    var wantsSearch = 0
    var wantsPage = 0
    /// Typed as a tag, but not yet one.
    @ObservationIgnored var halfTag = ""
    @ObservationIgnored weak var pageView: PageView?
    /// Another question than the one of the day.
    var asked = 0
    /// The month in the calendar and the chosen day.
    var month: Day
    var day: Day

    var question: Question?
    var messages: [Message] = []
    private(set) var toast: Toast?
    private(set) var saveProblem: String?
    /// Something slow that the user waits for.
    private(set) var busy: String?
    private(set) var openProblem: String?
    /// A safe copy, an import or an export that runs, 0 to 1.
    private(set) var progress: Double?
    private(set) var progressText = ""
    /// Photos on their way into an entry.
    private(set) var arriving = 0
    var isLight = false
    /// Counts up whenever something locks, so that half-typed secrets go too.
    private(set) var locks = 0

    @ObservationIgnored private var session = Flag()
    @ObservationIgnored private var work = Flag()
    /// A number for each state of an entry, and the entries whose state is not on the disk yet.
    @ObservationIgnored private var states: [ID: Int] = [:]
    @ObservationIgnored private(set) var pending = Set<ID>()
    @ObservationIgnored private var counter = 0
    @ObservationIgnored private var isShelfPending = false
    @ObservationIgnored private var isTyped = false
    @ObservationIgnored private var firstChange: ContinuousClock.Instant?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private let line = DispatchQueue(label: "org.novrin.journal.saving", qos: .userInitiated)
    /// Entries that could not be saved before locking, encrypted.
    @ObservationIgnored private(set) var unsaved: [ID: Data] = [:]
    @ObservationIgnored private let hays = Hays()
    @ObservationIgnored private var search = Flag()
    @ObservationIgnored private var lastKey = ContinuousClock.now
    @ObservationIgnored private var lastTry = ContinuousClock.now
    @ObservationIgnored private var lastPage: (id: ID, time: ContinuousClock.Instant)?
    /// Without the lock of the folder, two apps could write into each other's diary.
    @ObservationIgnored private var blocked: Trouble?
    /// Exports that are being written. Quitting waits for them, so that no half one stays behind.
    @ObservationIgnored let leaving = DispatchGroup()
    @ObservationIgnored private var seen: (Int, Double?) = (0, nil)
    @ObservationIgnored let album: Album
    @ObservationIgnored let pictures: Pictures
    /// Closes panels of macOS that would stay over a locked diary, and forgets what could be undone.
    @ObservationIgnored var onLock: () -> Void = {}
    /// The page is about to show something else: what is being composed is handed over, and nothing can be undone any more.
    @ObservationIgnored var onTurn: () -> Void = {}

    init(diary d: Diary, world w: World) {
        let t = Day(w.now(), in: w.zone())
        (diary, world, today, month, day) = (d, w, t, t.firstOfMonth, t)
        pictures = Pictures(program: w.reader)
        album = Album(d, Pictures(program: w.reader))
        look()
    }
    var isOpen: Bool { phase == .open }
    var settings: Shelf.Settings { shelf.settings }
    var time: Int { Int(world.now().timeIntervalSince1970) }

    private func look() {
        if let b = blocked { phase = .trouble(b); return }
        switch diary.look() {
        case .fresh: phase = .fresh
        case .locked(let r): phase = .locked(hasRecovery: r)
        case .trouble(let t): phase = .trouble(t)
        }
    }
    func refuse(_ why: Trouble) { blocked = why; look() }
    func lookAgain() {
        if blocked != nil, (try? diary.claim()) == true { blocked = nil }
        if !isOpen, busy == nil { look() }
    }

    // MARK: Opening and locking

    /// Something slow with keys, on another thread. Nil when it failed or the diary was locked meanwhile.
    /// `inLine`: in turn with saving.
    private func slowly<T: Sendable>(_ what: String, inLine: Bool = false, _ body: @escaping @Sendable (Diary) throws -> T) async -> Result<T, any Error>? {
        guard busy == nil else { return nil }
        if let b = blocked { return .failure(b) }
        let mine = session, d = diary
        (busy, openProblem) = (what, nil)
        let r: Result<T, any Error>
        if inLine { r = await withCheckedContinuation { go in line.async { go.resume(returning: Result { try body(d) }) } } } else {
            do { r = .success(try await apart { try body(d) }) } catch { r = .failure(error) }
        }
        busy = nil
        return mine.isOn ? nil : r
    }
    func create(_ password: String, replacing: Bool = false) async {
        guard Password.problem(password) == nil, keepsUnsaved() else { return }
        take(await slowly("Making your journal…") { try $0.create(password: password, replacing: replacing) }) { self.offersKey = true }
    }
    func open(_ s: Secret, evenOlder: Bool = false) async {
        let r = await slowly("Opening…") { try $0.open(s, evenOlder: evenOlder) }
        if case .failure(let e) = r, e as? Trouble == .onlyOlder { question = .older(s); return }
        if case .recovery = s { take(r) { self.needsPassword = true } } else { take(r) }
    }
    private func take(_ r: Result<Diary.Opened, any Error>?, then: () -> Void = {}) {
        switch r {
        case nil: if !isOpen { diary.lock(); look() }
        case .failure(let e):
            look()
            openProblem = switch e as? Trouble { case .wrong: "That is not right. Look at capital letters and the keyboard's language."; case .stopped: nil; default: e.localizedDescription }
        case .success(let o):
            (shelf, states, pending, isShelfPending, isTyped, firstChange) = (o.shelf, [:], [], false, false, nil)
            hays.forget()
            entries = o.entries.sorted { $0.order < $1.order }
            (phase, needsPassword, offersKey, question, saveProblem, hasRecovery) = (.open, false, false, nil, nil, diary.hasRecovery)
            (journal, tag, onlyFavourites, query, current) = (nil, nil, false, "", nil)
            messages += o.notes.map { Message(text: $0.text) }
            lastKey = .now
            clockChanged()
            (month, day) = (today.firstOfMonth, today)
            bringBackUnsaved()
            changed()
            then()
            section = .journal
            // Shortly after locking, the same entry again; otherwise an empty page
            if let l = lastPage, l.time.duration(to: .now) < .seconds(3600), let e = entry(l.id), e.deleted == nil { show(l.id) } else { show(nil) }
            lastPage = nil
            cleanUp()
        }
    }
    private func bringBackUnsaved() {
        for (id, d) in unsaved {
            if let e = diary.unsealed(d) { put(e); continue }
            let isKept = (try? diary.setAside(sealed: d)) != nil
            messages.append(Message(text: "An entry could not be saved before the journal locked, and the journal is not the same any more. " + (isKept ? "The entry is kept, encrypted, in the journal's folder." : "The entry is lost.")))
            _ = id
        }
        unsaved = [:]
        if !pending.isEmpty { soon() }
    }
    func lock() {
        locks += 1
        if !isOpen {
            // It may hold a password that was typed
            question = nil
            // What is just opening closes by itself when it is ready. Waiting for it here would stop the window
            if busy != nil { session.set(); session = Flag(); onLock() }
            return
        }
        let what = busy
        var lost = 0
        if isOpen {
            // The page hands over what is still being composed
            leave()
            if let c = current, isTyped || entry(c.id) != nil { lastPage = (c.id, .now) }
            // Waits for a password that is just being written
            if !saveNow() {
                for id in pending { if let e = entry(id), let d = try? diary.sealed(e) { unsaved[id] = d } else { lost += 1 } }
            }
        }
        session.set(); work.set(); search.set()
        (session, work, search) = (Flag(), Flag(), Flag())
        waiting?.cancel()
        messages = []
        func say(_ s: String) { messages.append(Message(text: s)) }
        if arriving > 0 { say("The journal locked while photos were being put in. Look whether all of them are there.") }
        if progress != nil { say("The journal locked before this was finished: \(progressText)") }
        if case .recovery(let c) = question, isOpen {
            // Only what the diary itself says counts. It is slow, and only needed when the key was being written
            let works = what != nil && (try? diary.check(.recovery(c))) == true
            say(works ? "The new recovery key works. Keep it. An earlier one does not work any more." : "The journal locked before the new recovery key was finished. That key does not work. Throw the paper away. An earlier key still works.")
        }
        if what == Self.changing { say("The journal locked while the password was being changed. Try the new password first, then the old one.") }
        if lost > 0 { say(lost == 1 ? "One entry could not be saved, and could not be kept either. Its last changes are lost." : "\(lost) entries could not be saved, and could not be kept either. Their last changes are lost.") }
        if isShelfPending { say("Your last change of the settings could not be saved.") }
        onLock()
        diary.lock()
        album.forget()
        pictures.stop()
        hays.forget()
        (shelf, entries, shown, tags, current, viewing, question, toast) = (Shelf(), [], [], [], nil, nil, nil, nil)
        (states, pending, isShelfPending, isTyped, firstChange) = ([:], [], false, false, nil)
        (needsPassword, offersKey, hasRecovery, arriving, progress, openProblem) = (false, false, false, 0, nil, nil)
        phase = .locked(hasRecovery: false)
        (journal, tag, onlyFavourites, query) = (nil, nil, false, "")
        pages += 1
        version += 1
        saveProblem = unsaved.isEmpty ? nil : Self.kept
        look()
    }
    private static let kept = "What you wrote last is not saved yet. It is kept, encrypted, until you open the journal again. Do not quit before."
    func used() { lastKey = .now }
    /// Every few seconds.
    func tick(_ now: ContinuousClock.Instant = .now) {
        // Long work holds locking off, but only while it goes on: a server may never answer
        if arriving != seen.0 || progress != seen.1 { seen = (arriving, progress); lastKey = now }
        if !isOpen, !unsaved.isEmpty, busy == nil, lastTry.duration(to: now) >= .seconds(10) { lastTry = now; saveUnsaved() }
        if isOpen, lastKey.duration(to: now) >= .seconds(settings.lockAfter * 60) { lock() }
    }
    func clockChanged() { today = Day(world.now(), in: world.zone()) }
    #if DEBUG
    func pretend(arriving n: Int) { arriving = n }
    /// In the memory only.
    func pretend(entries e: [Entry]) { entries = (entries + e).sorted { $0.order < $1.order }; version += 1; changed() }
    #endif

    // MARK: Entries

    func entry(_ id: ID?) -> Entry? { id.flatMap { i in place(i).map { entries[$0] } } }
    @ObservationIgnored private var places: (version: Int, all: [ID: Int]) = (-1, [:])
    private func place(_ id: ID) -> Int? {
        if places.version != version { places = (version, Dictionary(entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })) }
        return places.all[id].flatMap { $0 < entries.count && entries[$0].id == id ? $0 : nil }
    }
    /// Into the store, at its place, to be saved.
    private func put(_ e: Entry) {
        counter += 1
        states[e.id] = counter
        pending.insert(e.id)
        if let n = place(e.id) {
            if entries[n].order == e.order { entries[n] = e; version += 1; places.version = version; return }
            entries.remove(at: n)
        }
        let o = e.order
        var a = 0, b = entries.count
        while a < b { let m = (a + b) / 2; if entries[m].order < o { a = m + 1 } else { b = m } }
        entries.insert(e, at: a)
        version += 1
    }
    /// After changes of the store: the list and the tags.
    private func changed() {
        tags = Array(Set(entries.lazy.filter { $0.deleted == nil }.flatMap(\.tags))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if let t = tag, !tags.contains(t) { tag = nil }
        sift()
    }
    /// Filters at once; words are looked for on another thread.
    private func sift() {
        search.set()
        search = Flag()
        guard isOpen else { return }
        let few = entries.filter { $0.deleted == nil && (journal == nil || $0.journal == journal) && (tag == nil || $0.tags.contains(tag!)) && (!onlyFavourites || $0.isFavourite) }
        let q = Search.Question(query)
        guard !q.isEmpty else { shown = few; return }
        let mine = search, h = hays, s = shelf, all = few.map { ($0, states[$0.id] ?? 0) }
        Task {
            let found = try? await apart { try all.filter { if mine.isOn { throw Trouble.stopped }; return q.fits(h.get($0.0, $0.1, s)) }.map(\.0) }
            if !mine.isOn, let found { shown = found }
        }
    }
    /// The page is about to show something else, or to close.
    private func leave() {
        onTurn()
        if !halfTag.isEmpty { let t = halfTag; halfTag = ""; for x in t.split(separator: ",") { write { $0.add(tag: String(x)) } } }
    }
    /// The state on the page goes into the store.
    private func take() {
        guard isTyped, let c = current else { return }
        isTyped = false
        put(c)
        changed()
    }
    /// The page is left. An empty new entry is gone with it.
    private func drop() { leave(); take(); current = nil; pages += 1 }

    /// Another entry, or an empty page for a new one.
    func show(_ id: ID?, day d: Day? = nil, takesKeys: Bool = true) {
        guard isOpen else { return }
        if let id, current?.id == id { return }
        leave()
        take()
        viewing = nil
        if let id { current = entry(id) } else {
            let p = Import.wall(world.now(), world.zone())
            let j = journal ?? current?.journal ?? entries.first { $0.deleted == nil && shelf.journals.map(\.id).contains($0.journal) }?.journal ?? shelf.journals[0].id
            current = Entry(journal: j, day: d ?? p.0, minute: p.1, now: time)
            asked = 0
        }
        pages += 1
        if takesKeys { wantsPage += 1 }
        if firstChange != nil { soon() }
    }
    func new(day d: Day? = nil) { section = .journal; if let c = current, entry(c.id) == nil, c.isEmpty, d == nil || c.day == d { wantsPage += 1 } else { show(nil, day: d) } }
    /// From another page.
    func go(to id: ID) {
        section = .journal
        // The list has to show it
        if let e = entry(id) { if let j = journal, e.journal != j { journal = nil }; if let t = tag, !e.tags.contains(t) { tag = nil }; if !e.isFavourite { onlyFavourites = false }; query = "" }
        show(id)
    }
    var isNew: Bool { current.map { entry($0.id) == nil } ?? false }

    /// Changes the entry on the page.
    func write(_ body: (inout Entry) -> Void) {
        guard isOpen, let old = current else { return }
        var e = old
        body(&e)
        guard e != old else { return }
        // An empty new page is not an entry yet
        let isThere = entry(e.id) != nil
        if !isThere, !isTyped, e.isEmpty { current = e; return }
        if !isThere, entries.count >= Limits.entries { say("The journal is full. It holds up to \(Limits.entries) entries."); return }
        e.changed = time
        current = e
        isTyped = true
        soon()
    }
    /// From a field: it may be one keystroke behind the model and still belong to the entry before.
    func write(_ id: ID, _ body: (inout Entry) -> Void) { if current?.id == id { write(body) } else { change(id, body) } }
    /// Changes one that need not be on the page.
    func change(_ id: ID, _ body: (inout Entry) -> Void) {
        if current?.id == id { write(body); take(); return }
        guard isOpen, var e = entry(id) else { return }
        let old = e
        body(&e)
        guard e != old else { return }
        e.changed = time
        put(e)
        changed()
        soon()
    }
    func edit(_ body: (inout Shelf) -> Void) {
        guard isOpen else { return }
        var s = shelf
        body(&s)
        guard s != shelf else { return }
        if s.things != shelf.things { hays.forget() }
        shelf = s
        isShelfPending = true
        soon()
    }
    func name(of journal: ID) -> String { shelf.journals.first { $0.id == journal }?.name ?? "Journal" }

    // MARK: Saving

    /// One second after the last change, and at the latest five seconds after the first.
    private func soon() {
        let now = ContinuousClock.now, first = firstChange ?? now
        firstChange = first
        waiting?.cancel()
        let wait = min(.seconds(1), max(.zero, now.duration(to: first + .seconds(5))))
        waiting = Task { try? await Task.sleep(for: wait); if !Task.isCancelled { _ = await save() } }
    }
    var isSaved: Bool { !isTyped && pending.isEmpty && !isShelfPending }
    /// True when everything up to now is on the disk.
    @discardableResult func save() async -> Bool {
        guard isOpen else { return false }
        take()
        firstChange = nil
        let mine = session, d = diary
        // One that fails must not hold back the other
        var bad: (any Error)?
        while !pending.isEmpty || isShelfPending && bad == nil {
            // The shelf first: an entry may be in a journal that only the new one names
            if isShelfPending, bad == nil {
                let s = shelf
                let r: Result<Void, any Error> = await withCheckedContinuation { go in line.async { go.resume(returning: Result { try d.save(s) }) } }
                if mine.isOn { return false }
                if case .failure(let e) = r { bad = e; continue }
                // Only now: whoever locks or quits meanwhile must see that it is not on the disk yet
                if shelf == s { isShelfPending = false }
                continue
            }
            let all = pending.compactMap { id in entry(id).map { ($0, states[id] ?? 0) } }
            if all.isEmpty { pending = []; break }
            let r: [(ID, Int, Result<[Diary.Note], any Error>)] = await withCheckedContinuation { go in line.async { go.resume(returning: all.map { e, n in (e.id, n, Result { try d.save(e) }) }) } }
            if mine.isOn { return false }
            if let e = done(r) { return failed(e) }
        }
        if let bad { return failed(bad) }
        saveProblem = nil
        return true
    }
    /// The same on this thread, for locking and quitting.
    @discardableResult func saveNow() -> Bool {
        guard isOpen else { return saveUnsaved() }
        leave()
        take()
        // A saving that is on its way comes first
        line.sync {}
        if isShelfPending || !pending.isEmpty {
            if isShelfPending { do { try diary.save(shelf); isShelfPending = false } catch { _ = failed(error) } }
            let r = pending.compactMap { id in entry(id).map { e in (id, states[id] ?? 0, Result { try diary.save(e) }) } }
            if let e = done(r) { return failed(e) }
            pending = []
            guard !isShelfPending else { return false }
        }
        (saveProblem, firstChange) = (nil, nil)
        return true
    }
    private func done(_ all: [(ID, Int, Result<[Diary.Note], any Error>)]) -> (any Error)? {
        var bad: (any Error)?
        for (id, n, r) in all {
            switch r {
            case .success(let notes):
                if states[id] ?? 0 == n { pending.remove(id) }
                for t in notes.map(\.text) where !messages.contains(where: { $0.text == t }) { messages.append(Message(text: t)) }
            case .failure(let e): bad = e
            }
        }
        return bad
    }
    private func failed(_ e: any Error) -> Bool {
        saveProblem = "What you wrote last is not saved yet. It stays here, and the app tries again. \(e.localizedDescription)"
        waiting?.cancel()
        waiting = Task { try? await Task.sleep(for: .seconds(5)); if !Task.isCancelled { await save() } }
        return false
    }
    /// What was kept when the diary locked. True when there is none any more.
    @discardableResult private func saveUnsaved() -> Bool {
        guard !unsaved.isEmpty else { return true }
        for (id, d) in unsaved where (try? diary.save(sealed: d)) != nil { unsaved[id] = nil }
        guard unsaved.isEmpty else { return false }
        saveProblem = nil
        look()
        return true
    }
    /// Before another diary takes the place of this one.
    private func keepsUnsaved() -> Bool {
        if isOpen || saveUnsaved() { return true }
        openProblem = "What you wrote last is not saved yet, and would be lost. Open the journal first, or quit without it."
        return false
    }
    func say(_ s: String) {
        let t = Toast(text: s)
        toast = t
        Task { try? await Task.sleep(for: .seconds(4)); if toast?.id == t.id { toast = nil } }
    }

    // MARK: Trash

    var trash: [Entry] { entries.filter { $0.deleted != nil }.sorted { ($0.deleted!, $0.id) > ($1.deleted!, $1.id) } }
    func daysLeft(_ e: Entry) -> Int { max(0, Limits.trashDays - (time - (e.deleted ?? time)) / 86_400) }
    func delete(_ id: ID) {
        guard entry(id) != nil || current?.id == id else { return }
        // What was typed a moment ago goes to the trash too, and is not just gone
        if current?.id == id { leave(); take() }
        if entry(id) == nil { current = nil; isTyped = false; show(nil); return }
        let now = time
        change(id) { $0.deleted = now }
        if current?.id == id { current = nil; if section == .journal { show(nil) } }
        say("Moved to the trash. It stays there for \(Limits.trashDays) days.")
    }
    func bringBack(_ id: ID) { change(id) { $0.deleted = nil }; say("Brought back") }
    func deleteForever(_ ids: [ID]) async {
        let all = ids.compactMap(entry).filter { $0.deleted != nil }
        guard isOpen, !all.isEmpty else { return }
        let gone = Set(all.map(\.id)), kept = Set(entries.lazy.filter { !gone.contains($0.id) }.flatMap(\.files)), photos = all.flatMap(\.files).filter { !kept.contains($0) }
        entries.removeAll { gone.contains($0.id) }
        pending.subtract(gone)
        version += 1
        changed()
        let mine = session, d = diary
        let r: Result<Void, any Error> = await withCheckedContinuation { go in line.async { go.resume(returning: Result { try d.deleteForever(Array(gone), photos: photos) }) } }
        guard !mine.isOn, case .failure(let e) = r else { return }
        messages.append(Message(text: "Not everything could be deleted. It is still in the trash. \(e.localizedDescription)"))
        for e in all { put(e) }
        changed()
        soon()
    }
    /// After opening: what lay in the trash for 30 days goes.
    private func cleanUp() {
        // After a long time away the trash waits for a day. The clock of the Mac may be wrong, and this cannot be undone
        let now = time, last = shelf.opened ?? now, limit = now - Limits.trashDays * 86_400
        // It has waited, but not yet for a day
        if shelf.waits == true, (0..<86_400).contains(now - last) { return }
        let hasOld = entries.contains { ($0.deleted ?? .max) < limit || $0.removed.contains { $0.time < limit } }
        let wait = shelf.waits != true && now - last > 25 * 86_400 && hasOld
        if shelf.opened == nil || wait || shelf.waits != nil || abs(now - last) > 86_400 { edit { $0.opened = now; $0.waits = wait ? true : nil } }
        if wait { messages.append(Message(text: "By this Mac's clock you were away for a long time. What lies in the trash for more than \(Limits.trashDays) days goes for ever tomorrow. If the date \(Self.long(today)) is wrong, set the clock right first.")); return }
        let old = entries.filter { ($0.deleted ?? .max) < limit }.map(\.id)
        let photos = entries.filter { e in !old.contains(e.id) && e.removed.contains { $0.time < limit } }
        guard !old.isEmpty || !photos.isEmpty else { return }
        Task {
            await deleteForever(old)
            var files: [ID] = []
            for p in photos {
                guard var e = entry(p.id) else { continue }
                files += e.removed.filter { $0.time < limit }.map(\.photo.id)
                e.removed.removeAll { $0.time < limit }
                if current?.id == e.id { write { $0.removed.removeAll { $0.time < limit } }; take() } else { put(e) }
            }
            // The files only when no entry on the disk names them any more
            if await save() { diary.removePhotos(files) }
        }
    }

    // MARK: Earlier states

    func showEarlier(_ id: ID) async {
        guard await save() else { return }
        let r = await slowly("Looking…") { try $0.earlier(id) }
        if case .success(let all) = r { if all.isEmpty { say("There is no earlier state yet. One is kept every half hour of writing.") } else { question = .earlier(id, all) } }
    }
    func use(_ old: Entry) {
        // First, or letters still being composed would come over the older words
        leave()
        guard let now = current?.id == old.id ? current : entry(old.id) else { return }
        diary.keepNext(old.id)
        var e = old
        e.photos.removeAll { !diary.hasPhoto($0.id) }
        // No photo of today gets lost
        let has = Set(e.photos.map(\.id)), t = time
        e.removed = now.removed.filter { !has.contains($0.photo.id) } + now.photos.filter { !has.contains($0.id) }.map { RemovedPhoto(photo: $0, time: t) }
        e.deleted = now.deleted
        change(old.id) { $0 = e }
        pages += 1
        say("The earlier state is back. The one before is kept too.")
    }

    // MARK: Photos

    enum Incoming: Sendable { case file(URL), bytes(Data) }
    func add(_ all: [Incoming]) async {
        guard isOpen, let page = current, !all.isEmpty else { return }
        let id = page.id, mine = session, d = diary, p = pictures, keeps = settings.keepsOriginals
        arriving += all.count
        var done = 0, wasThere = entry(id) != nil
        for one in all {
            let has = (current?.id == id ? current : entry(id))?.photos.count ?? 0
            let name: String = if case .file(let u) = one { "“\(u.lastPathComponent)”" } else { "The picture" }
            do {
                guard has < Limits.photos else { throw Trouble.tooLarge("An entry can have up to \(Limits.photos) photos.") }
                let photo = try await apart {
                    let raw: Data
                    switch one {
                    case .bytes(let b): raw = b
                    case .file(let u):
                        let ours = u.startAccessingSecurityScopedResource()
                        defer { if ours { u.stopAccessingSecurityScopedResource() } }
                        raw = try Import.photo(u, mustBe: nil)
                    }
                    if mine.isOn { throw Trouble.stopped }
                    let r = try p.clean(raw)
                    if mine.isOn { throw Trouble.stopped }
                    return Photo(id: try d.putPhoto(preview: r.preview, photo: r.photo, original: keeps ? raw : nil), width: r.width, height: r.height, hasOriginal: keeps)
                }
                if mine.isOn { return }
                if current?.id == id { write { $0.photos.append(photo) } } else if entry(id) != nil { change(id) { $0.photos.append(photo) } } else if !wasThere {
                    // It was a new page that somebody left: the first photo makes it an entry, the others find it
                    var e = Entry(journal: shelf.journals.contains { $0.id == page.journal } ? page.journal : shelf.journals[0].id, day: page.day, minute: page.minute, now: time)
                    e.id = id
                    e.photos = [photo]
                    put(e); changed(); soon()
                }
                if entry(id) != nil { wasThere = true }
                done += 1
            } catch {
                if mine.isOn { return }
                messages.append(Message(text: "\(name) was not put in. \(error.localizedDescription)"))
            }
            arriving -= 1
        }
        guard done > 0 else { return }
        if await save(), !mine.isOn { say(done == 1 ? "The photo is in. Its original still lies unprotected where it was." : "\(done) photos are in. Their originals still lie unprotected where they were.") }
    }
    func takeOut(_ photo: ID) { let t = time; viewing = nil; write { $0.take(out: photo, now: t) }; say("Taken out. You can put it back for \(Limits.trashDays) days.") }

    // MARK: Password, key, safe copy

    /// Nil when it is right.
    func problem(with password: String) async -> String? {
        guard let r = await slowly("Checking…", { try $0.check(.password(password)) }) else { return "The journal is locked." }
        switch r { case .success(true): return nil; case .success(false): return "That is not your password."; case .failure(let e): return e.localizedDescription }
    }
    private static let changing = "Changing the password…"
    private func settled(_ what: String, _ body: @escaping @Sendable (Diary) throws -> [Diary.Note]) async -> Bool {
        guard await save() else { return false }
        switch await slowly(what, inLine: true, body) {
        case nil: return false
        case .failure(let e): messages.append(Message(text: "That did not work. \(e.localizedDescription)")); return false
        case .success(let notes): messages += notes.map { Message(text: $0.text) }; return true
        }
    }
    @discardableResult func change(password: String) async -> Bool {
        guard Password.problem(password) == nil, await settled(Self.changing, { try $0.change(password: password) }) else { return false }
        needsPassword = false
        say("Your password is changed.")
        return true
    }
    /// Shows a new key. It counts only when the user has it on paper; until then an earlier one stays good.
    func makeKey() { question = .recovery(RecoveryKey()) }
    func laterKey() { offersKey = false; wantsPage += 1 }
    func finishKey() async {
        guard case .recovery(let c)? = question else { return }
        if await settled("Making the recovery key…", { try $0.set(recovery: c) }) { (question, offersKey, hasRecovery) = (nil, false, true); say("The recovery key works now"); wantsPage += 1 }
    }
    /// Something long with a bar. It ends when the diary locks or the user stops it.
    private func working<T: Sendable>(_ what: String, _ bad: String, _ body: @escaping @Sendable (Diary, @Sendable @escaping () -> Bool, @Sendable @escaping (Double) -> Void) throws -> T) async -> T? {
        guard progress == nil else { return nil }
        let d = diary, mine = session, w = Flag()
        work = w
        (progress, progressText) = (0, what)
        let stop: @Sendable () -> Bool = { mine.isOn || w.isOn }
        let tell: @Sendable (Double) -> Void = { p in Task { @MainActor in if !stop(), self.progress != nil { self.progress = min(1, max(0, p)) } } }
        do {
            let r = try await apart { try body(d, stop, tell) }
            if mine.isOn { return nil }
            progress = nil
            return r
        } catch {
            if mine.isOn { return nil }
            progress = nil
            if error as? Trouble != .stopped { messages.append(Message(text: "\(bad) \(error.localizedDescription)")) }
            return nil
        }
    }
    func stopWork() { work.set() }
    func writeCopy(to u: URL) async {
        guard await save() else { return }
        guard let r = await working("Making a safe copy", "The safe copy was not made.", { d, stop, tell in try d.writeCopy(to: u, stop: stop, progress: tell) }) else { return }
        let t = time
        edit { $0.settings.lastCopy = t }
        if r.left > 0 { messages.append(Message(text: "The safe copy is made, but \(r.left == 1 ? "one damaged or missing entry or photo is" : "\(r.left) damaged or missing entries and photos are") not in it.")) } else { say("Safe copy made and checked: \(r.entries) entries, \(r.photos) photos") }
    }
    /// What was there is set aside whole.
    func restore(from u: URL, _ s: Secret) async {
        if isOpen { leave(); guard await save() else { return }; lock() }
        guard keepsUnsaved() else { return }
        let mine = session, r = await slowly("Bringing the journal back…") { try $0.restore(from: u, s, stop: { mine.isOn }) }
        lastPage = nil
        if case .recovery = s { take(r) { self.needsPassword = true } } else { take(r) }
        if case .success = r { say("The journal is back") }
    }

    // MARK: Out and in

    func scope(_ s: Scope) -> [Entry] {
        take()
        switch s { case .entry(let i): return entry(i).map { [$0] } ?? []; case .shown: return shown; case .everything: return entries.filter { $0.deleted == nil } }
    }
    /// A copy that is no longer protected. The user has agreed to that.
    func export(_ s: Scope, _ form: Export.Form, to u: URL) async {
        let job = Export.Job(entries: scope(s), shelf: shelf, form: form, words: { JournalModel.long($0) }), p = pictures, g = leaving
        guard !job.entries.isEmpty, progress == nil else { return }
        g.enter()
        let r = await working("Exporting", "The export was not made.") { d, stop, tell in
            defer { g.leave() }
            let (at, missing) = try Export.write(job, to: u, photo: { try d.readPhoto($0, .photo) }, pictures: p, stop: stop, progress: tell)
            return (at.lastPathComponent, missing)
        }
        guard let r else { return }
        if r.1 > 0 { messages.append(Message(text: "“\(r.0)” is written, but \(r.1 == 1 ? "one photo" : "\(r.1) photos") could not be read and \(r.1 == 1 ? "is" : "are") not in it.")) } else { say("“\(r.0)” is written. That copy is not protected.") }
    }
    func savePhoto(_ p: Photo, whole: Bool, to u: URL) async {
        let d = diary, g = leaving, mine = session
        g.enter()
        do {
            try await apart { defer { g.leave() }; let b = try d.readPhoto(p.id, whole ? .original : .photo); if mine.isOn { throw Trouble.stopped }; try Disk().write(b, to: u, isPlain: true) }
            if !mine.isOn { say("Saved. That copy is not protected.") }
        } catch { if !mine.isOn { messages.append(Message(text: "The photo was not saved. \(error.localizedDescription)")) } }
    }
    func readImport(_ urls: [URL]) async {
        let j = shelf.journals[0].id, z = world.zone(), t = time
        guard let r = await working("Reading", "Nothing came in.", { _, stop, _ in
            let ours = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { ours.forEach { $0.stopAccessingSecurityScopedResource() } }
            return try Import.read(urls, journal: j, zone: z, now: t, stop: stop)
        }) else { return }
        question = .imported(r)
    }
    /// Into a journal of its own. Nothing that is there changes.
    func bringIn(_ r: Import.Result) async {
        guard await save(), !r.found.isEmpty else { return }
        guard entries.count + r.found.count <= Limits.entries else { messages.append(Message(text: "That is too much. The journal holds up to \(Limits.entries) entries.")); return }
        let j = Shelf.Journal((r.isDayOne ? "Day One " : "Imported ") + today.text, colour: shelf.journals.count % JournalColour.all.count), p = pictures, keeps = settings.keepsOriginals
        edit { $0.journals.append(j) }
        guard await save() else { return }
        // What was saved counts, also when it is stopped in the middle
        let box = Box(), all = r.found, things = shelf.things, mine = session
        _ = await working("Bringing entries in", "Not everything came in.") { d, stop, tell in
            for (n, f) in all.enumerated() {
                if stop() { throw Trouble.stopped }
                try autoreleasepool {
                    var e = f.entry
                    e.journal = j.id
                    var rest: [(String, String)] = []
                    // “Sleep: 7.5 hours” of an own export finds its place again
                    for (k, v) in f.rest { if let t = things.first(where: { $0.name == k }), e.things[t.id] == nil, v.count <= 200 { e.things[t.id] = !t.unit.isEmpty && v.hasSuffix(" " + t.unit) ? String(v.dropLast(t.unit.count + 1)) : v } else { rest.append((k, v)) } }
                    Import.append(rest, to: &e)
                    for (k, u) in f.photos.enumerated() {
                        do {
                            let raw = try Import.photo(u, mustBe: k < f.mustBe.count ? f.mustBe[k] : nil), c = try p.clean(raw)
                            var photo = Photo(id: try d.putPhoto(preview: c.preview, photo: c.photo, original: keeps ? raw : nil), width: c.width, height: c.height, hasOriginal: keeps)
                            if k < f.captions.count { photo.caption = f.captions[k] }
                            e.photos.append(photo)
                        } catch Trouble.notOpen { throw Trouble.stopped } catch { box.missing += 1 }
                    }
                    if stop() { throw Trouble.stopped }
                    try d.save(e)
                    box.done.append(e)
                }
                if n % 10 == 0 { tell(Double(n) / Double(all.count)) }
            }
        }
        // Locked meanwhile: they are on the disk, and read when it is opened again
        guard isOpen, !mine.isOn else { return }
        let isThere = shelf.journals.contains { $0.id == j.id }, name = name(of: j.id)
        entries = (entries + box.done).sorted { $0.order < $1.order }
        version += 1
        changed()
        var text = box.done.count == all.count ? "\(all.count == 1 ? "One entry is" : "\(all.count) entries are") in, in the journal “\(name)”." : "\(box.done.count) of \(all.count) entries are in, in the journal “\(name)”."
        if box.missing > 0 { text += box.missing == 1 ? " One photo could not be found or read." : " \(box.missing) photos could not be found or read." }
        messages.append(Message(text: text + " The files still lie unprotected where they were."))
        journal = isThere ? j.id : nil
    }
    /// Filled by one thread, and read when that is done.
    private final class Box: @unchecked Sendable { var done: [Entry] = [], missing = 0 }

    nonisolated static func long(_ d: Day) -> String { say(d, "EEEEdMMMMyyyy") }
    nonisolated static func say(_ d: Day, _ form: String) -> String {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")!
        f.setLocalizedDateFormatFromTemplate(form)
        return f.string(from: d.noon(in: f.timeZone))
    }
}
