import AppKit
import SwiftTerm

enum ThemeID: String, Codable, CaseIterable {
    case claudeCode = "Claude Code"
    case amberLight = "琥珀"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        if let matched = ThemeID(rawValue: raw) {
            self = matched
        } else {
            self = .claudeCode
        }
    }

    var displayName: String { rawValue }

    var theme: AppTheme {
        AppTheme.theme(for: self)
    }
}

struct AppTheme: Equatable {
    let id: ThemeID
    let isDark: Bool

    let sidebarBackground: NSColor
    let cardBackground: NSColor
    let borderColor: NSColor
    let headerBackground: NSColor
    let terminalBackground: NSColor
    let terminalForeground: NSColor
    let primaryText: NSColor
    let secondaryText: NSColor
    let accentColor: NSColor
    let runningColor: NSColor
    let idleColor: NSColor
    let exitedColor: NSColor
    let caretColor: NSColor
    let selectionColor: NSColor
    let sidebarSelectionBackground: NSColor
    let sidebarSelectionBorder: NSColor
    let ansiColors: [SwiftTerm.Color]

    var agyColorScheme: String {
        isDark ? "terminal" : "light"
    }

    static func terminalFont(size: Int, family: String = "") -> NSFont {
        let clamped = CGFloat(max(9, min(28, size)))
        if family == FontCatalog.systemMonoId {
            return NSFont.monospacedSystemFont(ofSize: clamped, weight: .regular)
        }
        if !family.isEmpty, let resolved = AppFonts.resolve(family: family, size: clamped, weight: .regular) {
            return resolved
        }
        if let custom = NSFont(name: "LXGWWenKaiMono-Regular", size: clamped) {
            return custom
        }
        return NSFont.monospacedSystemFont(ofSize: clamped, weight: .regular)
    }

    static func theme(for id: ThemeID) -> AppTheme {
        switch id {
        case .claudeCode:
            return AppTheme(
                id: .claudeCode,
                isDark: true,
                sidebarBackground: hexNS(0x171615),
                cardBackground: hexNS(0x282724),
                borderColor: hexNS(0x383632),
                headerBackground: hexNS(0x1F1E1D),
                terminalBackground: hexNS(0x1F1E1D),
                terminalForeground: hexNS(0xF4F3EE),
                primaryText: hexNS(0xF4F3EE),
                secondaryText: hexNS(0xADA79E),
                accentColor: hexNS(0xD97757),
                runningColor: hexNS(0x4EBA65),
                idleColor: hexNS(0x7A756D),
                exitedColor: hexNS(0xD9A45B),
                caretColor: hexNS(0xD97757),
                selectionColor: hexNS(0x4A3228, alpha: 0.85),
                sidebarSelectionBackground: hexNS(0xD97757, alpha: 0.20),
                sidebarSelectionBorder: hexNS(0xD97757, alpha: 0.42),
                ansiColors: makeAnsi(
                    0x2B2A27, 0xE5534B, 0x4EBA65, 0xD9A45B,
                    0xE8C4A8, 0xC98296, 0x5BA8A0, 0xADA79E,
                    0x7A756D, 0xD97757, 0x68CC7E, 0xE8BA6B,
                    0xE08363, 0xD99AAA, 0x73BFB7, 0xFAF9F5
                )
            )
        case .amberLight:
            // 中国传统色 · 锚色「琥珀」#CA6924 · NO.542 · 亮色
            return AppTheme(
                id: .amberLight,
                isDark: false,
                sidebarBackground: hexNS(0xF5DAC0),
                cardBackground: hexNS(0xFFEDDC),
                borderColor: hexNS(0xDFC0A4),
                headerBackground: hexNS(0xFCE2C6),
                terminalBackground: hexNS(0xFFE6CC),
                terminalForeground: hexNS(0x331B0C),
                primaryText: hexNS(0x331B0C),
                secondaryText: hexNS(0x7A5036),
                accentColor: hexNS(0xCA6924),
                runningColor: hexNS(0x3E6A3D),
                idleColor: hexNS(0x9E7A62),
                exitedColor: hexNS(0x8B5D33),
                caretColor: hexNS(0x5C3719),
                selectionColor: hexNS(0xD99B77, alpha: 0.65),
                sidebarSelectionBackground: hexNS(0xCA6924, alpha: 0.16),
                sidebarSelectionBorder: hexNS(0xCA6924, alpha: 0.40),
                ansiColors: makeAnsi(
                    0x391904, 0x5C3719, 0x3E6A3D, 0x5E5314,
                    0x2A52BE, 0x813C85, 0x126E82, 0x6E472F,
                    0x8A5D42, 0x8B5D33, 0x3E6A3D, 0x74692E,
                    0x355ECC, 0x8E4791, 0x136E82, 0x331B0C
                )
            )
        }
    }

    private static func hexNS(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    private static func hexTerm(_ hex: UInt32) -> SwiftTerm.Color {
        SwiftTerm.Color(
            red8: UInt16((hex >> 16) & 0xFF),
            green8: UInt16((hex >> 8) & 0xFF),
            blue8: UInt16(hex & 0xFF)
        )
    }

    private static func makeAnsi(
        _ c0: UInt32, _ c1: UInt32, _ c2: UInt32, _ c3: UInt32,
        _ c4: UInt32, _ c5: UInt32, _ c6: UInt32, _ c7: UInt32,
        _ c8: UInt32, _ c9: UInt32, _ c10: UInt32, _ c11: UInt32,
        _ c12: UInt32, _ c13: UInt32, _ c14: UInt32, _ c15: UInt32
    ) -> [SwiftTerm.Color] {
        [
            hexTerm(c0), hexTerm(c1), hexTerm(c2), hexTerm(c3),
            hexTerm(c4), hexTerm(c5), hexTerm(c6), hexTerm(c7),
            hexTerm(c8), hexTerm(c9), hexTerm(c10), hexTerm(c11),
            hexTerm(c12), hexTerm(c13), hexTerm(c14), hexTerm(c15),
        ]
    }
}
