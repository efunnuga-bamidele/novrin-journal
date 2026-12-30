import CryptoKit
import Foundation

/// The diary on the disk. Every method may be called from any thread; the slow ones say so.
/// The order of writing is in docs/design.md, section 4.
public final class Diary: @unchecked Sendable {
    public enum Look: Equatable, Sendable {
        case fresh, locked(hasRecovery: Bool)
        /// Nothing can be opened, and nothing is written.
        case trouble(Trouble)
    }
    /// What the user has to know. None of these name anything from the diary.
    public enum Note: Equatable, Hashable, Sendable {
        case damagedKeys, missingKeys, oldKeys, usedOlderKeys, changedElsewhere, shelfLost, shelfRepaired, listLost
        case earlierUsed(Int), damaged(Int), unreadable(Int), newer(Int), missing(Int), older(Int), photosMissing(Int)
        case notRepaired(String), secondFailed(String), noOlder
        private static func n(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "One " + one : "\(n) " + many }
        public var text: String {
            switch self {
            case .damagedKeys: "One of the two key files of the diary was damaged or could not be read. The other one was right and is used. The damaged one is kept in the diary's folder."
            case .missingKeys: "One of the two key files of the diary was missing. It was made again from the other one."
            case .oldKeys: "The key file of the diary is older than it was. Somebody or a program may have put an old file back. An old password may be valid again: set a new one in Settings."
            case .usedOlderKeys: "You opened the diary with an earlier password. That one counts again. The newer key file is kept in the diary's folder."
            case .changedElsewhere: "Another program changed a file of the diary. That version is kept in the diary's folder, and yours was saved."
            case .shelfLost: "The file with the names of your journals, your questions and settings was damaged. Your entries are all there. The damaged file is kept."
            case .shelfRepaired: "One of the two files with the names of your journals and the settings was damaged or missing. The other one was right and is used."
            case .listLost: "The list of entries was damaged or missing, so the app cannot tell whether an entry is missing. All entries that are there were read."
            case .earlierUsed(let x): Self.n(x, "entry was damaged on the disk. An earlier state of it is used: look whether your last changes are there.", "entries were damaged on the disk. Earlier states of them are used: look whether your last changes are there.") + " The damaged files are kept."
            case .damaged(let x): Self.n(x, "entry is damaged on the disk and cannot be read. The others are not affected. The damaged file is kept.", "entries are damaged on the disk and cannot be read. The others are not affected. The damaged files are kept.") + " A safe copy may still have them."
            case .unreadable(let x): Self.n(x, "entry cannot be read from the disk just now. It was left as it is.", "entries cannot be read from the disk just now. They were left as they are.")
            case .newer(let x): Self.n(x, "entry comes from a newer version of Novrin Journal. It was left as it is.", "entries come from a newer version of Novrin Journal. They were left as they are.")
            case .missing(let x): Self.n(x, "entry that was there when the diary was last closed is missing on the disk.", "entries that were there when the diary was last closed are missing on the disk.") + " Something outside this app removed them. A safe copy or a backup may still have them."
            case .older(let x): Self.n(x, "entry is older on the disk than when the diary was last closed.", "entries are older on the disk than when the diary was last closed.") + " Something outside this app put old files back."
            case .photosMissing(let x): Self.n(x, "photo is missing on the disk.", "photos are missing on the disk.")
            case .notRepaired(let s): "The diary is open, but its files could not be put in order. \(s)"
            case .secondFailed(let s): "Your change is saved, but its second copy is not. An old password may still open that one. \(s)"
            case .noOlder: "The earlier state of an entry could not be kept. The entry itself is saved."
            }
        }
    }
    public struct Opened: Sendable { public var shelf: Shelf, entries: [Entry], notes: [Note] }
    private struct Open { var keys: KeyFile, key: SymmetricKey }
    private struct Known { var revision: UInt64, nonce: Data }

    public let home: URL
    public var folder: URL { home.appendingPathComponent("Diary", isDirectory: true) }
    public var keyFiles: [URL] { ["keys.njk", "keys-2.njk"].map(folder.appendingPathComponent) }
    public var shelfFiles: [URL] { ["shelf.nje", "shelf-2.nje"].map(folder.appendingPathComponent) }
    public var listFile: URL { folder.appendingPathComponent("list.nje") }
    public var entryFolder: URL { folder.appendingPathComponent("entries", isDirectory: true) }
    public var olderFolder: URL { folder.appendingPathComponent("older", isDirectory: true) }
    public var photoFolder: URL { folder.appendingPathComponent("photos", isDirectory: true) }
    public var asideFolder: URL { folder.appendingPathComponent("aside", isDirectory: true) }
    private static let folders = ["entries", "older", "photos", "aside"]
    static let keepsOlder = 5
    private static let olderEvery = 1_800.0

