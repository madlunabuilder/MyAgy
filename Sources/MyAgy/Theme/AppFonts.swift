import AppKit

struct FontChoice: Identifiable, Hashable {
    let id: String
    let label: String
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
            resolved = custom
        } else {
            resolved = NSFont.monospacedDigitSystemFont(ofSize: scaled, weight: weight)
        }

        cacheLock.lock()
        fontCache[key] = resolved
        cacheLock.unlock()
        return resolved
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
}

enum FontCatalog {
    static let systemMonoId = "__system_mono__"

    private static let availableFamilies: Set<String> = Set(NSFontManager.shared.availableFontFamilies)

    static func uiChoices() -> [FontChoice] {
        var result: [FontChoice] = [
            FontChoice(id: "", label: "系统默认（苹方）")
        ]
        let candidates: [(String, String)] = [
            ("PingFang SC", "PingFang SC"),
            ("LXGW WenKai", "霞鹜文楷"),
            ("Hiragino Sans GB", "冬青黑体"),
            ("Songti SC", "宋体"),
            ("Kaiti SC", "楷体"),
            ("Helvetica Neue", "Helvetica Neue"),
            ("Avenir Next", "Avenir Next"),
        ]
        for (family, label) in candidates where availableFamilies.contains(family) {
            result.append(FontChoice(id: family, label: label))
        }
        return result
    }

    static func terminalChoices() -> [FontChoice] {
        var result: [FontChoice] = [
            FontChoice(id: "", label: "默认（霞鹜文楷 Mono）"),
            FontChoice(id: systemMonoId, label: "SF Mono（系统等宽）"),
        ]
        let candidates: [(String, String)] = [
            ("LXGW WenKai Mono", "霞鹜文楷 Mono"),
            ("Menlo", "Menlo"),
            ("Monaco", "Monaco"),
            ("Courier New", "Courier New"),
            ("PT Mono", "PT Mono"),
            ("Andale Mono", "Andale Mono"),
            ("JetBrains Mono", "JetBrains Mono"),
            ("Fira Code", "Fira Code"),
            ("Sarasa Mono SC", "Sarasa Mono SC"),
        ]
        for (family, label) in candidates where availableFamilies.contains(family) {
            result.append(FontChoice(id: family, label: label))
        }
        return result
    }
}
