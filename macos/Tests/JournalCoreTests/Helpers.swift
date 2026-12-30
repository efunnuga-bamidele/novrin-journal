import Foundation
import Testing
@testable import JournalCore

let clock = Date(timeIntervalSince1970: 1_798_500_000)
let right = "a lamp in the harbour 9", other = "quiet otters read maps 4"
let may = Day(2026, 5, 3)!

final class Watch: @unchecked Sendable {
    private let turn = NSLock()
    private var d = clock
    var now: Date { get { turn.withLock { d } } set { turn.withLock { d = newValue } } }
}
/// A folder of its own, deleted at the end.
final class Place: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("novrin-journal-test-\(UUID().uuidString)", isDirectory: true)
    let watch = Watch()
    var home: URL { url.appendingPathComponent("home", isDirectory: true) }
    init() { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    /// The folder stays as long as this diary.
    func diary(_ disk: Disk = Disk()) -> Diary { Diary(home: home, rounds: 10_000, disk: disk, now: { self.watch.now }) }
    /// Every file with its bytes.
    static func files(_ u: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        for case let f as URL in FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)! where (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            out[String(f.resolvingSymlinksInPath().path.dropFirst(u.resolvingSymlinksInPath().path.count + 1))] = try! Data(contentsOf: f)
        }
        return out
    }
    func copy(_ name: String) -> Place { let p = Place(); try! FileManager.default.copyItem(at: home, to: p.home); return p }
}
func entry(_ title: String, _ text: String = "", day: Day = may, minute: Int = 600, journal: ID = String(repeating: "a", count: 32)) -> Entry {
    var e = Entry(journal: journal, day: day, minute: minute, now: 1_798_500_000)
    (e.title, e.writing) = (title, Writing(text))
    return e
}
func flip(_ d: Data, _ n: Int, by x: UInt8 = 1) -> Data { var e = d; e[e.startIndex + n] ^= x; return e }
func trouble(_ body: () throws -> Void) -> Trouble? { do { try body(); return nil } catch { return error as? Trouble ?? .unreadable("\(error)") } }
func titles(_ o: Diary.Opened) -> [String] { o.entries.map(\.title).sorted() }
