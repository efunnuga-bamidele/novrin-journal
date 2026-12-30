import Charts
import JournalCore
import NovrinUI
import SwiftUI

struct CalendarPage: View {
    let model: JournalModel
    @Environment(\.skin) private var skin
    @Environment(\.palette) private var palette
    /// 1 Monday to 7 Sunday, as the Mac is set.
    private var firstWeekday: Int { (Calendar.current.firstWeekday + 5) % 7 + 1 }
    private var cells: [Day] {
        let m = model.month, before = (m.weekday - firstWeekday + 7) % 7
        let days = m.adding(months: 1).since(m), weeks = (before + days + 6) / 7
        return (0..<weeks * 7).map { m.adding($0 - before) }
    }
    var body: some View {
        let cells = cells, first = cells[0], end = cells[cells.count - 1]
        let all = Dictionary(grouping: model.entries.lazy.filter { $0.day >= first && $0.day <= end && $0.deleted == nil }) { $0.day }
        SteadyScroll(most: 1000) { width in
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    PageHead(JournalModel.say(model.month, "MMMMyyyy")).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { model.month = model.month.adding(months: -1) } label: { Image(systemName: "chevron.left") }.buttonStyle(.chip).accessibilityLabel("The month before")
                    Button("Today") { model.month = model.today.firstOfMonth; model.day = model.today }.buttonStyle(.chip)
                    Button { model.month = model.month.adding(months: 1) } label: { Image(systemName: "chevron.right") }.buttonStyle(.chip).accessibilityLabel("The next month")
                }
                Pane {
                    let w = (width - 32 - 6 * 6) / 7
                    HStack(spacing: 6) { ForEach(cells.prefix(7), id: \.self) { d in Text(verbatim: JournalModel.say(d, "EEE")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(skin.soft).frame(width: w) } }.accessibilityHidden(true)
                    VStack(spacing: 6) {
                        ForEach(0..<cells.count / 7, id: \.self) { r in HStack(spacing: 6) { ForEach(cells[r * 7..<r * 7 + 7], id: \.self) { d in cell(d, all[d] ?? [], w) } } }
                    }
                }
                DayList(model: model, title: JournalModel.long(model.day), entries: model.entries.filter { $0.day == model.day && $0.deleted == nil }) {
                    Button("Write for This Day") { model.new(day: model.day) }.modifier(PaneButton())
                }
            }
        }
    }
    private func cell(_ d: Day, _ e: [Entry], _ w: Double) -> some View {
        let isIn = d.month == model.month.month, isChosen = d == model.day
        return Button { model.day = d; if !isIn { model.month = d.firstOfMonth } } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(verbatim: "\(d.day)").font(.system(size: 13, weight: d == model.today ? .bold : .regular)).monospacedDigit()
                        .foregroundStyle(d == model.today ? Color.white : skin.ink).padding(.horizontal, d == model.today ? 6 : 0).background(d == model.today ? palette.main : .clear, in: .capsule)
                    Spacer(minLength: 0)
                    if let m = e.lazy.compactMap(\.mood).first { Face(mood: m).frame(width: 15, height: 15) }
                }
                ForEach(e.reversed().prefix(2)) { x in Text(verbatim: x.name).font(.system(size: 10.5)).lineLimit(1).foregroundStyle(skin.soft).frame(maxWidth: .infinity, alignment: .leading) }
                if e.count > 2 { Text(verbatim: "+ \(e.count - 2)").font(.system(size: 10.5)).foregroundStyle(skin.soft) }
                Spacer(minLength: 0)
            }
            .padding(6).frame(width: w, height: 70)
            .background(skin.ink.opacity(e.isEmpty ? 0.025 : 0.075), in: .rect(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isChosen ? skin.accent(palette) : .clear, lineWidth: 2)).opacity(isIn ? 1 : 0.4).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel("\(JournalModel.long(d)), \(e.isEmpty ? "no entry" : e.count == 1 ? "1 entry" : "\(e.count) entries")").accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
