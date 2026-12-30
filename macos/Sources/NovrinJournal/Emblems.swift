import NovrinUI
import SwiftUI

extension Emblem {
    /// The app itself: an open book under a small moon, clear at 16 pixels too.
    static let app = Emblem(light: 0xFFD9B8, middle: 0xC4526A, dark: 0x4A1240, body: square, marks: [
        .init("M120 104c-18-14-42-18-66-16v78c24-2 48 2 66 16 18-14 42-18 66-16V88c-24-2-48 2-66 16Z", stroke: 14), .init("M120 106v72", stroke: 12),
        .init("M128 44a20 20 0 1 0 16 30a16 16 0 0 1-16-30Z"),
    ])
    static let journal = Emblem(light: 0xFFD9B8, middle: 0xC4526A, dark: 0x4A1240, body: folded, marks: [.init("M74 92h50M74 122h92M74 152h70", stroke: 13)])
    static let calendar = Emblem(light: 0xBFE6FF, middle: 0x2A7FDC, dark: 0x123C8F, body: square, marks: [.init("M70 76h100v96H70ZM70 104h100", stroke: 12), .init("M94 62v22M146 62v22", stroke: 12)])
    static let memories = Emblem(light: 0xFFE3A5, middle: 0xD9711D, dark: 0x5C200B, body: circle, marks: [.init("M80 92a48 48 0 1 1-8 30", stroke: 12), .init("M72 74v24h24M120 92v28l20 12", stroke: 12)])
    static let charts = Emblem(light: 0xB9FFF3, middle: 0x2AA195, dark: 0x0B3B45, body: diamond, marks: [.init("M76 144l28-30 24 16 36-42", stroke: 13)])
    static let trash = Emblem(light: 0xDCCBFF, middle: 0x6A3FE6, dark: 0x25107A, body: square, marks: [.init("M72 88h96M100 88V72h40v16", stroke: 12), .init("M84 104l6 66h60l6-66", stroke: 12)])
}
extension Palette {
    /// An evening: warm, and dark enough for white words.
    static let dusk = Palette(main: 0xB84A66, deep: 0x5E2154, dark: 0x240B2E, bright: 0xFFC9A8)
}
extension Section {
    var emblem: Emblem { switch self { case .journal: .journal; case .calendar: .calendar; case .memories: .memories; case .charts: .charts; case .trash: .trash; case .settings: .settings } }
    var palette: Palette { switch self { case .journal: .dusk; case .calendar: .blue; case .memories: .orange; case .charts: .teal; case .trash: .violet; case .settings: .indigo } }
}
