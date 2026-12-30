import Foundation

public typealias ID = String
public func newID() -> ID { Crypto.random(16).hex }
public enum Limits {
    public static let entries = 100_000, text = 1_000_000, photos = 200, photoFile = 200_000_000, pixels = 200_000_000, dots = 50_000_000, textFile = 10_000_000, jsonFile = 300_000_000, importFiles = 20_000
    public static let rounds: ClosedRange<UInt32> = 10_000...50_000_000
    /// How long deleted entries and photos stay.
    public static let trashDays = 30
    static let entryStep = 4_096, previewStep = 16_384, photoStep = 65_536
    /// The largest sealed entry, shelf or list that is read.
    static let sealed = 64 << 20, photoSealed = 700 << 20
}
public struct Photo: Codable, Hashable, Sendable, Identifiable {
    public var id: ID, width: Int, height: Int, caption = "", hasOriginal = false
    public init(id: ID, width: Int, height: Int, hasOriginal: Bool = false) { (self.id, self.width, self.height, self.hasOriginal) = (id, width, height, hasOriginal) }
}
public struct RemovedPhoto: Codable, Hashable, Sendable {
    public var photo: Photo, time: Int
    public init(photo: Photo, time: Int) { (self.photo, self.time) = (photo, time) }
}

public enum Mood: Int, Codable, CaseIterable, Sendable {
    case veryLow = 1, low, between, good, veryGood
    public var title: String { switch self { case .veryLow: "Very low"; case .low: "Low"; case .between: "In between"; case .good: "Good"; case .veryGood: "Very good" } }
}

/// One entry. Day and minute are the clock on the wall where it was written.
public struct Entry: Equatable, Sendable, Identifiable {
    public var id = newID(), journal: ID, day: Day, minute: Int, title = "", writing = Writing()
    public var photos: [Photo] = [], removed: [RemovedPhoto] = []
    public var mood: Mood?, things: [ID: String] = [:], tags: [String] = [], isFavourite = false
    public var created: Int, changed: Int, deleted: Int?

    public init(journal: ID, day: Day, minute: Int, now: Int) { (self.journal, self.day, self.minute, created, changed) = (journal, day, min(1439, max(0, minute)), now, now) }
    /// Nothing in it that somebody would miss.
    public var isEmpty: Bool { title.allSatisfy(\.isWhitespace) && writing.isEmpty && photos.isEmpty && removed.isEmpty && mood == nil && tags.isEmpty && things.values.allSatisfy { $0.allSatisfy(\.isWhitespace) } }
    /// For lists: the title, or the first words.
    public var name: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        let f = writing.firstLine()
        return !f.isEmpty ? f : photos.isEmpty ? "Without words" : photos.count == 1 ? "A photo" : "\(photos.count) photos"
    }
    public var time: String { String(format: "%02d:%02d", minute / 60, minute % 60) }
    /// Newest first: by day and time, then by when it was made.
    public var order: Order { Order(day: day, minute: minute, created: created, id: id) }
    public struct Order: Comparable, Hashable, Sendable {
        let day: Day, minute: Int, created: Int, id: ID
        public static func < (a: Order, b: Order) -> Bool { a.day != b.day ? a.day > b.day : a.minute != b.minute ? a.minute > b.minute : a.created != b.created ? a.created > b.created : a.id < b.id }
    }
    /// One tag once, whatever its capitals.
    public mutating func add(tag: String) {
        let t = String(tag.trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespacesAndNewlines)).prefix(60))
        guard !t.isEmpty, tags.count < 100, !tags.contains(where: { $0.compare(t, options: .caseInsensitive) == .orderedSame }) else { return }
        tags.append(t)
    }
    public mutating func take(out photo: ID, now: Int) {
        guard let n = photos.firstIndex(where: { $0.id == photo }) else { return }
        removed.append(RemovedPhoto(photo: photos.remove(at: n), time: now))
    }
    public mutating func putBack(_ photo: ID) {
        guard let n = removed.firstIndex(where: { $0.photo.id == photo }) else { return }
        photos.append(removed.remove(at: n).photo)
    }
    /// All photo files that belong to it.
    public var files: [ID] { photos.map(\.id) + removed.map(\.photo.id) }
}

