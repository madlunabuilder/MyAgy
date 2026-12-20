import Foundation
import SQLite3

struct DiscoveredConversation {
    let id: String
    let title: String
    let workspacePath: String?
    let stepCount: Int
    let lastModifiedAt: Date
    let relativeTimeText: String
    let notFullyIdle: Bool
}

struct ReadOnlySQLiteHandle {
    let db: OpaquePointer
    let cleanupPaths: [String]
}

final class AgyDataService {
    private struct AnnotationCacheEntry {
        let existed: Bool
        let mtimeMs: Int64
        let size: UInt64
        let title: String?
    }

    let agyDirectoryURL: URL
    private let usesCustomAgyDirectory: Bool
    private let fileManager = FileManager.default
    private let stateLock = NSLock()
    private var lastSignature: String = ""
    private var lastAnnotationsDirStamp: String = ""
    private var annotationCache: [String: AnnotationCacheEntry] = [:]

    private static let cachedHomePath = StatuslineIPCPolicy.cachedHomePath
    private static let formatterLock = NSLock()

    private static let isoWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let sqliteFormatters: [DateFormatter] = {
        let patterns = [
            "yyyy-MM-dd HH:mm:ss.SSSSSSXXXXX",
            "yyyy-MM-dd HH:mm:ss.SSSXXXXX",
            "yyyy-MM-dd HH:mm:ssXXXXX",
            "yyyy-MM-dd HH:mm:ss.SSSSSS",
            "yyyy-MM-dd HH:mm:ss",
        ]
        return patterns.map { pattern in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = pattern
            return f
        }
    }()

    init(agyDirectoryOverride: String? = nil) {
        let envDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved: String
        if let override = agyDirectoryOverride, !override.isEmpty {
            resolved = override
        } else if let envDir, !envDir.isEmpty {
            resolved = envDir
        } else {
            resolved = fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
                .path
        }
        let isOverride = (agyDirectoryOverride?.isEmpty == false) || (envDir?.isEmpty == false)
        self.usesCustomAgyDirectory = isOverride
        self.agyDirectoryURL = URL(fileURLWithPath: resolved, isDirectory: true)
    }

    var databaseFileExists: Bool {
        fileManager.fileExists(atPath: agyDirectoryURL.appendingPathComponent("conversation_summaries.db").path)
    }

    /// Thread-safe combined check + discover for background polling.
    /// Returns `nil` if external data has not changed and `force == false`.
    /// Only advances `lastSignature` after a successful SQLite read so transient failures retry automatically.
    func discoverIfChanged(force: Bool) -> (conversations: [DiscoveredConversation]?, trustedWorkspaces: [String])? {
        let current = computeChangeSignature()
        if !force {
            stateLock.lock()
            let unchanged = (current == lastSignature)
            stateLock.unlock()
            if unchanged {
                return nil
            }
        }

        let trusted = loadTrustedWorkspaces()
        let conversations = loadConversationsFromSQLite(force: force)
        if conversations != nil || !databaseFileExists {
            stateLock.lock()
            lastSignature = current
            stateLock.unlock()
        }
        return (conversations, trusted)
    }

    // MARK: - 3-Tier Read-Only SQLite Open (WAL-safe)

