import JournalCore
import NovrinUI
import SwiftUI

/// Password twice, with a word about it.
struct NewPassword: View {
    let model: JournalModel, button: String
    var needsYes = false
    let go: (String) -> Void
    @State private var one = ""
    @State private var two = ""
    @State private var idea: String?
    @State private var isSure = false
    private var problem: String? { one.isEmpty ? nil : Password.problem(one) ?? (two.isEmpty || one == two ? nil : "The two are not the same.") }
    private var isReady: Bool { !one.isEmpty && Password.problem(one) == nil && one == two && (!needsYes || isSure) && model.busy == nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SecretLine("New password", one, isFirst: true) { one = $0 }.modifier(FieldBox())
            SecretLine("The same again", two, enter: { if isReady { go(one) } }) { two = $0 }.modifier(FieldBox())
            if let p = problem { Hint(text: p) } else { Note("Best are four or more words that have nothing to do with each other. Use it nowhere else.") }
            if let i = idea {
                Text(verbatim: i).font(.system(size: 17, weight: .medium, design: .monospaced)).accessibilityLabel("Suggestion: \(i)")
                Note("Write it down before you go on. It is random and is not kept anywhere.")
                Button("Use It") { (one, two) = (i, i) }.modifier(PaneButton())
            } else { Button("Suggest One") { idea = Password.suggestion() }.modifier(PaneButton()) }
            if needsYes {
                Toggle(isOn: $isSure) { Text("I understand: without the password or the recovery key nobody can open the journal. There is no other way in.").font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true) }.toggleStyle(.checkbox).padding(.top, 4)
            }
            Button(button) { go(one) }.buttonStyle(MainButton()).disabled(!isReady)
        }
    }
}
struct Busy: View {
    let text: String
    var body: some View { HStack(spacing: 10) { ProgressView().controlSize(.small); Text(verbatim: text).font(.system(size: 13, weight: .medium)) }.accessibilityElement(children: .combine) }
}
/// Before there is a diary.
struct FreshPage: View {
    let model: JournalModel, files: Files
    var body: some View {
        SteadyScroll(most: 900) { _ in
            HStack(alignment: .top, spacing: 40) {
                VStack(alignment: .leading, spacing: 14) {
                    EmblemView(.app).frame(width: 130, height: 130)
                    Text("Novrin Journal").font(.system(size: 38, weight: .light)).accessibilityAddTraits(.isHeader)
                    Text("A calm place for your days: words, photos and moods.").font(.system(size: 17, weight: .light)).foregroundStyle(Tone.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(["Everything stays on this Mac. The app never uses the internet.", "Words, titles, tags, moods and photos are encrypted.", "Without your password or recovery key nobody can open it. Not you, and not us.", "No outside expert has checked it yet. Make a safe copy now and then."], id: \.self) { t in
                        HStack(alignment: .firstTextBaseline, spacing: 10) { Image(systemName: "circle.fill").font(.system(size: 5)).accessibilityHidden(true); Text(t).font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true) }
                    }
                    Button("Bring Back a Safe Copy…") { files.pickCopy() }.buttonStyle(.chip).padding(.top, 6)
                }
                .frame(maxWidth: 380, alignment: .leading)
                Pane(title: "Begin with a password") {
                    NewPassword(model: model, button: "Make My Journal", needsYes: true) { p in Task { await model.create(p) } }
                    if let b = model.busy { Busy(text: b) }
                    if let e = model.openProblem { Hint(text: e) }
                }
            }
            .padding(.top, 20)
        }
    }
}
struct LockPage: View {
    let model: JournalModel, files: Files, hasRecovery: Bool
    @State private var password = ""
    @State private var code = ""
    @State private var usesKey = false
    private func go() {
        guard model.busy == nil else { return }
        if usesKey {
            guard let c = RecoveryKey(typed: code) else { return }
            Task { await model.open(.recovery(c)); if model.isOpen { code = "" } }
        } else if !password.isEmpty { let p = password; password = ""; Task { await model.open(.password(p)) } }
    }
    var body: some View {
        VStack(spacing: 18) {
            EmblemView(.app).frame(width: 150, height: 150)
            Text("Your journal is locked").font(.system(size: 28, weight: .light)).accessibilityAddTraits(.isHeader)
            Pane {
                if usesKey {
                    Line("Recovery key", code, example: "XXXX-XXXX-…", font: .monospacedSystemFont(ofSize: 13.5, weight: .regular), isFirst: true, enter: go) { code = $0 }.modifier(FieldBox())
                    if code.filter({ !$0.isWhitespace && $0 != "-" }).count >= 36, RecoveryKey(typed: code) == nil { Hint(text: "There is a typing mistake in the key.") } else { Note("The 36 letters and digits from your paper.") }
                } else { SecretLine("Password", password, isFirst: true, enter: go) { password = $0 }.modifier(FieldBox()) }
                HStack(spacing: 8) {
                    Button("Open", action: go).buttonStyle(MainButton()).disabled(model.busy != nil || (usesKey ? RecoveryKey(typed: code) == nil : password.isEmpty))
                    if let b = model.busy { Busy(text: b) }
                }
                if let e = model.openProblem { Hint(text: e) }
            }
            .frame(width: 440)
            HStack(spacing: 8) {
                if hasRecovery { Button(usesKey ? "Use the Password" : "Use the Recovery Key") { usesKey.toggle(); code = "" }.buttonStyle(.chip) }
                Button("Bring Back a Safe Copy…") { files.pickCopy() }.buttonStyle(.chip)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
struct TroublePage: View {
    let model: JournalModel, files: Files, trouble: Trouble
    private var text: (String, String) {
        switch trouble {
        case .newer: ("This journal is from a newer version", "A newer Novrin Journal wrote it. It was left as it is. Get the newest version of the app to open it.")
        case .missing: ("The key files of the journal are missing", "Entries are there, but the two files that hold their key are not. Without them nothing can be opened. If you have a safe copy or a backup of the folder, bring it back.")
        case .damaged: ("The journal is damaged", "Both of its key files are damaged. They were left as they are. If you have a safe copy or a backup of the folder, bring it back.")
        default: ("The journal cannot be read", trouble.localizedDescription + " It was left as it is.")
        }
    }
    var body: some View {
        Scroll(title: text.0) {
            Pane {
                Hint(text: text.1)
                HStack(spacing: 8) {
                    Button("Bring Back a Safe Copy…") { files.pickCopy() }
                    Button("Try Again") { model.lookAgain() }
                    Button("Show in Finder") { files.show([model.diary.folder]) }
                }.modifier(PaneButton())
                if let b = model.busy { Busy(text: b) }
                if let e = model.openProblem { Hint(text: e) }
            }
            if trouble != .newer { Pane(title: "Or begin again") { Note("The old journal is kept whole beside the new one, under another name."); Button("Make a New, Empty Journal…") { model.question = .startAnew }.modifier(PaneButton()) } }
        }
    }
}
/// After opening with the recovery key.
struct NeedPasswordPage: View {
    let model: JournalModel
    var body: some View {
        Scroll(title: "Set a new password", note: "You opened the journal with the recovery key.") {
            Pane { NewPassword(model: model, button: "Set the Password") { p in Task { await model.change(password: p) } }; if let b = model.busy { Busy(text: b) } }.frame(maxWidth: 520)
        }
    }
}
struct OfferKeyPage: View {
    let model: JournalModel
    var body: some View {
        Scroll(title: "Your journal is ready", note: "One more thing before the first entry.") {
            Pane(title: "The recovery key") {
                Text("If you forget the password, a key on paper is the only other way in. Nobody can reset the password for you. Print the key, or write it down, and keep it in a safe place.").font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) { Button("Make the Key") { model.makeKey() }.buttonStyle(MainButton()); Button("Later") { model.laterKey() }.modifier(PaneButton()) }
                if let b = model.busy { Busy(text: b) }
            }.frame(maxWidth: 560)
        }
    }
}
