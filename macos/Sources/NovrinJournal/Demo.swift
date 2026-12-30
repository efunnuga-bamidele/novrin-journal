#if DEBUG
import AppKit
import JournalCore
import NovrinKit
import SwiftUI

/// `NOVRIN_DEMO=1`, a picture or the self-test: an invented diary in a folder of its own, with a clipboard of its own. The password is `demo of the journal`.
@MainActor enum Demo {
    private static let e = ProcessInfo.processInfo.environment
    static let password = "demo of the journal"
    static let folder: AppFolder? = {
        if let own = SelfTest.folder { return AppFolder(url: own.appendingPathComponent("data", isDirectory: true)) }
        guard e["NOVRIN_DEMO"] != nil || e["NOVRIN_SNAPSHOT"] != nil else { return nil }
        return AppFolder(url: FileManager.default.temporaryDirectory.appendingPathComponent("novrin-journal-demo-\(getpid())", isDirectory: true))
    }()
    static let board = NSPasteboard(name: .init("org.novrin.journal.demo.\(getpid())"))
    /// The 9th of December 2026, in the evening.
    static let world = World(now: { Date(timeIntervalSince1970: 1_796_845_200) }, zone: { TimeZone(identifier: "Europe/London")! }, rounds: 10_000)
    /// Only ever the folder made above.
    static func cleanUp() { board.releaseGlobally(); if SelfTest.folder == nil, let f = folder?.url, f.lastPathComponent.hasPrefix("novrin-journal-demo-") { try? FileManager.default.removeItem(at: f) } }

    /// Invented landscapes, drawn here.
    static func picture(_ n: Int, _ w: Double = 1200, _ h: Double = 800) -> Data {
        let sky: [[Color]] = [[.init(red: 0.98, green: 0.72, blue: 0.5), .init(red: 0.45, green: 0.4, blue: 0.7)], [.init(red: 0.62, green: 0.82, blue: 0.95), .init(red: 0.93, green: 0.96, blue: 0.98)], [.init(red: 0.1, green: 0.13, blue: 0.32), .init(red: 0.45, green: 0.3, blue: 0.5)]]
        let land: [Color] = [.init(red: 0.22, green: 0.2, blue: 0.38), .init(red: 0.2, green: 0.45, blue: 0.35), .init(red: 0.05, green: 0.06, blue: 0.16)]
        let v = ImageRenderer(content: ZStack {
            LinearGradient(colors: sky[n % 3], startPoint: .top, endPoint: .bottom)
            Circle().fill(.white.opacity(0.85)).frame(width: 90, height: 90).position(x: w * (0.25 + 0.2 * Double(n % 3)), y: h * 0.3)
            ForEach(0..<3, id: \.self) { k in Path { p in
                let y = h * (0.55 + 0.14 * Double(k))
                p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: 0, y: y))
                for x in stride(from: 0.0, through: w, by: 20) { p.addLine(to: CGPoint(x: x, y: y + sin(x / (130 - Double(k) * 25) + Double(n * 2 + k)) * 45)) }
                p.addLine(to: CGPoint(x: w, y: h))
            }.fill(land[n % 3].opacity(0.45 + 0.25 * Double(k))) }
        }.frame(width: w, height: h))
        return NSBitmapImageRep(cgImage: v.cgImage!).representation(using: .jpeg, properties: [.compressionFactor: 0.85])!
    }
    static func fill(_ own: AppFolder) {
        let scene = e["NOVRIN_SCENE"] ?? ""
        guard scene != "fresh", SelfTest.folder == nil else { return }
        let d = Diary(home: own.url, rounds: 10_000, now: world.now), p = Pictures(program: world.reader)
        var s = try! d.create(password: password).shelf
        s.journals = [.init("My days", colour: 4), .init("Garden", colour: 1), .init("Travels", colour: 2)]
        try! d.save(s)
        let now = Int(world.now().timeIntervalSince1970), today = Day(world.now(), in: world.zone())
        func photo(_ n: Int, _ caption: String = "", tall: Bool = false) -> Photo {
            let r = try! p.clean(picture(n, tall ? 700 : 1200, tall ? 1000 : 800))
            var x = Photo(id: try! d.putPhoto(preview: r.preview, photo: r.photo, original: nil), width: r.width, height: r.height)
            x.caption = caption
            return x
        }
        func add(_ back: Int, _ h: Int, _ m: Int, _ t: String, _ md: String, journal: Int = 0, mood: Mood? = nil, tags: [String] = [], star: Bool = false, sleep: String? = nil, _ more: (inout Entry) -> Void = { _ in }) {
            var e = Entry(journal: s.journals[journal].id, day: today.adding(-back), minute: h * 60 + m, now: now - back * 86_400)
            (e.title, e.writing, e.mood, e.isFavourite) = (t, Writing(markdown: md), mood, star)
            tags.forEach { e.add(tag: $0) }
            if let sleep { e.things[s.things[0].id] = sleep }
            more(&e)
            try! d.save(e)
        }
        add(0, 18, 40, "First frost", "The garden was white this morning, every leaf with a **thin silver edge**. I stood there in slippers for far too long.\n\nThings I want to remember:\n\n- the robin on the handle of the spade\n- how *quiet* the street was\n- tea that was still hot when I came back in\n\n> Winter is not the end of the garden, it is its night.\n\nIn the evening we cooked soup from the last pumpkins. Mira laughed so hard about the lid that she had to sit down.", mood: .good, tags: ["garden", "Mira"], star: true, sleep: "7.5") { $0.photos = [photo(1, "The meadow behind the house"), photo(0), photo(2, "", tall: true)]; $0.things[s.things[2].id] = "clear, -2" }
        add(1, 21, 5, "", "Long day at work. The train was late twice, but I finished the book on the way.", mood: .between, tags: ["work"], sleep: "6")
        add(2, 8, 15, "A letter from Jonas", "He writes that the harbour is frozen and the children skate to school.", mood: .veryGood, tags: ["friends"], sleep: "8", { _ in })
        add(2, 22, 10, "", "Could not sleep. Wrote a list instead, and that helped.", mood: .low)
        add(5, 19, 0, "Bulbs are in", "Forty tulips and a row of crocus.\n\n1. red ones by the gate\n2. white ones under the pear tree", journal: 1, mood: .good, tags: ["garden"]) { $0.photos = [photo(1)] }
        add(9, 20, 30, "Concert", "Four voices and a cello in the small church.", mood: .veryGood, tags: ["music"], star: true, sleep: "7")
        add(24, 17, 45, "Three days by the sea", "Wind, wind, and a café with blue chairs.", journal: 2, mood: .veryGood, tags: ["sea"]) { $0.photos = [photo(0, "The evening of the first day"), photo(1)] }
        add(365, 20, 0, "Snow, at last", "The whole village was out with sledges. We were the slowest and the loudest.", mood: .veryGood, tags: ["winter"]) { $0.photos = [photo(2)] }
        add(1461, 7, 30, "New flat", "Boxes everywhere. Breakfast on the floor, with the good cups.", mood: .good)
        var seed: UInt64 = 7
        func dice(_ n: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(seed >> 33) % n }
        let small = ["A walk along the river.", "Bread, soup, and early to bed.", "Rain all day, and a good film.", "Called my sister.", "Tidied the shed and found the old kite.", "Market in the morning.", "A slow Sunday.", "Read in the park until it got cold."]
        for back in stride(from: 12, to: 420, by: 1) where dice(5) < 2 && !(150...205).contains(back) && back != 24 && back != 365 {
            add(back, 17 + dice(6), dice(60), "", small[dice(small.count)], mood: dice(4) == 0 ? nil : Mood(rawValue: min(5, max(1, 3 + dice(3) - (back > 300 ? 1 : 0) + dice(2) - dice(2))))!, sleep: dice(3) == 0 ? nil : String(format: "%.1f", 6 + Double(dice(25)) / 10))
        }
        add(3, 9, 0, "Shopping list", "Milk, candles, string.") { $0.deleted = now - 86_400 }
        _ = try! d.set(recovery: RecoveryKey())
        d.lock()
        p.stop()
        if scene == "damaged" { for u in d.keyFiles { try! Data("not a journal".utf8).write(to: u) } }
    }
}

