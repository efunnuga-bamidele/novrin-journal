import JournalCore
import NovrinUI
import SwiftUI

/// The list on the left, the open page on the right.
struct JournalPage: View {
    let model: JournalModel, files: Files
    var body: some View {
        HStack(spacing: 14) {
            EntryList(model: model, files: files).frame(width: 310)
            ZStack {
                if let e = model.current { EntryPage(model: model, files: files, entry: e) }
                if let v = model.viewing, let p = model.current?.photos.first(where: { $0.id == v }) { PhotoViewer(model: model, files: files, entry: model.current?.id ?? "", photo: p, all: model.current?.photos ?? []).id(v) }
            }
        }
        .padding(.leading, 6).padding(.trailing, 20).padding(.bottom, 20)
    }
}
/// The paper that lists and pages lie on.
struct Sheet: ViewModifier {
    @Environment(\.skin) private var skin
    @Environment(\.palette) private var palette
    func body(content: Self.Content) -> some View {
        content.foregroundStyle(skin.ink)
            .background { let r = RoundedRectangle(cornerRadius: 16, style: .continuous); if skin.isLight { r.fill(Tone.paper) } else { r.fill(palette.dark.opacity(0.55)).overlay(r.fill(.white.opacity(0.06))).overlay(r.strokeBorder(Tone.edge)) } }
            .clipShape(.rect(cornerRadius: 16)).environment(\.colorScheme, skin.isLight ? .light : .dark).tint(skin.accent(palette))
    }
}

private struct EntryList: View {
    let model: JournalModel, files: Files
    @Environment(\.skin) private var skin
    private var isFiltered: Bool { model.journal != nil || model.tag != nil || model.onlyFavourites || !model.query.isEmpty }
    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(skin.soft).accessibilityHidden(true)
                    Line("Search", model.query, example: "Search everything", focus: model.wantsSearch) { model.query = $0 }
                    if !model.query.isEmpty { IconButton("Clear the search", "xmark.circle.fill") { model.query = "" }.frame(height: 18) }
                }.modifier(FieldBox())
                HStack(spacing: 6) {
                    Menu {
                        Picker("Journal", selection: Binding { model.journal } set: { model.journal = $0 }) { Text("All journals").tag(ID?.none); ForEach(model.shelf.journals) { Text(verbatim: $0.name).tag(ID?.some($0.id)) } }.pickerStyle(.inline)
                        if !model.tags.isEmpty { Picker("Tag", selection: Binding { model.tag } set: { model.tag = $0 }) { Text("All tags").tag(String?.none); ForEach(model.tags, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) } }.pickerStyle(.menu) }
                        Toggle("Only favourites", isOn: Binding { model.onlyFavourites } set: { model.onlyFavourites = $0 })
                    } label: { Text(verbatim: title).lineLimit(1) }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true).accessibilityLabel("Show: \(title)")
                    Spacer(minLength: 0)
                    IconButton("New entry", "square.and.pencil") { model.new() }
                }
            }
            .padding(12)
            Rectangle().fill(skin.faint).frame(height: 1)
            ZStack {
                EntryTable(model: model, entries: model.shown, chosen: model.current?.id, version: model.version)
                if model.shown.isEmpty { Text(isFiltered ? "Nothing here fits." : "Your entries will stand here.").font(.system(size: 13)).foregroundStyle(skin.soft).padding(20).allowsHitTesting(false) }
            }
            Rectangle().fill(skin.faint).frame(height: 1)
            HStack {
                Text(verbatim: model.shown.count == 1 ? "1 entry" : "\(model.shown.count.formatted()) entries").font(.system(size: 11.5)).foregroundStyle(skin.soft)
                Spacer()
                IconButton("Export these entries", "square.and.arrow.up") { model.question = .export(.shown) }.disabled(model.shown.isEmpty)
            }.padding(.horizontal, 12).frame(height: 34)
        }
        .modifier(Sheet())
    }
    private var title: String {
        let a = [model.journal.map(model.name(of:)), model.tag.map { "#" + $0 }, model.onlyFavourites ? "Favourites" : nil].compactMap(\.self)
        return a.isEmpty ? "All entries" : a.joined(separator: ", ")
    }
}

