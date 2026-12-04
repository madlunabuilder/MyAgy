import AppKit
import SwiftTerm

enum ThemeID: String, Codable, CaseIterable {
    case claudeCode = "Claude Code"
    case tokyoNight = "Tokyo Night"
    case pro = "Pro"
    case basic = "Basic"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        if let matched = ThemeID(rawValue: raw) {
            self = matched
        } else {
            switch raw {
            case "claudeWarm": self = .claudeCode
            case "tokyoNight": self = .tokyoNight
            case "paperLight": self = .basic
            default: self = .claudeCode
            }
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
                ansiColors: makeAnsi(
                    0x2B2A27, 0xE5534B, 0x4EBA65, 0xD9A45B,
                    0xE8C4A8, 0xC98296, 0x5BA8A0, 0xADA79E,
                    0x7A756D, 0xD97757, 0x68CC7E, 0xE8BA6B,
                    0xE08363, 0xD99AAA, 0x73BFB7, 0xFAF9F5
                )
            )
        case .tokyoNight:
            return AppTheme(
                id: .tokyoNight,
                isDark: true,
                sidebarBackground: hexNS(0x13141C),
                cardBackground: hexNS(0x1C1E2D),
                borderColor: hexNS(0x2E344E),
                headerBackground: hexNS(0x16161E),
                terminalBackground: hexNS(0x1A1B26),
                terminalForeground: hexNS(0xC0CAF5),
                primaryText: hexNS(0xC0CAF5),
                secondaryText: hexNS(0x737DA2),
                accentColor: hexNS(0x7AA2F7),
                runningColor: hexNS(0x9ECE6A),
                idleColor: hexNS(0x565F89),
                exitedColor: hexNS(0xE0AF68),
                caretColor: hexNS(0x7AA2F7),
                selectionColor: hexNS(0x33467C, alpha: 0.78),
                ansiColors: makeAnsi(
                    0x15161E, 0xF7768E, 0x9ECE6A, 0xE0AF68,
                    0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xA9B1D6,
                    0x414868, 0xF7768E, 0x9ECE6A, 0xE0AF68,
                    0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xC0CAF5
                )
            )
        case .pro:
            return AppTheme(
                id: .pro,
                isDark: true,
                sidebarBackground: hexNS(0x111111),
                cardBackground: hexNS(0x1C1C1E),
                borderColor: hexNS(0x323236),
                headerBackground: hexNS(0x141414),
                terminalBackground: hexNS(0x000000),
                terminalForeground: hexNS(0xF2F2F2),
                primaryText: hexNS(0xF2F2F2),
                secondaryText: hexNS(0x9A9AA0),
                accentColor: hexNS(0xD97757),
                runningColor: hexNS(0x4EBA65),
                idleColor: hexNS(0x6E6E73),
                exitedColor: hexNS(0xD9A45B),
                caretColor: hexNS(0x808080),
                selectionColor: hexNS(0x333338, alpha: 0.85),
                ansiColors: makeAnsi(
                    0x000000, 0x990000, 0x00A600, 0x999900,
                    0x2066B2, 0xB200B2, 0x00A6B2, 0xBFBFBF,
                    0x666666, 0xE50000, 0x00D900, 0xE5E500,
                    0x3B8EEA, 0xE500E5, 0x00E5E5, 0xE5E5E5
                )
            )
        case .basic:
            return AppTheme(
                id: .basic,
                isDark: false,
                sidebarBackground: hexNS(0xF2F0EC),
                cardBackground: hexNS(0xFFFFFF),
                borderColor: hexNS(0xDCD8D0),
                headerBackground: hexNS(0xF7F5F0),
                terminalBackground: hexNS(0xFFFFFF),
                terminalForeground: hexNS(0x1D1C1A),
                primaryText: hexNS(0x1D1C1A),
                secondaryText: hexNS(0x6E6A63),
                accentColor: hexNS(0xC96442),
                runningColor: hexNS(0x2E8540),
                idleColor: hexNS(0x9A948A),
                exitedColor: hexNS(0xB87514),
                caretColor: hexNS(0x7F7F7F),
                selectionColor: hexNS(0xDCE8F8, alpha: 0.90),
                ansiColors: makeAnsi(
                    0x1D1C1A, 0xC63B32, 0x2E7D32, 0x9C6500,
                    0x2563EB, 0x8E3B9E, 0x0E7490, 0x6E6A63,
                    0x57534E, 0xDC2626, 0x16A34A, 0xB45309,
                    0x1D4ED8, 0x9333EA, 0x0891B2, 0x1C1917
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