/// Entries as cards that open on a click.
struct DayList<Extra: View>: View {
    let model: JournalModel, title: String, entries: [Entry]
    @ViewBuilder let extra: Extra
    @Environment(\.skin) private var skin
    var body: some View {
        Pane {
            HStack { Text(verbatim: title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader); Spacer(); extra }
            ForEach(entries.reversed()) { e in
                Button { model.go(to: e.id) } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Text(verbatim: e.time).font(.system(size: 12)).monospacedDigit().foregroundStyle(skin.soft).frame(width: 40, alignment: .leading).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: e.name).font(.system(size: 15, weight: .semibold, design: .serif)).lineLimit(1)
                            if !e.title.isEmpty, !e.writing.isEmpty { Text(verbatim: String(e.writing.text.prefix(400)).replacingOccurrences(of: "\n", with: " ")).font(.system(size: 13, design: .serif)).foregroundStyle(skin.soft).lineLimit(2).multilineTextAlignment(.leading) }
                        }
                        Spacer(minLength: 0)
                        ForEach(e.photos.prefix(2)) { p in Thumb(album: model.album, id: p.id).frame(width: 54, height: 44).clipShape(.rect(cornerRadius: 7)) }
                        if let m = e.mood { Face(mood: m).frame(width: 20, height: 20) }
                    }
                    .padding(.vertical, 6).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityLabel("\(e.time), \(e.name)")
            }
        }
    }
}
struct MemoriesPage: View {
    let model: JournalModel
    var body: some View {
        let t = model.today, all = Dictionary(grouping: model.entries.lazy.filter { $0.deleted == nil && $0.day.month == t.month && $0.day.day == t.day && $0.day.year < t.year }) { $0.day.year }
        Scroll(title: JournalModel.say(t, "dMMMM"), note: all.isEmpty ? "Nothing was written on this day in earlier years. That is all right." : "What you wrote on this day in earlier years.") {
            ForEach(all.keys.sorted(by: >), id: \.self) { y in
                DayList(model: model, title: "\(String(y)), \(t.year - y == 1 ? "one year ago" : "\(t.year - y) years ago")", entries: all[y]!) { EmptyView() }
            }
        }
    }
}

