import CryptoKit
import Foundation

/// The whole diary as one file. Everything in it is encrypted already. Design 2.6.
enum SafeCopy {
    static let magic = Data("NOVRINJC".utf8)
    enum Kind: UInt8 { case entry = 1, shelf, list, photo }

    /// `fill` puts in the parts and gives back the list of what is in it.
    static func write(to url: URL, keys: KeyFile, key: SymmetricKey, disk: Disk, stop: @escaping () -> Bool, progress: (Double) -> Void, fill: (_ put: @escaping (Kind, ID, Data) throws -> Void) throws -> Listing) throws {
        var parts = 0
        try disk.write(to: url, { put in
            try withoutActuallyEscaping(put) { put in
                var sum = SHA256()
                func add(_ d: Data) throws { sum.update(data: d); try put(d) }
                var head = magic
                head.add(UInt32(1))
                head.add(UInt64(keys.bytes.count))
                try add(head + keys.bytes)
                let list = try fill { kind, id, d in
                    if stop() { throw Trouble.stopped }
                    var h = Data([kind.rawValue]) + Data(hex: id, count: 16)!
                    h.add(UInt64(d.count))
                    try add(h)
                    try add(d)
                    parts += 1
                }
                let l = try Sealed.make(try JSONEncoder().encode(list), .list, id: Sealed.none, revision: 1, diary: keys.id, key: key)
                var h = Data([Kind.list.rawValue])
                h.add(UInt64(l.count))
                try add(h + l)
                try put(Data(sum.finalize()))
            }
        }, check: { new in
            var n = 0
            _ = try read(new, stop: stop, key: { k in guard k.isRight(key) else { throw Trouble.damaged }; return key }) { _, _, _ in n += 1; if n % 20 == 0 { progress(0.6 + 0.4 * Double(n) / Double(max(1, parts))) } }
        })
    }

    /// Reads and checks everything. `each` gets every part after it was opened once.
    static func read(_ url: URL, stop: () -> Bool, key open: (KeyFile) throws -> SymmetricKey, each: (Kind, ID, Data) throws -> Void) throws -> (KeyFile, SymmetricKey, Listing) {
        let r = try Stream(url)
        guard try r.take(8) == magic else { throw Trouble.damaged }
        guard try r.u32() == 1 else { throw Trouble.newer }
        let length = try r.u64()
        guard length <= UInt64(KeyFile.most) else { throw Trouble.damaged }
        let keys = try KeyFile(try r.take(length)), key = try open(keys)
        var entries: [ID: UInt64] = [:], photos = Set<ID>(), hasShelf = false
        while true {
            if stop() { throw Trouble.stopped }
            guard let kind = Kind(rawValue: try r.take(1).first!) else { throw Trouble.damaged }
            let done: Listing? = try autoreleasepool {
                let id = kind == .list ? Sealed.none : try r.take(16).hex, size = try r.u64()
                guard size <= UInt64(kind == .photo ? Limits.photoSealed : Limits.sealed) else { throw Trouble.damaged }
                let d = try r.take(size)
                switch kind {
                case .shelf:
                    guard !hasShelf, id == Sealed.none else { throw Trouble.damaged }
                    _ = try JSONDecoder().decode(Shelf.self, from: try Sealed.open(d, .shelf, id: id, diary: keys.id, key: key).content)
                    hasShelf = true
                case .entry:
                    let (c, h) = try Sealed.open(d, .entry, id: id, diary: keys.id, key: key)
                    guard entries[id] == nil, entries.count < Limits.entries * 2, try JSONDecoder().decode(Entry.self, from: c).id == id else { throw Trouble.damaged }
                    entries[id] = h.revision
                case .photo:
                    guard photos.insert(id).inserted else { throw Trouble.damaged }
                    _ = try PhotoFile.check(d, id: id, diary: keys.id, key: key)
                case .list: return try JSONDecoder().decode(Listing.self, from: try Sealed.open(d, .list, id: id, diary: keys.id, key: key).content)
                }
                try each(kind, id, d)
                return nil
            }
            guard let l = done else { continue }
            guard hasShelf, l.entries == entries, Set(l.photos ?? []) == photos else { throw Trouble.damaged }
            let sum = r.digest
            guard try r.take(32) == sum, r.left == 0 else { throw Trouble.damaged }
            return (keys, key, l)
        }
    }

    /// Reads a file in order. Not mapped into memory: a disk that is pulled out would end the app.
    private final class Stream {
        private let f: Int32, name: String
        private(set) var left: UInt64
        private var sum = SHA256()
        init(_ url: URL) throws {
            name = url.lastPathComponent
            f = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            guard f >= 0 else { throw errno == ENOENT ? Trouble.missing : Disk.fault("“\(name)” cannot be read") }
            var s = stat()
            guard fstat(f, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { close(f); throw Trouble.unreadable("“\(name)” is not a file.") }
            left = UInt64(s.st_size)
        }
        deinit { close(f) }
        var digest: Data { Data(sum.finalize()) }
        func take(_ n: UInt64) throws -> Data {
            guard n <= left else { throw Trouble.damaged }
            let d = try Disk.read(f, count: Int(n), name: name)
            left -= n
            sum.update(data: d)
            return d
        }
        func u32() throws -> UInt32 { var r = Reader(try take(4)); return try r.u32() }
        func u64() throws -> UInt64 { var r = Reader(try take(8)); return try r.u64() }
    }
}
