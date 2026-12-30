import JournalCore
import NovrinUI
import SwiftUI

struct RootView: View {
    @Bindable var model: JournalModel
    let files: Files
    @State private var width = 1200.0
    private static let sections = Section.allCases.map { AppSection($0.rawValue, $0.title, emblem: $0.emblem, palette: $0.palette, atBottom: $0 == .settings) }
    var body: some View {
        ZStack {
            if model.isOpen, !model.needsPassword, !model.offersKey {
                Shell(Self.sections, current: Binding { model.section.rawValue } set: { model.section = Section(rawValue: $0) ?? .journal }, compact: width < 1180) { id in
                    top {
                        switch Section(rawValue: id) ?? .journal {
                        case .journal: JournalPage(model: model, files: files)
                        case .calendar: CalendarPage(model: model)
                        case .memories: MemoriesPage(model: model)
                        case .charts: ChartsPage(model: model)
                        case .trash: TrashPage(model: model)
                        case .settings: SettingsPage(model: model, files: files)
                        }
                    }
                }
            } else {
                ZStack {
                    Backdrop(.dusk)
                    top {
                        switch model.phase {
                        case .fresh: FreshPage(model: model, files: files).id(model.locks)
                        case .locked(let r): LockPage(model: model, files: files, hasRecovery: r).id(model.locks)
                        case .trouble(let t): TroublePage(model: model, files: files, trouble: t)
                        case .open: if model.needsPassword { NeedPasswordPage(model: model) } else { OfferKeyPage(model: model) }
                        }
                    }.padding(.top, 44)
                }
                .ignoresSafeArea().foregroundStyle(.white).tint(Palette.dusk.bright).environment(\.palette, .dusk).environment(\.colorScheme, .dark)
            }
            if let q = model.question { QuestionView(model: model, files: files, question: q).id(q.id) }
        }
        .overlay(alignment: .bottom) { if let t = model.toast { Text(verbatim: t.text).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 18).frame(minHeight: 38).background(Color(hex: 0x1A1730), in: .capsule).overlay(Capsule().strokeBorder(.white.opacity(0.25))).shadow(color: .black.opacity(0.35), radius: 14, y: 5).padding(.bottom, 18).padding(.horizontal, 40).allowsHitTesting(false) } }
        .environment(\.skin, model.isLight ? .light : .dark)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
    private func top(@ViewBuilder _ page: () -> some View) -> some View {
        VStack(spacing: 10) {
            if let p = model.saveProblem { Banner(text: p) }
            if let p = model.progress {
                HStack(spacing: 14) { Text(verbatim: model.progressText).font(.system(size: 13, weight: .medium)); ProgressView(value: p).tint(.white).accessibilityLabel(model.progressText); Button("Stop") { model.stopWork() }.buttonStyle(.chip) }.padding(.horizontal, 24)
            }
            ForEach(model.messages.suffix(3)) { m in Banner(text: m.text) { model.messages.removeAll { $0.id == m.id } } }
            page().frame(maxHeight: .infinity)
        }
    }
}
/// A question inside the window, not in a window of its own: so it is kept out of screen sharing like the rest, and is gone when the diary locks.
private struct QuestionView: View {
    let model: JournalModel, files: Files, question: JournalModel.Question
    @State private var password = ""
    @State private var code = ""
    @State private var usesKey = false
    @State private var problem: String?
    @State private var isRight = false
    @State private var hasIt = false
    @State private var form = Export.Form.pdf
    @State private var chosen: UInt64?
    @Environment(\.skin) private var skin
    private func close() { model.question = nil }
    private var isKey: Bool { if case .recovery = question { true } else { false } }
    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().contentShape(.rect).accessibilityHidden(true)
            ScrollView {
                Pane { content }.frame(width: 500).background(skin.isLight ? Color.clear : Color(hex: 0x2B1733), in: .rect(cornerRadius: 16)).compositingGroup().shadow(color: .black.opacity(0.5), radius: 30, y: 12).padding(.vertical, 40).frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(.center)
        }
        // Dark glass over a dark window cannot be read
        .background { if !skin.isLight { Color(hex: 0x1B1026).opacity(0.78).ignoresSafeArea() } }
        .environment(\.palette, .dusk).accessibilityAddTraits(.isModal).onExitCommand { if model.busy == nil, !isKey { close() } }
    }
    private func head(_ s: String) -> some View { Text(verbatim: s).font(.system(size: 18, weight: .semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader) }
    private func text(_ s: String) -> some View { Text(verbatim: s).font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true) }
    private func buttons(_ go: String, isReady: Bool = true, _ run: @escaping () -> Void) -> some View {
        HStack(spacing: 8) { Button(go, action: run).buttonStyle(MainButton()).disabled(!isReady || model.busy != nil); Button("Cancel", action: close).modifier(PaneButton()).disabled(model.busy != nil); if let b = model.busy { Busy(text: b) } }.padding(.top, 4)
    }
    private func scopeText(_ s: JournalModel.Scope) -> String {
        switch s { case .entry: "This entry"; case .shown: model.shown.count == 1 ? "The entry in the list" : "The \(model.shown.count) entries in the list"; case .everything: "All your entries" }
    }
    @ViewBuilder private var content: some View {
        switch question {
        case .export(let s):
            head("This copy will not be encrypted")
            text("\(scopeText(s)) will be written in plain form to the place you choose. Everybody who can use this Mac, that disk or its backups can read it.")
            Picker("As", selection: $form) { ForEach(Export.Form.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.radioGroup).font(.system(size: 13.5))
            buttons("Choose a Place…") { close(); files.export(s, form) }
        case .savePhoto(let p, let whole):
            head("This copy will not be encrypted")
            text(whole ? "The original file is written as it came in, with everything hidden in it, such as the place where it was taken." : "The photo is written to the place you choose. Everybody who can use this Mac, that disk or its backups can see it.")
            buttons("Choose a Place…") { close(); files.save(p, whole: whole) }
        case .forever(let ids):
            head(ids.count == 1 ? "Delete “\(model.entry(ids[0])?.name ?? "")” for ever?" : "Delete \(ids.count) entries for ever?")
            text("With all photos in \(ids.count == 1 ? "it" : "them"). This cannot be undone. Older safe copies and backups of this Mac may still have \(ids.count == 1 ? "it" : "them").")
            buttons("Delete for Ever") { close(); Task { await model.deleteForever(ids) } }
        case .startAnew:
            head("Make a new, empty journal")
            text("The old one is kept whole beside it, under another name.")
            NewPassword(model: model, button: "Make My Journal", needsYes: true) { p in Task { await model.create(p, replacing: true) } }
            Button("Cancel", action: close).modifier(PaneButton())
            if let b = model.busy { Busy(text: b) }
        case .older(let s):
            let what = if case .password = s { "password" } else { "recovery key" }
            head("This \(what) fits only an older state")
            text("The journal has two key files, and they do not belong together: the newer one does not open with this \(what), the older one does. Perhaps you changed it; then cancel and use the new one. Or a program put an old file back.\n\nYour entries are the same either way. If you go on, the older password and key count again. The newer file is kept.")
            buttons("Use the Older One") { close(); Task { await model.open(s, evenOlder: true) } }
        case .password(let why): if isRight { change } else { ask(why) }
        case .recovery(let c):
            head("Your recovery key")
            text("It opens the journal without the password. It is shown only now. Print it or write it down, and keep it away from this Mac. It works as soon as you press Done; until then an earlier key stays good.")
            Text(verbatim: { let g = c.text.split(separator: "-"); return stride(from: 0, to: 9, by: 3).map { g[$0..<$0 + 3].joined(separator: " – ") }.joined(separator: "\n") }()).font(.system(size: 21, weight: .medium, design: .monospaced)).lineSpacing(6).frame(maxWidth: .infinity).padding(.vertical, 8).accessibilityLabel("Recovery key: \(c.text)")
            Button("Print…") { files.printKey(c) }.modifier(PaneButton())
            Note("macOS keeps a printed page on the disk for a while. A printer in an office may keep it too. If that worries you, write the key down by hand.")
            Toggle("I have the key on paper", isOn: $hasIt).toggleStyle(.checkbox)
            buttons("Done", isReady: hasIt) { Task { await model.finishKey() } }
        case .restore(let u):
            head("Bring back “\(u.lastPathComponent)”")
            text(model.phase == .fresh ? "It opens with the password from the day it was made." : "It opens with the password from the day it was made, and takes the place of the journal that is here now. That one is kept beside it.")
            if usesKey { Line("Recovery key", code, example: "XXXX-XXXX-…", font: .monospacedSystemFont(ofSize: 13.5, weight: .regular), isFirst: true) { code = $0 }.modifier(FieldBox()) } else { SecretLine("Password of the copy", password, isFirst: true) { password = $0 }.modifier(FieldBox()) }
            Button(usesKey ? "Use the Password" : "Use the Recovery Key") { usesKey.toggle() }.modifier(PaneButton())
            if let e = model.openProblem { Hint(text: e) }
            buttons("Bring It Back", isReady: usesKey ? RecoveryKey(typed: code) != nil : !password.isEmpty) {
                let s: Secret = usesKey ? .recovery(RecoveryKey(typed: code)!) : .password(password)
                Task { await model.restore(from: u, s); if !model.isOpen { model.question = .restore(u) } }
            }
        case .imported(let r):
            let n = r.found.count, photos = r.found.reduce(0) { $0 + $1.photos.count }
            head(n == 0 ? "Nothing was found" : n == 1 ? "One entry was found" : "\(n.formatted()) entries were found")
            if n > 0 {
                let days = r.found.map(\.entry.day)
                text("From \(JournalModel.long(days.min()!)) to \(JournalModel.long(days.max()!))\(photos == 0 ? "" : photos == 1 ? ", with one photo" : ", with \(photos.formatted()) photos"). They get a journal of their own. Nothing that is there is changed.")
                VStack(alignment: .leading, spacing: 4) { ForEach(r.found.prefix(6), id: \.entry.id) { f in Text(verbatim: "\(f.entry.day.text)  \(f.entry.name)").font(.system(size: 12.5)).foregroundStyle(skin.soft).lineLimit(1) } }
                if r.isDayOne { Note("Places, weather, sound and films of Day One are not taken over.") }
            }
            ForEach(Array(r.problems.prefix(5).enumerated()), id: \.0) { Hint(text: $0.1) }
            if r.problems.count > 5 { Note("And \(r.problems.count - 5) more that could not be read.") }
            if n > 0 { buttons("Bring Them In") { close(); Task { await model.bringIn(r) } } } else { Button("Close", action: close).modifier(PaneButton()) }
        case .earlier(let id, let all):
            head("Earlier states of this entry")
            Choice("Earlier state", all.map { ($0.id, when($0.entry)) }, chosen ?? all[0].id) { chosen = $0 }
            let e = all.first { $0.id == chosen ?? all[0].id }?.entry ?? all[0].entry
            ScrollView { Text(verbatim: (e.title.isEmpty ? "" : e.title + "\n\n") + String(e.writing.text.prefix(20_000))).font(.system(size: 13.5, design: .serif)).frame(maxWidth: .infinity, alignment: .leading).padding(10) }.frame(height: 260).background(skin.ink.opacity(0.05), in: .rect(cornerRadius: 8))
            Note("The present state is kept as an earlier one, and its photos stay.")
            buttons("Use This State") { close(); if model.current?.id == id { model.use(e) } }
        }
    }
    private func when(_ e: Entry) -> String {
        let (d, m) = Import.wall(Date(timeIntervalSince1970: Double(e.changed)), model.world.zone())
        return "\(JournalModel.long(d)), \(String(format: "%02d:%02d", m / 60, m % 60))"
    }
    @ViewBuilder private func ask(_ why: JournalModel.Why) -> some View {
        let go = {
            let p = password
            Task {
                problem = await model.problem(with: p)
                guard problem == nil, model.isOpen else { return }
                switch why { case .change: isRight = true; case .key: model.makeKey() }
            }
        }
        head("Your password, please")
        text(why == .change ? "First the one that you use now." : "A recovery key that you made before stops working when the new one is done.")
        SecretLine("Password", password, isFirst: true, enter: { if !password.isEmpty, model.busy == nil { _ = go() } }) { password = $0 }.modifier(FieldBox())
        if let p = problem { Hint(text: p) }
        buttons("Go On", isReady: !password.isEmpty) { _ = go() }
    }
    @ViewBuilder private var change: some View {
        head("Your new password")
        NewPassword(model: model, button: "Change It") { p in Task { if await model.change(password: p) { close() } } }
        Note("Safe copies that you made before still open with the old password. Whoever has old files of this journal and the old password can still read those.")
        Button("Cancel", action: close).modifier(PaneButton()).disabled(model.busy != nil)
        if let b = model.busy { Busy(text: b) }
    }
}