extension Entry: Codable {
    private enum K: String, CodingKey { case format, id, journal, day, minute, title, text, kinds, marks, photos, removed, mood, things, tags, isFavourite, created, changed, deleted }
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        let f = try c.decode(Int.self, forKey: .format)
        guard f == 1 else { throw f > 1 ? Trouble.newer : Trouble.damaged }
        id = try c.decode(ID.self, forKey: .id)
        journal = try c.decode(ID.self, forKey: .journal)
        day = try c.decode(Day.self, forKey: .day)
        minute = min(1439, max(0, try c.decode(Int.self, forKey: .minute)))
        title = try c.decode(String.self, forKey: .title)
        let kinds = try c.decode(String.self, forKey: .kinds).map { Writing.Kind(rawValue: $0) ?? .plain }
        let marks = try c.decode([[Int]].self, forKey: .marks)
        writing = Writing(try c.decode(String.self, forKey: .text), kinds: kinds, marks: marks.compactMap { $0.count == 3 ? .init($0[0], $0[1], .init(rawValue: $0[2])) : nil })
        photos = try c.decode([Photo].self, forKey: .photos)
        removed = try c.decode([RemovedPhoto].self, forKey: .removed)
        mood = try c.decodeIfPresent(Int.self, forKey: .mood).flatMap(Mood.init)
        things = try c.decode([ID: String].self, forKey: .things)
        tags = try c.decode([String].self, forKey: .tags)
        isFavourite = try c.decode(Bool.self, forKey: .isFavourite)
        created = try c.decode(Int.self, forKey: .created)
        changed = try c.decode(Int.self, forKey: .changed)
        deleted = try c.decodeIfPresent(Int.self, forKey: .deleted)
        guard ([id] + files).allSatisfy({ Data(hex: $0, count: 16) != nil }) else { throw Trouble.damaged }
    }
    public func encode(to e: any Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(1, forKey: .format)
        try c.encode(id, forKey: .id); try c.encode(journal, forKey: .journal); try c.encode(day, forKey: .day); try c.encode(minute, forKey: .minute)
        try c.encode(title, forKey: .title); try c.encode(writing.text, forKey: .text); try c.encode(writing.kindLetters, forKey: .kinds)
        try c.encode(writing.marks.map { [$0.from, $0.length, $0.style.rawValue] }, forKey: .marks)
        try c.encode(photos, forKey: .photos); try c.encode(removed, forKey: .removed); try c.encodeIfPresent(mood?.rawValue, forKey: .mood)
        try c.encode(things, forKey: .things); try c.encode(tags, forKey: .tags); try c.encode(isFavourite, forKey: .isFavourite)
        try c.encode(created, forKey: .created); try c.encode(changed, forKey: .changed); try c.encodeIfPresent(deleted, forKey: .deleted)
    }
}

/// What does not belong to one entry.
public struct Shelf: Codable, Equatable, Sendable {
    public struct Journal: Codable, Equatable, Sendable, Identifiable {
        public var id = newID(), name: String, colour = 0
        public init(_ name: String, colour: Int = 0) { (self.name, self.colour) = (name, colour) }
    }
    /// Something small to note each day.
    public struct Thing: Codable, Equatable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable { case number, words }
        public var id = newID(), name: String, kind: Kind, unit = "", isOn = true
        public init(_ name: String, _ kind: Kind, unit: String = "") { (self.name, self.kind, self.unit) = (name, kind, unit) }
    }
    public struct Settings: Codable, Equatable, Sendable {
        /// Minutes without a key or click.
        public var lockAfter = 5
        public var asksQuestions = true, keepsOriginals = false, notesMood = true
        public var lastCopy: Int?
        public static let locks = [1, 2, 5, 10, 15, 30, 60]
        public init() {}
    }
    public var format = 1
    public var journals = [Journal("Journal")]
    public var things = [Thing("Sleep", .number, unit: "hours"), Thing("Sport", .number, unit: "minutes"), Thing("Weather", .words)]
    public var questions: [String] = []
    public var settings = Settings()
    /// When the diary was opened last, to the day; and whether the trash waits for the next opening.
    public var opened: Int?, waits: Bool?
    public init() {}
    mutating func tidy() {
        if journals.isEmpty { journals = [Journal("Journal")] }
        settings.lockAfter = min(1440, max(1, settings.lockAfter))
    }
}
struct Listing: Codable, Equatable { 
    var format = 1, keys: UInt64 = 0, entries: [ID: UInt64] = [:]
    /// Only in a safe copy: the photos in it.
    var photos: [ID]?
    /// Entries that went missing; the user was told once.
    var lost: [ID]?
}

public enum Questions {
    public static let own = ["What was good today?", "What is on your mind right now?", "Who did you talk to, and about what?", "What did you notice outside?", "What would you like to remember from today?", "What made you laugh?", "What was difficult, and what helped?", "What are you looking forward to?", "What did you eat, and with whom?", "What did you learn or find out?", "Which small thing went well?", "What would you tell a friend about this day?", "What are you thankful for?", "What did you decide?", "Which song, book or film is with you these days?", "What do you want to do differently tomorrow?"]
    /// A question for this day; `n` counts how often another one was wanted.
    public static func pick(_ all: [String], day: Day, _ n: Int) -> String? {
        let good = all.filter { !$0.allSatisfy(\.isWhitespace) }
        guard !good.isEmpty else { return nil }
        let k = (day.year * 372 + day.month * 31 + day.day) * 7 + n
        return good[((k % good.count) + good.count) % good.count]
    }
}
