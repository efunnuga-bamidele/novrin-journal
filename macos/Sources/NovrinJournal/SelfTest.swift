#if DEBUG
import AppKit
import JournalCore
import OSLog
import SwiftUI

/// `NOVRIN_SELFTEST=<empty folder>` drives the real window through its own fields, buttons, menus and keys with an invented diary, and quits. Exit code 0 when everything was right.
/// `NOVRIN_SELFTEST_PART` is `start`, `write`, `lock`, `rest`, `many` or empty for all: each part also works alone.
/// The window is transparent and takes no clicks, the clipboard is one of its own, and nothing outside the folder is touched.
@MainActor enum SelfTest {
    nonisolated static let folder = ProcessInfo.processInfo.environment["NOVRIN_SELFTEST"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    private static var bad = 0, checks = 0, started = Date.now, mayEnd = false, last = "", before: Set<String> = []
    /// None of these may stand anywhere outside the encrypted parts.
    private static let marks = ["Zanzibar", "lighthouse", "kd93zulu", "Ada Example", "yanktag", "The very last", "Boathouse"]
    private static let one = "a lamp in the harbour 9", two = "quiet otters read maps 4", three = "seven boats under snow 2"

    static func runIfAsked(_ app: AppDelegate) -> Bool {
        guard let folder else { return false }
        started = .now
        before = Set(outside())
        // Not on the main thread: it also ends an app that hangs
        DispatchQueue.global().asyncAfter(deadline: .now() + 110) { print("BAD  done within 110 s"); fflush(stdout); _exit(1) }
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didUpdateNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { n in
                let w = n.object as? NSWindow
                MainActor.assumeIsolated { if let w, w.alphaValue > 0 || !w.ignoresMouseEvents { w.alphaValue = 0; w.ignoresMouseEvents = true } }
            }
        }
        // The app's own delegate comes first: by now it has saved and locked
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                say("quitting saves the last key and locks", mayEnd && !app.model.isOpen && !app.model.diary.isOpen && disk(app)?.contains { $0.writing.text == "The very last" } == true)
                say("quitting clears the clipboard", Demo.board.string(forType: .string) == nil)
                leaks(folder)
                sum()
            }
        }
        Task { await run(app, folder); say("the app ends by itself", false); sum() }
        return true
    }
    private static func sum() -> Never {
        print(bad == 0 ? "ok   all \(checks) checks" : "BAD  \(bad) of \(checks) wrong", String(format: "in %.1f s", Date.now.timeIntervalSince(started)))
        fflush(stdout)
        exit(bad == 0 ? 0 : 1)
    }
    private static func say(_ what: String, _ ok: Bool) { checks += 1; if !ok { bad += 1 }; print(ok ? "ok  " : "BAD ", what, String(format: "(%.1f)", Date.now.timeIntervalSince(started))); fflush(stdout) }
    /// Long, since other work may keep this Mac busy; it ends as soon as the check is right.
    @discardableResult private static func wait(_ s: Double = 12, _ check: () -> Bool) async -> Bool {
        let end = Date.now + s
        while Date.now < end { if check() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return check()
    }
    private static func expect(_ what: String, _ check: () -> Bool) async { say(what, await wait(12, check)) }
    /// What stands on the disk, read from a copy by a second diary that shares nothing with the app.
    private static func disk(_ app: AppDelegate) -> [Entry]? {
        let u = folder!.appendingPathComponent("reader-\(UUID().uuidString)"), d = Diary(home: u, rounds: 10_000, now: app.model.world.now)
        defer { d.lock(); try? FileManager.default.removeItem(at: u) }
        guard (try? FileManager.default.copyItem(at: app.model.diary.home, to: u)) != nil else { return nil }
        return try? d.open(.password(last)).entries
    }

    // MARK: Traces

    /// Files in the places of macOS that carry this program's name. Only names are looked at.
    private static func outside() -> [String] {
        let l = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return ["Preferences", "Caches", "Saved Application State", "Logs", "HTTPStorages"].flatMap { p in
            ((try? FileManager.default.contentsOfDirectory(atPath: l.appendingPathComponent(p).path)) ?? []).filter { let n = $0.lowercased(); return n.contains("novrinjournal") || n.contains("novrin.journal") }.map { l.appendingPathComponent(p).appendingPathComponent($0).path }
        }
    }
    private static func leaks(_ root: URL) {
        var files: [URL] = []
        for r in [root] + outside().map({ URL(fileURLWithPath: $0) }) {
            files.append(r)
            files += (FileManager.default.enumerator(at: r, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
        }
        // What the test itself put there as the user's originals, or exported
        files.removeAll { $0.path.contains("/originals") }
        let needles = marks.flatMap { [Data($0.utf8), $0.data(using: .utf16LittleEndian)!] }
        let planted = root.appendingPathComponent("planted")
        try! Data("xx lighthouse xx".utf8).write(to: planted)
        files.append(planted)
        var found = files.filter { u in
            if marks.contains(where: { u.lastPathComponent.contains($0) }) { return true }
            guard let d = try? Data(contentsOf: u) else { return false }
            return needles.contains { d.range(of: $0) != nil }
        }
        say("the search for traces finds what is readable", found.contains(planted))
        found.removeAll { $0 == planted }
        say("no word, title or tag stands readable in \(files.count) files", found.isEmpty && files.count > 5)
        for f in found { print("     ", f.path) }
        let entries = (try? OSLogStore(scope: .currentProcessIdentifier).getEntries().map(\.composedMessage)) ?? []
        say("nor in \(entries.count) lines of the log of macOS", !entries.contains { e in marks.contains { e.contains($0) } })
        say("nor in the preferences", !marks.contains { "\(UserDefaults.standard.dictionaryRepresentation())".contains($0) })
        say("nothing new for the app in the user's Library", Set(outside()).subtracting(before).allSatisfy { $0.contains("/Preferences/") })
    }

    // MARK: The window, as VoiceOver reads it

    private static func children(_ e: AnyObject) -> [AnyObject] { (e.accessibilityChildren?() ?? []).map { $0 as AnyObject } }
    private static func strings(_ e: AnyObject) -> [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { n in
            let s = NSSelectorFromString(n)
            return e.responds(to: s) ? e.perform(s)?.takeUnretainedValue() as? String : nil
        }
    }
    private static func all(_ e: AnyObject) -> [AnyObject] { [e] + children(e).flatMap(all) }
    private static func shows(_ s: String, _ w: NSWindow) -> Bool { w.contentView.map { all($0).flatMap(strings).contains { $0.contains(s) } } ?? false }
    private static func control(_ name: String, _ w: NSWindow) -> AnyObject? {
        w.contentView.flatMap { all($0).last { let r = $0.accessibilityRole?() ?? nil; return (r == .button || r == .checkBox || r == .radioButton) && strings($0).contains(name) } }
    }
    private static func works(_ name: String, _ w: NSWindow) -> Bool { control(name, w)?.isAccessibilityEnabled?() == true }
    private static func press(_ name: String, _ w: NSWindow) async {
        guard await wait(12, { works(name, w) }) else { return say("there is “\(name)” to press", false) }
        // From the run loop, as a click comes
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { _ = control(name, w)?.accessibilityPerformPress?() } }
        try? await Task.sleep(for: .milliseconds(120))
    }
    private static func views<T: NSView>(_ v: NSView?, _ type: T.Type) -> [T] { v.map { [($0 as? T)].compactMap(\.self) + $0.subviews.flatMap { views($0, type) } } ?? [] }

    // MARK: Fields and keys

    private static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .command) async {
        // Built as the keyboard's own; it is not sent to the system
        let c = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        c.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
        if NSApp.mainMenu?.performKeyEquivalent(with: NSEvent(cgEvent: c)!) != true { say("the menu has the key \(code)", false) }
        try? await Task.sleep(for: .milliseconds(100))
    }
    private static func enter(_ text: String, _ t: NSTextView?, clears: Bool = true) async {
        if clears { t?.selectAll(nil) }
        for c in text { if c == "\n" { t?.insertNewline(nil) } else { t?.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }; try? await Task.sleep(for: .milliseconds(3)) }
        try? await Task.sleep(for: .milliseconds(80))
    }
    /// Key by key into the field with this name for VoiceOver. The last one is the one on top.
    private static func type(_ text: String, into field: String, _ w: NSWindow, enter isEntered: Bool = false) async {
        func line() -> NSTextField? { views(w.contentView, NSTextField.self).last { $0.isEditable && $0.accessibilityLabel() == field } }
        func area() -> NSTextView? { views(w.contentView, QuietTextView.self).last { !$0.isFieldEditor && $0.accessibilityLabel() == field } }
        guard await wait(12, { line() != nil || area() != nil }) else { return say("there is a field “\(field)”", false) }
        if let f = line() {
            w.makeFirstResponder(f)
            let t = f.currentEditor() as? NSTextView
            await enter(text, t)
            if isEntered { t?.doCommand(by: #selector(NSResponder.insertNewline(_:))); try? await Task.sleep(for: .milliseconds(120)) }
        } else { w.makeFirstResponder(area()); await enter(text, area()) }
    }
    private static func page(_ w: NSWindow) -> PageView? { views(w.contentView, PageView.self).last }
    /// In a menu that shows what is chosen.
    private static func choose(_ title: String, _ w: NSWindow) async {
        func find() -> (NSPopUpButton, Int)? { for p in views(w.contentView, NSPopUpButton.self).reversed() { p.menu?.update(); if let n = p.menu?.items.firstIndex(where: { $0.title == title }) { return (p, n) } }; return nil }
        guard await wait(12, { find() != nil }), let (p, n) = find() else { return say("a menu has “\(title)”", false) }
        p.menu?.performActionForItem(at: n)
        try? await Task.sleep(for: .milliseconds(120))
    }
    private static func second(_ folder: URL) -> Process {
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.environment = ProcessInfo.processInfo.environment.merging(["NOVRIN_SELFTEST": folder.path]) { $1 }
        p.standardOutput = FileHandle.nullDevice
        try! p.run()
        return p
    }

    private static func run(_ app: AppDelegate, _ root: URL) async {
        let m = app.model, w = app.window, part = ProcessInfo.processInfo.environment["NOVRIN_SELFTEST_PART"] ?? ""
        func has(_ p: String) -> Bool { part.isEmpty || part == p }
        say("nothing real is touched", m.diary.home.path.hasPrefix(root.path))
        say("the window asks to be left out of screen sharing, and says nothing in its title", w.sharingType == .none && !w.isRestorable && w.title == "Novrin Journal")
        w.setFrameAutosaveName("")
        // SwiftUI fills its tree for VoiceOver only when asked; this is for this app alone
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        (w.alphaValue, w.ignoresMouseEvents) = (0, true)
        w.makeKeyAndOrderFront(nil)
        if has("start") { await start(app, w, root) } else { await m.create(one); last = one; m.laterKey(); await wait { page(w) != nil } }
        if has("write") { await write(app, w, root) }
        if has("lock") { await lock(app, w) }
        if has("rest") { await rest(app, w, root) }
        if has("many") { await many(app, w) }

        // The last key, also with a question open
        await key(45)
        await wait { m.isNew }
        await type("The very last", into: "Entry", w)
        Clip.shared.copy("kd93zulu")
        m.question = .password(.change)
        try? await Task.sleep(for: .milliseconds(200))
        mayEnd = true
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        try? await Task.sleep(for: .seconds(15))
    }

    private static func start(_ app: AppDelegate, _ w: NSWindow, _ root: URL) async {
        let m = app.model
        await expect("first it says that nobody else can open it, and that no expert has checked it", { shows("No outside expert has checked it yet", w) && shows("Without your password or recovery key nobody can open it", w) })
        await type("short", into: "New password", w)
        await expect("a short password is refused", { shows("t least 10", w) })
        await type(one, into: "New password", w)
        await type(one, into: "The same again", w)
        say("nothing is made before the warning is confirmed", !works("Make My Journal", w) && m.phase == .fresh)
        await press("I understand: without the password or the recovery key nobody can open the journal. There is no other way in.", w)
        await press("Make My Journal", w)
        last = one
        await expect("the journal is made", { m.isOpen && disk(app)?.isEmpty == true })
        await press("Make the Key", w)
        await wait { if case .recovery = m.question { true } else { false } }
        guard case .recovery(let code)? = m.question else { return say("there is a recovery key", false) }
        await expect("the key is shown, and wants to be written down", { shows(code.text, w) && !works("Done", w) })
        say("it can be printed", app.files.printing(code).printInfo.paperSize.width > 500)
        await press("I have the key on paper", w)
        await press("Done", w)
        await expect("it works from then on", { m.question == nil && m.hasRecovery })
        await expect("the page is open and the cursor is in it", { page(w) != nil && w.firstResponder === page(w) })

        let twin = second(root)
        await expect("a second app on the same journal ends at once", { !twin.isRunning && twin.terminationStatus == 0 })
    }

    private static func write(_ app: AppDelegate, _ w: NSWindow, _ root: URL) async {
        let m = app.model
        await key(45)
        await expect("⌘N gives an empty page with a question", { m.isNew && page(w)?.question?.hasSuffix("?") == true && w.firstResponder === page(w) })
        let asked = page(w)?.question
        await press("Another Question", w)
        await expect("another question on request", { page(w)?.question != asked })
        await type("Zanzibar", into: "Title", w)
        let p = page(w)!
        w.makeFirstResponder(p)
        await enter("The lighthouse had four floors.", p)
        await key(11); await enter(" kd93zulu", p, clears: false); await key(11)
        await enter("\nmilk", p, clears: false)
        await key(19, [.command, .option]); await enter("\nbread\n\nthe end", p, clears: false)
        await expect("words, bold and a list are on the disk by themselves", { disk(app)?.first { $0.title == "Zanzibar" }?.writing.markdown == "The lighthouse had four floors. **kd93zulu**\n\n- milk\n- bread\n\nthe end\n" })
        let id = m.current!.id
        await press("Mood: Good", w)
        await type("7.5", into: "Sleep, hours", w)
        await type("yanktag", into: "New tag", w, enter: true)
        await press("Add to the favourites", w)
        await expect("mood, sleep, tag and favourite too", { disk(app)?.first { $0.id == id }.map { $0.mood == .good && $0.things.values.contains("7.5") && $0.tags == ["yanktag"] && $0.isFavourite } == true })
        await expect("the list shows the entry", { m.shown.count == 1 && shows("Zanzibar", w) })

        // Undo stays inside the entry
        w.makeFirstResponder(p)
        await enter(" x", p, clears: false)
        // The window is not the active one, so the key itself finds no target here
        w.firstResponder?.tryToPerform(Selector(("undo:")), with: nil)
        await expect("undo takes back what was typed", { m.current?.writing.text.hasSuffix(" x") == false })
        await key(45)
        await wait { m.isNew }
        // The field is emptied from outside after Return; undoing in it afterwards must not reach words that are gone
        await type("yanktag two", into: "New tag", w, enter: true)
        w.firstResponder?.tryToPerform(Selector(("undo:")), with: nil)
        w.firstResponder?.tryToPerform(Selector(("redo:")), with: nil)
        await type("Boathouse, half a tag", into: "New tag", w)
        await type("Second", into: "Title", w)
        w.firstResponder?.tryToPerform(Selector(("undo:")), with: nil)
        m.show(id)
        await expect("turning the page takes half a tag along, and undo does not reach back", { m.entries.first { $0.title.hasPrefix("Sec") || $0.tags.contains("Boathouse") }?.tags == ["yanktag two", "Boathouse", "half a tag"] && m.entry(id)?.title == "Zanzibar" && page(w)?.undoManager?.canUndo != true })

        // Letters that are still being composed
        await wait { page(w)?.string.contains("lighthouse") == true }
        let q = page(w)!
        w.makeFirstResponder(q)
        q.setSelectedRange(NSRange(location: (q.string as NSString).length, length: 0))
        q.setMarkedText("né", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        await key(45)
        await expect("letters that were being composed are kept when the page turns", { m.entry(id)?.writing.text.hasSuffix("né") == true && m.current?.writing.isEmpty == true })

        // Photos
        let originals = root.appendingPathComponent("originals", isDirectory: true)
        try! FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        let a = originals.appendingPathComponent("a.jpg"), b = originals.appendingPathComponent("b.jpg")
        try! Demo.picture(0, 600, 400).write(to: a); try! Demo.picture(1, 600, 400).write(to: b)
        m.show(id)
        await m.add([.file(a), .file(b)])
        await expect("two photos are in, and the app says that the originals still lie there", { disk(app)?.first { $0.id == id }?.photos.count == 2 && shows("originals still lie unprotected", w) })
        await press("Photo", w)
        await type("Ada Example on the stairs", into: "Caption", w)
        await press("Next", w)
        await press("Take Out", w)
        await expect("a caption is written, and one photo taken out", { m.current?.photos.count == 1 && m.current?.removed.count == 1 && (m.current?.photos.first?.caption == "Ada Example on the stairs" || m.current?.removed.first?.photo.caption == "Ada Example on the stairs") })

        // Search
        await key(3)
        await expect("⌘F goes to the search", { (w.firstResponder as? NSTextView)?.isFieldEditor == true })
        await type("LIGHTHOUSE zan", into: "Search", w)
        await expect("it finds words and titles", { m.shown.map(\.id) == [id] })
        await press("Export these entries", w)
        await expect("exporting warns first", { shows("This copy will not be encrypted", w) })
        await press("Cancel", w)
        await press("Clear the search", w)
        await m.export(.entry(id), .pdf, to: originals.appendingPathComponent("out.pdf"))
        say("a PDF is written", FileManager.default.fileExists(atPath: originals.appendingPathComponent("out.pdf").path))

        // The clipboard
        await wait { page(w)?.string.contains("lighthouse") == true }
        w.makeFirstResponder(page(w)); page(w)?.selectAll(nil); page(w)?.copy(nil)
        say("copied words are marked as private", Demo.board.string(forType: .string)?.contains("lighthouse") == true && Demo.board.types?.contains(Clip.concealed) == true)
    }

    private static func lock(_ app: AppDelegate, _ w: NSWindow) async {
        let m = app.model
        m.makeKey()
        guard case .recovery(let code)? = m.question else { return say("a key", false) }
        await m.finishKey()
        await key(45)
        await wait { m.isNew }
        await type("Zanzibar at night", into: "Entry", w)
        Clip.shared.copy("lighthouse")
        await key(37)
        await expect("⌘L locks at once; the window and the clipboard show nothing", { !m.isOpen && !m.diary.isOpen && shows("Your journal is locked", w) && !shows("Zanzibar", w) && Demo.board.string(forType: .string) == nil })
        say("what was typed just before is on the disk", disk(app)?.contains { $0.writing.text == "Zanzibar at night" } == true)
        await type(two, into: "Password", w)
        await press("Open", w)
        await expect("a wrong password does not open it", { !m.isOpen && shows("That is not right", w) })
        await type(one, into: "Password", w)
        await press("Open", w)
        await expect("the right one does, at the same page", { m.isOpen && m.current?.writing.text == "Zanzibar at night" && page(w)?.string == "Zanzibar at night" })
        // Work that has just ended counts as somebody being there; the first tick sees that
        m.tick()
        m.tick(.now + .seconds(m.settings.lockAfter * 60 + 1))
        await expect("it locks when nobody is there", { !m.isOpen })
        await press("Use the Recovery Key", w)
        await type(code.text.lowercased().replacingOccurrences(of: "-", with: " "), into: "Recovery key", w)
        await press("Open", w)
        await expect("the recovery key opens it and wants a new password first", { m.isOpen && shows("Set a new password", w) && !shows("Zanzibar", w) })
        await type(two, into: "New password", w)
        await type(two, into: "The same again", w)
        await press("Set the Password", w)
        await expect("the new password is set", { !m.needsPassword && { last = two; return disk(app)?.isEmpty == false }() })
        await key(43)
        await press("Change the password", w)
        await type(one, into: "Password", w)
        await press("Go On", w)
        await expect("changing asks for the right one", { shows("That is not your password", w) })
        await type(two, into: "Password", w)
        await press("Go On", w)
        await type(three, into: "New password", w)
        await type(three, into: "The same again", w)
        await press("Change It", w)
        await expect("the password is changed", { m.question == nil && { last = three; return disk(app)?.isEmpty == false }() })
    }

    private static func rest(_ app: AppDelegate, _ w: NSWindow, _ root: URL) async {
        let m = app.model, today = m.today
        await key(43)
        await expect("Settings says what it cannot do", { shows("No outside security expert has checked this app", w) })
        await choose("15 minutes", w)
        await type("Boathouse", into: "New journal", w)
        await press("Add the journal", w)
        await type("Steps", into: "New thing to note", w)
        await press("Add the thing", w)
        await press("A question to begin with", w)
        await expect("time, journal, thing and question are kept", { m.settings.lockAfter == 15 && m.shelf.journals.last?.name == "Boathouse" && m.shelf.things.last?.name == "Steps" && !m.settings.asksQuestions })
        await expect("and saved", { m.isSaved })

        // Some days
        for (n, d) in [today.adding(-1), today.adding(-8), Day(today.year - 1, today.month, today.day) ?? today.adding(-365)].enumerated() {
            m.new(day: d)
            m.write { $0.title = "Zanzibar \(n)"; $0.mood = Mood(rawValue: n + 2) }
        }
        await m.save()
        await key(19)
        await expect("the calendar shows them", { shows("\(JournalModel.long(today.adding(-1))), 1 entry", w) })
        await press("\(JournalModel.long(today.adding(-1))), 1 entry", w)
        await press("Write for This Day", w)
        await expect("one can write for an earlier day", { m.section == .journal && m.current?.day == today.adding(-1) && m.isNew })
        await key(20)
        await expect("On This Day shows last year's", { shows("one year ago", w) && shows("Zanzibar 2", w) })
        await key(21)
        await expect("the charts count moods and claim nothing", { shows("Low: 1", w) && shows("no medical advice", w) })
        await press("As numbers", w)
        await expect("also as numbers", { shows("Week of", w) })

        // Trash
        await key(18)
        guard let e = m.entries.first(where: { $0.title == "Zanzibar 0" }) else { return say("the entry is there", false) }
        m.show(e.id)
        try? await Task.sleep(for: .milliseconds(100))
        await key(51)
        await expect("⌘⌫ puts the entry in the trash", { m.trash.map(\.id) == [e.id] && m.current?.id != e.id })
        await key(23)
        await press("Delete Zanzibar 0 for ever", w)
        await expect("deleting for ever asks first", { shows("This cannot be undone", w) && m.trash.count == 1 })
        await press("Delete for Ever", w)
        await expect("then it is gone from the disk", { m.trash.isEmpty && disk(app)?.contains { $0.id == e.id } == false })

        // Safe copy and back
        let copy = root.appendingPathComponent("copy.novrinjournal")
        await m.writeCopy(to: copy)
        say("a safe copy", m.settings.lastCopy != nil)
        let count = m.entries.count
        m.new(); m.write { $0.title = "Zanzibar later" }
        m.question = .restore(copy)
        await type(last, into: "Password of the copy", w)
        await press("Bring It Back", w)
        await expect("the copy is back, the journal from before is kept", { m.isOpen && m.entries.count == count && m.diary.earlierDiaries.count == 1 })
    }

    private static func many(_ app: AppDelegate, _ w: NSWindow) async {
        let m = app.model, j = m.shelf.journals[0].id, now = m.time
        m.section = .journal
        m.pretend(entries: (0..<20_000).map { n in
            var e = Entry(journal: j, day: m.today.adding(-n / 2), minute: 600 + n % 2, now: now)
            (e.title, e.writing) = ("Day \(n)", Writing("Walked to the harbour, number \(n), and had soup. \(n % 50 == 7 ? "firm" : "")"))
            return e
        })
        await wait { m.shown.count >= 20_000 }
        try? await Task.sleep(for: .milliseconds(700))
        func time(_ body: () -> Void) async -> Int {
            await Task.yield()
            let s = ContinuousClock.now
            body()
            w.contentView?.layoutSubtreeIfNeeded(); w.displayIfNeeded(); CATransaction.flush()
            return Int((ContinuousClock.now - s) / .milliseconds(1))
        }
        let s = ContinuousClock.now
        let start = await time { m.query = "firm soup" }
        await wait { m.shown.count == 400 }
        let search = Int((ContinuousClock.now - s) / .milliseconds(1)), clear = await time { m.query = "" }, open = await time { m.show(m.entries[9_000].id) }, typed = await time { m.write { $0.title += "x" } }, turned = await time { m.show(m.entries[12_000].id) }
        m.section = .calendar; try? await Task.sleep(for: .milliseconds(900)); let calendar = await time { m.month = m.month.adding(months: -5) }
        m.section = .journal
        say("20,000 entries: search \(start) + \(search) ms, all \(clear) ms, open \(open) ms, a key \(typed) ms, turn \(turned) ms, calendar \(calendar) ms", start < 400 && search < 4_000 && clear < 600 && open < 500 && typed < 200 && turned < 800 && calendar < 600)
    }
}
#endif
