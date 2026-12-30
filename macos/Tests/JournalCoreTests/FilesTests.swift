import CryptoKit
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import JournalCore

let builtFolder = Bundle(for: Place.self).bundleURL.deletingLastPathComponent()
/// The program that opens pictures, as the core tests have it.
func reader(_ patience: Double = 60) -> Pictures { Pictures(program: builtFolder.appendingPathComponent("JournalHammer"), patience: patience) }

/// A photo with a place, a camera, a comment and a preview inside.
func picture(_ w: Int = 300, _ h: Int = 200, _ type: UTType = .jpeg, turned: Int = 1) -> Data {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: h / 2, width: w / 2, height: h - h / 2))
    let out = NSMutableData(), d = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, [
        kCGImagePropertyOrientation: turned,
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.85, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 2.35, kCGImagePropertyGPSLongitudeRef: "E"],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret comment", kCGImagePropertyExifDateTimeOriginal: "2026:05:03 10:00:00"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Camera of Ottilie", kCGImagePropertyTIFFModel: "M1"],
        kCGImageDestinationEmbedThumbnail: true,
    ] as CFDictionary)
    CGImageDestinationFinalize(d)
    return out as Data
}

@Suite struct PictureTests {
    @Test func nothingHiddenIsLeft() throws {
        let raw = picture()
        #expect(raw.range(of: Data("Ottilie".utf8)) != nil)
        let r = try reader().clean(raw)
        #expect(r.width == 300 && r.height == 200)
        for d in [r.photo, r.preview] {
            let p = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(d as CFData, nil)!, 0, nil) as! [CFString: Any]
            #expect(p[kCGImagePropertyGPSDictionary] == nil)
            let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            #expect(exif[kCGImagePropertyExifUserComment] == nil && exif[kCGImagePropertyExifDateTimeOriginal] == nil && tiff[kCGImagePropertyTIFFMake] == nil)
            for s in ["Ottilie", "secret comment", "2026:05"] { #expect(d.range(of: Data(s.utf8)) == nil) }
        }
    }
    @Test func uprightAndSmaller() throws {
        let p = reader()
        // Turned by a quarter: the red corner goes along
        let a = try p.open(picture(300, 200, turned: 6))
        #expect(a.width == 200 && a.height == 300)
        func red(_ d: Dots, _ x: Int, _ y: Int) -> Bool { let i = d.bytes.startIndex + (y * d.width + x) * 4; return d.bytes[i] > 200 && d.bytes[i + 1] < 80 }
        #expect(red(a, 190, 10) && !red(a, 10, 10))
        #expect(try p.open(picture(900, 300), side: 90).width == 90)
        for t in [UTType.png, .tiff, .heic, .gif] { #expect(try p.open(picture(40, 30, t)).height == 30, "\(t)") }
        #expect(try p.clean(picture(2_000, 1_000)).preview.count < 200_000)
    }
    @Test func damagedOnes() throws {
        let p = reader(), good = picture(400, 300)
        for d in [Data(), Data("no picture".utf8), good.prefix(200), Data("%PDF-1.4\n%%EOF".utf8), Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8)] { #expect(throws: Trouble.self) { _ = try p.open(d) } }
        var g = SystemRandomNumberGenerator()
        for _ in 0..<60 { var d = good; for _ in 0..<8 { d[Int.random(in: 0..<d.count, using: &g)] = UInt8.random(in: 0...255, using: &g) }; _ = try? p.open(d) }
        #expect(try p.open(good).width == 400)
    }
    @Test func aSlowOneIsEnded() throws {
        // No time at all: whatever it does is too slow
        #expect(throws: Trouble.self) { _ = try reader(0).open(picture(3_000, 3_000)) }
    }
    /// The helper cannot read a file of the user, not write one, and not reach a network.
    @Test func itIsLockedIn() throws {
        let p = Place(), u = p.url.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: u)
        func run(_ tool: String, _ a: [String]) throws -> Int32 {
            let r = Process()
            r.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            r.arguments = ["-p", Pictures.rules(tool), tool] + a
            (r.standardOutput, r.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
            try r.run(); r.waitUntilExit()
            return r.terminationStatus
        }
        let real = u.resolvingSymlinksInPath().path, full = real.hasPrefix("/private") ? real : "/private" + real
        #expect(try run("/bin/cat", ["/usr/share/dict/README"]) == 0 || run("/bin/cat", ["/System/Library/CoreServices/SystemVersion.plist"]) == 0)
        #expect(try run("/bin/cat", [full]) != 0)
        #expect(try run("/usr/bin/touch", [full + ".new"]) != 0 && !FileManager.default.fileExists(atPath: u.path + ".new"))
        #expect(try run("/usr/bin/nc", ["-z", "-w", "1", "127.0.0.1", "9"]) != 0)
    }
}

@Suite struct FilesTests {
    private let zone = TimeZone(identifier: "Europe/Berlin")!, j = String(repeating: "a", count: 32)
    private func words(_ d: Day) -> String { d.text }

