import AppKit
import CoreText
import SwiftUI

struct FontChoice: Identifiable, Hashable {
    let id: String
    let label: String
    let familyName: String
    let isRecommended: Bool
    let isInstalled: Bool

    init(
        id: String,
        label: String,
        familyName: String = "",
        isRecommended: Bool = false,
        isInstalled: Bool = true
    ) {
        self.id = id
        self.label = label
        self.familyName = familyName
        self.isRecommended = isRecommended
        self.isInstalled = isInstalled
    }
}

enum AppFonts {
    private struct FontCacheKey: Hashable {
        let family: String
        let sizeTenths: Int
        let weightRaw: Int
        let monoDigit: Bool
    }

    private static let cacheLock = NSLock()
    private static var fontCache: [FontCacheKey: NSFont] = [:]

    static var uiFamily: String = ""
    static var uiSize: Int = 13

    static var scale: CGFloat {
        CGFloat(uiSize) / 13.0
    }

    static func ui(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let scaled = ((size * scale) * 2.0).rounded() / 2.0
        let family = uiFamily
        let key = FontCacheKey(
            family: family,
            sizeTenths: Int((scaled * 10.0).rounded()),
            weightRaw: Int((weight.rawValue * 1000.0).rounded()),
            monoDigit: false
        )
        cacheLock.lock()
        if let cached = fontCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let resolved: NSFont
        if !family.isEmpty, let custom = resolve(family: family, size: scaled, weight: weight) {
            resolved = custom
        } else {
            resolved = NSFont.systemFont(ofSize: scaled, weight: weight)
        }

        cacheLock.lock()
        fontCache[key] = resolved
        cacheLock.unlock()
        return resolved
    }

    static func uiMonoDigit(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let scaled = ((size * scale) * 2.0).rounded() / 2.0
        let family = uiFamily
        let key = FontCacheKey(
            family: family,
            sizeTenths: Int((scaled * 10.0).rounded()),
            weightRaw: Int((weight.rawValue * 1000.0).rounded()),
            monoDigit: true
        )
        cacheLock.lock()
        if let cached = fontCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let resolved: NSFont
        if !family.isEmpty, let custom = resolve(family: family, size: scaled, weight: weight) {
            if let tabular = applyMonospacedDigitsFeature(to: custom), hasMonospacedDigits(tabular) {
                resolved = tabular
            } else if hasMonospacedDigits(custom) {
                resolved = custom
            } else {
                resolved = NSFont.monospacedDigitSystemFont(ofSize: scaled, weight: weight)
            }
        } else {
            resolved = NSFont.monospacedDigitSystemFont(ofSize: scaled, weight: weight)
        }

        cacheLock.lock()
        fontCache[key] = resolved
        cacheLock.unlock()
        return resolved
    }

    static func applyMonospacedDigitsFeature(to font: NSFont) -> NSFont? {
        let featureSettings: [[NSFontDescriptor.FeatureKey: Int]] = [
            [
                .typeIdentifier: kNumberSpacingType,
                .selectorIdentifier: kMonospacedNumbersSelector,
            ]
        ]
        let descriptor = font.fontDescriptor.addingAttributes([
            .featureSettings: featureSettings
        ])
        return NSFont(descriptor: descriptor, size: font.pointSize)
    }

    static func hasMonospacedDigits(_ font: NSFont) -> Bool {
        let ctFont = font as CTFont
        let digitScalars: [UniChar] = Array(0x30...0x39).map { UniChar($0) }
        var glyphs = [CGGlyph](repeating: 0, count: digitScalars.count)
        guard CTFontGetGlyphsForCharacters(ctFont, digitScalars, &glyphs, digitScalars.count) else {
            return false
        }
        if glyphs.contains(0) {
            return false
        }

        // Measure via CTLine so AAT/OpenType tabular-number features (kMonospacedNumbersSelector / tnum) take effect.
        var minWidth: CGFloat = .greatestFiniteMagnitude
        var maxWidth: CGFloat = 0
        for digit in 0...9 {
            let attr = NSAttributedString(string: "\(digit)", attributes: [.font: font])
            let line = CTLineCreateWithAttributedString(attr)
            let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            guard w.isFinite, w > 0 else { return false }
            if w < minWidth { minWidth = w }
            if w > maxWidth { maxWidth = w }
        }
        return (maxWidth - minWidth) <= 0.15
    }