    private static func openValidatedHandle(
        pathOrURI: String,
        flags: Int32,
        busyTimeoutMs: Int32 = 0,
        cleanupPaths: [String] = []
    ) -> ReadOnlySQLiteHandle? {
        var rawDB: OpaquePointer?
        let rc = sqlite3_open_v2(pathOrURI, &rawDB, flags, nil)
        guard rc == SQLITE_OK, let db = rawDB else {
            if let rawDB { sqlite3_close(rawDB) }
            return nil
        }
        if busyTimeoutMs > 0 {
            sqlite3_busy_timeout(db, busyTimeoutMs)
        }
        var probe: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT 1 FROM conversation_summaries LIMIT 1;", -1, &probe, nil) == SQLITE_OK {
            sqlite3_finalize(probe)
            return ReadOnlySQLiteHandle(db: db, cleanupPaths: cleanupPaths)
        }
        if let probe { sqlite3_finalize(probe) }
        sqlite3_close(db)
        return nil
    }

    static func openReadOnlySQLite(dbPath: String) -> ReadOnlySQLiteHandle? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dbPath) else { return nil }

        // 1. Direct read-only open
        if let direct = openValidatedHandle(
            pathOrURI: dbPath,
            flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,
            busyTimeoutMs: 300
        ) {
            return direct
        }

        // 2. If non-empty -wal exists without usable -shm, copy .db + -wal to isolated /tmp snapshot
        let walPath = dbPath + "-wal"
        if let walStamp = StatuslineIPCPolicy.fileStamp(atPath: walPath, fileManager: fm), walStamp.size > 0 {
            let stamp = "\(getpid())_\(UUID().uuidString)"
            let tmpDB = "/tmp/myagy_ro_snap_\(stamp).db"
            let tmpWal = tmpDB + "-wal"
            let tmpShm = tmpDB + "-shm"
            let cleanupPaths = [tmpDB, tmpWal, tmpShm]
            do {
                try fm.copyItem(atPath: dbPath, toPath: tmpDB)
                try fm.copyItem(atPath: walPath, toPath: tmpWal)
                if let snap = openValidatedHandle(
                    pathOrURI: tmpDB,
                    flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX,
                    cleanupPaths: cleanupPaths
                ) {
                    return snap
                }
            } catch {
                // Fall through to immutable URI
            }
            for p in cleanupPaths {
                try? fm.removeItem(atPath: p)
            }
        }

        // 3. Immutable URI fallback
        let encodedURI = URL(fileURLWithPath: dbPath).absoluteString + "?immutable=1"
        return openValidatedHandle(
            pathOrURI: encodedURI,
            flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        )
    }

    static func closeReadOnlySQLite(_ handle: ReadOnlySQLiteHandle) {
        sqlite3_close(handle.db)
        let fm = FileManager.default
        for p in handle.cleanupPaths {
            try? fm.removeItem(atPath: p)
        }
    }

    // MARK: - Model Resolution (Read-Only)

    static func sanitizeModelSpec(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.count <= 128 else {
            return nil
        }
        for scalar in trimmed.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return nil
            }
        }
        return trimmed
    }

    func loadDefaultModelFromSettings() -> String? {
        let settingsURL = agyDirectoryURL.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: settingsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return Self.sanitizeModelSpec(json["model"] as? String)
    }

    func loadLastConversationModelFromTranscript(conversationId: String) -> String? {
        let cid = conversationId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cid.isEmpty,
              !cid.contains("/"),
              !cid.contains("\\"),
              !cid.contains("..") else {
            return nil
        }

        var candidates = [
            agyDirectoryURL
                .appendingPathComponent("brain", isDirectory: true)
                .appendingPathComponent(cid, isDirectory: true)
                .appendingPathComponent(".system_generated/logs/transcript.jsonl", isDirectory: false)
                .path
        ]
        if !usesCustomAgyDirectory {
            candidates.append(
                Self.cachedHomePath + "/.gemini/antigravity/brain/\(cid)/.system_generated/logs/transcript.jsonl"
            )
        }

        let maxTailBytes: UInt64 = 65_536
        for path in candidates {
            guard fileManager.fileExists(atPath: path),
                  let fh = FileHandle(forReadingAtPath: path) else {
                continue
            }
            defer { try? fh.close() }

            let size = (try? fileManager.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value ?? 0
            guard size > 0 else { continue }
            let startOffset: UInt64 = (size > maxTailBytes) ? (size - maxTailBytes) : 0
            do {
                try fh.seek(toOffset: startOffset)
                guard let chunk = try fh.readToEnd(), !chunk.isEmpty else { continue }
                var lines = chunk.split(separator: 0x0A, omittingEmptySubsequences: true)
                if startOffset > 0 && lines.count > 1 {
                    lines.removeFirst()
                }

                var fallbackModel: String? = nil
                for lineSlice in lines.reversed() {
                    guard let obj = try? JSONSerialization.jsonObject(with: Data(lineSlice)) as? [String: Any] else {
                        continue
                    }
                    guard (obj["source"] as? String) == "MODEL",
                          let model = Self.sanitizeModelSpec(obj["model"] as? String) else {
                        continue
                    }
                    if (obj["type"] as? String) == "PLANNER_RESPONSE" {
                        return model
                    }
                    if fallbackModel == nil {
                        fallbackModel = model
                    }
                }
                if let fallbackModel {
                    return fallbackModel
                }
            } catch {
                continue
            }
        }
        return nil
    }

    // MARK: - Trusted Workspaces & Path Normalization

    private func loadTrustedWorkspaces() -> [String] {
        let settingsURL = agyDirectoryURL.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: settingsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["trustedWorkspaces"] as? [String] else {
            return []
        }

        var result: [String] = []
        var seen: Set<String> = []
        for raw in list {
            guard let normalized = Self.normalizeWorkspacePath(raw) else { continue }
            if seen.insert(normalized).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    static func normalizeWorkspacePath(_ rawPath: String) -> String? {
        var path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path == "/" || path == cachedHomePath {
            return nil
        }
        return path
    }

    // MARK: - SQLite Discovery

    private func loadConversationsFromSQLite(force: Bool) -> [DiscoveredConversation]? {
        let dbURL = agyDirectoryURL.appendingPathComponent("conversation_summaries.db")
        guard fileManager.fileExists(atPath: dbURL.path) else {
            return []
        }

        guard let handle = Self.openReadOnlySQLite(dbPath: dbURL.path) else {
            return nil
        }
        defer { Self.closeReadOnlySQLite(handle) }

        let hasNotFullyIdleColumn = tableHasColumn(handle.db, table: "conversation_summaries", column: "not_fully_idle")
        let selectCols = hasNotFullyIdleColumn
            ? "conversation_id, title, preview, workspace_uris, project_id, step_count, last_modified_time, not_fully_idle"
            : "conversation_id, title, preview, workspace_uris, project_id, step_count, last_modified_time"
        let sql = """
        SELECT \(selectCols)
        FROM conversation_summaries
        WHERE (app_data_dir = 'antigravity-cli' OR app_data_dir = '' OR app_data_dir IS NULL)
          AND (parent_conversation_id = '' OR parent_conversation_id IS NULL)
          AND (nesting_depth = 0 OR nesting_depth IS NULL)
          AND (killed = 0 OR killed = 'false' OR killed IS NULL)
          AND conversation_id != '08331048-a4ec-4a25-b458-26d01ade8798'
        ORDER BY last_modified_time DESC
        LIMIT 150;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle.db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        let annotationsDirPath = agyDirectoryURL.appendingPathComponent("annotations", isDirectory: true).path
        let currentAnnotationsDirStamp = StatuslineIPCPolicy.fileStampString(atPath: annotationsDirPath, fileManager: fileManager)
        stateLock.lock()
        let annotationsDirUnchanged = !force && (currentAnnotationsDirStamp == lastAnnotationsDirStamp && !lastAnnotationsDirStamp.isEmpty)
        lastAnnotationsDirStamp = currentAnnotationsDirStamp
        stateLock.unlock()

        let now = Date()
        var results: [DiscoveredConversation] = []
        results.reserveCapacity(64)
        var seenIds: Set<String> = []

        var stepRC = sqlite3_step(stmt)
        while stepRC == SQLITE_ROW {
            autoreleasepool {
                let id = columnText(stmt, index: 0)
                if !id.isEmpty {
                    seenIds.insert(id)
                    let dbTitle = columnText(stmt, index: 1)
                    let preview = columnText(stmt, index: 2)
                    if !preview.contains("请以资深 macOS SwiftUI 交互设计师") {
                        let workspaceURIs = columnText(stmt, index: 3)
                        let projectId = columnText(stmt, index: 4)
                        let stepCount = Int(sqlite3_column_int(stmt, 5))
                        let modifiedStr = columnText(stmt, index: 6)
                        let notFullyIdle: Bool = {
                            guard hasNotFullyIdleColumn else { return false }
                            let intVal = sqlite3_column_int(stmt, 7)
                            if intVal != 0 { return true }
                            let strVal = columnText(stmt, index: 7).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            return strVal == "true" || strVal == "1"
                        }()

                        let annotationTitle = loadAnnotationTitle(
                            conversationId: id,
                            annotationsDirUnchanged: annotationsDirUnchanged
                        )
                        let title = resolveTitle(
                            id: id,
                            annotationTitle: annotationTitle,
                            dbTitle: dbTitle,
                            preview: preview
                        )
                        let workspacePath = resolveWorkspacePath(workspaceURIsJSON: workspaceURIs, projectId: projectId)
                        let modifiedAt = parseDate(modifiedStr) ?? Date(timeIntervalSince1970: 0)
                        let relText = SessionItem.relativeText(for: modifiedAt, now: now)

                        results.append(
                            DiscoveredConversation(
                                id: id,
                                title: title,
                                workspacePath: workspacePath,
                                stepCount: stepCount,
                                lastModifiedAt: modifiedAt,
                                relativeTimeText: relText,
                                notFullyIdle: notFullyIdle
                            )
                        )
                    }
                }
            }
            stepRC = sqlite3_step(stmt)
        }

        // Guard against mid-query SQLITE_BUSY / SQLITE_IOERR returning a partial list and wiping sessions.
        guard stepRC == SQLITE_DONE else {
            return nil
        }

        stateLock.lock()
        if annotationCache.count > seenIds.count + 64 {
            for key in annotationCache.keys where !seenIds.contains(key) {
                annotationCache.removeValue(forKey: key)
            }
        }
        stateLock.unlock()

        return results
    }

    private func tableHasColumn(_ db: OpaquePointer, table: String, column: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if columnText(stmt, index: 1).caseInsensitiveCompare(column) == .orderedSame {
                return true
            }
        }
        return false
    }

    private func columnText(_ stmt: OpaquePointer, index: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cStr)
    }

    private func resolveWorkspacePath(workspaceURIsJSON: String, projectId: String) -> String? {
        if projectId == "outside-of-project" {
            return nil
        }
        let trimmed = workspaceURIsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let uris = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return nil
        }
        for uriString in uris {
            if let url = URL(string: uriString), url.isFileURL {
                if let normalized = Self.normalizeWorkspacePath(url.path) {
                    return normalized
                }
            } else if uriString.hasPrefix("/") {
                if let normalized = Self.normalizeWorkspacePath(uriString) {
                    return normalized
                }
            }
        }
        return nil
    }

    // MARK: - Protobuf Text Format Annotation Parser

    static func parseProtobufTextTitle(_ content: String) -> String? {
        let bytes = Array(content.utf8)
        let n = bytes.count
        let key: [UInt8] = [0x74, 0x69, 0x74, 0x6C, 0x65] // "title"
        let kLen = key.count

        func isBoundaryBefore(_ idx: Int) -> Bool {
            if idx == 0 { return true }
            let b = bytes[idx - 1]
            let isWordChar = (b >= 0x30 && b <= 0x39)
                || (b >= 0x41 && b <= 0x5A)
                || (b >= 0x61 && b <= 0x7A)
                || b == 0x5F
            return !isWordChar
        }

        func hexValue(_ b: UInt8) -> UInt8? {
            if b >= 0x30 && b <= 0x39 { return b - 0x30 }
            if b >= 0x41 && b <= 0x46 { return b - 0x41 + 10 }
            if b >= 0x61 && b <= 0x66 { return b - 0x61 + 10 }
            return nil
        }

        var i = 0
        while i + kLen < n {
            if bytes[i] == key[0] && isBoundaryBefore(i) {
                var matched = true
                for k in 1..<kLen where bytes[i + k] != key[k] {
                    matched = false
                    break
                }
                if matched {
                    var p = i + kLen
                    while p < n && (bytes[p] == 0x20 || bytes[p] == 0x09) {
                        p += 1
                    }
                    if p < n && bytes[p] == 0x3A { // ':'
                        p += 1
                        while p < n && (bytes[p] == 0x20 || bytes[p] == 0x09) {
                            p += 1
                        }
                        if p < n && bytes[p] == 0x22 { // '"'
                            p += 1
                            var outBytes: [UInt8] = []
                            outBytes.reserveCapacity(64)
                            while p < n {
                                let b = bytes[p]
                                if b == 0x22 { // closing '"'
                                    let decoded = String(decoding: outBytes, as: UTF8.self)
                                        .trimmingCharacters(in: .whitespacesAndNewlines)
                                    return decoded.isEmpty ? nil : decoded
                                }
                                if b == 0x5C, p + 1 < n { // '\'
                                    let next = bytes[p + 1]
                                    switch next {
                                    case 0x6E: // n
                                        outBytes.append(0x0A); p += 2
                                    case 0x72: // r
                                        outBytes.append(0x0D); p += 2
                                    case 0x74: // t
                                        outBytes.append(0x09); p += 2
                                    case 0x22: // "
                                        outBytes.append(0x22); p += 2
                                    case 0x27: // '
                                        outBytes.append(0x27); p += 2
                                    case 0x5C: // \
                                        outBytes.append(0x5C); p += 2
                                    case 0x30...0x37: // octal \[0-7]{1,3}
                                        var val: UInt16 = UInt16(next - 0x30)
                                        var consumed = 2
                                        if p + 2 < n && bytes[p + 2] >= 0x30 && bytes[p + 2] <= 0x37 {
                                            val = (val << 3) | UInt16(bytes[p + 2] - 0x30)
                                            consumed = 3
                                            if p + 3 < n && bytes[p + 3] >= 0x30 && bytes[p + 3] <= 0x37 {
                                                val = (val << 3) | UInt16(bytes[p + 3] - 0x30)
                                                consumed = 4
                                            }
                                        }
                                        outBytes.append(UInt8(truncatingIfNeeded: val))
                                        p += consumed
                                    case 0x78, 0x58: // \xHH
                                        if p + 2 < n, let hi = hexValue(bytes[p + 2]) {
                                            if p + 3 < n, let lo = hexValue(bytes[p + 3]) {
                                                outBytes.append((hi << 4) | lo)
                                                p += 4
                                            } else {
                                                outBytes.append(hi)
                                                p += 3
                                            }
                                        } else {
                                            outBytes.append(next)
                                            p += 2
                                        }
                                    default:
                                        outBytes.append(next)
                                        p += 2
                                    }
                                    continue
                                }
                                outBytes.append(b)
                                p += 1
                            }
                            return nil
                        }
                    }
                }
            }
            i += 1
        }
        return nil
    }

    private func loadAnnotationTitle(conversationId: String, annotationsDirUnchanged: Bool) -> String? {
        stateLock.lock()
        let cached = annotationCache[conversationId]
        stateLock.unlock()

        if let cached, !cached.existed && annotationsDirUnchanged {
            return nil
        }

        let pbtxtURL = agyDirectoryURL
            .appendingPathComponent("annotations", isDirectory: true)
            .appendingPathComponent("\(conversationId).pbtxt")
        let pbtxtPath = pbtxtURL.path

        guard let stamp = StatuslineIPCPolicy.fileStamp(atPath: pbtxtPath, fileManager: fileManager) else {
            stateLock.lock()
            annotationCache[conversationId] = AnnotationCacheEntry(existed: false, mtimeMs: 0, size: 0, title: nil)
            stateLock.unlock()
            return nil
        }

        if let cached, cached.existed && cached.mtimeMs == stamp.mtimeMs && cached.size == stamp.size {
            return cached.title
        }

        let parsedTitle: String?
        if let content = try? String(contentsOf: pbtxtURL, encoding: .utf8) {
            parsedTitle = Self.parseProtobufTextTitle(content)
        } else {
            parsedTitle = nil
        }

        stateLock.lock()
        annotationCache[conversationId] = AnnotationCacheEntry(
            existed: true,
            mtimeMs: stamp.mtimeMs,
            size: stamp.size,
            title: parsedTitle
        )
        stateLock.unlock()
        return parsedTitle
    }

    private func resolveTitle(
        id: String,
        annotationTitle: String?,
        dbTitle: String,
        preview: String
    ) -> String {
        if let annotationTitle, !annotationTitle.isEmpty {
            return annotationTitle
        }
        let cleanDb = dbTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanDb.isEmpty {
            return cleanDb
        }

        let stripped = preview
            .replacingOccurrences(of: "<USER_REQUEST>", with: "")
            .replacingOccurrences(of: "</USER_REQUEST>", with: "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("<") }) ?? ""

        if !stripped.isEmpty {
            if stripped.count > 36 {
                return String(stripped.prefix(36)) + "…"
            }
            return stripped
        }
        return "会话 \(id.prefix(8))"
    }

    private func parseDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        Self.formatterLock.lock()
        defer { Self.formatterLock.unlock() }
        if let d = Self.isoWithFractional.date(from: trimmed) ?? Self.isoPlain.date(from: trimmed) {
            return d
        }
        for formatter in Self.sqliteFormatters {
            if let d = formatter.date(from: trimmed) {
                return d
            }
        }
        return nil
    }

    private func computeChangeSignature() -> String {
        let paths = [
            agyDirectoryURL.appendingPathComponent("conversation_summaries.db").path,
            agyDirectoryURL.appendingPathComponent("conversation_summaries.db-wal").path,
            agyDirectoryURL.appendingPathComponent("settings.json").path,
            agyDirectoryURL.appendingPathComponent("annotations").path,
        ]
        return paths.map { StatuslineIPCPolicy.fileStampString(atPath: $0, fileManager: fileManager) }.joined(separator: "|")
    }
}
