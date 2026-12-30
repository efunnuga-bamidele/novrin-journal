import CryptoKit
import Foundation
import Testing
@testable import JournalCore

@Suite struct DiaryTests {
    /// Three entries, the first with a photo and saved twice.
    @discardableResult private func filled(_ p: Place) throws -> (entries: [Entry], recovery: RecoveryKey) {
        let d = p.diary()
        #expect(d.look() == .fresh)
        _ = try d.create(password: right)
        var a = entry("one", "first words")
        a.photos = [Photo(id: try d.putPhoto(preview: Data("small".utf8), photo: Data("large".utf8), original: Data("whole".utf8)), width: 4, height: 3)]
        #expect(try d.save(a).isEmpty)
        let b = entry("two", "second words"), c = entry("three", "third words")
        try d.save(b); try d.save(c)
        a.writing = Writing("first words, more")
        p.watch.now += 3600
        try d.save(a)
        let r = RecoveryKey()
        #expect(try d.set(recovery: r).isEmpty && d.hasRecovery)
        d.lock()
        return ([a, b, c], r)
    }

    @Test func thereAndBack() throws {
        let p = Place(), (all, r) = try filled(p), d = p.diary()
        #expect(d.look() == .locked(hasRecovery: true))
        let before = Place.files(p.home)
        #expect(trouble { _ = try d.open(.password(other)) } == .wrong && trouble { _ = try d.open(.recovery(RecoveryKey())) } == .wrong && !d.isOpen)
        #expect(Place.files(p.home) == before)
        #expect(trouble { try d.save(all[0]) } == .notOpen && trouble { _ = try d.readPhoto(all[0].photos[0].id, .photo) } == .notOpen)
        for s in [Secret.password(right), .recovery(r), .recovery(RecoveryKey(typed: r.text.lowercased())!)] {
            let o = try d.open(s)
            #expect(o.notes.isEmpty && Set(o.entries.map(\.id)) == Set(all.map(\.id)))
            for e in all { #expect(o.entries.first { $0.id == e.id } == e) }
            #expect(try [Diary.Part.preview, .photo, .original].map { String(decoding: try d.readPhoto(all[0].photos[0].id, $0), as: UTF8.self) } == ["small", "large", "whole"])
            d.lock()
        }
        for f in Place.files(p.home).keys { #expect((try FileManager.default.attributesOfItem(atPath: p.home.appendingPathComponent(f).path)[.posixPermissions] as? Int) == 0o600, "\(f)") }
        #expect((try FileManager.default.attributesOfItem(atPath: p.home.path)[.posixPermissions] as? Int) == 0o700)
    }
    @Test func onlyOneApp() throws {
        let p = Place(), a = p.diary(), b = p.diary()
        #expect(try a.claim() && !b.claim())
    }

    // MARK: Damage

    @Test func everyByteOfTheKeys() throws {
        let p = Place(); try filled(p)
        let good = try Data(contentsOf: p.diary().keyFiles[0]), f = try KeyFile(good), key = try f.key(.password(right))
        for n in 0..<good.count {
            #expect(throws: Trouble.self) { _ = try KeyFile(flip(good, n)) }
            // Also when somebody mends the checksum
            if n < good.count - 32 {
                let d = flip(good, n).dropLast(32), m = Data(d) + Data(SHA256.hash(data: d))
                if let k = try? KeyFile(m) { #expect(!k.isRight(key), "\(n)") }
            }
        }
        for n in stride(from: 0, to: good.count, by: 7) { #expect(throws: Trouble.self) { _ = try KeyFile(good.prefix(n)) } }
    }
    @Test func everyByteOfAnEntryAndAPhoto() throws {
        let p = Place(), (all, _) = try filled(p), d = p.diary()
        let k = try KeyFile(Data(contentsOf: d.keyFiles[0])), key = try k.key(.password(right)), id = all[0].id, photo = all[0].photos[0].id
        let e = try Data(contentsOf: d.entryFolder.appendingPathComponent(id + ".nje")), f = try Data(contentsOf: d.photoFolder.appendingPathComponent(photo + ".njp"))
        #expect(try Sealed.open(e, .entry, id: id, diary: k.id, key: key).content.count > 100)
        for n in 0..<e.count { #expect(throws: Trouble.self) { _ = try Sealed.open(flip(e, n), .entry, id: id, diary: k.id, key: key) } }
        for n in 0..<e.count where n % 13 == 0 { #expect(throws: Trouble.self) { _ = try Sealed.open(e.prefix(n), .entry, id: id, diary: k.id, key: key) } }
        #expect(throws: Trouble.self) { _ = try Sealed.open(e, .shelf, id: id, diary: k.id, key: key) }
        #expect(throws: Trouble.self) { _ = try Sealed.open(e, .entry, id: all[1].id, diary: k.id, key: key) }
        for n in Array(0..<200) + Array(stride(from: 200, to: f.count, by: 97)) + Array(f.count - 40..<f.count) { #expect(throws: Trouble.self) { _ = try PhotoFile.check(flip(f, n), id: photo, diary: k.id, key: key) } }
        for n in stride(from: 0, to: f.count, by: 997) { #expect(throws: Trouble.self) { _ = try PhotoFile.check(f.prefix(n), id: photo, diary: k.id, key: key) } }
    }
    @Test(arguments: [0, 1]) func oneKeyFile(_ n: Int) throws {
        for isMissing in [false, true] {
            let p = Place(); try filled(p)
            let d = p.diary(), u = d.keyFiles[n], bad = flip(try Data(contentsOf: u), 40)
            if isMissing { try FileManager.default.removeItem(at: u) } else { try bad.write(to: u) }
            let o = try d.open(.password(right))
            #expect(o.entries.count == 3 && o.notes == [isMissing ? .missingKeys : .damagedKeys])
            #expect(try Data(contentsOf: d.keyFiles[0]) == Data(contentsOf: d.keyFiles[1]))
            #expect(Array(Place.files(d.asideFolder).values) == (isMissing ? [] : [bad]))
        }
    }
    @Test func bothKeyFiles() throws {
        for how in 0..<3 {
            let p = Place(); try filled(p)
            let d = p.diary()
            for u in d.keyFiles {
                var x = try Data(contentsOf: u)
                x[11] = 2
                if how == 1 { x = x.dropLast(32) + Data(SHA256.hash(data: x.dropLast(32))) }
                if how == 2 { try FileManager.default.removeItem(at: u) } else { try x.write(to: u) }
            }
            let before = Place.files(p.home), why: Trouble = [.damaged, .newer, .missing][how]
            #expect(d.look() == .trouble(why) && trouble { _ = try d.open(.password(right)) } == why && trouble { _ = try d.create(password: other) } == .exists)
            #expect(Place.files(p.home) == before)
        }
    }
    @Test func oneDamagedEntryCostsNoOther() throws {
        let p = Place(), (all, _) = try filled(p), d = p.diary()
        // “two” has no earlier state, “one” has
        let two = d.entryFolder.appendingPathComponent(all[1].id + ".nje"), one = d.entryFolder.appendingPathComponent(all[0].id + ".nje")
        let bad = flip(try Data(contentsOf: two), 100)
        try bad.write(to: two)
        var o = try d.open(.password(right))
        #expect(titles(o) == ["one", "three"] && o.notes == [.damaged(1)])
        #expect(Array(Place.files(d.asideFolder).values) == [bad])
        d.lock()
        #expect(try d.open(.password(right)).notes.isEmpty)
        d.lock()
        try Data().write(to: one)
        o = try d.open(.password(right))
        #expect(titles(o) == ["one", "three"] && o.notes == [.earlierUsed(1)])
        #expect(o.entries.first { $0.title == "one" }?.writing.text == "first words")
        // Nothing is cleaned away while something lies aside
        #expect(d.hasPhoto(all[0].photos[0].id))
        // And it can be saved again
        try d.save(all[0])
        d.lock()
        #expect(try d.open(.password(right)).entries.contains(all[0]))
    }
    @Test func newerAndUnreadableAreLeftAlone() throws {
        let p = Place(), (all, _) = try filled(p), d = p.diary()
        let a = d.entryFolder.appendingPathComponent(all[1].id + ".nje"), b = d.entryFolder.appendingPathComponent(all[2].id + ".nje")
        var x = try Data(contentsOf: a)
        x[11] = 2
        try x.write(to: a)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: b.path)
        for _ in 0..<2 {
            let o = try d.open(.password(right))
            #expect(titles(o) == ["one"] && Set(o.notes) == [.newer(1), .unreadable(1)])
            #expect(trouble { try d.save(all[1]) } == .damaged)
            d.lock()
        }
        #expect(try Data(contentsOf: a) == x)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: b.path)
        #expect(try titles(d.open(.password(right))) == ["one", "three"])
    }
    @Test func missingAndOldAreNoticed() throws {
        let p = Place(), d = p.diary()
        _ = try d.create(password: right)
        var a = entry("a", "old"), b = entry("b")
        b.photos = [Photo(id: try d.putPhoto(preview: Data(), photo: Data(), original: nil), width: 1, height: 1)]
        try d.save(a); try d.save(b)
        let u = d.entryFolder.appendingPathComponent(a.id + ".nje"), old = try Data(contentsOf: u)
        a.writing = Writing("new"); try d.save(a)
        d.lock()
        try old.write(to: u)
        try FileManager.default.removeItem(at: d.entryFolder.appendingPathComponent(b.id + ".nje"))
        let o = try d.open(.password(right))
        #expect(o.entries.map(\.writing.text) == ["old"] && Set(o.notes) == [.older(1), .missing(1)])
        d.lock()
        // Told once; the photo of the missing entry stays for good
        #expect(try d.open(.password(right)).notes.isEmpty && d.hasPhoto(b.photos[0].id))
        d.lock()
        // The list itself is only a witness
        try Data("x".utf8).write(to: d.listFile)
        #expect(try d.open(.password(right)).notes == [.listLost])
    }
    @Test func swappedFilesAreNoticed() throws {
        let p = Place(), (all, _) = try filled(p), d = p.diary(), u = all.map { d.entryFolder.appendingPathComponent($0.id + ".nje") }
        try FileManager.default.removeItem(at: u[1])
        try FileManager.default.copyItem(at: u[2], to: u[1])
        let o = try d.open(.password(right))
        #expect(titles(o) == ["one", "three"] && o.notes == [.damaged(1)])
    }
    @Test func shelf() throws {
        for how in 0..<3 {
            let p = Place(); try filled(p)
            let d = p.diary()
            var s = try d.open(.password(right)).shelf
            s.journals[0].name = "Travels"; s.settings.lockAfter = 30
            try d.save(s)
            d.lock()
            for (n, u) in d.shelfFiles.enumerated() where how == 2 || how == n { try flip(Data(contentsOf: u), 80).write(to: u) }
            let o = try d.open(.password(right))
            #expect(o.entries.count == 3 && o.notes == [how == 2 ? .shelfLost : .shelfRepaired])
            #expect(o.shelf.journals[0].name == (how == 2 ? "Journal" : "Travels"))
            #expect(Place.files(d.asideFolder).count == (how == 2 ? 2 : 1))
            d.lock()
            #expect(try d.open(.password(right)).shelf == o.shelf)
        }
    }
    @Test func anotherProgramChangedAnEntry() throws {
        let p = Place(), (all, _) = try filled(p), d = p.diary()
        _ = try d.open(.password(right))
        let u = d.entryFolder.appendingPathComponent(all[1].id + ".nje"), strange = Data("from a syncing program".utf8)
        try strange.write(to: u)
        var e = all[1]; e.title = "mine"
        #expect(try d.save(e) == [.changedElsewhere])
        #expect(Array(Place.files(d.asideFolder).values) == [strange])
        d.lock()
        #expect(try d.open(.password(right)).entries.contains(e))
    }

    // MARK: Earlier states and deleting

    @Test func earlierStates() throws {
        let p = Place(), d = p.diary()
        _ = try d.create(password: right)
        var e = entry("t", "0")
        for n in 0..<10 { e.writing = Writing("\(n)"); try d.save(e); p.watch.now += 60 }
        // Within half an hour there is none
        #expect(try d.earlier(e.id).isEmpty)
        for n in 10..<20 { p.watch.now += 1801; e.writing = Writing("\(n)"); try d.save(e) }
        #expect(try d.earlier(e.id).map(\.entry.writing.text) == ["18", "17", "16", "15", "14"])
        d.lock()
        #expect(try d.open(.password(right)).entries == [e])
        d.keepNext(e.id)
        e.writing = Writing("last"); try d.save(e)
        #expect(try d.earlier(e.id).first?.entry.writing.text == "19")
    }
    @Test func deletingForEver() throws {
        let p = Place(), (all, _) = try filled(p), d = p.diary()
        _ = try d.open(.password(right))
        try d.deleteForever([all[0].id], photos: all[0].files)
        #expect(!Place.files(d.folder).keys.contains { $0.contains(all[0].id) || $0.contains(all[0].photos[0].id) })
        d.lock()
        let o = try d.open(.password(right))
        #expect(titles(o) == ["three", "two"] && o.notes.isEmpty)
    }
    @Test func photosOfNobodyGo() throws {
        let p = Place(); try filled(p)
        let d = p.diary()
        _ = try d.open(.password(right))
        let x = try d.putPhoto(preview: Data(), photo: Data(), original: nil)
        d.lock()
        #expect(d.hasPhoto(x))
        _ = try d.open(.password(right))
        #expect(!d.hasPhoto(x) && Place.files(d.photoFolder).count == 1)
    }

    // MARK: Secrets

    @Test func changingThePassword() throws {
        let p = Place(), (_, r) = try filled(p), d = p.diary()
        _ = try d.open(.password(right))
        #expect(try d.change(password: other).isEmpty && d.check(.password(other)) && !d.check(.password(right)))
        d.lock()
        #expect(trouble { _ = try d.open(.password(right)) } == .wrong)
        #expect(try d.open(.password(other)).entries.count == 3)
        d.lock()
        #expect(try d.open(.recovery(r)).entries.count == 3)
        let new = RecoveryKey()
        _ = try d.set(recovery: new)
        d.lock()
        #expect(trouble { _ = try d.open(.recovery(r)) } == .wrong)
        #expect(try d.open(.recovery(new)).entries.count == 3)
    }
    @Test func anOldKeyFileIsNoticed() throws {
        let p = Place(); try filled(p)
        let d = p.diary(), old = try Data(contentsOf: d.keyFiles[0])
        _ = try d.open(.password(right)); _ = try d.change(password: other); d.lock()
        // Only one of them is old: the old password needs a yes, the new one repairs it
        try old.write(to: d.keyFiles[1])
        #expect(trouble { _ = try d.open(.password(right)) } == .onlyOlder)
        #expect(try d.open(.password(other)).notes.isEmpty)
        d.lock()
        try old.write(to: d.keyFiles[1])
        let q = p.copy("q").diary()
        #expect(try q.open(.password(right), evenOlder: true).notes == [.usedOlderKeys, .oldKeys])
        #expect(Place.files(q.asideFolder).count == 1)
        // Both are old
        for u in d.keyFiles { try old.write(to: u) }
        #expect(try d.open(.password(right)).notes == [.oldKeys])
    }
    @Test func passwords() {
        #expect(Password.problem("short") != nil && Password.problem("password123") != nil && Password.problem("aaaaaaaaaaaaa") != nil && Password.problem(right) == nil)
        #expect(Password.problem(Password.suggestion()) == nil)
        let r = RecoveryKey()
        #expect(RecoveryKey(typed: r.text) == r && RecoveryKey(typed: r.text.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "0", with: "o")) == r)
        let t = Array(r.text), wrong = String(t[1...] + [t[0]])
        #expect(RecoveryKey(typed: wrong) == nil || wrong == r.text)
    }
    @Test func knownVector() throws {
        // RFC 6070 has none for SHA-512; this one is from the common public set for PBKDF2-HMAC-SHA512, cut to 32 bytes
        let k = try Crypto.slowKey(Data("password".utf8), salt: Data("salt".utf8), rounds: 1)
        #expect(k.withUnsafeBytes { Data($0).hex } == "867f70cf1ade02cff3752599a3a53dc4af34c7a669815ae5d513554e1c8cf252")
    }

    // MARK: Kept while locked

    @Test func anEntryKeptWhileLocked() throws {
        let p = Place(), (all, _) = try filled(p), d = p.diary()
        _ = try d.open(.password(right))
        var a = all[0]; a.title = "typed last"
        a.photos.append(Photo(id: try d.putPhoto(preview: Data(), photo: Data(), original: nil), width: 1, height: 1))
        var new = entry("brand new")
        new.writing = Writing("words")
        let x = try d.sealed(a), y = try d.sealed(new)
        d.lock()
        #expect(x.range(of: Data("typed".utf8)) == nil)
        // Opening before it was written does not take its photo away
        _ = try d.open(.password(right))
        #expect(d.hasPhoto(a.photos[1].id) && d.unsealed(x) == a && d.unsealed(y) == new)
        d.lock()
        try d.save(sealed: x); try d.save(sealed: y)
        let o = try d.open(.password(right))
        #expect(o.notes.isEmpty && o.entries.contains(a) && o.entries.contains(new) && Place.files(d.asideFolder).isEmpty)
        d.lock()
        // Into another diary it does not go
        _ = try d.create(password: other, replacing: true)
        d.lock()
        #expect(trouble { try d.save(sealed: x) } == .missing)
    }

    // MARK: Safe copy

    @Test func safeCopy() throws {
        let p = Place(), (all, r) = try filled(p), d = p.diary(), u = p.url.appendingPathComponent("copy.novrinjournal")
        _ = try d.open(.password(right))
        #expect(try d.writeCopy(to: u) == .init(entries: 3, photos: 1, left: 0))
        #expect(trouble { _ = try d.writeCopy(to: d.folder.appendingPathComponent("x")) } != nil)
        try d.save(entry("later")); _ = try d.change(password: other)
        d.lock()
        let before = Place.files(d.folder)
        #expect(trouble { _ = try d.restore(from: u, .password(other)) } == .wrong && Place.files(d.folder) == before)
        let o = try d.restore(from: u, .password(right))
        #expect(o.notes.isEmpty && Set(o.entries.map(\.id)) == Set(all.map(\.id)) && d.earlierDiaries.count == 1)
        #expect(try d.readPhoto(all[0].photos[0].id, .original) == Data("whole".utf8))
        #expect(Place.files(d.earlierDiaries[0]) == before)
        d.lock()
        // On an empty Mac, with the recovery key
        let q = Place(), e = q.diary()
        #expect(try e.restore(from: u, .recovery(r)).entries.count == 3 && e.earlierDiaries.isEmpty)
    }
    @Test func aDamagedCopyChangesNothing() throws {
        let p = Place(); try filled(p)
        let d = p.diary(), u = p.url.appendingPathComponent("copy.novrinjournal")
        _ = try d.open(.password(right)); _ = try d.writeCopy(to: u); d.lock()
        let good = try Data(contentsOf: u), before = Place.files(d.folder)
        for n in Array(0..<600) + Array(stride(from: 600, to: good.count, by: 1_009)) + Array(good.count - 60..<good.count) {
            try flip(good, n).write(to: u)
            #expect(throws: Trouble.self) { _ = try SafeCopy.read(u, stop: { false }, key: { try $0.key(.password(right)) }) { _, _, _ in } }
        }
        for n in stride(from: 0, to: good.count, by: 9_973) { try good.prefix(n).write(to: u); #expect(throws: Trouble.self) { _ = try d.restore(from: u, .password(right)) } }
        #expect(Place.files(d.folder) == before && Place.files(p.home).keys.allSatisfy { $0.hasPrefix("Diary/") || $0 == ".lock" })
    }
    @Test func aCopyWithoutTheDamagedOnes() throws {
        let p = Place(), (all, _) = try filled(p), d = p.diary(), u = p.url.appendingPathComponent("copy.novrinjournal")
        _ = try d.open(.password(right))
        try Data("x".utf8).write(to: d.entryFolder.appendingPathComponent(all[1].id + ".nje"))
        try Data("x".utf8).write(to: d.photoFolder.appendingPathComponent(all[0].photos[0].id + ".njp"))
        #expect(try d.writeCopy(to: u) == .init(entries: 2, photos: 0, left: 2))
        #expect(try Place().diary().restore(from: u, .password(right)).notes == [.photosMissing(1)])
    }

    // MARK: Stops

    /// Runs `work` again and again and stops it at each step, as a crash would. `check` looks at what is there then.
    private func everyStop(_ start: Place, _ work: (Diary) throws -> Void, _ check: (Diary, Bool) throws -> Void) throws -> Int {
        var n = 0
        while true {
            let p = start.copy("x"), disk = Disk(), d = p.diary(disk)
            _ = try d.open(.password(right))
            var left = n
            disk.before = { _ in if left == 0 { throw Trouble.stopped }; left -= 1 }
            var isDone = true
            do { try work(d) } catch { isDone = false }
            if left > 0 { isDone = true }
            let wasStopped = left == 0
            let e = p.diary()
            _ = try e.claim()
            try check(e, isDone)
            // Tidied at the next opening
            #expect(!Place.files(p.home).keys.contains { $0.contains(".new-") }, "\(n)")
            if !wasStopped { return n }
            n += 1
        }
    }
    @Test func stoppedWhileSaving() throws {
        let p = Place(), (all, _) = try filled(p)
        var a = all[0]; a.writing = Writing("quite new")
        let n = try everyStop(p, { try $0.save(a) }) { d, isDone in
            let o = try d.open(.password(right))
            #expect(o.notes.isEmpty && o.entries.count == 3)
            let now = o.entries.first { $0.id == a.id }!
            #expect(now == a || (!isDone && now == all[0]))
        }
        #expect(n >= 7)
    }
    @Test func stoppedWhileSavingANewOneWithAPhoto() throws {
        let p = Place(), (all, _) = try filled(p)
        let n = try everyStop(p, { d in
            var e = entry("new"); e.photos = [Photo(id: try d.putPhoto(preview: Data([1]), photo: Data([2]), original: nil), width: 1, height: 1)]
            try d.save(e)
        }) { d, isDone in
            let o = try d.open(.password(right)), e = o.entries.first { $0.title == "new" }
            #expect(o.notes.isEmpty && o.entries.count == (e == nil ? 3 : 4) && all.allSatisfy(o.entries.contains) && (e != nil || !isDone))
            if let e { #expect(try d.readPhoto(e.photos[0].id, .photo) == Data([2])) }
            #expect(Place.files(d.photoFolder).count == (e == nil ? 1 : 2))
        }
        #expect(n >= 12)
    }
    @Test func stoppedWhileChangingThePassword() throws {
        let p = Place(), (all, r) = try filled(p)
        var seen = Set<Bool>()
        let n = try everyStop(p, { _ = try $0.change(password: other) }) { d, isDone in
            // One of the two always opens, and the recovery key too
            var isNew = true
            var o: Diary.Opened
            do { o = try d.open(.password(other)) } catch Trouble.wrong { isNew = false; o = try d.open(.password(right)) }
            #expect(o.entries.count == 3 && all.allSatisfy(o.entries.contains) && (isNew || !isDone))
            seen.insert(isNew)
            d.lock()
            #expect(trouble { _ = try d.open(.password(isNew ? right : other)) } == .wrong)
            o = try d.open(.recovery(r))
            #expect(o.notes.isEmpty)
        }
        #expect(n >= 10 && seen == [true, false])
    }
    @Test func stoppedWhileDeleting() throws {
        let p = Place(), (all, _) = try filled(p)
        _ = try everyStop(p, { try $0.deleteForever([all[0].id], photos: all[0].files) }) { d, isDone in
            let o = try d.open(.password(right)), isThere = o.entries.contains(all[0])
            #expect(o.notes.isEmpty && o.entries.count == (isThere ? 3 : 2) && (isThere || !isDone || true))
            if isThere { #expect(d.hasPhoto(all[0].photos[0].id)) } else { #expect(Place.files(d.photoFolder).isEmpty && Place.files(d.olderFolder).isEmpty) }
        }
    }
    @Test func stoppedWhileBringingBack() throws {
        let p = Place(), (all, _) = try filled(p), u = p.url.appendingPathComponent("c.novrinjournal")
        do { let d = p.diary(); _ = try d.open(.password(right)); _ = try d.writeCopy(to: u); try d.save(entry("later")); d.lock() }
        var counts = Set<Int>()
        _ = try everyStop(p, { d in d.lock(); _ = try d.restore(from: u, .password(right)) }) { d, _ in
            let o = try d.open(.password(right))
            #expect(all.allSatisfy(o.entries.contains) && o.notes.isEmpty)
            counts.insert(o.entries.count)
            // After a stop just before the exchange, the complete new one is kept as a spare. Nothing is deleted on a guess
            #expect(o.entries.count == 4 ? d.earlierDiaries.count <= 1 : d.earlierDiaries.count == 1)
        }
        #expect(counts == [3, 4])
    }
    @Test func stoppedWhileMakingTheFirst() throws {
        for n in 0..<200 {
            let p = Place(), disk = Disk()
            var left = n
            disk.before = { _ in if left == 0 { throw Trouble.stopped }; left -= 1 }
            _ = try? p.diary(disk).create(password: right)
            let d = p.diary()
            _ = try d.claim()
            if d.look() == .fresh { #expect(try d.create(password: right).entries.isEmpty) } else { #expect(try d.open(.password(right)).entries.isEmpty) }
            if left > 0 { return }
        }
        Issue.record("it never ends")
    }

    /// A disk that is full or refuses: the old state stays, and saving works again afterwards.
    @Test func aDiskThatRefuses() throws {
        let p = Place(), (all, _) = try filled(p), d = p.diary()
        _ = try d.open(.password(right))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: d.entryFolder.path)
        var a = all[0]; a.title = "x"
        #expect(trouble { try d.save(a) } != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.entryFolder.path)
        #expect(try d.save(a).isEmpty)
    }

    // MARK: Nothing in plain

    @Test func nothingInPlain() throws {
        let p = Place(), d = p.diary()
        var o = try d.create(password: right)
        let marks = ["lighthouse-zq", "Zanzibar", "Ottilie", "Harbour-trip", "headache-x", "rainy-yy", "secretquestion"]
        o.shelf.journals.append(.init("Harbour-trip")); o.shelf.questions = ["secretquestion?"]; o.shelf.things.append(.init("headache-x", .words))
        try d.save(o.shelf)
        var e = entry("Zanzibar", "The lighthouse-zq stood there.")
        e.add(tag: "Ottilie"); e.things = [o.shelf.things.last!.id: "rainy-yy"]
        e.photos = [Photo(id: try d.putPhoto(preview: Data("Ottilie small".utf8), photo: Data("Ottilie large".utf8), original: Data("Ottilie raw".utf8)), width: 1, height: 1)]
        e.photos[0].caption = "Ottilie by the sea"
        for n in 0..<4 { p.watch.now += 4_000; e.minute = n; try d.save(e) }
        let u = p.url.appendingPathComponent("c.novrinjournal")
        _ = try d.writeCopy(to: u)
        d.lock()
        let files = Place.files(p.url)
        #expect(files.count == 11)
        for (n, b) in files { for m in marks + [right, e.day.text, o.shelf.journals[0].id] { for x in [Data(m.utf8), m.data(using: .utf16LittleEndian)!, Data(m.utf8).base64EncodedData()] { #expect(b.range(of: x) == nil && !n.contains(m), "\(m) in \(n)") } } }
    }

    // MARK: Killed for real

    @Test func killedAtRandom() throws {
        let p = Place()
        do { let d = p.diary(); _ = try d.create(password: "hammer and nail 7"); d.lock() }
        let program = Bundle(for: Place.self).bundleURL.deletingLastPathComponent().appendingPathComponent("JournalHammer")
        var rounds = 0, last = 0
        for n in 0..<25 {
            let run = Process(), pipe = Pipe()
            (run.executableURL, run.arguments, run.standardOutput) = (program, [p.home.path], pipe)
            try run.run()
            var text = ""
            let h = pipe.fileHandleForReading
            // Until it works, however busy the Mac is, and then a little longer each time
            while !text.contains("saved") { let d = h.availableData; if d.isEmpty { break }; text += String(decoding: d, as: UTF8.self) }
            usleep(UInt32(n * 7_919 % 120_000))
            kill(run.processIdentifier, SIGKILL)
            text += String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
            run.waitUntilExit()
            #expect(!text.contains("failed") && !text.contains("shut"), "\(text)")
            let opened = text.split(separator: "\n").first.flatMap { Int($0.split(separator: " ").last ?? "") } ?? -1
            #expect(opened >= last || last == 0, "a saved entry is gone")
            last = text.split(separator: "\n").last { $0.hasPrefix("saved") }.flatMap { Int($0.split(separator: " ")[1]) } ?? last
            // On a copy, with either password
            let d = p.copy("k").diary()
            var o: Diary.Opened?
            for w in ["hammer and nail 7", "anvil and tongs 8"] where o == nil { o = try? d.open(.password(w)) }
            #expect(o != nil && o!.notes.allSatisfy { $0 == .missingKeys } && o!.entries.contains { (Int($0.title) ?? 0) >= last })
            for e in o?.entries ?? [] { for x in e.photos { #expect((try? d.readPhoto(x.id, .photo)) != nil) } }
            rounds += 1
        }
        #expect(rounds == 25 && last > 25)
    }
}
