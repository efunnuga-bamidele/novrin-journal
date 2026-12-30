import AppKit
import JournalCore
import SwiftUI

/// Opened photos, in the memory only, and only while the diary is open.
@MainActor final class Album {
    private let diary: Diary, pictures: Pictures
    private var small: [ID: CGImage] = [:], order: [ID] = [], session = 0
    private var running: [ID: Task<CGImage?, Never>] = [:]
    init(_ d: Diary, _ p: Pictures) { (diary, pictures) = (d, p) }
    func forget() { session += 1; (small, order, running) = ([:], [], [:]); pictures.stop() }
    func ready(_ id: ID) -> CGImage? { small[id] }
    /// Nil when it is missing or damaged.
    func preview(_ id: ID) async -> CGImage? {
        if let i = small[id] { return i }
        if let t = running[id] { return await t.value }
        let mine = session, d = diary, p = pictures
        let t = Task { try? await apart { try p.open(try d.readPhoto(id, .preview)).image } }
        running[id] = t
        let i = await t.value
        guard mine == session else { return nil }
        running[id] = nil
        if let i {
            small[id] = i
            order.append(id)
            if order.count > 300 { small[order.removeFirst()] = nil }
        }
        return i
    }
    func large(_ id: ID, side: Int) async -> CGImage? {
        let mine = session, d = diary, p = pictures
        let i = try? await apart { try p.open(try d.readPhoto(id, .photo), side: side).image }
        return mine == session ? i ?? nil : nil
    }
}

/// A small photo that fills its place.
struct Thumb: View {
    let album: Album, id: ID
    @State private var image: CGImage?
    @State private var isBad = false
    var body: some View {
        ZStack {
            Rectangle().fill(.gray.opacity(0.22))
            if let i = image ?? album.ready(id) { GeometryReader { g in Image(decorative: i, scale: 1).resizable().scaledToFill().frame(width: g.size.width, height: g.size.height).clipped() } } else if isBad { Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary) }
        }
        .clipped()
        .task(id: id) { (image, isBad) = (nil, false); image = await album.preview(id); isBad = image == nil }
    }
}
