import AppKit
import JournalCore
import UniformTypeIdentifiers

/// The panels of macOS, and the printer. Each is closed when the diary locks.
@MainActor final class Files {
    let model: JournalModel
    weak var window: NSWindow?
    private var panel: NSSavePanel?
    static let copyType = UTType(filenameExtension: "novrinjournal") ?? .data
    init(_ m: JournalModel) { model = m }

    func close() {
        panel?.cancel(nil)
        panel = nil
        // The printing panel
        if let w = window, let s = w.attachedSheet { w.endSheet(s, returnCode: .cancel) }
    }
    private func ask(_ p: NSSavePanel, _ then: @escaping @MainActor ([URL]) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        panel = p
        let wasOpen = model.isOpen, locks = model.locks
        p.beginSheetModal(for: window) { [weak self] r in
            guard let self else { return }
            self.panel = nil
            let u = (p as? NSOpenPanel)?.urls ?? p.url.map { [$0] } ?? []
            if r == .OK, !u.isEmpty, self.model.isOpen == wasOpen, self.model.locks == locks { then(u) }
        }
    }
    func pickPhotos() {
        let p = NSOpenPanel()
        (p.allowsMultipleSelection, p.allowedContentTypes, p.message, p.prompt) = (true, [.image], "Copies are put into the entry. The originals stay where they are, unprotected.", "Put In")
        ask(p) { u in Task { await self.model.add(u.map { .file($0) }) } }
    }
    func pickImport() {
        let p = NSOpenPanel()
        (p.allowsMultipleSelection, p.canChooseDirectories, p.allowedContentTypes) = (true, true, [.plainText, .json, UTType(filenameExtension: "md") ?? .plainText, .folder])
        (p.message, p.prompt) = ("Markdown or text files, a folder of them, or the unpacked export of Day One", "Read")
        ask(p) { u in Task { await self.model.readImport(u) } }
    }
    func export(_ s: JournalModel.Scope, _ f: Export.Form) {
        let p = NSSavePanel()
        // The name says nothing from the diary, only the day of today
        (p.nameFieldStringValue, p.message, p.prompt) = ("Journal export \(model.today.text)", "This copy will not be encrypted.", "Export")
        switch f { case .pdf: p.allowedContentTypes = [.pdf]; case .text: p.allowedContentTypes = [.plainText]; case .markdown: p.message = "A new folder with one file for each entry. It will not be encrypted." }
        ask(p) { u in Task { await self.model.export(s, f, to: u[0]) } }
    }
    func save(_ photo: Photo, whole: Bool) {
        let p = NSSavePanel()
        (p.nameFieldStringValue, p.message, p.prompt) = (whole ? "Original photo" : "Photo.jpg", "This copy will not be encrypted.", "Save")
        if !whole { p.allowedContentTypes = [.jpeg] }
        ask(p) { u in Task { await self.model.savePhoto(photo, whole: whole, to: u[0]) } }
    }
    func saveCopy() {
        let p = NSSavePanel()
        (p.allowedContentTypes, p.nameFieldStringValue, p.message) = ([Self.copyType], "Journal copy \(model.today.text)", "The copy is encrypted and opens with your password of today. Keep it on another disk.")
        ask(p) { u in Task { await self.model.writeCopy(to: u[0]) } }
    }
    func pickCopy() {
        let p = NSOpenPanel()
        (p.allowedContentTypes, p.message, p.prompt) = ([Self.copyType], "A safe copy of Novrin Journal", "Choose")
        ask(p) { u in self.model.question = .restore(u[0]) }
    }
    func show(_ u: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(u) }

    func printKey(_ c: RecoveryKey) {
        guard let window, window.attachedSheet == nil else { return }
        printing(c).runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
    func printing(_ c: RecoveryKey) -> NSPrintOperation {
        let i = NSPrintInfo.shared.copy() as! NSPrintInfo
        (i.topMargin, i.bottomMargin, i.leftMargin, i.rightMargin) = (0, 0, 0, 0)
        (i.isHorizontallyCentered, i.isVerticallyCentered, i.horizontalPagination, i.verticalPagination) = (true, true, .fit, .fit)
        let o = NSPrintOperation(view: KeyPaper(c, model.today), printInfo: i)
        o.jobTitle = "Recovery key"
        return o
    }
}
/// The recovery key on paper.
final class KeyPaper: NSView {
    private let code: RecoveryKey, day: Day
    init(_ c: RecoveryKey, _ d: Day) { (code, day) = (c, d); super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 720)) }
    required init?(coder: NSCoder) { fatalError("not from a file") }
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        var y = 40.0
        func text(_ s: String, _ f: NSFont, _ gap: Double) {
            let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: NSColor.black]), w = bounds.width - 60
            let h = ceil(a.boundingRect(with: NSSize(width: w, height: 1000), options: [.usesLineFragmentOrigin]).height)
            a.draw(with: NSRect(x: 30, y: y, width: w, height: h), options: [.usesLineFragmentOrigin])
            y += h + gap
        }
        text("Novrin Journal: recovery key", .systemFont(ofSize: 24, weight: .semibold), 8)
        text("Made on \(day.text)", .systemFont(ofSize: 12), 26)
        text("This key opens your journal without the password:", .systemFont(ofSize: 14), 14)
        let g = code.text.split(separator: "-").map(String.init)
        text(stride(from: 0, to: 9, by: 3).map { g[$0..<$0 + 3].joined(separator: "  –  ") }.joined(separator: "\n"), .monospacedSystemFont(ofSize: 25, weight: .medium), 26)
        for s in ["Who has this paper and your journal can read everything in it. Keep it like money, and not beside the Mac.",
                  "To use it: open Novrin Journal, choose “Use the Recovery Key”, and type it. Then set a new password. Capitals and dashes do not matter. There is no letter O, I, L or U.",
                  "Without the password and without this paper nobody can open the journal, not even the makers of the app.",
                  "The paper alone is not enough: the journal itself or a safe copy is needed too.",
                  "A newer key makes this one useless."] { text("•  " + s, .systemFont(ofSize: 13), 10) }
        text("\nWhere my safe copies are:  ______________________________", .systemFont(ofSize: 13), 0)
    }
}