/// Quiet charts. They show averages of what was noted, and nothing more.
struct ChartsPage: View {
    enum Span: String, CaseIterable { case half = "6 months", year = "1 year", five = "5 years", all = "Everything" }
    struct Row: Identifiable { let id: String, title: String, unit: String, points: [Statistics.Point], isMood: Bool }
    let model: JournalModel
    @State private var span = Span.year
    @State private var step = Statistics.Step.week
    @State private var asNumbers = false
    @State private var rows: [Row] = []
    @State private var moods: [(Mood, Int)] = []
    @State private var isReady = false
    @Environment(\.skin) private var skin
    @Environment(\.palette) private var palette
    private var from: Day? { switch span { case .half: model.today.adding(months: -6); case .year: model.today.adding(months: -12); case .five: model.today.adding(months: -60); case .all: nil } }
    private var key: String { "\(model.version) \(span) \(step)" }
    private func count() {
        let f = from.map { Statistics.start($0, step) }, all = model.entries.filter { $0.deleted == nil && $0.day <= model.today && (f == nil || $0.day >= f!) }
        moods = Statistics.moods(all)
        var r = [Row(id: "mood", title: "Mood", unit: "", points: Statistics.points(all.compactMap { e in e.mood.map { (e.day, Double($0.rawValue)) } }, step), isMood: true)]
        for t in model.shelf.things where t.kind == .number { r.append(Row(id: t.id, title: t.name, unit: t.unit, points: Statistics.points(all.compactMap { e in e.things[t.id].flatMap(Statistics.number).map { (e.day, $0) } }, step), isMood: false)) }
        rows = r.filter { !$0.points.isEmpty }
        isReady = true
    }
    var body: some View {
        Scroll(title: "Looking Back", note: rows.isEmpty && isReady ? "When you note a mood, or numbers like hours of sleep, quiet charts appear here. You need not." : "Averages of what you noted. They explain nothing and are no medical advice.") {
            HStack(spacing: 10) {
                Picker("Time", selection: $span) { ForEach(Span.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.fixedSize()
                Picker("Average of each", selection: $step) { Text("Week").tag(Statistics.Step.week); Text("Month").tag(Statistics.Step.month) }.fixedSize()
                Spacer()
                Text("As numbers").accessibilityHidden(true)
                Toggle("As numbers", isOn: $asNumbers).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }.font(.system(size: 13))
            if let m = rows.first, m.isMood { MoodCounts(all: moods) }
            ForEach(rows) { r in
                Pane(title: r.unit.isEmpty ? r.title : "\(r.title), \(r.unit)") { if asNumbers { NumberTable(row: r, step: step) } else { LineChart(row: r, step: step).frame(height: 170) } }
            }
        }
        .task(id: key) { count() }
    }
}
private func name(_ d: Day, _ s: Statistics.Step) -> String { s == .month ? JournalModel.say(d, "MMMMyyyy") : "Week of \(JournalModel.say(d, "dMMMyyyy"))" }
private func value(_ p: Statistics.Point, _ r: ChartsPage.Row) -> String {
    let n = p.mean.formatted(.number.precision(.fractionLength(0...1)))
    return r.isMood ? "\(Mood(rawValue: Int(p.mean.rounded()))?.title ?? "") (\(n) of 5)" : r.unit.isEmpty ? n : "\(n) \(r.unit)"
}
private struct MoodCounts: View {
    let all: [(Mood, Int)]
    @Environment(\.skin) private var skin
    @Environment(\.palette) private var palette
    var body: some View {
        let most = Double(max(1, all.map(\.1).max() ?? 1))
        Pane(title: "How often each mood was noted") {
            ForEach(all.reversed(), id: \.0) { m, n in
                HStack(spacing: 10) {
                    Face(mood: m).frame(width: 20, height: 20)
                    Text(m.title).font(.system(size: 12.5)).frame(width: 78, alignment: .leading)
                    GeometryReader { g in
                        HStack(spacing: 8) {
                            UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4).fill(skin.accent(palette)).frame(width: n == 0 ? 0 : max(3, (g.size.width - 60) * Double(n) / most), height: 12)
                            Text(verbatim: "\(n)").font(.system(size: 12)).monospacedDigit().foregroundStyle(skin.soft)
                        }.frame(maxHeight: .infinity)
                    }.frame(height: 20)
                }.accessibilityElement(children: .ignore).accessibilityLabel("\(m.title): \(n)")
            }
        }
    }
}
private struct LineChart: View {
    let row: ChartsPage.Row, step: Statistics.Step
    @State private var over: Statistics.Point?
    @Environment(\.skin) private var skin
    @Environment(\.palette) private var palette
    private static let zone = TimeZone(identifier: "UTC")!
    private func date(_ d: Day) -> Date { d.noon(in: Self.zone) }
    /// A new line after each gap: nothing is drawn where nothing was noted.
    private var runs: [(Int, Statistics.Point)] {
        var n = 0, last: Day?, out: [(Int, Statistics.Point)] = []
        for p in row.points { if let l = last, Statistics.start(l.adding(step == .week ? 7 : 32), step) != p.start { n += 1 }; out.append((n, p)); last = p.start }
        return out
    }
    var body: some View {
        let c = skin.accent(palette), all = runs, counts = Dictionary(grouping: all) { $0.0 }.mapValues(\.count)
        Chart {
            ForEach(all, id: \.1.id) { n, p in
                LineMark(x: .value("Time", date(p.start)), y: .value(row.title, p.mean), series: .value("Part", n)).foregroundStyle(c).lineStyle(.init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                if counts[n] == 1 || all.count <= 30 { PointMark(x: .value("Time", date(p.start)), y: .value(row.title, p.mean)).foregroundStyle(c).symbolSize(50) }
            }
            if let o = over {
                RuleMark(x: .value("Time", date(o.start))).foregroundStyle(skin.ink.opacity(0.3)).lineStyle(.init(lineWidth: 1))
                PointMark(x: .value("Time", date(o.start)), y: .value(row.title, o.mean)).foregroundStyle(c).symbolSize(90)
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        VStack(alignment: .leading, spacing: 2) { Text(verbatim: value(o, row)).font(.system(size: 12, weight: .semibold)); Text(verbatim: "\(name(o.start, step)), \(o.count == 1 ? "1 day" : "\(o.count) days") noted").font(.system(size: 11)) }
                            .foregroundStyle(skin.isLight ? Color.white : Tone.ink).padding(8).background(skin.isLight ? Tone.ink : .white, in: .rect(cornerRadius: 7))
                    }
            }
        }
        .chartXScale(range: .plotDimension(padding: 8))
        .chartYScale(domain: row.isMood ? 1...5 : 0...max(1, (row.points.map(\.mean).max() ?? 1) * 1.1))
        .chartYAxis {
            if row.isMood { AxisMarks(position: .leading, values: [1, 3, 5]) { v in AxisGridLine().foregroundStyle(skin.faint); AxisValueLabel { if let n = v.as(Int.self) { Text(Mood(rawValue: n)!.title).foregroundStyle(skin.soft) } } } } else { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in AxisGridLine().foregroundStyle(skin.faint); AxisValueLabel().foregroundStyle(skin.soft) } }
        }
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { _ in AxisValueLabel(collisionResolution: .greedy(minimumSpacing: 8)).foregroundStyle(skin.soft) } }
        .padding(.trailing, 14)
        .chartOverlay { x in
            GeometryReader { g in
                Rectangle().fill(.clear).contentShape(.rect).onContinuousHover { h in
                    guard case .active(let at) = h, let f = x.plotFrame, let d: Date = x.value(atX: at.x - g[f].origin.x) else { over = nil; return }
                    over = row.points.min { abs(date($0.start).timeIntervalSince(d)) < abs(date($1.start).timeIntervalSince(d)) }
                }
            }
        }
        .accessibilityLabel("\(row.title), average of each \(step.rawValue)")
    }
}
private struct NumberTable: View {
    let row: ChartsPage.Row, step: Statistics.Step
    @Environment(\.skin) private var skin
    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(row.points.reversed()) { p in
                HStack { Text(verbatim: name(p.start, step)); Spacer(); Text(verbatim: value(p, row)).monospacedDigit(); Text(verbatim: p.count == 1 ? "1 day" : "\(p.count) days").foregroundStyle(skin.soft).frame(width: 70, alignment: .trailing) }.font(.system(size: 12.5)).padding(.vertical, 5).accessibilityElement(children: .combine)
            }
        }
    }
}

