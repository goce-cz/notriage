import SwiftUI
import NotriageCore

/// NotriageCore.Tab clashes with SwiftUI.Tab, so the app always uses this name.
typealias TriageTab = NotriageCore.Tab
/// NotriageCore.Settings clashes with SwiftUI.Settings (the scene); this module-level name wins in every file.
typealias Settings = NotriageCore.Settings

/// The --p-* colour tokens of the design mock, for light and dark.
struct Palette {
    var bg, line, t1, t2, sel, chip, acc, red, green, grey, bub, bubline: Color
    /// Inside comment bubbles: code background and the bar of a block quote.
    var code, quotebar: Color

    static let light = Palette(
        bg: Color(hex: 0xffffff), line: Color(hex: 0xe1e3e6), t1: Color(hex: 0x1c1d1f), t2: Color(hex: 0x5c6068),
        sel: Color(hex: 0xf0f1f3), chip: Color(hex: 0xe9eaec), acc: Color(hex: 0x0b6e7a), red: Color(hex: 0xc2362b),
        green: Color(hex: 0x1b7a3e), grey: Color(hex: 0xa9adb4), bub: Color(hex: 0xf7f8f9), bubline: Color(hex: 0xe1e3e6),
        code: Color(hex: 0xebedf0), quotebar: Color(hex: 0xd0d3d8))

    static let dark = Palette(
        bg: Color(hex: 0x1f2125), line: Color(hex: 0x33363c), t1: Color(hex: 0xecedef), t2: Color(hex: 0xa3a7af),
        sel: Color(hex: 0x2b2e34), chip: Color(hex: 0x33363c), acc: Color(hex: 0x5cc4cf), red: Color(hex: 0xff7b72),
        green: Color(hex: 0x56d08a), grey: Color(hex: 0x6b6f77), bub: Color(hex: 0x34383f), bubline: Color(hex: 0x454a52),
        code: Color(hex: 0x282b31), quotebar: Color(hex: 0x5d626b))

    static func forScheme(_ scheme: ColorScheme) -> Palette { scheme == .dark ? .dark : .light }

    func tone(_ tone: Tone) -> Color {
        switch tone {
        case .review: return acc
        case .blocked: return red
        case .ready: return green
        case .neutral: return grey
        }
    }

    /// Avatar colours, picked by a hash of the login (same hash as the mock).
    static let avatarColors: [Color] = [0x4a6bc0, 0x9a548a, 0xa8642f, 0x3d826c, 0x7560b5, 0x9e4f58].map { Color(hex: $0) }
    static func avatarColor(_ login: String) -> Color {
        var n = 0
        for u in login.utf16 { n = (n * 31 + Int(u)) % 997 }
        return avatarColors[n % avatarColors.count]
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

private struct PaletteKey: EnvironmentKey { static let defaultValue = Palette.light }
extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// Sizes taken from the mock's CSS.
enum Metrics {
    static let panelWidth: CGFloat = 620
    static let panelRadius: CGFloat = 14
    static let snoozeLabelWidth: CGFloat = 24
    static let snoozeSlotMinHeight: CGFloat = 104
}