    static func resolve(family: String, size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        guard !family.isEmpty else { return nil }
        let key = FontCacheKey(
            family: "raw:\(family)",
            sizeTenths: Int((size * 10.0).rounded()),
            weightRaw: Int((weight.rawValue * 1000.0).rounded()),
            monoDigit: false
        )
        cacheLock.lock()
        if let cached = fontCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let fmWeight: Int
        if weight.rawValue <= NSFont.Weight.light.rawValue {
            fmWeight = 3
        } else if weight.rawValue < NSFont.Weight.medium.rawValue {
            fmWeight = 5
        } else if weight.rawValue < NSFont.Weight.semibold.rawValue {
            fmWeight = 6
        } else if weight.rawValue < NSFont.Weight.bold.rawValue {
            fmWeight = 8
        } else {
            fmWeight = 9
        }
        let found = NSFontManager.shared.font(withFamily: family, traits: [], weight: fmWeight, size: size)
            ?? NSFont(name: family, size: size)
        if let found {
            cacheLock.lock()
            fontCache[key] = found
            cacheLock.unlock()
        }
        return found
    }

    static func nsWeight(from weight: Font.Weight) -> NSFont.Weight {
        switch weight {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        default: return .regular
        }
    }

    static func swiftUI(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        let nsW = nsWeight(from: weight)
        if design == .default {
            return Font(ui(size, weight: nsW))
        }
        let scaled = ((size * scale) * 2.0).rounded() / 2.0
        if design == .monospaced {
            return Font(NSFont.monospacedSystemFont(ofSize: scaled, weight: nsW))
        }
        return .system(size: scaled, weight: weight, design: design)
    }

    static func previewFont(for choice: FontChoice, size: CGFloat, isTerminal: Bool) -> Font {
        let scaled = ((size * scale) * 2.0).rounded() / 2.0
        if !choice.isInstalled {
            return Font(NSFont.systemFont(ofSize: scaled, weight: .regular))
        }
        if choice.id.isEmpty {
            if isTerminal {
                return Font(AppTheme.terminalFont(size: Int(scaled.rounded()), family: ""))
            }
            return Font(NSFont.systemFont(ofSize: scaled, weight: .regular))
        }
        if choice.id == FontCatalog.systemMonoId {
            return Font(NSFont.monospacedSystemFont(ofSize: scaled, weight: .regular))
        }
        if let resolved = resolve(family: choice.id, size: scaled, weight: .regular) {
            return Font(resolved)
        }
        return Font(NSFont.systemFont(ofSize: scaled, weight: .regular))
    }
}

enum FontCatalog {
    static let systemMonoId = "__system_mono__"

    private struct ScannedFontEntry {
        let family: String
        let localizedName: String
    }

    private static let lock = NSLock()
    private static var hasScanned = false
    private static var scannedEntries: [ScannedFontEntry] = []
    private static var installedFamilySet: Set<String> = []
    private static var localizedNameByFamily: [String: String] = [:]
    private static var monospaceCache: [String: Bool] = [:]

    private static let recommendedUIFamilies: [(family: String, fallbackLabel: String)] = [
        ("PingFang SC", "PingFang SC"),
        ("LXGW WenKai", "霞鹜文楷"),
        ("Hiragino Sans GB", "冬青黑体"),
        ("Songti SC", "宋体"),
        ("Kaiti SC", "楷体"),
        ("Helvetica Neue", "Helvetica Neue"),
        ("Avenir Next", "Avenir Next"),
    ]

    private static let recommendedTerminalFamilies: [(family: String, fallbackLabel: String)] = [
        ("LXGW WenKai Mono", "霞鹜文楷 Mono"),
        ("Menlo", "Menlo"),
        ("Monaco", "Monaco"),
        ("JetBrains Mono", "JetBrains Mono"),
        ("Fira Code", "Fira Code"),
        ("Maple Mono", "Maple Mono"),
        ("Sarasa Mono SC", "Sarasa Mono SC"),
        ("Cascadia Code", "Cascadia Code"),
        ("PT Mono", "PT Mono"),
        ("Courier New", "Courier New"),
        ("Andale Mono", "Andale Mono"),
    ]

