import CryptoKit
import Foundation

/// One way of opening: the diary key, encrypted for a password or a recovery key. Design 2.1.
struct Slot: Equatable, Sendable {
    enum Kind: UInt8 { case password = 1, recovery = 2 }
    let kind: Kind, rounds: UInt32
    let salt, nonce, wrapped, tag: Data
    private static func head(_ k: Kind, _ rounds: UInt32, _ salt: Data) -> Data { var d = Data([k.rawValue]); d.add(rounds); d.append(salt); return d }
    var bytes: Data { Self.head(kind, rounds, salt) + nonce + wrapped + tag }

    static func make(_ secret: Secret, rounds: UInt32, key: SymmetricKey, start: Data) throws -> Slot {
        let (kind, bytes) = parts(secret), salt = Crypto.random(32), slow = try Crypto.slowKey(bytes, salt: salt, rounds: rounds)
        let s = try key.withUnsafeBytes { try Crypto.seal(Data($0), slow, start + head(kind, rounds, salt)) }
        let slot = Slot(kind: kind, rounds: rounds, salt: salt, nonce: s.nonce, wrapped: s.text, tag: s.tag)
        // The secret itself has to open it before it may replace anything
        guard try slot.open(secret, start: start).withUnsafeBytes({ Data($0) }) == key.withUnsafeBytes({ Data($0) }) else { throw Trouble.damaged }
        return slot
    }
    static func parts(_ s: Secret) -> (Kind, Data) { switch s { case .password(let p): (.password, Password.bytes(p)); case .recovery(let k): (.recovery, Data(k.secret.utf8)) } }
    static func read(_ r: inout Reader) throws -> Slot {
        guard let kind = Kind(rawValue: try r.u8()) else { throw Trouble.damaged }
        let rounds = try r.u32()
        guard Limits.rounds.contains(rounds) else { throw Trouble.damaged }
        return Slot(kind: kind, rounds: rounds, salt: try r.take(32), nonce: try r.take(12), wrapped: try r.take(32), tag: try r.take(16))
    }
    func open(_ secret: Secret, start: Data) throws -> SymmetricKey {
        let slow = try Crypto.slowKey(Self.parts(secret).1, salt: salt, rounds: rounds)
        guard let k = try? Crypto.open(nonce: nonce, text: wrapped, tag: tag, slow, start + Self.head(kind, rounds, salt)) else { throw Trouble.wrong }
        return SymmetricKey(data: k)
    }
}

/// `keys.njk`. Design 2.1.
struct KeyFile: Sendable, Equatable {
    static let magic = Data("NOVRINJK".utf8), most = 10_000
    let id: Data, revision: UInt64, slots: [Slot], bytes: Data
    private let signed: Data, mac: Data

    private static func start(_ id: Data) -> Data { var d = magic; d.add(UInt32(1)); return d + id }
    static func sealKey(_ k: SymmetricKey) -> SymmetricKey { Crypto.key(k, "keys") }

    init(_ d: Data) throws {
        var r = Reader(d)
        guard d.count > 64 + 37, try r.take(8) == Self.magic else { throw Trouble.damaged }
        guard Data(SHA256.hash(data: d.prefix(d.count - 32))) == d.suffix(32) else { throw Trouble.damaged }
        guard try r.u32() == 1 else { throw Trouble.newer }
        id = try r.take(16)
        revision = try r.u64()
        let n = try r.u8()
        guard revision > 0, (1...2).contains(n) else { throw Trouble.damaged }
        slots = try (0..<n).map { _ in try Slot.read(&r) }
        guard slots.map(\.kind) == (n == 1 ? [.password] : [.password, .recovery]) else { throw Trouble.damaged }
        signed = Data(d.prefix(r.at - d.startIndex))
        mac = try r.take(32)
        guard r.left == 32 else { throw Trouble.damaged }
        bytes = d
    }
    static func make(id: Data, revision: UInt64, slots: [Slot], key: SymmetricKey) throws -> KeyFile {
        var d = start(id)
        d.add(revision)
        d.append(UInt8(slots.count))
        slots.forEach { d.append($0.bytes) }
        d.append(Data(HMAC<SHA256>.authenticationCode(for: d, using: sealKey(key))))
        d.append(Data(SHA256.hash(data: d)))
        let f = try KeyFile(d)
        guard f.isRight(key) else { throw Trouble.damaged }
        return f
    }
    static func slot(_ s: Secret, rounds: UInt32, id: Data, key: SymmetricKey) throws -> Slot { try Slot.make(s, rounds: rounds, key: key, start: start(id)) }
    func isRight(_ k: SymmetricKey) -> Bool { HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: signed, using: Self.sealKey(k)) }
    func has(_ k: Slot.Kind) -> Bool { slots.contains { $0.kind == k } }
    /// Slow. `wrong` when the secret does not fit.
    func key(_ s: Secret) throws -> SymmetricKey {
        guard let slot = slots.first(where: { $0.kind == Slot.parts(s).0 }) else { throw Trouble.wrong }
        let k = try slot.open(s, start: Self.start(id))
        guard isRight(k) else { throw Trouble.damaged }
        return k
    }
}

/// An entry, the shelf or the list, each with a key of its own. Design 2.2.
enum Sealed {
    enum Kind: UInt8 { case entry = 1, shelf, list }
    static let magic = Data("NOVRINJE".utf8), none = String(repeating: "0", count: 32), extra = 81
    struct Head: Equatable { let kind: Kind, diary: Data, id: ID, revision: UInt64, nonce: Data }

