import AppKit
import Foundation

struct TerminalFileLinkTarget: Equatable {
    let fileURL: URL
    let lineRange: ClosedRange<Int>?
    let isDirectory: Bool
    let exists: Bool

    var displayFileName: String {
        let name = fileURL.lastPathComponent
        return name.isEmpty ? fileURL.path : name
    }

    var lineBadgeText: String? {
        guard let range = lineRange else { return nil }
        if range.lowerBound == range.upperBound {
            return "L\(range.lowerBound)"
        }
        return "L\(range.lowerBound)-L\(range.upperBound)"
    }
}

enum TerminalLinkResolution: Equatable {
    case localFile(TerminalFileLinkTarget)
    case externalURL(URL)
}

enum TerminalFileLinkResolver {
    private static let fragmentLineRegex = try? NSRegularExpression(
        pattern: #"^[Ll]?([0-9]+)(?:-[Ll]?([0-9]+))?$"#
    )
    private static let colonLineRegex = try? NSRegularExpression(
        pattern: #":([0-9]+)(?::[0-9]+)?$"#
    )

    static func resolve(
        rawLink: String,
        workingDirectory: String? = nil,
        fileManager: FileManager = .default
    ) -> TerminalLinkResolution? {
        let trimmed = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Explicit URL with scheme (file://, http://, https://, mailto:, etc.)
        if let schemeRange = trimmed.range(of: "://") {
            let scheme = trimmed[..<schemeRange.lowerBound].lowercased()
            if scheme == "file" {
                return resolveFileSchemeURL(trimmed, fileManager: fileManager)
            }
            if let url = URL(string: trimmed) {
                return .externalURL(url)
            }
            return nil
        }

        if trimmed.lowercased().hasPrefix("mailto:"), let url = URL(string: trimmed) {
            return .externalURL(url)
        }

        // 2. Local filesystem path (absolute, ~-prefixed, or relative to session workingDirectory)
        return resolveLocalPathString(trimmed, workingDirectory: workingDirectory, fileManager: fileManager)
    }

    @discardableResult
    static func openWithDefaultApp(
        _ target: TerminalFileLinkTarget,
        fileManager: FileManager = .default,
        urlOpener: (URL) -> Bool = { NSWorkspace.shared.open($0) },
        finderRevealer: (TerminalFileLinkTarget, FileManager) -> Bool = { revealInFinder($0, fileManager: $1) }
    ) -> Bool {
        if fileManager.fileExists(atPath: target.fileURL.path) {
            if urlOpener(target.fileURL) {
                return true
            }
            return finderRevealer(target, fileManager)
        }
        return finderRevealer(target, fileManager)
    }

    @discardableResult
    static func revealInFinder(_ target: TerminalFileLinkTarget, fileManager: FileManager = .default) -> Bool {
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: target.fileURL.path, isDirectory: &isDir) {
            if isDir.boolValue {
                return NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: target.fileURL.path)
            }
            NSWorkspace.shared.activateFileViewerSelecting([target.fileURL])
            return true
        }