struct TrashPage: View {
    let model: JournalModel
    @Environment(\.skin) private var skin
    var body: some View {
        let all = model.trash
        Scroll(title: "Trash", note: all.isEmpty ? "Nothing is in the trash." : "Entries stay here for \(Limits.trashDays) days. Then they are deleted for ever.") {
            if !all.isEmpty {
                HStack { Spacer(); Button("Empty the Trash…") { model.question = .forever(all.map(\.id)) }.buttonStyle(.chip) }
                Pane {
                    LazyVStack(spacing: 4) {
                        ForEach(all) { e in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) { Text(verbatim: e.name).font(.system(size: 14, weight: .semibold, design: .serif)).lineLimit(1); Text(verbatim: "\(JournalModel.long(e.day)). \(model.daysLeft(e) == 1 ? "1 day" : "\(model.daysLeft(e)) days") left").font(.system(size: 12)).foregroundStyle(skin.soft).lineLimit(1) }
                                Spacer()
                                Button("Bring Back") { model.bringBack(e.id) }.modifier(PaneButton()).accessibilityLabel("Bring back \(e.name)")
                                Button("Delete…") { model.question = .forever([e.id]) }.modifier(PaneButton()).accessibilityLabel("Delete \(e.name) for ever")
                            }.padding(.vertical, 5)
                        }
                    }
                }
            }
        }
    }
}

