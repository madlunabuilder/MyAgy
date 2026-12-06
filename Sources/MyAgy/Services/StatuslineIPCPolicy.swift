import Foundation

enum StatuslineIPCPolicy {
    static let cachedHomePath = FileManager.default.homeDirectoryForCurrentUser.path

    static func fileStamp(atPath path: String, fileManager: FileManager = .default) -> (mtimeMs: Int64, size: UInt64)? {
        guard let attrs = try? fileManager.attributesOfItem(atPath: path) else {
            return nil
        }
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return (mtimeMs: Int64(mtime * 1000), size: size)
    }

    static func fileStampString(atPath path: String, fileManager: FileManager = .default) -> String {
        guard let stamp = fileStamp(atPath: path, fileManager: fileManager) else {
            return "0:0"
        }
        return "\(stamp.mtimeMs):\(stamp.size)"
    }

    /// Unified cache directory resolution shared by SessionStore, PendingSessionMapReader,
    /// and SessionActivityReader:
    /// 1. Explicit dataDirectoryOverride (used by isolated tests)
    /// 2. AGY_STATUSLINE_CACHE_DIR (matches bin/agy-statusline)
    /// 3. MYAGY_DATA_DIR
    /// 4. MYAGY_AGY_DIR
    /// 5. Default ~/.cache/agy-statusline
    static func resolveStatuslineCacheDirectory(dataDirectoryOverride: String? = nil) -> URL {
        if let override = trimmedNonEmpty(dataDirectoryOverride) {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let env = ProcessInfo.processInfo.environment
        if let cacheDir = trimmedNonEmpty(env["AGY_STATUSLINE_CACHE_DIR"]) {
            return URL(fileURLWithPath: cacheDir, isDirectory: true)
        }
        if let dataDir = trimmedNonEmpty(env["MYAGY_DATA_DIR"]) {
            return URL(fileURLWithPath: dataDir, isDirectory: true)
        }
        if let agyDir = trimmedNonEmpty(env["MYAGY_AGY_DIR"]) {
            return URL(fileURLWithPath: agyDir, isDirectory: true)
        }
        return URL(fileURLWithPath: cachedHomePath, isDirectory: true)
            .appendingPathComponent(".cache/agy-statusline", isDirectory: true)
    }

    private static func trimmedNonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