        if let parent = nearestExistingDirectory(for: target.fileURL, fileManager: fileManager) {
            return NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: parent.path)
        }
        return false
    }

    static func nearestExistingDirectory(for url: URL, fileManager: FileManager = .default) -> URL? {
        var cursor = url.standardizedFileURL.deletingLastPathComponent()
        var visited = 0
        while visited < 64 {
            visited += 1
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: cursor.path, isDirectory: &isDir), isDir.boolValue {
                return cursor
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path {
                break
            }
            cursor = parent
        }
        return nil
    }

    // MARK: - Private Parsing Helpers

    private static func resolveFileSchemeURL(
        _ raw: String,
        fileManager: FileManager
    ) -> TerminalLinkResolution? {
        // Parse fragment (#L10-L20) safely even when path contains raw non-ASCII characters.
        let (withoutFragment, fragment) = splitFragment(raw)
        var lineRange = parseLineFragment(fragment)

        let decodedPath: String
        if let comps = URLComponents(string: withoutFragment), !comps.path.isEmpty {
            decodedPath = comps.path
        } else if let url = URL(string: withoutFragment), url.isFileURL {
            decodedPath = url.path
        } else {
            // Fallback for unencoded spaces / CJK characters in file:// strings
            var stripped = withoutFragment
            if stripped.lowercased().hasPrefix("file://localhost/") {
                stripped = String(stripped.dropFirst("file://localhost".count))
            } else if stripped.lowercased().hasPrefix("file://") {
                stripped = String(stripped.dropFirst("file://".count))
            }
            decodedPath = stripped.removingPercentEncoding ?? stripped
        }

        guard !decodedPath.isEmpty else { return nil }
        var finalPath = decodedPath
        if lineRange == nil,
           !fileManager.fileExists(atPath: finalPath),
           let extracted = stripColonLineSuffix(from: finalPath) {
            finalPath = extracted.path
            lineRange = extracted.lineRange
        }

        let url = URL(fileURLWithPath: finalPath).standardizedFileURL
        var isDir: ObjCBool = false
        let exists = fileManager.fileExists(atPath: url.path, isDirectory: &isDir)
        return .localFile(
            TerminalFileLinkTarget(
                fileURL: url,
                lineRange: lineRange,
                isDirectory: exists && isDir.boolValue,
                exists: exists
            )
        )
    }

    private static func resolveLocalPathString(
        _ raw: String,
        workingDirectory: String?,
        fileManager: FileManager
    ) -> TerminalLinkResolution? {
        let (withoutFragment, fragment) = splitFragment(raw)
        let fragmentRange = parseLineFragment(fragment)

        var candidates: [(path: String, lineRange: ClosedRange<Int>?)] = [
            (withoutFragment, fragmentRange)
        ]
        if fragmentRange == nil, let stripped = stripColonLineSuffix(from: withoutFragment) {
            candidates.append((stripped.path, stripped.lineRange))
        }

        for candidate in candidates {
            let expanded = expandPath(candidate.path, workingDirectory: workingDirectory)
            guard let resolvedPath = expanded else { continue }
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: resolvedPath, isDirectory: &isDir) {
                let url = URL(fileURLWithPath: resolvedPath).standardizedFileURL
                return .localFile(
                    TerminalFileLinkTarget(
                        fileURL: url,
                        lineRange: candidate.lineRange,
                        isDirectory: isDir.boolValue,
                        exists: true
                    )
                )
            }
        }
        return nil
    }

    private static func expandPath(_ rawPath: String, workingDirectory: String?) -> String? {
        guard !rawPath.isEmpty else { return nil }
        if rawPath.hasPrefix("~") {
            return NSString(string: rawPath).expandingTildeInPath
        }
        if rawPath.hasPrefix("/") {
            return rawPath
        }
        if let workingDirectory, !workingDirectory.isEmpty {
            let base = URL(fileURLWithPath: workingDirectory, isDirectory: true)
            return base.appendingPathComponent(rawPath).standardizedFileURL.path
        }
        return nil
    }

    private static func splitFragment(_ input: String) -> (String, String?) {
        guard let hashIdx = input.lastIndex(of: "#") else {
            return (input, nil)
        }
        let base = String(input[..<hashIdx])
        let frag = String(input[input.index(after: hashIdx)...])
        return (base, frag.isEmpty ? nil : frag)
    }

    static func parseLineFragment(_ fragment: String?) -> ClosedRange<Int>? {
        guard let fragment, !fragment.isEmpty, let regex = fragmentLineRegex else { return nil }
        let ns = fragment as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: fragment, options: [], range: full),
              match.range(at: 1).location != NSNotFound,
              let start = Int(ns.substring(with: match.range(at: 1))),
              start > 0 else {
            return nil
        }
        if match.range(at: 2).location != NSNotFound,
           let end = Int(ns.substring(with: match.range(at: 2))),
           end > 0 {
            return min(start, end)...max(start, end)
        }
        return start...start
    }

    private static func stripColonLineSuffix(from path: String) -> (path: String, lineRange: ClosedRange<Int>)? {
        guard let regex = colonLineRegex else { return nil }
        let ns = path as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: path, options: [], range: full),
              match.range(at: 1).location != NSNotFound,
              let line = Int(ns.substring(with: match.range(at: 1))),
              line > 0 else {
            return nil
        }
        let stripped = ns.substring(to: match.range.location)
        guard !stripped.isEmpty else { return nil }
        return (stripped, line...line)
    }
}