    private let rounds: UInt32, now: @Sendable () -> Date
    let disk: Disk
    private let turn = NSRecursiveLock()
    private var opened: Open?
    /// The entry files as this app last read or wrote them.
    private var known: [ID: Known] = [:]
    /// Entries that are not in `known`, but belong on the list: not readable now, or missing and told already.
    private var strange: [ID: UInt64] = [:], lost = Set<ID>()
    private var shelfRevision: UInt64 = 0
    private var keyDigest: SHA256.Digest?
    private var olderAt: [ID: Date] = [:]
    /// Photos that an entry names which could not be saved before locking.
    private var held = Set<ID>()
    /// Entries that were sealed before locking, with the state on the disk that they follow.
    private var base: [ID: Data] = [:]
    private var copying = 0
    private var lockFile: Int32 = -1

    public init(home: URL, rounds: UInt32 = 2_000_000, disk: Disk = Disk(), now: @escaping @Sendable () -> Date = { Date() }) { (self.home, self.rounds, self.disk, self.now) = (home, rounds, disk, now) }
    deinit { if lockFile >= 0 { close(lockFile) } }
    public var isOpen: Bool { turn.withLock { opened != nil } }

    /// False when another running app has this folder.
    public func claim() throws -> Bool {
        try turn.withLock {
            guard lockFile < 0 else { return true }
            try disk.folder(home)
            chmod(home.path, 0o700)
            let f = Darwin.open(home.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard f >= 0 else { throw Disk.fault("The folder of the app cannot be used") }
            guard flock(f, LOCK_EX | LOCK_NB) == 0 else {
                let code = errno
                close(f)
                if code == EWOULDBLOCK { return false }
                throw Disk.fault("The folder of the app cannot be used", code)
            }
            lockFile = f
            try? tidyFolders()
            return true
        }
    }

    // MARK: Looking

    private enum Found {
        case missing, damaged, unreadable(Trouble), good(KeyFile)
        var file: KeyFile? { if case .good(let k) = self { k } else { nil } }
    }
    private func find(_ u: URL) throws -> Found {
        let d: Data?
        do { d = try Disk.read(u, most: KeyFile.most) } catch Trouble.tooLarge { return .damaged } catch let t as Trouble { return .unreadable(t) }
        guard let d else { return .missing }
        do { return .good(try KeyFile(d)) } catch Trouble.newer { throw Trouble.newer } catch { return .damaged }
    }
    private static func names(_ u: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? [] }
    private static func ids(_ u: URL, _ end: String) throws -> [ID] {
        try FileManager.default.contentsOfDirectory(atPath: u.path).compactMap { $0.hasSuffix(end) && Data(hex: String($0.dropLast(end.count)), count: 16) != nil ? String($0.dropLast(end.count)) : nil }
    }
    private func isThere(_ u: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: u.path)) != nil }
    /// Whole diaries that were set aside.
    public var earlierDiaries: [URL] { Self.names(home).filter { $0.hasPrefix("Diary before ") }.sorted().map { home.appendingPathComponent($0) } }

    public func look() -> Look {
        turn.withLock {
            do {
                let both = try keyFiles.map(find)
                if let k = both.compactMap(\.file).max(by: { $0.revision < $1.revision }) { return .locked(hasRecovery: k.has(.recovery)) }
                for case .unreadable(let t) in both { return .trouble(t) }
                if both.contains(where: { if case .damaged = $0 { true } else { false } }) { return .trouble(.damaged) }
                // Without its keys nothing can be read, but something is there
                return isThere(folder) && !Self.names(folder).allSatisfy({ Self.folders.contains($0) && Self.names(folder.appendingPathComponent($0)).isEmpty || $0 == ".DS_Store" }) ? .trouble(.missing) : .fresh
            } catch let t as Trouble { return .trouble(t) } catch { return .trouble(.unreadable(error.localizedDescription)) }
        }
    }

    // MARK: Opening

    /// Slow. `evenOlder`: the user agreed to go on with the older key file, the only one that this password fits.
    public func open(_ secret: Secret, evenOlder: Bool = false) throws -> Opened {
        try turn.withLock {
            let found = try keyFiles.map(find)
            var good = found.compactMap(\.file)
            // The newest counts, the first if they are equal
            if good.count == 2, good[1].revision > good[0].revision { good.swapAt(0, 1) }
            guard let first = good.first else {
                for case .unreadable(let t) in found { throw t }
                throw found.contains { if case .damaged = $0 { true } else { false } } ? Trouble.damaged : Trouble.missing
            }
            var notes: [Note] = [], used = first, key: SymmetricKey
            do { key = try first.key(secret) } catch let t as Trouble where t == .wrong || t == .damaged {
                guard good.count == 2, good[1].bytes != first.bytes, !(t == .wrong && good[1].slots == first.slots), let k = try? good[1].key(secret) else { throw t }
                if t == .wrong, !evenOlder { throw Trouble.onlyOlder }
                (used, key) = (good[1], k)
                notes.append(t == .wrong ? .usedOlderKeys : .damagedKeys)
            }
            for f in found { switch f { case .missing: notes.append(.missingKeys); case .damaged, .unreadable: notes.append(.damagedKeys); case .good: break } }
            opened = Open(keys: used, key: key)
            (known, strange, lost, olderAt, keyDigest) = ([:], [:], [], [:], nil)
            do {
                for n in Self.folders { try disk.folder(folder.appendingPathComponent(n)) }
                // Whatever is not simply an older state of the same keys is set aside, never written over
                if let m = found[0].file, m.bytes == used.bytes || (m.id == used.id && m.revision < used.revision) { keyDigest = SHA256.hash(data: m.bytes) }
                if found[0].file?.bytes != used.bytes { try writeFirstKeys(used) }
                try writeSecondKeys(used)
            } catch { notes.append(.notRepaired(error.localizedDescription)) }
            do {
                let shelf = try readShelf(&notes), entries = try readEntries(&notes)
                return Opened(shelf: shelf, entries: entries, notes: notes.reduce(into: []) { if !$0.contains($1) { $0.append($1) } })
            } catch { opened = nil; throw error }
        }
    }
    /// Writes the list and forgets the key.
    public func lock() {
        turn.withLock {
            guard opened != nil else { return }
            // Only a witness. If the disk does not take it, the next opening does without
            try? writeList()
            (opened, known, strange, lost, olderAt) = (nil, [:], [:], [], [:])
        }
    }
    /// Slow. Whether this is the right password or recovery key now.
    public func check(_ secret: Secret) throws -> Bool {
        guard let o = turn.withLock({ opened }) else { throw Trouble.notOpen }
        do { _ = try o.keys.key(secret); return true } catch Trouble.wrong { return false }
    }

    private func readList(_ o: Open) -> Listing? {
        guard let d = try? Disk.read(listFile, most: Limits.sealed), let c = try? Sealed.open(d, .list, id: Sealed.none, diary: o.keys.id, key: o.key).content, let l = try? JSONDecoder().decode(Listing.self, from: c), l.format == 1 else { return nil }
        return l
    }
    private enum Read: Sendable { case good(Entry, Known), damaged, newer, unreadable, nothing }
    /// A place for each result, filled by several threads, each at its own places.
    private final class Slots: @unchecked Sendable {
        private let p: UnsafeMutableBufferPointer<Read>
        init(_ n: Int) { p = .allocate(capacity: n); p.initialize(repeating: .nothing) }
        deinit { p.deinitialize(); p.deallocate() }
        subscript(_ i: Int) -> Read { get { p[i] } set { p[i] = newValue } }
    }
    private static func entry(_ d: Data, _ id: ID, _ o: Open, _ j: JSONDecoder) throws -> (Entry, Known) {
        let (c, h) = try Sealed.open(d, .entry, id: id, diary: o.keys.id, key: o.key)
        let e: Entry
        do { e = try j.decode(Entry.self, from: c) } catch Trouble.newer { throw Trouble.newer } catch { throw Trouble.damaged }
        guard e.id == id else { throw Trouble.damaged }
        return (e, Known(revision: h.revision, nonce: h.nonce))
    }
    private func readEntries(_ notes: inout [Note]) throws -> [Entry] {
        guard let o = opened else { throw Trouble.notOpen }
        let list = readList(o), all = try Self.ids(entryFolder, ".nje")
        if let l = list { if o.keys.revision < l.keys { notes.append(.oldKeys) } } else if !all.isEmpty { notes.append(.listLost) }
        let width = 64, chunks = (all.count + width - 1) / width, box = Slots(all.count), place = entryFolder
        DispatchQueue.concurrentPerform(iterations: chunks) { n in
            autoreleasepool {
                let j = JSONDecoder()
                for i in n * width..<min(all.count, (n + 1) * width) {
                    var r = Read.nothing
                    do {
                        guard let d = try Disk.read(place.appendingPathComponent(all[i] + ".nje"), most: Limits.sealed) else { continue }
                        let (e, k) = try Self.entry(d, all[i], o, j)
                        r = .good(e, k)
                    } catch Trouble.newer { r = .newer } catch Trouble.damaged { r = .damaged } catch Trouble.tooLarge { r = .damaged } catch { r = .unreadable }
                    box[i] = r
                }
            }
        }
        var out: [Entry] = [], count = (damaged: 0, earlier: 0, newer: 0, unreadable: 0, old: 0)
        out.reserveCapacity(all.count)
        for (i, id) in all.enumerated() {
            let listed = list?.entries[id] ?? 0
            switch box[i] {
            case .good(let e, var k):
                let isOld = k.revision < listed
                if isOld { count.old += 1; k.revision = listed }
                out.append(e); known[id] = k
                // Written again under a new number, so that this is told once. Very many would take too long
                if isOld, count.old <= 200 { do { _ = try save(e) } catch { notes.append(.notRepaired(error.localizedDescription)) } }
            case .newer: count.newer += 1; strange[id] = listed
            case .unreadable, .nothing: count.unreadable += 1; strange[id] = listed
            case .damaged:
                do {
                    try setAside(entryFolder.appendingPathComponent(id + ".nje"), as: id, ".nje")
                    // The newest earlier state that is right takes its place
                    let earlier = olderNames(id).lazy.compactMap { n in (try? Disk.read(self.olderFolder.appendingPathComponent(n.name), most: Limits.sealed)).flatMap { $0 }.flatMap { try? Self.entry($0, id, o, JSONDecoder()) } }.first
                    if let (e, k) = earlier {
                        known[id] = Known(revision: max(listed, k.revision), nonce: Data())
                        olderAt[id] = now()
                        _ = try save(e)
                        out.append(e); count.earlier += 1
                    } else { count.damaged += 1 }
                } catch { count.damaged += 1; strange[id] = listed; known[id] = nil; notes.append(.notRepaired(error.localizedDescription)) }
            }
        }
        if count.earlier > 0 { notes.append(.earlierUsed(count.earlier)) }
        if count.damaged > 0 { notes.append(.damaged(count.damaged)) }
        if count.newer > 0 { notes.append(.newer(count.newer)) }
        if count.unreadable > 0 { notes.append(.unreadable(count.unreadable)) }
        if count.old > 0 { notes.append(.older(count.old)) }
        // What was on the list and is not there
        let there = Set(all), told = Set(list?.lost ?? [])
        lost = Set((list?.entries ?? [:]).keys.filter { !there.contains($0) }).union(told.subtracting(there))
        let fresh = lost.subtracting(told).count
        if fresh > 0 { notes.append(.missing(fresh)) }
        try tidy(out, isWhole: list != nil && strange.isEmpty && lost.isEmpty, &notes)
        do { try writeList() } catch { notes.append(.notRepaired(error.localizedDescription)) }
        return out
    }
    /// What a stop left behind. `isWhole`: every entry was read, so a photo that none names belongs to nobody.
    private func tidy(_ all: [Entry], isWhole: Bool, _ notes: inout [Note]) throws {
        for f in [folder] + Self.folders.map(folder.appendingPathComponent) { for n in Self.names(f) where n.hasPrefix(".new-") { try? disk.remove(f.appendingPathComponent(n)) } }
        let there = Set((try? Self.ids(photoFolder, ".njp")) ?? []), named = Set(all.flatMap(\.files))
        let gone = named.subtracting(there).count
        if gone > 0 { notes.append(.photosMissing(gone)) }
        guard isWhole, copying == 0, Self.names(asideFolder).allSatisfy({ $0.hasPrefix("list ") }) else { return }
        for id in there.subtracting(named).subtracting(held) { try? disk.remove(photo(id)) }
        let entries = Set(all.map(\.id))
        for n in Self.names(olderFolder) where n.hasSuffix(".nje") && !entries.contains(String(n.prefix(32))) { try? disk.remove(olderFolder.appendingPathComponent(n)) }
    }

    // MARK: Saving

    private func stamp() -> String {
        let f = DateFormatter()
        (f.locale, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyy-MM-dd HH.mm.ss")
        return f.string(from: now())
    }
    private func free(_ start: String, _ end: String, in place: URL) -> URL {
        let s = "\(start) \(stamp())"
        for n in 1... { let u = place.appendingPathComponent(n == 1 ? s + end : "\(s) \(n)\(end)"); if !isThere(u) { return u } }
        fatalError("no free name")
    }
    private func setAside(_ u: URL, as name: String, _ end: String) throws {
        try disk.folder(asideFolder)
        try disk.move(u, to: free(name, end, in: asideFolder))
    }

    /// True when the file there was not the known one and was set aside.
    @discardableResult private func writeFirstKeys(_ k: KeyFile) throws -> Bool {
        var isStrange = false
        do { if let d = try Disk.read(keyFiles[0], most: KeyFile.most) { isStrange = SHA256.hash(data: d) != keyDigest } } catch { isStrange = true }
        if isStrange { try setAside(keyFiles[0], as: "keys", ".njk") }
        try disk.write(k.bytes, to: keyFiles[0])
        keyDigest = SHA256.hash(data: k.bytes)
        return isStrange
    }
    private func writeSecondKeys(_ k: KeyFile) throws {
        switch try find(keyFiles[1]) {
        case .missing: break
        case .good(let s) where s.bytes == k.bytes: return
        case .good(let s) where s.id == k.id && s.revision < k.revision: break
        default: try setAside(keyFiles[1], as: "keys-2", ".njk")
        }
        try disk.write(k.bytes, to: keyFiles[1])
    }

    private func olderNames(_ id: ID) -> [(name: String, revision: UInt64)] {
        Self.names(olderFolder).compactMap { n in n.hasPrefix(id + "-") && n.hasSuffix(".nje") ? UInt64(n.dropFirst(33).dropLast(4)).map { (n, $0) } : nil }.sorted { $0.1 > $1.1 }
    }
    /// The present file also gets a name among the earlier states.
    private func keepOlder(_ id: ID, _ k: Known) -> Bool {
        let t = now()
        if let last = olderAt[id], t.timeIntervalSince(last) < Self.olderEvery, t >= last { return true }
        do {
            let new = olderFolder.appendingPathComponent("\(id)-\(k.revision).nje")
            try disk.link(entryFolder.appendingPathComponent(id + ".nje"), as: new)
            olderAt[id] = t
            for o in olderNames(id).dropFirst(Self.keepsOlder) { try disk.remove(olderFolder.appendingPathComponent(o.name)) }
            return true
        } catch { olderAt[id] = t; return false }
    }
    private func write(_ d: Data, _ id: ID) throws -> [Note] {
        let u = entryFolder.appendingPathComponent(id + ".nje"), h = try Sealed.head(d)
        var notes: [Note] = []
        if isThere(u) {
            // Only the file that this app knows may be written over
            let there = try? Disk.read(u, count: Sealed.extra).flatMap { try? Sealed.head($0.0) }
            if let k = known[id], let t = there, t.nonce == k.nonce, t.id == id { if !keepOlder(id, Known(revision: t.revision, nonce: t.nonce)) { notes.append(.noOlder) } } else {
                try setAside(u, as: id, ".nje")
                notes.append(.changedElsewhere)
            }
        } else if known[id] == nil { olderAt[id] = now() }
        try disk.write(d, to: u)
        known[id] = Known(revision: h.revision, nonce: h.nonce)
        return notes
    }
    private func seal(_ e: Entry, _ o: Open) throws -> Data {
        guard e.writing.length <= Limits.text else { throw Trouble.tooLarge("This entry is too long. Up to \(Limits.text) letters fit into one.") }
        guard strange[e.id] == nil else { throw Trouble.damaged }
        let j = JSONEncoder()
        j.outputFormatting = [.withoutEscapingSlashes]
        let plain = try j.encode(e), d = try Sealed.make(plain, .entry, id: e.id, revision: (known[e.id]?.revision ?? 0) + 1, diary: o.keys.id, key: o.key)
        // What a reader would refuse is never written
        guard try JSONDecoder().decode(Entry.self, from: plain) == e else { throw Trouble.damaged }
        return d
    }
    /// When this returns, the entry is on the disk.
    @discardableResult public func save(_ e: Entry) throws -> [Note] {
        try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            return try write(try seal(e, o), e.id)
        }
    }
    /// For an entry that could not be saved before locking: encrypted, to be kept in the memory.
    public func sealed(_ e: Entry) throws -> Data {
        try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            let d = try seal(e, o)
            held.formUnion(e.files)
            base[e.id] = known[e.id]?.nonce ?? Data()
            return d
        }
    }
    /// Saves such an entry, with or without the diary open. The file on the disk must still be the one that it follows.
    public func save(sealed d: Data) throws {
        try turn.withLock {
            let h = try Sealed.head(d)
            // Nothing is put into another diary that took the place of this one
            guard h.kind == .entry, let k = try keyFiles.lazy.compactMap({ try self.find($0).file }).first, k.id == h.diary else { throw Trouble.missing }
            let u = entryFolder.appendingPathComponent(h.id + ".nje")
            if opened == nil {
                let there = try Disk.read(u, count: Sealed.extra).map { try Sealed.head($0.0) }
                known[h.id] = there.flatMap { $0.nonce == base[h.id] ? Known(revision: $0.revision, nonce: $0.nonce) : nil }
            }
            defer { if opened == nil { known = [:] } }
            _ = try write(d, h.id)
            base[h.id] = nil
            if base.isEmpty { held = [] }
        }
    }
    /// Such an entry of another diary, kept encrypted among the files that were set aside.
    public func setAside(sealed d: Data) throws {
        try turn.withLock {
            let id = try Sealed.head(d).id
            try disk.folder(asideFolder)
            try disk.write(d, to: free(id, ".nje", in: asideFolder))
            base[id] = nil
            if base.isEmpty { held = [] }
        }
    }
    /// What is in such an entry. Nil when it belongs to another diary.
    public func unsealed(_ d: Data) -> Entry? {
        turn.withLock { opened.flatMap { o in (try? Sealed.head(d)).flatMap { h in try? Self.entry(d, h.id, o, JSONDecoder()).0 } } }
    }

    private func readShelf(_ notes: inout [Note]) throws -> Shelf {
        guard let o = opened else { throw Trouble.notOpen }
        var good: [(Shelf, UInt64, Int)] = [], bad: [Int] = [], shut: Trouble?
        for (n, u) in shelfFiles.enumerated() {
            let d: Data?
            do { d = try Disk.read(u, most: Limits.sealed) } catch Trouble.tooLarge { bad.append(n); continue } catch let t as Trouble { shut = t; continue }
            guard let d else { continue }
            do {
                let (c, h) = try Sealed.open(d, .shelf, id: Sealed.none, diary: o.keys.id, key: o.key), s = try JSONDecoder().decode(Shelf.self, from: c)
                guard s.format == 1 else { throw s.format > 1 ? Trouble.newer : Trouble.damaged }
                good.append((s, h.revision, n))
            } catch Trouble.newer { throw Trouble.newer } catch { bad.append(n) }
        }
        do { for n in bad { try setAside(shelfFiles[n], as: n == 0 ? "shelf" : "shelf-2", ".nje") } } catch { notes.append(.notRepaired(error.localizedDescription)) }
        guard var best = good.max(by: { ($0.1, -$0.2) < ($1.1, -$1.2) }) else {
            // It may be right, only not readable now
            if let shut { throw shut }
            shelfRevision = 0
            if !bad.isEmpty || isThere(listFile) { notes.append(.shelfLost) }
            let s = Shelf()
            do { try save(s) } catch { notes.append(.notRepaired(error.localizedDescription)) }
            return s
        }
        shelfRevision = best.1
        best.0.tidy()
        if good.count < 2 || good[0].1 != good[1].1 {
            if good.count < 2 { notes.append(.shelfRepaired) }
            do { try save(best.0) } catch { notes.append(.notRepaired(error.localizedDescription)) }
        }
        return best.0
    }
    public func save(_ s: Shelf) throws {
        try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            let d = try Sealed.make(try JSONEncoder().encode(s), .shelf, id: Sealed.none, revision: shelfRevision + 1, diary: o.keys.id, key: o.key)
            try disk.write(d, to: shelfFiles[0])
            shelfRevision += 1
            try disk.write(d, to: shelfFiles[1])
        }
    }
    private func writeList(without gone: Set<ID> = []) throws {
        guard let o = opened else { throw Trouble.notOpen }
        var l = Listing(keys: o.keys.revision, entries: strange.merging(known.mapValues(\.revision)) { $1 })
        for id in gone { l.entries[id] = nil }
        l.lost = lost.isEmpty ? nil : lost.sorted()
        if let old = readList(o) { if old == l { return } } else if let d = try Disk.read(listFile, count: Sealed.extra)?.0 {
            // From a newer version: left alone. Damaged: kept
            do { _ = try Sealed.head(d) } catch Trouble.newer { return } catch {}
            try setAside(listFile, as: "list", ".nje")
        }
        try disk.write(try Sealed.make(try JSONEncoder().encode(l), .list, id: Sealed.none, revision: 1, diary: o.keys.id, key: o.key), to: listFile)
    }

    // MARK: Deleting

    /// `photos`: files that no other entry names. When this returns, the entries are gone from the disk.
    public func deleteForever(_ ids: [ID], photos: [ID]) throws {
        try turn.withLock {
            try writeList(without: Set(ids))
            let all = Set(ids)
            for id in ids {
                try disk.remove(entryFolder.appendingPathComponent(id + ".nje"))
                known[id] = nil
            }
            for n in Self.names(olderFolder) where all.contains(String(n.prefix(32))) { try disk.remove(olderFolder.appendingPathComponent(n)) }
            removePhotos(photos)
        }
    }
    /// What stays, because a safe copy is being made or the disk refuses, goes at the next opening.
    public func removePhotos(_ ids: [ID]) { turn.withLock { if copying == 0 { for id in ids { try? disk.remove(photo(id)) } } } }

    // MARK: Earlier states

    public struct Earlier: Sendable, Identifiable { public let id: UInt64, entry: Entry }
    /// Slow. The newest first; damaged ones are left out.
    public func earlier(_ id: ID) throws -> [Earlier] {
        guard let o = turn.withLock({ opened }) else { throw Trouble.notOpen }
        return olderNames(id).compactMap { n in (try? Disk.read(olderFolder.appendingPathComponent(n.name), most: Limits.sealed)).flatMap { $0 }.flatMap { try? Self.entry($0, id, o, JSONDecoder()) }.map { Earlier(id: n.revision, entry: $0.0) } }
    }
    /// The present state is kept among the earlier ones at the next saving, whatever the time.
    public func keepNext(_ id: ID) { turn.withLock { olderAt[id] = nil } }

    // MARK: Photos

    private func photo(_ id: ID) -> URL { photoFolder.appendingPathComponent(id + ".njp") }
    public func hasPhoto(_ id: ID) -> Bool { isThere(photo(id)) }
    /// Slow. It belongs to the diary only when a saved entry names it.
    public func putPhoto(preview: Data, photo p: Data, original: Data?) throws -> ID {
        guard let o = turn.withLock({ opened }) else { throw Trouble.notOpen }
        let id = newID(), parts = [preview, p] + (original.map { [$0] } ?? []), d = try PhotoFile.make(parts, id: id, diary: o.keys.id, key: o.key)
        try disk.write(to: photo(id), { try $0(d) }) { new in
            guard let back = try Disk.read(new, most: Limits.photoSealed), try PhotoFile.check(back, id: id, diary: o.keys.id, key: o.key) == parts else { throw Trouble.unreadable("The disk gave back something else than was written.") }
        }
        return id
    }
    public enum Part: Sendable { case preview, photo, original }
    /// Slow for whole photos.
    public func readPhoto(_ id: ID, _ part: Part) throws -> Data {
        guard let o = turn.withLock({ opened }) else { throw Trouble.notOpen }
        guard let (first, size) = try Disk.read(photo(id), count: PhotoFile.headMost) else { throw Trouble.missing }
        let m = try PhotoFile.map(first, size: size, id: id, diary: o.keys.id), p: PhotoFile.Part = switch part { case .preview: .preview; case .photo: .photo; case .original: .original }
        guard Int(p.rawValue) < m.parts.count else { throw Trouble.missing }
        let r = m.parts[Int(p.rawValue)]
        guard let (d, _) = try Disk.read(photo(id), from: r.lowerBound, count: r.count) else { throw Trouble.missing }
        return try PhotoFile.open(d, p, m, id: id, key: o.key)
    }

    // MARK: Password and recovery key

    private func write(_ slots: [Slot], _ o: Open) throws -> [Note] {
        let k = try KeyFile.make(id: o.keys.id, revision: o.keys.revision + 1, slots: slots, key: o.key)
        var notes: [Note] = []
        if try writeFirstKeys(k) { notes.append(.changedElsewhere) }
        opened = Open(keys: k, key: o.key)
        do { try writeSecondKeys(k); try writeList() } catch { notes.append(.secondFailed(error.localizedDescription)) }
        return notes
    }
    /// Slow. The new password counts when this returns, and the old one no longer.
    public func change(password: String) throws -> [Note] {
        try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            return try write([try KeyFile.slot(.password(password), rounds: rounds, id: o.keys.id, key: o.key)] + o.keys.slots.filter { $0.kind == .recovery }, o)
        }
    }
    /// Slow. The key is valid when this returns, and an older one no longer.
    public func set(recovery r: RecoveryKey) throws -> [Note] {
        try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            return try write(o.keys.slots.filter { $0.kind == .password } + [try KeyFile.slot(.recovery(r), rounds: rounds, id: o.keys.id, key: o.key)], o)
        }
    }
    public var hasRecovery: Bool { turn.withLock { opened?.keys.has(.recovery) ?? false } }

    // MARK: A new diary, a safe copy, bringing one back

    /// Slow. A diary that is there is set aside whole, but only when `replacing`.
    public func create(password: String, replacing: Bool = false) throws -> Opened {
        let id = Crypto.random(16), key = SymmetricKey(size: .bits256)
        let k = try KeyFile.make(id: id, revision: 1, slots: [try KeyFile.slot(.password(password), rounds: rounds, id: id, key: key)], key: key)
        _ = try k.key(.password(password))
        let shelf = try Sealed.make(try JSONEncoder().encode(Shelf()), .shelf, id: Sealed.none, revision: 1, diary: id, key: key)
        let list = try Sealed.make(try JSONEncoder().encode(Listing(keys: 1)), .list, id: Sealed.none, revision: 1, diary: id, key: key)
        try build(replacing: replacing) { new in
            for n in ["shelf.nje", "shelf-2.nje"] { try disk.write(shelf, to: new.appendingPathComponent(n)) }
            try disk.write(list, to: new.appendingPathComponent("list.nje"))
            return k
        }
        return try open(.password(password))
    }
    public struct CopyResult: Equatable, Sendable { public var entries = 0, photos = 0, left = 0 }
    /// Slow, and it holds up no saving. Also reads the copy again, completely.
    public func writeCopy(to target: URL, stop: @escaping @Sendable () -> Bool = { false }, progress: @Sendable (Double) -> Void = { _ in }) throws -> CopyResult {
        let (o, ids) = try turn.withLock {
            guard let o = opened else { throw Trouble.notOpen }
            copying += 1
            return (o, known.keys.sorted())
        }
        defer { turn.withLock { copying -= 1 } }
        let own = home.resolvingSymlinksInPath().path, there = target.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard there != own, !there.hasPrefix(own + "/") else { throw Trouble.unreadable("That folder belongs to the app itself. Choose another place.") }
        let shelf = try turn.withLock { () throws -> Data in
            for u in shelfFiles { if let d = try? Disk.read(u, most: Limits.sealed), (try? Sealed.open(d, .shelf, id: Sealed.none, diary: o.keys.id, key: o.key)) != nil { return d } }
            throw Trouble.damaged
        }
        var result = CopyResult(left: turn.withLock { strange.count + lost.count })
        try SafeCopy.write(to: target, keys: o.keys, key: o.key, disk: disk, stop: stop, progress: progress) { put in
            try put(.shelf, Sealed.none, shelf)
            var list = Listing(keys: o.keys.revision), photos: [ID] = [], done: [ID] = []
            for (n, id) in ids.enumerated() {
                if n % 50 == 0 { progress(0.1 * Double(n) / Double(ids.count)) }
                try autoreleasepool {
                    guard let d = try? turn.withLock({ try Disk.read(entryFolder.appendingPathComponent(id + ".nje"), most: Limits.sealed) }) else { if isThere(entryFolder.appendingPathComponent(id + ".nje")) { result.left += 1 }; return }
                    guard let (e, k) = try? Self.entry(d, id, o, JSONDecoder()) else { result.left += 1; return }
                    try put(.entry, id, d)
                    list.entries[id] = k.revision
                    photos += e.files
                }
            }
            for (n, id) in Set(photos).sorted().enumerated() {
                progress(0.1 + 0.5 * Double(n) / Double(photos.count))
                try autoreleasepool {
                    guard let d = try? Disk.read(photo(id), most: Limits.photoSealed), (try? PhotoFile.check(d, id: id, diary: o.keys.id, key: o.key)) != nil else { result.left += 1; return }
                    try put(.photo, id, d)
                    done.append(id)
                }
            }
            list.photos = done
            (result.entries, result.photos) = (list.entries.count, done.count)
            return list
        }
        return result
    }
    /// Slow, and it holds nothing up meanwhile. The diary that was there is set aside whole.
    public func restore(from url: URL, _ secret: Secret, stop: @Sendable () -> Bool = { false }) throws -> Opened {
        try build(replacing: true) { new in
            let (k, key, list) = try SafeCopy.read(url, stop: stop, key: { try $0.key(secret) }) { kind, id, d in
                switch kind {
                case .shelf: for n in ["shelf.nje", "shelf-2.nje"] { try disk.write(d, to: new.appendingPathComponent(n)) }
                case .entry: try disk.write(d, to: new.appendingPathComponent("entries/\(id).nje"))
                case .photo: try disk.write(d, to: new.appendingPathComponent("photos/\(id).njp"))
                case .list: break
                }
            }
            var l = list
            l.photos = nil
            try disk.write(try Sealed.make(try JSONEncoder().encode(l), .list, id: Sealed.none, revision: 1, diary: k.id, key: key), to: new.appendingPathComponent("list.nje"))
            return k
        }
        return try open(secret)
    }

    /// In a folder of its own, which takes the place of `Diary` in one step when it is complete.
    private func build(replacing: Bool, _ fill: (URL) throws -> KeyFile) throws {
        guard replacing || look() == .fresh else { throw Trouble.exists }
        let new = free("Diary new", "", in: home), mark = new.appendingPathComponent("unfinished")
        do {
            try disk.folder(new)
            try disk.write(Data(), to: mark)
            for n in Self.folders { try disk.folder(new.appendingPathComponent(n)) }
            let k = try fill(new)
            for n in ["keys.njk", "keys-2.njk"] { try disk.write(k.bytes, to: new.appendingPathComponent(n)) }
            try disk.remove(mark)
        } catch {
            try? disk.removeFolder(new)
            throw error
        }
        try turn.withLock {
            guard isThere(folder) else { return try disk.move(new, to: folder) }
            try disk.swap(new, folder)
            // Now the old one has the other name. If this fails, the next start does it
            try? disk.move(new, to: free("Diary before", "", in: home))
        }
    }
    /// What a stop left behind while a diary was being built.
    private func tidyFolders() throws {
        for n in Self.names(home) where n.hasPrefix("Diary new ") {
            let u = home.appendingPathComponent(n), has = Self.names(u)
            // Without the mark and with keys it is a whole diary that lost its place
            if has.contains("unfinished") || !has.contains("keys.njk") && !has.contains("keys-2.njk") && Self.folders.allSatisfy({ Self.names(u.appendingPathComponent($0)).isEmpty }) { try disk.removeFolder(u) } else { try disk.move(u, to: free("Diary before", "", in: home)) }
        }
    }
}
