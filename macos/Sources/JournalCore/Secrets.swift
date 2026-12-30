import CryptoKit
import Foundation

/// How a diary is opened.
public enum Secret: Sendable { case password(String), recovery(RecoveryKey) }

/// 160 random bits that a person can copy from paper.
public struct RecoveryKey: Sendable, Equatable {
    static let letters = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    /// The 32 letters that count.
    public let secret: String
    public init() { secret = Self.write(Crypto.random(20)) }

    private static func write(_ d: Data) -> String {
        var out = "", bits: UInt64 = 0, n = 0
        for b in d {
            bits = bits << 8 | UInt64(b)
            n += 8
            while n >= 5 { n -= 5; out.append(letters[Int(bits >> UInt64(n) & 31)]) }
            bits &= 31
        }
        return out
    }
    private static func check(_ s: String) -> String { String(write(Data(SHA256.hash(data: Data(s.utf8)))).prefix(4)) }

    /// Nine groups of four.
    public var text: String {
        let all = Array(secret + Self.check(secret))
        return stride(from: 0, to: all.count, by: 4).map { String(all[$0..<$0 + 4]) }.joined(separator: "-")
    }
    /// What was typed from paper; nil when letters are missing or wrong.
    public init?(typed: String) {
        var t = ""
        for c in typed.uppercased() where !c.isWhitespace && !"-–—‑".contains(c) {
            let l: Character = switch c { case "O": "0"; case "I", "L": "1"; default: c }
            guard Self.letters.contains(l) else { return nil }
            t.append(l)
        }
        guard t.count == 36 else { return nil }
        secret = String(t.prefix(32))
        guard Self.check(secret) == t.suffix(4) else { return nil }
    }
}

public enum Password {
    public static let least = 10
    /// Why it is not taken, in words for the user.
    public static func problem(_ p: String) -> String? {
        if p.count < least { return "At least \(least) characters." }
        if Set(p.lowercased()).count < 5 { return "Too uniform. Use more different characters." }
        let l = p.lowercased().filter(\.isLetter), all = p.lowercased()
        let known = ["password", "passwort", "qwerty", "qwertz", "letmein", "iloveyou", "welcome", "administrator", "novrinjournal", "mydiary", "diary", "changeme"]
        if known.contains(where: { l == $0 || l == $0 + $0 }) || known.contains(where: { all.hasPrefix($0) && p.count < $0.count + 5 }) { return "This is one of the first that is tried. Choose another one." }
        for run in ["01234567890123456789", "98765432109876543210", "abcdefghijklmnopqrstuvwxyz", "qwertyuiopasdfghjklzxcvbnm", "qwertzuiopasdfghjklyxcvbnm"] where run.contains(all) { return "This is one of the first that is tried. Choose another one." }
        return nil
    }
    /// Five groups of five letters that can be spoken: 80 random bits.
    public static func suggestion() -> String {
        let c = Array("bdfghjklmnprstvz"), v = Array("aiou")
        let d = Array(Crypto.random(10))
        return stride(from: 0, to: 10, by: 2).map { i in
            let w = Int(d[i]) << 8 | Int(d[i + 1])
            return String([c[w >> 12 & 15], v[w >> 10 & 3], c[w >> 6 & 15], v[w >> 4 & 3], c[w & 15]])
        }.joined(separator: "-")
    }
    /// The same letters give the same bytes, however the keyboard made them.
    static func bytes(_ p: String) -> Data { Data(p.precomposedStringWithCanonicalMapping.utf8) }
}
