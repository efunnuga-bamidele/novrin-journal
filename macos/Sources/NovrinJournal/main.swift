import AppKit
import JournalCore
import NovrinKit
import NovrinUI
import SwiftUI

/// A menu entry with what it does.
final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, key: String = "", _ flags: NSEvent.ModifierFlags = .command, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(go), keyEquivalent: key)
        keyEquivalentModifierMask = flags
        target = self
    }
    required init(coder: NSCoder) { fatalError("not from a file") }
    @objc @MainActor private func go() { run() }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let call = Notification.Name("org.novrin.journal.show")
    let model: JournalModel, files: Files
    private var appearance: NSKeyValueObservation?, keys: Any?, menuOnScreen: NSMenu?
    private(set) lazy var window: NSWindow = {
        let w = AppWindow.make(title: "Novrin Journal", minimum: NSSize(width: 1000, height: 660), content: RootView(model: model, files: files))
        // No picture of the window is kept by the Mac, and it is left out of screen sharing where macOS follows this
        w.isRestorable = false
        w.sharingType = .none
        // In the Dock it is a picture of the app, not of the pages
        w.miniwindowImage = NSApp.applicationIconImage
        files.window = w
        w.delegate = self
        return w
    }()

    override init() {
        var folder = AppFolder(app: "Novrin Journal"), world = World()
        #if DEBUG
        // A debug build without a folder of its own never opens the real journal
        if let own = Demo.folder { (folder, world) = (own, Demo.world); Clip.shared = Clip(Demo.board); Demo.fill(own) } else if ProcessInfo.processInfo.environment["NOVRIN_DATA"]?.isEmpty != false { print("A debug build needs NOVRIN_DATA, NOVRIN_DEMO, NOVRIN_SNAPSHOT or NOVRIN_SELFTEST."); exit(2) }
        #endif
        let diary = Diary(home: folder.url, rounds: world.rounds, now: world.now)
        var problem: Trouble?
        do {
            if try !diary.claim() {
                DistributedNotificationCenter.default().postNotificationName(Self.call, object: folder.url.path, userInfo: nil, deliverImmediately: true)
                exit(0)
            }
        } catch { problem = error as? Trouble ?? .unreadable("The folder of the app cannot be used. \(error.localizedDescription)") }
        model = JournalModel(diary: diary, world: world)
        if let problem { model.refuse(problem) }
        files = Files(model)
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = menu()
        #if DEBUG
        if let look = ProcessInfo.processInfo.environment["NOVRIN_LOOK"] { NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }
        #endif
        appearance = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [model] app, _ in MainActor.assumeIsolated { model.isLight = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua } }
        model.onTurn = { [weak self] in
            guard let self else { return }
            // Letters that are still being composed count as they stand
            if let t = self.window.firstResponder as? NSTextView, t.hasMarkedText() { t.unmarkText(); t.didChangeText() }
            // What was typed is also in the memory for undo
            (self.window.firstResponder as? QuietTextView)?.forgetSteps()
            self.model.pageView?.forgetSteps()
        }
        model.onLock = { [weak self] in
            guard let self else { return }
            Clip.shared.clear()
            self.files.close()
            self.menuOnScreen?.cancelTrackingWithoutAnimation()
            self.window.makeFirstResponder(nil)
            self.lineEditor.string = ""
            self.lineEditor.forgetSteps()
            self.model.pageView?.load(Writing())
        }
        watch()
        #if DEBUG
        if Snapshot.runIfAsked(self) || SelfTest.runIfAsked(self) { return }
        #endif
        DistributedNotificationCenter.default().addObserver(forName: Self.call, object: model.diary.home.path, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.window.makeKeyAndOrderFront(nil); NSApp.activate() } }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    /// Everything that locks the diary.
    private func watch() {
        let m = model
        let lock: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { m.lock() } }
        // Menus and help tags are windows of their own
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: nil) { n in let w = n.object as? NSWindow; MainActor.assumeIsolated { w?.sharingType = .none } }
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] n in nonisolated(unsafe) let x = n.object as? NSMenu; MainActor.assumeIsolated { self?.menuOnScreen = x } }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.menuOnScreen = nil } }
        let own = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] { own.addObserver(forName: n, object: nil, queue: .main, using: lock) }
        for n in ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"] { DistributedNotificationCenter.default().addObserver(forName: .init(n), object: nil, queue: .main, using: lock) }
        let look: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { NSTimeZone.resetSystemTimeZone(); m.clockChanged() } }
        for n in [NSNotification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange] { NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main, using: look) }
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { e in MainActor.assumeIsolated { m.used() }; return e }
        let t = Timer(timeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { m.tick() } }
        // Also while a panel is open
        RunLoop.main.add(t, forMode: .common)
    }
    private let lineEditor = QuietTextView.forFields()
    /// The covered fields keep the one of macOS.
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? { client is QuietField ? lineEditor : nil }
    func windowWillBeginSheet(_ n: Notification) { Task { window.attachedSheet?.preventsApplicationTerminationWhenModal = false; window.attachedSheet?.sharingType = .none } }
    func applicationDidBecomeActive(_ notification: Notification) { model.clockChanged(); model.lookAgain() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.arriving > 0 {
            let a = NSAlert()
            (a.messageText, a.informativeText) = ("Photos are still being put in", "If you quit now, some of them will be missing. The files they come from stay where they are.")
            for t in ["Do Not Quit", "Quit Anyway"] { a.addButton(withTitle: t) }
            if a.runModal() == .alertFirstButtonReturn { window.makeKeyAndOrderFront(nil); return .terminateCancel }
        }
        while !model.saveNow() {
            let a = NSAlert()
            (a.messageText, a.informativeText) = ("What you wrote last is not saved", (model.saveProblem ?? "") + " If you quit now, it is lost.")
            for t in ["Do Not Quit", "Try Again", "Quit Anyway"] { a.addButton(withTitle: t) }
            switch a.runModal() {
            case .alertFirstButtonReturn: window.makeKeyAndOrderFront(nil); return .terminateCancel
            case .alertSecondButtonReturn: continue
            default: return .terminateNow
            }
        }
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        Clip.shared.clear()
        model.lock()
        model.pictures.stop()
        // An export stops or ends, and takes its half file with it
        _ = model.leaving.wait(timeout: .now() + 20)
        #if DEBUG
        Demo.cleanUp()
        #endif
    }

    private func menu() -> NSMenu {
        func holder(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let h = NSMenuItem(), m = NSMenu(title: title)
            items.forEach(m.addItem)
            h.submenu = m
            return h
        }
        let m = model, f = files
        /// Only in an open diary, and not behind a question.
        func open(_ go: @escaping @MainActor () -> Void) -> @MainActor () -> Void { { if m.isOpen, !m.needsPassword, !m.offersKey, m.question == nil { go() } } }
        func page(_ go: @escaping @MainActor () -> Void) -> @MainActor () -> Void { open { if m.section == .journal, m.viewing == nil, m.current != nil { go() } } }
        let entry = holder("Entry", [
            ActionItem("New Entry", key: "n", run: open { m.new() }),
            ActionItem("Add Photos…", key: "o", run: page { f.pickPhotos() }),
            ActionItem("Favourite", key: "d", run: page { m.write { $0.isFavourite.toggle() } }), .separator(),
            ActionItem("Export This Entry…", key: "e", run: page { if let e = m.current, !e.isEmpty { m.question = .export(.entry(e.id)) } }),
            ActionItem("Move to the Trash", key: "\u{8}", run: page { if let e = m.current { m.delete(e.id) } }), .separator(),
            ActionItem("Make a Safe Copy…", run: open { f.saveCopy() }), .separator(),
            ActionItem("Lock Now", key: "l") { m.lock() },
        ])
        let format = holder("Format", PageFormat.allCases.map { x in ActionItem(x.title, key: x.key.0, x.key.1, run: page { x.run(m) }) })
        let view = holder("View", Section.allCases.enumerated().map { n, s in ActionItem(s.title, key: s == .settings ? "," : "\(n + 1)", run: open { m.section = s }) } + [.separator(), ActionItem("Search", key: "f", run: open { m.section = .journal; m.viewing = nil; m.wantsSearch += 1 })])
        return MainMenu.make(app: "Novrin Journal", extra: [entry, format, view])
    }
}

// The same program, started a second time and locked in, opens the pictures. It does nothing else
if CommandLine.arguments.dropFirst().first == PictureHelper.word { PictureHelper.serve() }
IconExport.runIfAsked(emblem: .app, palette: .dusk)
// If the program breaks, no picture of its memory is written
var none = rlimit(rlim_cur: 0, rlim_max: 0)
setrlimit(RLIMIT_CORE, &none)
// Text fields of macOS keep nothing and suggest nothing
UserDefaults.standard.register(defaults: ["NSAutomaticSpellingCorrectionEnabled": false, "NSAutomaticTextCompletionEnabled": false, "NSAutomaticInlinePredictionEnabled": false, "NSQuitAlwaysKeepsWindows": false])
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
NSApp.setActivationPolicy(.regular)
NSApp.run()
