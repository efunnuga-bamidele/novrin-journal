import CryptoKit
import Foundation

/// Texts from outside become entries. The files stay as they are. All of it is slow and may be on a server.
public enum Import {
    /// An entry that is ready but not yet in the diary, and the files of its photos.
    public struct Found: Sendable { public var entry: Entry, photos: [URL], mustBe: [String?] = [], captions: [String] = []
        /// Names and values that have no place in an entry. They may fit the small things that this diary notes; else they belong into the text.
        public var rest: [(String, String)] = []
    }
    public struct Result: Sendable { public var found: [Found] = [], problems: [String] = [], isDayOne = false }

    static func text(_ d: Data) -> String? {
        if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) { return String(data: d, encoding: .utf16) }
        let u = d.starts(with: [0xEF, 0xBB, 0xBF]) ? d.dropFirst(3) : d
        // A file full of zeros is no text
        if u.prefix(4_096).contains(0) { return nil }
        return String(data: u, encoding: .utf8) ?? String(data: u, encoding: .windowsCP1252)
    }

    /// Files and folders that the user chose.
    public static func read(_ urls: [URL], journal: ID, zone: TimeZone, now: Int, stop: () -> Bool = { false }) throws -> Result {
        var files: [URL] = [], r = Result()
        for u in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isFolder) else { r.problems.append("“\(u.lastPathComponent)” is not there."); continue }
            guard isFolder.boolValue else { files.append(u); continue }
            var seen = 0
            let all = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let f = all?.nextObject() as? URL {
                seen += 1
                if stop() { throw Trouble.stopped }
                guard seen <= 200_000, files.count <= Limits.importFiles else { throw Trouble.tooLarge("There are too many files. Up to \(Limits.importFiles) texts can come in at a time.") }
                if ["md", "markdown", "txt", "json"].contains(f.pathExtension.lowercased()), (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { files.append(f) }
            }
        }
        guard files.count <= Limits.importFiles else { throw Trouble.tooLarge("There are too many files. Up to \(Limits.importFiles) texts can come in at a time.") }
        for f in files.sorted(by: { $0.path < $1.path }) {
            if stop() { throw Trouble.stopped }
            do {
                try autoreleasepool {
                    if f.pathExtension.lowercased() == "json" {
                        guard let d = try Disk.read(f, most: Limits.jsonFile) else { throw Trouble.missing }
                        let (all, bad) = try dayOne(d, folder: f.deletingLastPathComponent(), journal: journal, now: now, stop: stop)
                        r.found += all
                        r.isDayOne = true
                        if bad > 0 { r.problems.append("\(bad) entries in “\(f.lastPathComponent)” are left out, because they are too long or have no date that can be read.") }
                    } else {
                        guard let d = try Disk.read(f, most: Limits.textFile) else { throw Trouble.missing }
                        guard let t = text(d) else { throw Trouble.unreadable("It is not a text.") }
                        let made = (try? FileManager.default.attributesOfItem(atPath: f.path)[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: Double(now))
                        r.found.append(try markdown(t, file: f, made: made, journal: journal, zone: zone, now: now))
                    }
                }
            } catch Trouble.stopped { throw Trouble.stopped } catch { r.problems.append("“\(f.lastPathComponent)” was left out. \(error.localizedDescription)") }
            guard r.found.count <= Limits.entries else { throw Trouble.tooLarge("There are too many entries.") }
        }
        return r
    }

    /// Day and minute on the wall there.
    public static func wall(_ d: Date, _ z: TimeZone) -> (Day, Int) {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = z
        let p = c.dateComponents([.hour, .minute], from: d)
        return (Day(d, in: z), p.hour! * 60 + p.minute!)
    }
    private static func minute(_ s: String) -> Int? {
        let p = s.prefix(5).split(separator: ":")
        guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    static func markdown(_ text: String, file: URL, made: Date, journal: ID, zone: TimeZone, now: Int) throws -> Found {
        var (day, min) = wall(made, zone), body = text.replacingOccurrences(of: "\r\n", with: "\n")
        let name = file.deletingPathExtension().lastPathComponent, isPlain = file.pathExtension.lowercased() == "txt"
        var title = name
        if let d = Day(text: String(name.prefix(10))) {
            (day, min) = (d, 720)
            title = name.dropFirst(10).trimmingCharacters(in: CharacterSet(charactersIn: " -_–"))
            // “14.30 ” or “1430 ” after the day, as this app's own export writes it
            if let r = title.range(of: #"^\d{2}[.\-]?\d{2}(?=\s|$)"#, options: .regularExpression) {
                let n = title[r].filter(\.isNumber)
                if let h = Int(n.prefix(2)), let m = Int(n.suffix(2)), h < 24, m < 60 { min = h * 60 + m; title = title[r.upperBound...].trimmingCharacters(in: .whitespaces) }
            }
        }
        var e = Entry(journal: journal, day: day, minute: min, now: now)
        // Words of the head that have no place in an entry. None may be dropped without a word
        var rest: [(String, String)] = []
        if let (lines, after) = head(body) {
            var list = "", hasTitle = false, alone: String?
            // A name without a value and without a list after it
            func close() { if let a = alone { rest.append((a, "")) }; alone = nil }
            for l in lines {
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t == "-" { continue }
                if t.hasPrefix("- ") { alone = nil; let v = value(t.dropFirst(2)); if list != "tags" || !add(v, &e) { rest.append((list, v)) }; continue }
                let c = t.firstIndex(of: ":")!, name = value(t[..<c]), k = name.lowercased(), v = value(t[t.index(after: c)...])
                close()
                list = k
                if v.isEmpty { if !known.contains(k) { alone = name }; continue }
                var isTaken = true
                switch k {
                case "date", "created", "day":
                    if let d = Day(text: String(v.prefix(10))) { e.day = d; e.minute = minute(String(v.dropFirst(11))) ?? (k == "date" ? 720 : e.minute) } else { isTaken = false }
                case "time": if let m = minute(v) { e.minute = m } else { isTaken = false }
                case "title": if hasTitle { isTaken = false } else { (title, hasTitle) = (v, true) }
                case "tags": for t in v.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: ",") { let one = value(t); if !add(one, &e) { rest.append((k, one)) } }
                case "mood":
                    e.mood = Mood.allCases.first { $0.title.lowercased() == v.lowercased() || String($0.rawValue) == v }
                    isTaken = e.mood != nil
                case "favourite", "favorite", "starred":
                    e.isFavourite = ["true", "yes", "1"].contains(v.lowercased())
                    isTaken = e.isFavourite || ["false", "no", "0"].contains(v.lowercased())
                // The name of the journal there. All entries of an import get one of their own
                case "journal": break
                default: isTaken = false
                }
                if !isTaken { rest.append((name, v)) }
            }
            close()
            body = after
        }
        var photos: [URL] = [], captions: [String] = []
        if !isPlain { body = pictures(body) { address, caption in
            guard photos.count < Limits.photos, let u = inside(address, file.deletingLastPathComponent()) else { return nil }
            photos.append(u); captions.append(caption)
            return ""
        } }
        e.writing = isPlain ? Writing(body.trimmingCharacters(in: .newlines)) : Writing(markdown: body)
        // A first heading that says the same as the title, or is the title
        if !isPlain, title.isEmpty || title == name, let p = e.writing.paragraphs.first, p.kind == .heading, p.pieces.map(\.text).joined().count <= longest {
            title = p.pieces.map(\.text).joined()
            e.writing = Writing(paragraphs: Array(e.writing.paragraphs.dropFirst()))
        }
        if title.count <= longest { e.title = title } else { e.writing = Writing(paragraphs: [(.plain, [Writing.Piece(text: title, style: [])])] + e.writing.paragraphs) }
        // With room for what stood in the head
        guard e.writing.length <= Limits.text - 30_000 else { throw Trouble.tooLarge("It is too long for one entry.") }
        return Found(entry: e, photos: photos, captions: captions, rest: rest)
    }
    private static let known: Set = ["date", "created", "day", "time", "title", "tags", "mood", "favourite", "favorite", "starred", "journal"]
    /// The longest title.
    private static let longest = 500
    /// The lines between two lines of ---, and the text after them. Nil when they do not all look like a head: then they are words of the diary.
    private static func head(_ s: String) -> (lines: [Substring], after: String)? {
        guard s.hasPrefix("---\n") else { return nil }
        let start = s.index(s.startIndex, offsetBy: 4), most = s.index(start, offsetBy: 20_000, limitedBy: s.endIndex) ?? s.endIndex
        var lines: [Substring] = [], at = start
        while at < most {
            let end = s[at...].firstIndex(of: "\n") ?? s.endIndex, l = s[at..<end]
            let next = end < s.endIndex ? s.index(after: end) : end
            if l == "---" { return (lines, String(s[next...])) }
            let t = l.trimmingCharacters(in: .whitespaces)
            if !(t.isEmpty || t == "-" || t.hasPrefix("- ") && !lines.isEmpty) {
                // “name: value”, and the name is short and does not stand further in
                guard l.first != " ", let c = t.firstIndex(of: ":"), c > t.startIndex, t[..<c].count <= 60, t[c...].count == 1 || t[t.index(after: c)] == " " else { return nil }
            }
            lines.append(l)
            at = next
        }
        return nil
    }
    /// False when it does not fit whole.
    private static func add(_ tag: String, _ e: inout Entry) -> Bool {
        let t = tag.trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespacesAndNewlines))
        if t.isEmpty { return true }
        guard t.count <= 60, e.tags.count < 100 else { return false }
        e.add(tag: t)
        return true
    }
    /// Words that found no place, at the end of the text.
    public static func append(_ rest: [(String, String)], to e: inout Entry) {
        if !rest.isEmpty { e.writing = Writing(paragraphs: (e.writing.isEmpty ? [] : e.writing.paragraphs) + rest.map { (.plain, [Writing.Piece(text: $0.0.isEmpty ? $0.1 : $0.1.isEmpty ? $0.0 : "\($0.0): \($0.1)", style: [])]) }) }
    }
    private static func value(_ s: some StringProtocol) -> String { let t = s.trimmingCharacters(in: .whitespaces); return t.count > 1 && t.first == "\"" && t.last == "\"" ? String(t.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\") : t }

    /// Takes `![caption](address)` out of the text wherever `take` gives something to put there. One pass: no sign is looked at twice.
    static func pictures(_ s: String, _ take: (String, String) -> String?) -> String {
        guard s.contains("![") else { return s }
        let u = Array(s.utf8), n = u.count
        func text(_ r: Range<Int>) -> String { String(decoding: u[r], as: UTF8.self) }
        var out: [UInt8] = [], i = 0, middle = 0, end = 0, line = 0, other = 0
        while i < n {
            guard u[i] == 33, i + 1 < n, u[i + 1] == 91 else { out.append(u[i]); i += 1; continue }
            // The next “](” and the next “)” only ever move on
            middle = max(middle, i + 2)
            while middle < n, !(u[middle] == 93 && middle + 1 < n && u[middle + 1] == 40) { middle += 1 }
            end = max(end, middle + 2)
            while end < n, u[end] != 41 { end += 1 }
            // All of it stands in one line, and no other picture begins in the caption: else these are words
            line = max(line, i + 2)
            while line < n, u[line] != 10 { line += 1 }
            other = max(other, i + 2)
            while other < n, !(u[other] == 33 && other + 1 < n && u[other + 1] == 91) { other += 1 }
            guard end < n, end - i <= 4_000, end < line, middle < other else { out += u[i...i + 1]; i += 2; continue }
            var address = text(middle + 2..<end).trimmingCharacters(in: .whitespaces)
            if address.hasPrefix("<"), address.hasSuffix(">") { address = String(address.dropFirst().dropLast()) }
            if let new = take(address, text(i + 2..<middle).replacingOccurrences(of: "\\", with: "")) { out += Array(new.utf8) } else { out += u[i...end] }
            i = end + 1
        }
        return String(decoding: out, as: UTF8.self)
    }
    /// A file named by a text, only when it lies in the same folder or below, also after following links.
    static func inside(_ address: String, _ folder: URL) -> URL? {
        guard !address.isEmpty, !address.hasPrefix("/"), !address.contains("://"), !address.contains("\0"), let path = address.removingPercentEncoding else { return nil }
        let u = folder.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL, top = folder.resolvingSymlinksInPath().standardizedFileURL.path
        guard u.path.hasPrefix(top + "/"), ["jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "webp", "avif", "bmp"].contains(u.pathExtension.lowercased()) else { return nil }
        return (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true ? u : nil
    }

    // MARK: Day One

    private struct Export: Decodable {
        struct Item: Decodable {
            struct Picture: Decodable { var md5: String?, type: String? }
            var creationDate: String?, modifiedDate: String?, timeZone: String?, text: String?, tags: [String]?, starred: Bool?, photos: [Picture]?
        }
        var entries: [Item]
    }
    static func dayOne(_ d: Data, folder: URL, journal: ID, now: Int, stop: () -> Bool) throws -> ([Found], bad: Int) {
        guard let x = try? JSONDecoder().decode(Export.self, from: d), !x.entries.isEmpty else { throw Trouble.unreadable("It is not an export from Day One.") }
        guard x.entries.count <= Limits.entries else { throw Trouble.tooLarge("There are too many entries.") }
        let iso = ISO8601DateFormatter()
        func time(_ s: String?) -> Date? {
            guard let s, s.utf8.count < 40 else { return nil }
            iso.formatOptions = s.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
            return iso.date(from: s)
        }
        let photoFolder = folder.appendingPathComponent("photos")
        var out: [Found] = [], bad = 0
        for i in x.entries {
            if stop() { throw Trouble.stopped }
            guard let made = time(i.creationDate), (i.text ?? "").utf16.count <= Limits.text else { bad += 1; continue }
            let (day, min) = wall(made, i.timeZone.flatMap { TimeZone(identifier: $0) } ?? TimeZone(identifier: "UTC")!)
            var e = Entry(journal: journal, day: day, minute: min, now: now)
            func whole(_ d: Date) -> Int { Int(Swift.min(4e9, Swift.max(0, d.timeIntervalSince1970))) }
            (e.created, e.changed) = (whole(made), time(i.modifiedDate).map(whole) ?? whole(made))
            e.isFavourite = i.starred ?? false
            var rest: [(String, String)] = []
            for t in i.tags ?? [] where !add(t, &e) { rest.append(("tags", t)) }
            // Photos, films and sounds stand in the text as addresses of Day One itself
            e.writing = Writing(markdown: pictures(i.text ?? "") { a, words in a.hasPrefix("dayone-moment:") ? words : nil })
            if let p = e.writing.paragraphs.first, p.kind == .heading, p.pieces.map(\.text).joined().count <= longest {
                e.title = p.pieces.map(\.text).joined()
                e.writing = Writing(paragraphs: Array(e.writing.paragraphs.dropFirst()))
            }
            guard e.writing.length + rest.reduce(0, { $0 + $1.1.utf16.count + 8 }) <= Limits.text else { bad += 1; continue }
            append(rest, to: &e)
            var f = Found(entry: e, photos: [])
            for (n, p) in (i.photos ?? []).prefix(Limits.importFiles).enumerated() {
                // Named by nothing that can be checked, or one too many: counted as not found
                guard n < Limits.photos, let m = p.md5?.lowercased(), Data(hex: m, count: 16) != nil else { f.photos.append(photoFolder.appendingPathComponent("no such photo")); f.mustBe.append(""); continue }
                let ends = [p.type?.lowercased() ?? "jpeg", "jpeg", "jpg", "png", "heic"].filter { (1...5).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isLetter } }
                let there = ends.lazy.map { photoFolder.appendingPathComponent("\(m).\($0)") }.first { FileManager.default.fileExists(atPath: $0.path) }
                f.photos.append(there ?? photoFolder.appendingPathComponent("\(m).\(ends.first ?? "jpeg")"))
                f.mustBe.append(m)
            }
            out.append(f)
        }
        return (out, bad)
    }
    /// The bytes of a photo of an import. With `mustBe` only a file with exactly this MD5, which says that it is the right one and nothing about safety.
    public static func photo(_ u: URL, mustBe: String?) throws -> Data {
        guard let d = try Disk.read(u, most: Limits.photoFile) else { throw Trouble.missing }
        if let m = mustBe, Data(Insecure.MD5.hash(data: d)).hex != m { throw Trouble.damaged }
        return d
    }
}