struct SettingsPage: View {
    let model: JournalModel, files: Files
    @State private var newThing = ""
    @State private var newJournal = ""
    @State private var isNumber = true
    @State private var own: String?
    @Environment(\.skin) private var skin
    private func set(_ body: (inout Shelf.Settings) -> Void) { model.edit { body(&$0.settings) } }
    private func span(_ m: Int) -> String { m == 1 ? "1 minute" : m == 60 ? "1 hour" : "\(m) minutes" }
    private func toggle(_ t: String, _ on: Bool, _ body: @escaping (inout Shelf.Settings, Bool) -> Void) -> some View { Toggle(t, isOn: Binding { on } set: { v in set { body(&$0, v) } }).labelsHidden().toggleStyle(.switch) }
    private func addThing() { let n = newThing.trimmingCharacters(in: .whitespaces); guard !n.isEmpty, model.shelf.things.count < 40 else { return }; newThing = ""; model.edit { $0.things.append(.init(String(n.prefix(60)), isNumber ? .number : .words)) } }
    private func addJournal() { let n = newJournal.trimmingCharacters(in: .whitespaces); guard !n.isEmpty, model.shelf.journals.count < 100 else { return }; newJournal = ""; model.edit { $0.journals.append(.init(String(n.prefix(60)), colour: $0.journals.count % JournalColour.all.count)) } }
    var body: some View {
        let s = model.settings
        Scroll(title: "Settings") {
            Pane(title: "Locking") {
                SettingLine(title: "Lock after", note: "Without a key or click. It also locks when the Mac sleeps, the screen locks or the screen saver starts, and with ⌘L.") { Choice("Lock after", Shelf.Settings.locks.map { ($0, span($0)) }, s.lockAfter) { n in set { $0.lockAfter = n } }.frame(width: 130) }
            }
            Pane(title: "Writing") {
                SettingLine(title: "A question to begin with", note: "On an empty page, and gone with the first letter.") { toggle("A question to begin with", s.asksQuestions) { $0.asksQuestions = $1 } }
                if s.asksQuestions {
                    Labelled("Your own questions, one in each line") { Area("Your own questions", own ?? model.shelf.questions.joined(separator: "\n")) { t in own = t; model.edit { $0.questions = t.split(separator: "\n").prefix(200).map { String($0.prefix(300)) } } }.frame(height: 66).modifier(FieldBox()) }
                }
                SettingLine(title: "Mood", note: "Five steps under each entry, always optional.") { toggle("Mood", s.notesMood) { $0.notesMood = $1 } }
                SettingLine(title: "Keep the original files of photos", note: "Off: the app keeps a clean copy without place, camera and time. On: the whole file is kept too, encrypted, with all that is hidden in it.") { toggle("Keep the original files of photos", s.keepsOriginals) { $0.keepsOriginals = $1 } }
            }
            Pane(title: "Small things to note") {
                ForEach(model.shelf.things) { t in
                    HStack(spacing: 8) {
                        Line("Name of the thing", t.name) { n in model.edit { x in if let i = x.things.firstIndex(where: { $0.id == t.id }) { x.things[i].name = String(n.prefix(60)) } } }.modifier(FieldBox())
                        Line("Unit of \(t.name)", t.unit, example: t.kind == .number ? "Unit" : "Words") { n in model.edit { x in if let i = x.things.firstIndex(where: { $0.id == t.id }) { x.things[i].unit = String(n.prefix(20)) } } }.modifier(FieldBox()).frame(width: 110)
                        Toggle(t.name, isOn: Binding { t.isOn } set: { v in model.edit { x in if let i = x.things.firstIndex(where: { $0.id == t.id }) { x.things[i].isOn = v } } }).labelsHidden().toggleStyle(.switch)
                    }
                }
                HStack(spacing: 8) { Line("New thing to note", newThing, example: "Something else", enter: addThing) { newThing = $0 }.modifier(FieldBox()); Choice("Kind", [(true, "Number"), (false, "Words")], isNumber) { isNumber = $0 }.frame(width: 110); Button("Add") { addThing() }.modifier(PaneButton()).accessibilityLabel("Add the thing").disabled(newThing.allSatisfy(\.isWhitespace)) }
                Note("Numbers get a quiet chart in Looking Back. Switched off, a thing is no longer asked for; what you noted stays.")
            }
            Pane(title: "Journals") {
                ForEach(model.shelf.journals) { j in
                    let n = model.entries.lazy.filter { $0.journal == j.id }.count
                    HStack(spacing: 8) {
                        Circle().fill(JournalColour.colour(j.colour, skin)).frame(width: 10, height: 10).accessibilityHidden(true)
                        Line("Name of the journal", j.name) { v in model.edit { x in if let i = x.journals.firstIndex(where: { $0.id == j.id }) { x.journals[i].name = String(v.prefix(60)) } } }.modifier(FieldBox())
                        Choice("Colour of \(j.name)", JournalColour.all.enumerated().map { ($0, $1.name) }, j.colour) { v in model.edit { x in if let i = x.journals.firstIndex(where: { $0.id == j.id }) { x.journals[i].colour = v } } }.frame(width: 100)
                        Button("Remove") { model.edit { $0.journals.removeAll { $0.id == j.id } } }.modifier(PaneButton()).accessibilityLabel("Remove \(j.name)").disabled(n > 0 || model.shelf.journals.count < 2 || model.current?.journal == j.id).help(n > 0 ? "There are entries in it" : "")
                    }
                }
                HStack(spacing: 8) { Line("New journal", newJournal, example: "Another journal", enter: addJournal) { newJournal = $0 }.modifier(FieldBox()); Button("Add") { addJournal() }.modifier(PaneButton()).accessibilityLabel("Add the journal").disabled(newJournal.allSatisfy(\.isWhitespace)) }
            }
            Pane(title: "Getting in") {
                SettingLine(title: "Password") { Button("Change…") { model.question = .password(.change) }.modifier(PaneButton()).accessibilityLabel("Change the password") }
                SettingLine(title: "Recovery key", note: model.hasRecovery ? "There is one. A new one makes it useless." : "There is none. Without it, a forgotten password means that everything is lost.") { Button(model.hasRecovery ? "Make a New One…" : "Make One…") { model.question = .password(.key) }.modifier(PaneButton()).accessibilityLabel("Make a recovery key") }
            }
            Pane(title: "Safe copy") {
                SettingLine(title: "Everything in one encrypted file", note: s.lastCopy.map { "The last one was made on \(JournalModel.long(Day(Date(timeIntervalSince1970: Double($0)), in: model.world.zone())))." } ?? "You have not made one yet. If this disk breaks, everything is lost.") { Button("Make a Copy…") { files.saveCopy() }.modifier(PaneButton()).disabled(model.progress != nil) }
                Note("It opens with the password and the recovery key of today, also after you change them here. Keep it on another disk.")
                SettingLine(title: "Bring one back", note: "It takes the place of this journal. This one is kept beside it.") { Button("Choose…") { files.pickCopy() }.modifier(PaneButton()).accessibilityLabel("Bring back a safe copy") }
                ForEach(model.diary.earlierDiaries, id: \.self) { u in SettingLine(title: u.lastPathComponent, note: "An earlier journal, still encrypted. Delete it in the Finder when you are sure.") { Button("Show in Finder") { files.show([u]) }.modifier(PaneButton()) } }
            }
            Pane(title: "In and out") {
                SettingLine(title: "Bring entries in", note: "From Markdown and text files, or from a Day One export (JSON, unpacked). They get a journal of their own.") { Button("Choose Files…") { files.pickImport() }.modifier(PaneButton()).disabled(model.progress != nil) }
                SettingLine(title: "Export everything", note: "As PDF, Markdown with photos, or plain text. That copy is not encrypted.") { Button("Export…") { model.question = .export(.everything) }.modifier(PaneButton()).disabled(model.progress != nil).accessibilityLabel("Export everything") }
            }
            Pane(title: "What you should know") {
                ForEach(["No outside security expert has checked this app.", "A harmful program that runs while the journal is open can read everything. So can anybody at your open Mac.", "macOS may write memory to its own swap file, which it encrypts. For a Mac that is switched off or sleeps long, FileVault should be on.", "The window asks macOS to keep it out of screenshots and screen sharing. That is not certain: newer programs can ignore it, and a camera always can.", "The app does not check spelling, because the spelling helper of macOS would see and could learn your words. Dictation and some input methods work outside this app.", "Photos and files you bring in are copies. The originals still lie where they were, unprotected.", "Deleted entries may still be in older backups of this Mac and in safe copies."], id: \.self) { Note("•  " + $0) }
            }
        }
    }
}