    @Test func markdownFiles() throws {
        let p = Place(), f = p.url.appendingPathComponent("in")
        try FileManager.default.createDirectory(at: f.appendingPathComponent("photos"), withIntermediateDirectories: true)
        try picture().write(to: f.appendingPathComponent("photos/a b.jpg"))
        try picture().write(to: p.url.appendingPathComponent("outside.jpg"))
        try FileManager.default.createSymbolicLink(at: f.appendingPathComponent("link.jpg"), withDestinationURL: p.url.appendingPathComponent("outside.jpg"))
        func put(_ n: String, _ s: String) throws { try Data(s.utf8).write(to: f.appendingPathComponent(n)) }
        try put("2026-05-03 14.30 At sea.md", "---\ndate: 2025-01-02 08:05\ntags: [sea, \"wind\"]\nmood: Good\nfavourite: true\n---\n\nHello **you**\n\n![the \\[boat](photos/a%20b.jpg)\n![no](../outside.jpg)\n![no](link.jpg)\n![no](/etc/x.jpg)\n![no](https://example.org/a.jpg)\n")
        try put("2024-02-29.txt", "plain *as is*\n- so")
        try put("Thoughts.md", "# A title\n\nand text")
        try put("zero.txt", "a\0b")
        try put("note.rtf", "not taken")
        try put(".hidden.md", "not taken")
        let r = try Import.read([f], journal: j, zone: zone, now: 5)
        #expect(r.found.count == 3 && r.problems.count == 1 && !r.isDayOne)
        let a = r.found[1]
        #expect(a.entry.title == "At sea" && a.entry.day == Day(2025, 1, 2) && a.entry.minute == 485 && a.entry.tags == ["sea", "wind"] && a.entry.mood == .good && a.entry.isFavourite)
        #expect(a.photos.map(\.lastPathComponent) == ["a b.jpg"] && a.captions == ["the [boat"])
        #expect(a.entry.writing.text.hasPrefix("Hello you") && a.entry.writing.marks.count == 1)
        #expect(r.found[0].entry.writing.text == "plain *as is*\n- so" && r.found[0].entry.day == Day(2024, 2, 29))
        #expect(r.found[2].entry.title == "A title" && r.found[2].entry.writing.text == "and text")
    }
    @Test func hostileFiles() throws {
        for s in ["---\n", "---\n---\n", "---\n\n---\n", "---\ndate:\n---\nx", "---\ndate: 9999-99-99 99:99\n---\nx", "![", "![](", "![]()", String(repeating: "---\n", count: 50_000), "---\n:\n: :\n---\n"] {
            _ = try Import.markdown(s, file: URL(fileURLWithPath: "/tmp/x.md"), made: clock, journal: j, zone: zone, now: 1)
        }
        for s in ["", "{}", "[]", "{\"entries\":[]}", "{\"entries\":{}}", String(repeating: "[", count: 100_000)] { #expect(throws: Trouble.self) { _ = try Import.dayOne(Data(s.utf8), folder: URL(fileURLWithPath: "/tmp"), journal: j, now: 1, stop: { false }) } }
    }
    @Test func dayOne() throws {
        let p = Place(), photo = picture(), md5 = Data(Insecure.MD5.hash(data: photo)).hex
        try FileManager.default.createDirectory(at: p.url.appendingPathComponent("photos"), withIntermediateDirectories: true)
        try photo.write(to: p.url.appendingPathComponent("photos/\(md5).jpeg"))
        let wrong = String(repeating: "0", count: 32)
        try picture(9, 9).write(to: p.url.appendingPathComponent("photos/\(wrong).jpeg"))
        let json = """
        {"metadata":{"version":"1.0"},"entries":[
        {"uuid":"A","creationDate":"2020-06-01T22:30:00Z","timeZone":"Europe\\/Berlin","text":"# Title\\n\\nSome **bold**\\n\\n![](dayone-moment:\\/\\/X)","tags":["one","two"],"starred":true,"photos":[{"md5":"\(md5)","type":"jpeg","identifier":"X"},{"md5":"\(wrong)","type":"../x"}],"location":{"latitude":1}},
        {"creationDate":"no date","text":"x"},
        {"creationDate":"2021-01-01T00:00:00Z"}]}
        """
        try Data(json.utf8).write(to: p.url.appendingPathComponent("Journal.json"))
        let r = try Import.read([p.url.appendingPathComponent("Journal.json")], journal: j, zone: zone, now: 5)
        #expect(r.isDayOne && r.found.count == 2 && r.problems.count == 1)
        let e = r.found[0].entry
        // Half past midnight where it was written
        #expect(e.day == Day(2020, 6, 2) && e.minute == 30 && e.title == "Title" && e.writing.text.trimmingCharacters(in: .newlines) == "Some bold" && e.tags == ["one", "two"] && e.isFavourite)
        #expect(try Import.photo(r.found[0].photos[0], mustBe: r.found[0].mustBe[0]) == photo)
        #expect(throws: Trouble.self) { _ = try Import.photo(r.found[0].photos[1], mustBe: r.found[0].mustBe[1]) }
    }

    /// Everything that somebody can read of what came in.
    private func words(_ f: Import.Found) -> String {
        var e = f.entry
        Import.append(f.rest, to: &e)
        return ([e.title, e.writing.text] + e.tags + f.captions).joined(separator: "\n")
    }
    @Test func importLosesNoWords() throws {
        let u = URL(fileURLWithPath: "/nowhere/note.md"), long = String(repeating: "long heading ", count: 60) + "LASTWORD"
        func md(_ s: String) throws -> Import.Found { try Import.markdown(s, file: u, made: .distantPast, journal: "x", zone: zone, now: 5) }
        func one(_ s: String) throws -> Import.Found {
            let d = try JSONSerialization.data(withJSONObject: ["entries": [["creationDate": "2026-05-03T10:00:00Z", "text": s, "tags": [String(repeating: "t", count: 70) + "TAGEND"]]]])
            return try Import.dayOne(d, folder: u.deletingLastPathComponent(), journal: "x", now: 5, stop: { false }).0[0]
        }
        for f in [md, one] {
            #expect(words(try f("# \(long)\n\nrest")).contains("LASTWORD"))
            #expect(words(try f("wow![1] and then SECRETWORDS happened.\n\n![](dayone-moment://AB)")).contains("SECRETWORDS"))
            #expect(words(try f("wow![1] and SECRETWORDS ![](dayone-moment://AB) more")).contains("SECRETWORDS"))
            #expect(words(try f("```x``` LOSTWORDS here\n\nafter")).contains("LOSTWORDS here"))
            #expect(words(try f("``` INFOWORDS\ncode\n``` ENDWORDS\n~~~\n```\nafter")).contains("INFOWORDS"))
        }
        #expect(words(try one("![CAPTION of it](dayone-moment://AB)")).contains("CAPTION of it"))
        #expect(words(try one("x")).contains("TAGEND"))
        // Two lines of --- around words are no head
        let w = try md("---\nMy first words here\nand more\n---\nafter")
        #expect(w.entry.writing.text.contains("My first words here") && w.entry.writing.text.contains("after"))
        #expect(try md("---\nWe said: nothing\n  further in\n---\nafter").entry.writing.text.contains("further in"))
        // In a real one, what has no place is kept
        let h = try md("---\ntitle: \"A\"\nmood: like a KITE\nplace: HARBOUR\npeople:\n  - MIRA\ntags:\n  - sea\n---\n\nText")
        #expect(h.entry.title == "A" && h.entry.tags == ["sea"] && h.entry.writing.text.trimmingCharacters(in: .newlines) == "Text")
        #expect(h.rest.map(\.0) == ["mood", "place", "people"] && h.rest.map(\.1) == ["like a KITE", "HARBOUR", "MIRA"])
    }
    /// Signs of Markdown and words in any order: each word is there afterwards.
    @Test(arguments: 1...6) func importLosesNoWordsAtRandom(_ seed: UInt64) throws {
        struct Dice: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return s ^ (s >> 29) } }
        var g = Dice(s: seed)
        let signs = ["\n", "\n", "\n\n", " ", " ", "---\n", "\n---\n", "```", "~~~", "`", "#", "# ", "## ", "- ", "* ", "1. ", "> ", "![", "](", ")", "[", "]", "**", "*", "_", "\\", ": ", "title: ", "tags:\n", "  - ", "mood: ", "date: ", "dayone-moment://", "&nbsp;", "  \n", "\"", "[ ] "]
        for round in 0..<1_500 {
            var s = round % 3 == 0 ? "---\n" : "", n = 0
            for _ in 0..<Int.random(in: 3...30, using: &g) { if Bool.random(using: &g) { n += 1; s += "wort\(n)x" } else { s += signs.randomElement(using: &g)! } }
            let d = try JSONSerialization.data(withJSONObject: ["entries": [["creationDate": "2026-05-03T10:00:00Z", "text": s]]])
            let a = words(try Import.markdown(s, file: URL(fileURLWithPath: "/nowhere/n.md"), made: .distantPast, journal: "x", zone: zone, now: 5)), b = words(try Import.dayOne(d, folder: URL(fileURLWithPath: "/nowhere"), journal: "x", now: 5, stop: { false }).0[0])
            for k in 1..<(n + 1) {
                #expect(a.contains("wort\(k)x"), "Markdown \(k) \(s.debugDescription)")
                // An address of Day One itself is no word
                if !s.contains("dayone-moment") { #expect(b.contains("wort\(k)x"), "Day One \(k) \(s.debugDescription)") }
            }
        }
    }
    private func diary() -> (Export.Job, [ID: Data]) {
        var s = Shelf()
        s.journals = [.init("Home")]
        var a = entry("The sea: a/b", "", journal: s.journals[0].id), b = entry("", "Second 🙂 day", day: may.adding(1), journal: s.journals[0].id)
        a.writing = Writing("Head\nWe walked far\none\ntwo\nfirst\nsaid", kinds: [.heading, .plain, .bullet, .bullet, .number, .quote], marks: [.init(8, 6, .bold)])
        a.photos = [Photo(id: newID(), width: 300, height: 200), Photo(id: newID(), width: 1, height: 1)]
        a.photos[0].caption = "a [boat]"
        a.mood = .good; a.add(tag: "sea"); a.things = [s.things[0].id: "7.5"]; a.isFavourite = true
        b.created = 1
        return (Export.Job(entries: [b, a], shelf: s, form: .text, words: { $0.text }), [a.photos[0].id: picture()])
    }
    private func job(_ form: Export.Form) -> (Export.Job, (ID) throws -> Data) { var (j, p) = diary(); j.form = form; return (j, { if let d = p[$0] { return d }; throw Trouble.missing }) }

