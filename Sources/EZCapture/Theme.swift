import AppKit
import SwiftUI

/// Colours taken from the EZ Capture design (dark window, purple accent, red record dot).
enum Theme {
    static let window = Color(hex: 0x1B1C21)
    static let card = Color(hex: 0x1F2025)
    static let cardHover = Color(hex: 0x24252B)
    static let cardBorder = Color.white.opacity(0.13)
    static let field = Color(hex: 0x24252B)
    static let fieldBorder = Color.white.opacity(0.22)
    static let accent = Color(hex: 0x7262F2)
    static let accentTop = Color(hex: 0x7868F3)
    static let accentBottom = Color(hex: 0x6A59EC)
    static let selectedTop = Color(hex: 0x2D2852)
    static let selectedBottom = Color(hex: 0x252240)
    static let text = Color(hex: 0xF2F2F5)
    static let secondaryText = Color(hex: 0xA3A3AD)
    static let toggleOff = Color(hex: 0x3A3B42)
    static let red = Color(hex: 0xEF4648)
    static let stopTop = Color(hex: 0xE5484D)
    static let stopBottom = Color(hex: 0xCC3A3F)
    static let warning = Color(hex: 0xF5A524)
    static let separator = Color.white.opacity(0.09)

    static let nsWindow = NSColor(hex: 0x1B1C21)
    static let nsAccent = NSColor(hex: 0x7262F2)
    static let nsRed = NSColor(hex: 0xEF4648)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}