/// One entry: when, title, words, photos, and what else was noted.
private struct EntryPage: View {
    let model: JournalModel, files: Files, entry: Entry
    @Environment(\.skin) private var skin
    @State private var showsNotes = true
    @State private var isOver = false
    private static let titleFont: NSFont = { let d = NSFont.systemFont(ofSize: 25, weight: .semibold); return d.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 25) } ?? d }()
    private var question: String? {
        guard model.isNew || entry.writing.isEmpty, model.settings.asksQuestions else { return nil }
        return Questions.pick(Questions.own + model.shelf.questions, day: entry.day, model.asked)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            VStack(alignment: .leading, spacing: 6) {
                Line("Title", entry.title, example: "Title, if you like", font: Self.titleFont) { t in model.write(entry.id) { $0.title = String(t.prefix(500)) } }.padding(.leading, 5)
                PageEditor(model: model, page: model.pages, focus: model.wantsPage, question: entry.writing.text.isEmpty ? question ?? "Write…" : nil).frame(maxHeight: .infinity)
            }
            .frame(maxWidth: 720).padding(.horizontal, 34).padding(.top, 14).frame(maxWidth: .infinity)
            if entry.writing.text.isEmpty, question != nil {
                HStack { Button("Another Question") { model.asked += 1 }.modifier(PaneButton()); Note("Or write whatever you like. Questions can be switched off in Settings.") }.padding(.horizontal, 34).padding(.bottom, 10)
            }
            if !entry.photos.isEmpty || model.arriving > 0 { strip }
            Rectangle().fill(skin.faint).frame(height: 1)
            NotesBar(model: model, entry: entry)
        }
        .modifier(Sheet())
        .overlay { if isOver { RoundedRectangle(cornerRadius: 16).strokeBorder(skin.soft, lineWidth: 2) } }
        .dropDestination(for: URL.self) { u, _ in let f = u.filter(\.isFileURL); Task { await model.add(f.map { .file($0) }) }; return !f.isEmpty } isTargeted: { isOver = $0 }
    }
    private var head: some View {
        HStack(spacing: 8) {
            WhenPicker(model: model, entry: entry)
            if model.shelf.journals.count > 1 {
                Circle().fill(JournalColour.colour(model.shelf.journals.first { $0.id == entry.journal }?.colour ?? 0, skin)).frame(width: 8, height: 8).accessibilityHidden(true)
                Choice("In the journal", model.shelf.journals.map { ($0.id, $0.name) } + (model.shelf.journals.contains { $0.id == entry.journal } ? [] : [(entry.journal, "Journal")]), entry.journal) { j in model.write(entry.id) { $0.journal = j } }.fixedSize()
            }
            Spacer(minLength: 0)
            FormatMenu(model: model)
            IconButton("Add photos", "photo.badge.plus") { files.pickPhotos() }
            IconButton(entry.isFavourite ? "Take out of the favourites" : "Add to the favourites", entry.isFavourite ? "heart.fill" : "heart", colour: entry.isFavourite ? (skin.isLight ? Color(hex: 0xB92A70) : Color(hex: 0xFF9CCB)) : nil) { model.write(entry.id) { $0.isFavourite.toggle() } }
            Menu {
                Button("Export This Entry…") { model.question = .export(.entry(entry.id)) }.disabled(entry.isEmpty)
                Button("Earlier States…") { Task { await model.showEarlier(entry.id) } }.disabled(model.isNew)
                if !entry.removed.isEmpty { Menu("Put a Photo Back") { ForEach(entry.removed, id: \.photo.id) { r in Button("Photo taken out on \(JournalModel.say(Day(Date(timeIntervalSince1970: Double(r.time)), in: model.world.zone()), "dMMMM"))") { model.write(entry.id) { $0.putBack(r.photo.id) } } } } }
                Divider()
                Button("Move to the Trash") { model.delete(entry.id) }.disabled(model.isNew && entry.isEmpty)
            } label: { Image(systemName: "ellipsis.circle").font(.system(size: 13, weight: .semibold)) }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for this entry")
        }
        .padding(.horizontal, 18).padding(.top, 12).foregroundStyle(skin.soft)
    }
    private var strip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(entry.photos) { p in
                    Button { model.viewing = p.id } label: {
                        Thumb(album: model.album, id: p.id).frame(width: min(190, max(66, 100 * Double(p.width) / Double(max(1, p.height)))), height: 100).clipShape(.rect(cornerRadius: 10)).contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityLabel(p.caption.isEmpty ? "Photo" : "Photo: \(p.caption)")
                }
                if model.arriving > 0 { Busy(text: model.arriving == 1 ? "One photo is coming in…" : "\(model.arriving) photos are coming in…").padding(.horizontal, 12) }
            }.padding(.horizontal, 34)
        }.frame(height: 112).padding(.bottom, 10)
    }
}
/// Day and time of the entry. The clock on the wall, without a time zone.
private struct WhenPicker: View {
    let model: JournalModel, entry: Entry
    @State private var isOpen = false
    @Environment(\.skin) private var skin
    private static let zone = TimeZone(identifier: "UTC")!
    private var date: Date { entry.day.noon(in: Self.zone).addingTimeInterval(Double(entry.minute - 720) * 60) }
    var body: some View {
        Button { isOpen.toggle() } label: { Text(verbatim: "\(JournalModel.long(entry.day)), \(entry.time)").font(.system(size: 13, weight: .medium)).foregroundStyle(skin.soft).lineLimit(1).contentShape(.rect) }
            .buttonStyle(.plain).help("Change the day or the time").accessibilityLabel("\(JournalModel.long(entry.day)), \(entry.time). Change")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                DatePicker("When", selection: Binding { date } set: { d in let (a, b) = Import.wall(d, Self.zone); model.write(entry.id) { $0.day = a; $0.minute = b } }, displayedComponents: [.date, .hourAndMinute]).datePickerStyle(.field).labelsHidden().environment(\.timeZone, Self.zone).padding(14)
            }
    }
}
private struct FormatMenu: View {
    let model: JournalModel
    var body: some View {
        Menu {
            ForEach(PageFormat.allCases, id: \.self) { f in Button(f.title) { f.run(model) } }
        } label: { Image(systemName: "textformat").font(.system(size: 13, weight: .semibold)) }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Format")
    }
}
@MainActor enum PageFormat: String, CaseIterable {
    case bold, italic, heading, bullets, numbers, quote
    var title: String { switch self { case .bold: "Bold"; case .italic: "Italic"; case .heading: "Heading"; case .bullets: "List"; case .numbers: "Numbered List"; case .quote: "Quote" } }
    var key: (String, NSEvent.ModifierFlags) { switch self { case .bold: ("b", .command); case .italic: ("i", .command); case .heading: ("1", [.command, .option]); case .bullets: ("2", [.command, .option]); case .numbers: ("3", [.command, .option]); case .quote: ("4", [.command, .option]) } }
    func run(_ m: JournalModel) {
        guard let v = m.pageView, v.window != nil else { return }
        v.window?.makeFirstResponder(v)
        switch self { case .bold: v.toggle(Writing.Style.bold); case .italic: v.toggle(Writing.Style.italic); case .heading: v.toggle(Writing.Kind.heading); case .bullets: v.toggle(Writing.Kind.bullet); case .numbers: v.toggle(Writing.Kind.number); case .quote: v.toggle(Writing.Kind.quote) }
    }
}