    @Test func plainText() throws {
        let p = Place(), (j, photo) = job(.text), u = p.url.appendingPathComponent("x.txt")
        #expect(try Export.write(j, to: u, photo: photo, pictures: reader()).missing == 0)
        let s = try String(contentsOf: u, encoding: .utf8)
        #expect(s.hasPrefix("2026-05-03, 10:00\nThe sea: a/b\n\nHead\nWe walked far\n• one\n• two\n1. first\n    said\n\nMood: Good\n"))
        #expect(s.contains("7.5") && s.contains("Tags: sea") && s.contains("Photos: 2, not in this text") && s.contains("Second 🙂 day"))
        #expect((try FileManager.default.contentsOfDirectory(atPath: p.url.path)) == ["x.txt"])
    }
    /// What goes out as Markdown comes in again the same.
    @Test func markdownThereAndBack() throws {
        let p = Place(), (j, photo) = job(.markdown), u = p.url.appendingPathComponent("Out")
        let (first, missing) = try Export.write(j, to: u, photo: photo, pictures: reader()), (second, _) = try Export.write(j, to: u, photo: photo, pictures: reader())
        #expect(first == u && missing == 1 && second.lastPathComponent == "Out 2")
        #expect(try FileManager.default.contentsOfDirectory(atPath: p.url.path).sorted() == ["Out", "Out 2"])
        let r = try Import.read([u], journal: "x", zone: zone, now: 5)
        #expect(r.problems.isEmpty && r.found.count == 2)
        for (f, e) in zip(r.found, j.entries) { #expect(f.entry.title == e.title && f.entry.day == e.day && f.entry.minute == e.minute && f.entry.mood == e.mood && f.entry.tags == e.tags && f.entry.isFavourite == e.isFavourite && f.entry.writing == e.writing) }
        #expect(r.found[0].photos.count == 1 && r.found[0].captions == ["a boat"])
        #expect(try Import.photo(r.found[0].photos[0], mustBe: nil) == photo(j.entries[0].photos[0].id))
    }
    @Test func pdf() throws {
        var (j, photo) = job(.pdf)
        let p = Place(), u = p.url.appendingPathComponent("x.pdf")
        j.entries[1].writing = Writing((0..<400).map { "Line \($0) of a long day by the sea" }.joined(separator: "\n") + "\n" + String(repeating: "endless ", count: 5_000))
        #expect(try Export.write(j, to: u, photo: photo, pictures: reader()).missing == 1)
        let d = try #require(PDFDocument(url: u)), s = d.string ?? ""
        for w in ["The sea: a/b", "We walked far", "Mood: Good", "Line 0 of", "Line 399 of", "endless"] { #expect(s.contains(w), "\(w)") }
        #expect(s.components(separatedBy: "endless").count == 5_001 && d.pageCount > 10)
        #expect(d.documentAttributes?[PDFDocumentAttribute.titleAttribute] == nil && d.documentAttributes?[PDFDocumentAttribute.authorAttribute] == nil)
        #expect(try Data(contentsOf: u).range(of: Data("Ottilie".utf8)) == nil)
    }
    @Test func aStoppedExportLeavesNothing() throws {
        for f in Export.Form.allCases {
            let p = Place(), (j, photo) = job(f)
            let n = Counter()
            #expect(throws: Trouble.self) { _ = try Export.write(j, to: p.url.appendingPathComponent("x"), photo: photo, pictures: reader(), stop: { n.next() > 1 }) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: p.url.path).isEmpty)
        }
    }
    /// Every step of writing an export fails once, as on a full disk: an older export stays as it was, and nobody is told that a new one is written.
    @Test func aDiskThatRefusesAnExport() throws {
        for f in [Export.Form.pdf, .text] {
            let (j, photo) = job(f), old = Data("the older one".utf8)
            let all = Counter(), whole = Disk(), first = Place()
            whole.before = { _ in _ = all.next() }
            _ = try Export.write(j, to: first.url.appendingPathComponent("x"), photo: photo, pictures: reader(), disk: whole)
            let steps = all.next() - 1
            #expect(steps > 6)
            // The first ones, the last ones, and some between
            for k in Set(Array(1...3) + Array((steps - 4)...steps) + (1...4).map { max(1, steps * $0 / 5) }).sorted() {
                let p = Place(), u = p.url.appendingPathComponent("x"), d = Disk(), n = Counter()
                try old.write(to: u)
                var isIn = false
                d.goesOn = true
                d.before = { s in if s == "flush folder" { isIn = true }; if n.next() == k { throw Trouble.unreadable("full") } }
                #expect(throws: Trouble.self, "\(f) \(k)") { _ = try Export.write(j, to: u, photo: photo, pictures: reader(), disk: d) }
                #expect(try isIn || Data(contentsOf: u) == old, "\(f) \(k)")
            }
        }
    }
    /// What a crash leaves of a copy that is not encrypted can be seen, and says what it is.
    @Test func anUnfinishedExportCanBeSeen() throws {
        for f in Export.Form.allCases {
            let p = Place(), (j, photo) = job(f)
            var seen: [String] = []
            _ = try Export.write(j, to: p.url.appendingPathComponent("x"), photo: { i in seen += try FileManager.default.contentsOfDirectory(atPath: p.url.path); return try photo(i) }, pictures: reader(), stop: { seen += (try? FileManager.default.contentsOfDirectory(atPath: p.url.path)) ?? []; return false })
            #expect(!seen.isEmpty && seen.allSatisfy { $0.hasPrefix("Unfinished export ") }, "\(f) \(seen)")
        }
    }
    /// The diary locks while the photos of the last entry are read.
    @Test func aStopInTheLastEntryLeavesNothing() throws {
        for f in [Export.Form.pdf, .markdown] {
            var (j, _) = job(f)
            let p = Place(), n = Counter()
            // The last entry is the one with two photos
            j.entries.removeAll { $0.photos.count != 2 }
            #expect(j.entries.count == 1)
            var isOff = false
            #expect(throws: Trouble.self) { _ = try Export.write(j, to: p.url.appendingPathComponent("x"), photo: { _ in if n.next() == 2 { isOff = true }; throw Trouble.notOpen }, pictures: reader(), stop: { isOff }) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: p.url.path).isEmpty)
        }
    }
    @Test func fileNames() {
        var e = entry("../a\u{0}\n" + String(repeating: "é", count: 300))
        #expect(!Export.fileName(e).contains("/") && Export.fileName(e).utf8.count <= 200 && Export.fileName(e).hasPrefix("2026-05-03 10.00 "))
        e.title = "..."
        #expect(Export.fileName(e) == "2026-05-03 10.00")
    }
}
final class Counter: @unchecked Sendable { private var n = 0; func next() -> Int { n += 1; return n } }
