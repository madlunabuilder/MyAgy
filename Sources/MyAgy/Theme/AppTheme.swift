import AppKit
import CoreText
import Darwin
import SwiftTerm

enum ThemeID: String, Codable, CaseIterable {
    case claudeCode = "Claude Code"
    case amberLight = "琥珀"
    case celadonLight = "天青"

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

    private struct TerminalFontCacheKey: Hashable {
        let family: String
        let size: Int
    }

    private static let terminalFontCacheLock = NSLock()
    private static var terminalFontCache: [TerminalFontCacheKey: NSFont] = [:]

    static func terminalFont(size: Int, family: String = "") -> NSFont {
        let clampedInt = max(9, min(28, size))
        let key = TerminalFontCacheKey(family: family, size: clampedInt)
        terminalFontCacheLock.lock()
        if let cached = terminalFontCache[key] {
            terminalFontCacheLock.unlock()
            return cached
        }
        terminalFontCacheLock.unlock()

        let clamped = CGFloat(clampedInt)
        let base: NSFont
        if family == FontCatalog.systemMonoId {
            base = NSFont.monospacedSystemFont(ofSize: clamped, weight: .regular)
        } else if !family.isEmpty, let resolved = AppFonts.resolve(family: family, size: clamped, weight: .regular) {
            base = resolved
        } else if let custom = NSFont(name: "LXGWWenKaiMono-Regular", size: clamped) {
            base = custom
        } else {
            base = NSFont.monospacedSystemFont(ofSize: clamped, weight: .regular)
        }

        let finalFont = patchOverflowingSingleCellSymbols(in: base, size: clamped)
        terminalFontCacheLock.lock()
        terminalFontCache[key] = finalFont
        terminalFontCacheLock.unlock()
        return finalFont
    }

    /// Prevents CJK-mono or custom fonts whose single-cell Unicode symbols (e.g. `⌘`, `⌥`, `→`, `●`)
    /// have 2x-wide glyphs (or fall back to wide proportional fonts like LucidaGrande) from overlapping
    /// adjacent characters in SwiftTerm's fixed-width cell grid.
    private static func patchOverflowingSingleCellSymbols(in base: NSFont, size: CGFloat) -> NSFont {
        let ctBase = base as CTFont
        var mChar: [UniChar] = [0x4D] // 'M'
        var mGlyph: [CGGlyph] = [0]
        var mAdv: [CGSize] = [.zero]
        guard CTFontGetGlyphsForCharacters(ctBase, &mChar, &mGlyph, 1), mGlyph[0] != 0 else {
            return base
        }
        _ = CTFontGetAdvancesForGlyphs(ctBase, .horizontal, &mGlyph, &mAdv, 1)
        let cellW = mAdv[0].width
        guard cellW.isFinite, cellW >= 3.0 else { return base }

        // Probe whether any wcwidth==1 symbols in U+2010..U+2BFF (skipping Box Drawing & Block Elements
        // which SwiftTerm draws natively) overflow > 1.25 * cellWidth in `base`.
        let utf8Locale = newlocale(LC_CTYPE_MASK, "UTF-8", nil)
        let prevLocale = uselocale(utf8Locale)
        defer {
            _ = uselocale(prevLocale)
            if let utf8Locale { freelocale(utf8Locale) }
        }

        var filteredCharSet = CTFontCopyCharacterSet(ctBase) as CharacterSet
        let overflowThreshold = cellW * 1.25
        var removedCount = 0

        let scanRanges: [ClosedRange<UInt32>] = [
            0x2010...0x24FF, // General Punctuation, Arrows, Math, Technical (⌘ ⌥ ⇧ ⌃ ⏎ ⌫ ⎋), Enclosed
            0x25A0...0x2BFF, // Geometric Shapes (● ◆ ▲), Misc Symbols, Dingbats (✓ ✖ ★), Misc Arrows
        ]
        for range in scanRanges {
            for cp in range {
                guard let scalar = Unicode.Scalar(cp), filteredCharSet.contains(scalar) else { continue }
                guard wcwidth(wchar_t(cp)) == 1 else { continue }
                var u16 = UniChar(cp)
                var glyph: CGGlyph = 0
                if CTFontGetGlyphsForCharacters(ctBase, &u16, &glyph, 1), glyph != 0 {
                    var adv = CGSize.zero
                    _ = CTFontGetAdvancesForGlyphs(ctBase, .horizontal, &glyph, &adv, 1)
                    if adv.width > overflowThreshold {
                        filteredCharSet.remove(scalar)
                        removedCount += 1
                    }
                }
            }
        }

        // Also check whether base is missing `⌘` (U+2318); if so, attach monospace cascade so it
        // falls back to Menlo / SF Mono instead of proportional LucidaGrande (13pt wide).
        var cmdChar: [UniChar] = [0x2318]
        var cmdGlyph: [CGGlyph] = [0]
        let hasNativeCmd = CTFontGetGlyphsForCharacters(ctBase, &cmdChar, &cmdGlyph, 1) && cmdGlyph[0] != 0
        guard removedCount > 0 || !hasNativeCmd else {
            return base
        }

        var cascade: [NSFontDescriptor] = []
        if let menlo = NSFont(name: "Menlo-Regular", size: size) {
            cascade.append(menlo.fontDescriptor)
        }
        cascade.append(NSFont.monospacedSystemFont(ofSize: size, weight: .regular).fontDescriptor)
        if let symbols = NSFont(name: "AppleSymbols", size: size) {
            cascade.append(symbols.fontDescriptor)
        }

        var attrs: [NSFontDescriptor.AttributeName: Any] = [
            .cascadeList: cascade,
        ]
        if removedCount > 0 {
            attrs[.characterSet] = filteredCharSet as NSCharacterSet
        }
        let patchedDesc = base.fontDescriptor.addingAttributes(attrs)
        return NSFont(descriptor: patchedDesc, size: size) ?? base
    }