/// Mood, small things and tags. All of it may stay empty.
private struct NotesBar: View {
    let model: JournalModel, entry: Entry
    @State private var newTag = ""
    @Environment(\.skin) private var skin
    private var things: [Shelf.Thing] { model.shelf.things.filter { t in t.isOn || !(entry.things[t.id] ?? "").isEmpty } }
    private func addTag() { let t = newTag; newTag = ""; for x in t.split(separator: ",") { model.write(entry.id) { $0.add(tag: String(x)) } } }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                if model.settings.notesMood || entry.mood != nil {
                    HStack(spacing: 5) {
                        ForEach(Mood.allCases, id: \.self) { m in
                            Button { model.write(entry.id) { $0.mood = $0.mood == m ? nil : m } } label: { Face(mood: m, isOn: entry.mood == m).frame(width: 25, height: 25).contentShape(.circle) }
                                .buttonStyle(.plain).help(m.title).accessibilityLabel("Mood: \(m.title)").accessibilityAddTraits(entry.mood == m ? .isSelected : [])
                        }
                        if let m = entry.mood { Text(verbatim: m.title).font(.system(size: 12)).foregroundStyle(skin.soft).accessibilityHidden(true) }
                    }
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(things) { t in
                            HStack(spacing: 5) {
                                Text(verbatim: t.name).font(.system(size: 12, weight: .medium)).foregroundStyle(skin.soft).accessibilityHidden(true)
                                Line(t.unit.isEmpty ? t.name : "\(t.name), \(t.unit)", entry.things[t.id] ?? "", example: t.unit.isEmpty ? "…" : t.unit, font: .systemFont(ofSize: 12.5)) { s in model.write(entry.id) { $0.things[t.id] = s.isEmpty ? nil : String(s.prefix(200)) } }.frame(width: t.kind == .number ? 58 : 110).padding(.horizontal, 7).padding(.vertical, 3).background(skin.ink.opacity(0.06), in: .rect(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(skin.ink.opacity(0.18)))
                            }
                        }
                    }
                }.scrollIndicators(.never).frame(height: 28)
            }
            HStack(spacing: 6) {
                Image(systemName: "number").font(.system(size: 11, weight: .semibold)).foregroundStyle(skin.soft).accessibilityHidden(true)
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(entry.tags, id: \.self) { t in
                            Button { model.write(entry.id) { $0.tags.removeAll { $0 == t } } } label: { HStack(spacing: 4) { Text(verbatim: t); Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 9).frame(height: 22).background(skin.ink.opacity(0.09), in: .capsule).contentShape(.capsule) }
                                .buttonStyle(.plain).help("Take this tag away").accessibilityLabel("Tag \(t). Take away")
                        }
                        Line("New tag", newTag, example: "Add a tag", font: .systemFont(ofSize: 12.5), enter: addTag) { newTag = $0; model.halfTag = $0 }.frame(width: 120)
                    }
                }.scrollIndicators(.never).frame(height: 24)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .onChange(of: entry.id) { newTag = ""; model.halfTag = "" }
    }
}