    static func refresh() {
        let fm = NSFontManager.shared
        let rawFamilies = fm.availableFontFamilies
        var entries: [ScannedFontEntry] = []
        entries.reserveCapacity(rawFamilies.count)
        var familySet: Set<String> = []
        var localizedMap: [String: String] = [:]

        for family in rawFamilies {
            guard !family.isEmpty, !family.hasPrefix(".") else { continue }
            guard familySet.insert(family).inserted else { continue }
            let rawLocalized = fm.localizedName(forFamily: family, face: nil)
            let display = rawLocalized.isEmpty ? family : rawLocalized
            localizedMap[family] = display
            entries.append(ScannedFontEntry(family: family, localizedName: display))
        }

        entries.sort { lhs, rhs in
            let order = lhs.localizedName.localizedStandardCompare(rhs.localizedName)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.family.localizedStandardCompare(rhs.family) == .orderedAscending
        }

        lock.lock()
        scannedEntries = entries
        installedFamilySet = familySet
        localizedNameByFamily = localizedMap
        monospaceCache.removeAll(keepingCapacity: true)
        hasScanned = true
        lock.unlock()
    }

    private static func ensureScanned() {
        lock.lock()
        let ready = hasScanned
        lock.unlock()
        if !ready {
            refresh()
        }
    }

    static func isInstalled(family: String) -> Bool {
        if family.isEmpty || family == systemMonoId {
            return true
        }
        ensureScanned()
        lock.lock()
        let result = installedFamilySet.contains(family)
        lock.unlock()
        return result
    }

    static func localizedDisplayName(for family: String) -> String {
        ensureScanned()
        lock.lock()
        let cached = localizedNameByFamily[family]
        lock.unlock()
        if let cached, !cached.isEmpty {
            return cached
        }
        let localized = NSFontManager.shared.localizedName(forFamily: family, face: nil)
        return localized.isEmpty ? family : localized
    }

    static func isMonospacedFamily(_ family: String) -> Bool {
        guard !family.isEmpty, !family.hasPrefix(".") else { return false }
        lock.lock()
        if let cached = monospaceCache[family] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let result = evaluateMonospacedFamily(family)

        lock.lock()
        monospaceCache[family] = result
        lock.unlock()
        return result
    }

    private static func evaluateMonospacedFamily(_ family: String) -> Bool {
        guard let font = AppFonts.resolve(family: family, size: 14.0, weight: .regular) else {
            return false
        }
        let ctFont = font as CTFont

        // Require real ASCII glyphs so symbol/dingbat fonts with .notdef boxes are excluded.
        let sampleChars: [UniChar] = [
            0x69, // 'i'
            0x6C, // 'l'
            0x57, // 'W'
            0x4D, // 'M'
            0x30, // '0'
            0x38, // '8'
        ]
        var glyphs = [CGGlyph](repeating: 0, count: sampleChars.count)
        guard CTFontGetGlyphsForCharacters(ctFont, sampleChars, &glyphs, sampleChars.count),
              !glyphs.contains(0) else {
            return false
        }

        // Condition 1: AppKit fixedPitchFontMask or CoreText kCTFontTraitMonoSpace.
        let fmTraits = NSFontManager.shared.traits(of: font)
        let ctTraits = CTFontGetSymbolicTraits(ctFont)
        let hasMonoTrait = fmTraits.contains(.fixedPitchFontMask) || ctTraits.contains(.traitMonoSpace)

        // Condition 2: Measured advance widths of narrow vs wide ASCII characters ('i' vs 'W', etc.) are equal.
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        _ = CTFontGetAdvancesForGlyphs(ctFont, .horizontal, glyphs, &advances, glyphs.count)
        let widths = advances.map(\.width)
        guard let minW = widths.min(), let maxW = widths.max(), minW > 0 else {
            return false
        }
        let tolerance: CGFloat = hasMonoTrait ? 0.5 : 0.15
        // Dual condition: recognizes fonts with fixedPitchFontMask/kCTFontTraitMonoSpace as well as
        // CJK+Latin dual-width monospace fonts (LXGW WenKai Mono, Sarasa Mono, Maple Mono) whose
        // ASCII narrow/wide characters ('i' vs 'W') share identical advance widths.
        return (maxW - minW) <= tolerance
    }

