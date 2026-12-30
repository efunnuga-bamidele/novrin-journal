import CryptoKit
import Foundation

/// Texts from outside become entries. The files stay as they are. All of it is slow and may be on a server.
public enum Import {
    /// An entry that is ready but not yet in the diary, and the files of its photos.
    public struct Found: Sendable { public var entry: Entry, photos: [URL], mustBe: [String?] = [], captions: [String] = [] }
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
                        if bad > 0 { r.problems.append("\(bad) entries in “\(f.lastPathComponent)” have no readable date and are left out.") }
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
        // The head between two lines of ---
        if body.hasPrefix("---\n"), let end = body.range(of: "\n---\n", range: body.index(body.startIndex, offsetBy: 3)..<(body.index(body.startIndex, offsetBy: 20_000, limitedBy: body.endIndex) ?? body.endIndex)) {
            var list = ""
            for l in body[body.index(body.startIndex, offsetBy: 4)..<Swift.max(end.lowerBound, body.index(body.startIndex, offsetBy: 4))].split(separator: "\n") {
                if l.hasPrefix("- ") || l.hasPrefix("  - ") { if list == "tags" { e.add(tag: value(l.drop { $0 == " " || $0 == "-" })) }; continue }
                guard let c = l.firstIndex(of: ":") else { continue }
                let k = l[..<c].trimmingCharacters(in: .whitespaces).lowercased(), v = value(l[l.index(after: c)...])
                list = k
                switch k {
                case "date", "created", "day":
                    if let d = Day(text: String(v.prefix(10))) { e.day = d; e.minute = minute(String(v.dropFirst(11))) ?? (k == "date" ? 720 : e.minute) }
                case "time": if let m = minute(v) { e.minute = m }
                case "title": title = v
                case "tags": for t in v.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: ",") { e.add(tag: value(t)) }
                case "mood": e.mood = Mood.allCases.first { $0.title.lowercased() == v.lowercased() || String($0.rawValue) == v }
                case "favourite", "favorite", "starred": e.isFavourite = ["true", "yes", "1"].contains(v.lowercased())
                default: break
                }
            }
            body = String(body[end.upperBound...])
        }
        var photos: [URL] = [], captions: [String] = []
        if !isPlain { body = pictures(body) { address, caption in
            guard photos.count < Limits.photos, let u = inside(address, file.deletingLastPathComponent()) else { return false }
            photos.append(u); captions.append(caption)
            return true
        } }
        e.writing = isPlain ? Writing(body.trimmingCharacters(in: .newlines)) : Writing(markdown: body)
        // A first heading that says the same as the title, or is the title
        if !isPlain, title.isEmpty || title == name, let p = e.writing.paragraphs.first, p.kind == .heading {
            title = p.pieces.map(\.text).joined()
            e.writing = Writing(paragraphs: Array(e.writing.paragraphs.dropFirst()))
        }
        e.title = String(title.prefix(500))
        guard e.writing.length <= Limits.text else { throw Trouble.tooLarge("It is too long for one entry.") }
        return Found(entry: e, photos: photos, captions: captions)
    }
    private static func value(_ s: some StringProtocol) -> String { let t = s.trimmingCharacters(in: .whitespaces); return t.count > 1 && t.first == "\"" && t.last == "\"" ? String(t.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\") : t }

    /// Takes `![caption](address)` out of the text wherever `take` says yes. One pass: no sign is looked at twice.
    static func pictures(_ s: String, _ take: (String, String) -> Bool) -> String {
        guard s.contains("![") else { return s }
        let u = Array(s.utf8), n = u.count
        func text(_ r: Range<Int>) -> String { String(decoding: u[r], as: UTF8.self) }
        var out: [UInt8] = [], i = 0, middle = 0, end = 0
        while i < n {
            guard u[i] == 33, i + 1 < n, u[i + 1] == 91 else { out.append(u[i]); i += 1; continue }
            // The next “](” and the next “)” only ever move on
            middle = max(middle, i + 2)
            while middle < n, !(u[middle] == 93 && middle + 1 < n && u[middle + 1] == 40) { middle += 1 }
            end = max(end, middle + 2)
            while end < n, u[end] != 41 { end += 1 }
            guard end < n, end - i <= 4_000 else { out += u[i...i + 1]; i += 2; continue }
            var address = text(middle + 2..<end).trimmingCharacters(in: .whitespaces)
            if address.hasPrefix("<"), address.hasSuffix(">") { address = String(address.dropFirst().dropLast()) }
            if !take(address, text(i + 2..<middle).replacingOccurrences(of: "\\", with: "")) { out += u[i...end] }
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
            for t in (i.tags ?? []).prefix(100) { e.add(tag: t) }
            // Photos, films and sounds stand in the text as addresses of Day One itself
            e.writing = Writing(markdown: pictures(i.text ?? "") { a, _ in a.hasPrefix("dayone-moment:") })
            if let p = e.writing.paragraphs.first, p.kind == .heading {
                e.title = String(p.pieces.map(\.text).joined().prefix(500))
                e.writing = Writing(paragraphs: Array(e.writing.paragraphs.dropFirst()))
            }
            var f = Found(entry: e, photos: [])
            for p in (i.photos ?? []).prefix(Limits.photos) {
                guard let m = p.md5?.lowercased(), Data(hex: m, count: 16) != nil else { continue }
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