/// `NOVRIN_SNAPSHOT=out.png` draws the window with the invented diary into a file and quits, without showing it.
/// `NOVRIN_SCENE` names the page, `NOVRIN_SIZE` is `1200x740` or `smallest`, `NOVRIN_LOOK` is `light` or `dark`.
@MainActor enum Snapshot {
    static func runIfAsked(_ app: AppDelegate) -> Bool {
        let e = ProcessInfo.processInfo.environment
        guard let path = e["NOVRIN_SNAPSHOT"] else { return false }
        Task {
            let m = app.model, w = app.window, scene = e["NOVRIN_SCENE"] ?? "journal"
            w.setFrameAutosaveName("")
            let size = e["NOVRIN_SIZE"] == "smallest" ? [w.contentMinSize.width, w.contentMinSize.height] : (e["NOVRIN_SIZE"] ?? "1200x740").split(separator: "x").compactMap { Double($0) }
            w.setContentSize(NSSize(width: size[0], height: size[1]))
            (w.alphaValue, w.ignoresMouseEvents) = (0, true)
            w.orderFrontRegardless()
            if !["fresh", "locked", "damaged"].contains(scene) { await m.open(.password(Demo.password)) }
            @MainActor func find(_ s: String) -> Entry { m.entries.first { $0.title.hasPrefix(s) }! }
            switch scene {
            case "journal": m.show(find("First frost").id)
            case "list": m.show(find("Bulbs").id)
            case "photo": m.show(find("First frost").id); m.viewing = m.current!.photos[0].id
            case "calendar": m.section = .calendar
            case "memories": m.section = .memories
            case "charts": m.section = .charts
            case "trash": m.section = .trash
            case "settings": m.section = .settings
            case "search": m.query = "river"
            case "export": m.show(find("First frost").id); m.question = .export(.entry(m.current!.id))
            case "key": m.section = .settings; m.makeKey()
            case "password": m.section = .settings; m.question = .password(.change)
            case "paper":
                let v = KeyPaper(RecoveryKey(), m.today), r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                Demo.cleanUp(); exit(0)
            default: break
            }
            try? await Task.sleep(for: .seconds(1.5))
            if let y = e["NOVRIN_SCROLL"].flatMap(Double.init) {
                @MainActor func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
                if let s = all(w.contentView!).first(where: { ($0.documentView?.frame.height ?? 0) > $0.frame.height + 40 }) { s.contentView.scroll(to: NSPoint(x: 0, y: y)); s.reflectScrolledClipView(s.contentView) }
                try? await Task.sleep(for: .seconds(0.4))
            }
            if let view = w.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            m.album.forget()
            Demo.cleanUp()
            exit(0)
        }
        return true
    }
}
#endif