    static func uiChoices(selectedFamily: String? = nil) -> [FontChoice] {
        ensureScanned()
        lock.lock()
        let entries = scannedEntries
        let installed = installedFamilySet
        let localizedMap = localizedNameByFamily
        lock.unlock()

        var result: [FontChoice] = []
        var added: Set<String> = []

        if let selected = selectedFamily, !selected.isEmpty, selected != systemMonoId, !installed.contains(selected) {
            result.append(FontChoice(
                id: selected,
                label: "\(selected)（未安装 · 已回退默认）",
                familyName: selected,
                isRecommended: true,
                isInstalled: false
            ))
            added.insert(selected)
        }

        result.append(FontChoice(
            id: "",
            label: "系统默认（苹方）",
            familyName: "",
            isRecommended: true,
            isInstalled: true
        ))

        for (family, fallbackLabel) in recommendedUIFamilies where installed.contains(family) {
            let localized = localizedMap[family] ?? fallbackLabel
            let label = (localized == family && fallbackLabel != family) ? fallbackLabel : localized
            result.append(FontChoice(
                id: family,
                label: label,
                familyName: family,
                isRecommended: true,
                isInstalled: true
            ))
            added.insert(family)
        }

        for entry in entries where !added.contains(entry.family) {
            result.append(FontChoice(
                id: entry.family,
                label: entry.localizedName,
                familyName: entry.family,
                isRecommended: false,
                isInstalled: true
            ))
            added.insert(entry.family)
        }

        return result
    }

    static func terminalChoices(includeAllFonts: Bool = false, selectedFamily: String? = nil) -> [FontChoice] {
        ensureScanned()
        lock.lock()
        let entries = scannedEntries
        let installed = installedFamilySet
        let localizedMap = localizedNameByFamily
        lock.unlock()

        var result: [FontChoice] = []
        var added: Set<String> = []

        if let selected = selectedFamily, !selected.isEmpty, selected != systemMonoId, !installed.contains(selected) {
            result.append(FontChoice(
                id: selected,
                label: "\(selected)（未安装 · 已回退默认）",
                familyName: selected,
                isRecommended: true,
                isInstalled: false
            ))
            added.insert(selected)
        }

        result.append(FontChoice(
            id: "",
            label: "默认（霞鹜文楷 Mono）",
            familyName: "",
            isRecommended: true,
            isInstalled: true
        ))
        result.append(FontChoice(
            id: systemMonoId,
            label: "SF Mono（系统等宽）",
            familyName: "SF Mono",
            isRecommended: true,
            isInstalled: true
        ))

        for (family, fallbackLabel) in recommendedTerminalFamilies where installed.contains(family) {
            let localized = localizedMap[family] ?? fallbackLabel
            let label = (localized == family && fallbackLabel != family) ? fallbackLabel : localized
            result.append(FontChoice(
                id: family,
                label: label,
                familyName: family,
                isRecommended: true,
                isInstalled: true
            ))
            added.insert(family)
        }

        for entry in entries where !added.contains(entry.family) {
            if includeAllFonts || isMonospacedFamily(entry.family) {
                result.append(FontChoice(
                    id: entry.family,
                    label: entry.localizedName,
                    familyName: entry.family,
                    isRecommended: false,
                    isInstalled: true
                ))
                added.insert(entry.family)
            }
        }

        return result
    }

    static func displayLabel(for family: String, isTerminal: Bool) -> String {
        if family.isEmpty {
            return isTerminal ? "默认（霞鹜文楷 Mono）" : "系统默认（苹方）"
        }
        if isTerminal && family == systemMonoId {
            return "SF Mono（系统等宽）"
        }
        if !isInstalled(family: family) {
            return "\(family)（未安装 · 已回退默认）"
        }
        if isTerminal, let match = recommendedTerminalFamilies.first(where: { $0.family == family }) {
            let localized = localizedDisplayName(for: family)
            return (localized == family && match.fallbackLabel != family) ? match.fallbackLabel : localized
        }
        if !isTerminal, let match = recommendedUIFamilies.first(where: { $0.family == family }) {
            let localized = localizedDisplayName(for: family)
            return (localized == family && match.fallbackLabel != family) ? match.fallbackLabel : localized
        }
        return localizedDisplayName(for: family)
    }
}