private struct PhotoViewer: View {
    let model: JournalModel, files: Files, entry: ID, photo: Photo, all: [Photo]
    @State private var image: CGImage?
    @State private var isBad = false
    @Environment(\.skin) private var skin
    private func step(_ n: Int) { if let i = all.firstIndex(where: { $0.id == photo.id }) { model.viewing = all[(i + n + all.count) % all.count].id } }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button("Back") { model.viewing = nil }.buttonStyle(.chip)
                Spacer()
                if all.count > 1 { Button("Previous") { step(-1) }.buttonStyle(.chip); Button("Next") { step(1) }.buttonStyle(.chip) }
                Button("Save a Copy…") { model.question = .savePhoto(photo, whole: false) }.buttonStyle(.chip)
                if photo.hasOriginal { Button("Save the Original…") { model.question = .savePhoto(photo, whole: true) }.buttonStyle(.chip) }
                Button("Take Out") { model.takeOut(photo.id) }.buttonStyle(.chip)
            }.padding(12)
            GeometryReader { g in
                ZStack {
                    if let i = image { Image(decorative: i, scale: 1).resizable().scaledToFit().frame(width: g.size.width, height: g.size.height).accessibilityLabel(photo.caption.isEmpty ? "Photo" : photo.caption).accessibilityElement() } else if isBad { Hint(text: "This photo is missing or damaged.") } else { ProgressView() }
                }.frame(width: g.size.width, height: g.size.height)
            }.padding(.horizontal, 12)
            Line("Caption", photo.caption, example: "A few words about it") { c in model.write(entry) { e in if let n = e.photos.firstIndex(where: { $0.id == photo.id }) { e.photos[n].caption = String(c.prefix(1_000)) } } }.modifier(FieldBox()).frame(maxWidth: 520).padding(12)
        }
        .foregroundStyle(.white).environment(\.skin, .dark).environment(\.colorScheme, .dark)
        .background(Color(hex: 0x120914), in: .rect(cornerRadius: 16))
        .task { image = await model.album.large(photo.id, side: 3_000); isBad = image == nil }
        .onExitCommand { model.viewing = nil }
    }
}