    static func head(_ d: Data) throws -> Head {
        var r = Reader(d)
        guard d.count >= extra, try r.take(8) == magic else { throw Trouble.damaged }
        guard try r.u32() == 1 else { throw Trouble.newer }
        guard let kind = Kind(rawValue: try r.u8()) else { throw Trouble.damaged }
        return Head(kind: kind, diary: try r.take(16), id: try r.take(16).hex, revision: try r.u64(), nonce: try r.take(12))
    }
    private static func key(_ k: SymmetricKey, _ kind: Kind, _ id: Data) -> SymmetricKey { Crypto.key(k, "file", Data([kind.rawValue]) + id) }
    static func make(_ content: Data, _ kind: Kind, id: ID, revision: UInt64, diary: Data, key k: SymmetricKey) throws -> Data {
        guard let i = Data(hex: id, count: 16) else { throw Trouble.damaged }
        var d = magic
        d.add(UInt32(1)); d.append(kind.rawValue); d.append(diary); d.append(i); d.add(revision)
        let s = try Crypto.seal(Crypto.pack(content, to: Limits.entryStep), key(k, kind, i), d)
        let all = d + s.nonce + s.text + s.tag
        guard all.count <= Limits.sealed else { throw Trouble.tooLarge("This is too much text for one entry.") }
        // Opened again before it may replace anything
        guard try open(all, kind, id: id, diary: diary, key: k).content == content else { throw Trouble.damaged }
        return all
    }
    static func open(_ d: Data, _ kind: Kind, id: ID, diary: Data, key k: SymmetricKey) throws -> (content: Data, head: Head) {
        let h = try head(d)
        guard h.kind == kind, h.id == id, h.diary == diary, let i = Data(hex: id, count: 16) else { throw Trouble.damaged }
        let s = d.startIndex
        guard let plain = try? Crypto.open(nonce: h.nonce, text: d[(s + 65)..<(d.endIndex - 16)], tag: d.suffix(16), key(k, kind, i), d.prefix(53)) else { throw Trouble.damaged }
        return (try Crypto.unpack(plain, multiple: Limits.entryStep), h)
    }
}

/// `photos/….njp`. Design 2.3.
enum PhotoFile {
    static let magic = Data("NOVRINJP".utf8)
    enum Part: UInt8 { case preview = 0, photo, original }
    private static func step(_ n: Int) -> Int { n == 0 ? Limits.previewStep : Limits.photoStep }
    private static func key(_ k: SymmetricKey, _ n: Int, _ id: Data) -> SymmetricKey { Crypto.key(k, "photo", Data([UInt8(n)]) + id) }

    static func make(_ parts: [Data], id: ID, diary: Data, key k: SymmetricKey) throws -> Data {
        guard (2...3).contains(parts.count), let i = Data(hex: id, count: 16) else { throw Trouble.damaged }
        let packed = parts.enumerated().map { Crypto.pack($1, to: step($0)) }
        var head = magic
        head.add(UInt32(1)); head.append(diary); head.append(i); head.append(UInt8(parts.count))
        packed.forEach { head.add(UInt64($0.count)) }
        var out = head
        for (n, p) in packed.enumerated() { let s = try Crypto.seal(p, key(k, n, i), head + Data([UInt8(n)])); out.append(s.nonce); out.append(s.text); out.append(s.tag) }
        return out
    }
    /// The start of the file and where each part lies.
    struct Map { let head: Data, parts: [Range<Int>] }
    static let headMost = 45 + 3 * 8
    static func map(_ first: Data, size: Int, id: ID, diary: Data) throws -> Map {
        var r = Reader(first)
        guard try r.take(8) == magic else { throw Trouble.damaged }
        guard try r.u32() == 1 else { throw Trouble.newer }
        guard try r.take(16) == diary, try r.take(16).hex == id else { throw Trouble.damaged }
        let n = Int(try r.u8())
        guard (2...3).contains(n) else { throw Trouble.damaged }
        var at = 45 + 8 * n, parts: [Range<Int>] = []
        for _ in 0..<n {
            let l = try r.u64()
            guard l <= UInt64(Limits.photoSealed) else { throw Trouble.damaged }
            parts.append(at..<at + Int(l) + 28)
            at += Int(l) + 28
        }
        guard at == size else { throw Trouble.damaged }
        return Map(head: Data(first.prefix(45 + 8 * n)), parts: parts)
    }
    static func open(_ sealed: Data, _ p: Part, _ m: Map, id: ID, key k: SymmetricKey) throws -> Data {
        let n = Int(p.rawValue)
        guard n < m.parts.count, sealed.count == m.parts[n].count, let i = Data(hex: id, count: 16) else { throw Trouble.damaged }
        guard let plain = try? Crypto.open(nonce: sealed.prefix(12), text: sealed.dropFirst(12).dropLast(16), tag: sealed.suffix(16), key(k, n, i), m.head + Data([p.rawValue])) else { throw Trouble.damaged }
        return try Crypto.unpack(plain, multiple: step(n))
    }
    /// Opens every part.
    static func check(_ d: Data, id: ID, diary: Data, key: SymmetricKey) throws -> [Data] {
        let m = try map(d.prefix(headMost), size: d.count, id: id, diary: diary)
        return try m.parts.enumerated().map { n, r in try open(d[(d.startIndex + r.lowerBound)..<(d.startIndex + r.upperBound)], Part(rawValue: UInt8(n))!, m, id: id, key: key) }
    }
}