    private static let cachedClaudeCodeTheme = AppTheme(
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

    // 中国传统色 · 锚色「琥珀」#CA6924 · NO.542 · 亮色
    private static let cachedAmberLightTheme = AppTheme(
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

    // 中国传统色 · 锚色「翠微 / 天青」#2A7B6F · 柔光青瓷亮色（与琥珀同明度）
    private static let cachedCeladonLightTheme = AppTheme(
        id: .celadonLight,
        isDark: false,
        sidebarBackground: hexNS(0xD3E2DB),
        cardBackground: hexNS(0xEBF4EF),
        borderColor: hexNS(0xB8CFC5),
        headerBackground: hexNS(0xD9E7E0),
        terminalBackground: hexNS(0xDFECE6),
        terminalForeground: hexNS(0x132925),
        primaryText: hexNS(0x132925),
        secondaryText: hexNS(0x486660),
        accentColor: hexNS(0x2A7B6F),
        runningColor: hexNS(0x2B7A4B),
        idleColor: hexNS(0x76918B),
        exitedColor: hexNS(0xB36B2C),
        caretColor: hexNS(0x1F6359),
        selectionColor: hexNS(0x8DC4B7, alpha: 0.58),
        sidebarSelectionBackground: hexNS(0x2A7B6F, alpha: 0.15),
        sidebarSelectionBorder: hexNS(0x2A7B6F, alpha: 0.38),
        ansiColors: makeAnsi(
            0x132925, 0xA8383B, 0x2B7A4B, 0x8A6116,
            0x23559C, 0x7C3F7E, 0x197278, 0x4D6B64,
            0x5F7D76, 0xC04542, 0x256F44, 0x9A6B19,
            0x2B62B0, 0x8C498E, 0x1D7D82, 0x132925
        )
    )

    static func theme(for id: ThemeID) -> AppTheme {
        switch id {
        case .claudeCode:
            return cachedClaudeCodeTheme
        case .amberLight:
            return cachedAmberLightTheme
        case .celadonLight:
            return cachedCeladonLightTheme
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
