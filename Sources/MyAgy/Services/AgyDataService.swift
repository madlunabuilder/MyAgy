import Foundation
import SQLite3

struct DiscoveredConversation {
    let id: String
    let title: String
    let workspacePath: String?
    let stepCount: Int
    let lastModifiedAt: Date
    let relativeTimeText: String
}

struct ReadOnlySQLiteHandle {
    let db: OpaquePointer
    let cleanupPaths: [String]
}

final class AgyDataService {
    let agyDirectoryURL: URL
    private let fileManager = FileManager.default
    private var lastSignature: String = ""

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
            "yyyy-MM-dd HH:mm:ss"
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
        self.agyDirectoryURL = URL(fileURLWithPath: resolved, isDirectory: true)
    }

    func hasExternalDataChanged() -> Bool {
        let current = computeChangeSignature()
        if current != lastSignature {
            lastSignature = current
            return true
        }
        return false
    }

    var databaseFileExists: Bool {
        fileManager.fileExists(atPath: agyDirectoryURL.appendingPathComponent("conversation_summaries.db").path)
    }

    func discover() -> (conversations: [DiscoveredConversation]?, trustedWorkspaces: [String]) {
        lastSignature = computeChangeSignature()
        let trusted = loadTrustedWorkspaces()
        let conversations = loadConversationsFromSQLite()
        return (conversations, trusted)
    }

    // MARK: - 3-Tier Read-Only SQLite Open (WAL-safe)

    static func openReadOnlySQLite(dbPath: String) -> ReadOnlySQLiteHandle? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dbPath) else { return nil }

        // 1. Direct read-only open
        var db: OpaquePointer?
        if sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
           let directDB = db {
            sqlite3_busy_timeout(directDB, 300)
            var probe: OpaquePointer?
            if sqlite3_prepare_v2(directDB, "SELECT 1 FROM conversation_summaries LIMIT 1;", -1, &probe, nil) == SQLITE_OK {
                sqlite3_finalize(probe)
                return ReadOnlySQLiteHandle(db: directDB, cleanupPaths: [])
            }
            if let probe { sqlite3_finalize(probe) }
            sqlite3_close(directDB)
        } else if let directDB = db {
            sqlite3_close(directDB)
        }

        // 2. If non-empty -wal exists without usable -shm, copy .db + -wal to isolated /tmp snapshot
        let walPath = dbPath + "-wal"
        if let attrs = try? fm.attributesOfItem(atPath: walPath),
           let walSize = (attrs[.size] as? NSNumber)?.uint64Value,
           walSize > 0 {
            let stamp = "\(getpid())_\(UUID().uuidString)"
            let tmpDB = "/tmp/myagy_ro_snap_\(stamp).db"
            let tmpWal = tmpDB + "-wal"
            let tmpShm = tmpDB + "-shm"
            do {
                try fm.copyItem(atPath: dbPath, toPath: tmpDB)
                try fm.copyItem(atPath: walPath, toPath: tmpWal)
                var snapDB: OpaquePointer?
                if sqlite3_open_v2(tmpDB, &snapDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
                   let snapDB {
                    var probe: OpaquePointer?
                    if sqlite3_prepare_v2(snapDB, "SELECT 1 FROM conversation_summaries LIMIT 1;", -1, &probe, nil) == SQLITE_OK {
                        sqlite3_finalize(probe)
                        return ReadOnlySQLiteHandle(db: snapDB, cleanupPaths: [tmpDB, tmpWal, tmpShm])
                    }
                    if let probe { sqlite3_finalize(probe) }
                    sqlite3_close(snapDB)
                }
            } catch {
                // Fall through to immutable URI
            }
            try? fm.removeItem(atPath: tmpDB)
            try? fm.removeItem(atPath: tmpWal)
            try? fm.removeItem(atPath: tmpShm)
        }

        // 3. Immutable URI fallback
        let encodedURI = URL(fileURLWithPath: dbPath).absoluteString + "?immutable=1"
        var immDB: OpaquePointer?
        if sqlite3_open_v2(encodedURI, &immDB, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
           let immDB {
            var probe: OpaquePointer?
            if sqlite3_prepare_v2(immDB, "SELECT 1 FROM conversation_summaries LIMIT 1;", -1, &probe, nil) == SQLITE_OK {
                sqlite3_finalize(probe)
                return ReadOnlySQLiteHandle(db: immDB, cleanupPaths: [])
            }
            if let probe { sqlite3_finalize(probe) }
            sqlite3_close(immDB)
        } else if let immDB {
            sqlite3_close(immDB)
        }

        return nil
    }

    static func closeReadOnlySQLite(_ handle: ReadOnlySQLiteHandle) {
        sqlite3_close(handle.db)
        let fm = FileManager.default
        for p in handle.cleanupPaths {
            try? fm.removeItem(atPath: p)
        }
    }

    // MARK: - Trusted Workspaces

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
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == "/" || path == home {
            return nil
        }
        return path
    }

    // MARK: - SQLite Discovery

    private func loadConversationsFromSQLite() -> [DiscoveredConversation]? {
        let dbURL = agyDirectoryURL.appendingPathComponent("conversation_summaries.db")
        guard fileManager.fileExists(atPath: dbURL.path) else {
            return []
        }

        guard let handle = Self.openReadOnlySQLite(dbPath: dbURL.path) else {
            return nil
        }
        defer { Self.closeReadOnlySQLite(handle) }

        let sql = """
        SELECT conversation_id, title, preview, workspace_uris, project_id, step_count, last_modified_time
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

        var results: [DiscoveredConversation] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnText(stmt, index: 0)
            guard !id.isEmpty else { continue }

            let dbTitle = columnText(stmt, index: 1)
            let preview = columnText(stmt, index: 2)
            if preview.contains("请以资深 macOS SwiftUI 交互设计师") {
                continue
            }

            let workspaceURIs = columnText(stmt, index: 3)
            let projectId = columnText(stmt, index: 4)
            let stepCount = Int(sqlite3_column_int(stmt, 5))
            let modifiedStr = columnText(stmt, index: 6)

            let annotationTitle = loadAnnotationTitle(conversationId: id)
            let title = resolveTitle(
                id: id,
                annotationTitle: annotationTitle,
                dbTitle: dbTitle,
                preview: preview
            )
            let workspacePath = resolveWorkspacePath(workspaceURIsJSON: workspaceURIs, projectId: projectId)
            let modifiedAt = parseDate(modifiedStr) ?? Date(timeIntervalSince1970: 0)
            let relText = formatRelativeTime(modifiedAt)

            results.append(
                DiscoveredConversation(
                    id: id,
                    title: title,
                    workspacePath: workspacePath,
                    stepCount: stepCount,
                    lastModifiedAt: modifiedAt,
                    relativeTimeText: relText
                )
            )
        }
        return results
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

    private func loadAnnotationTitle(conversationId: String) -> String? {
        let pbtxtURL = agyDirectoryURL
            .appendingPathComponent("annotations", isDirectory: true)
            .appendingPathComponent("\(conversationId).pbtxt")
        guard let content = try? String(contentsOf: pbtxtURL, encoding: .utf8),
              let titleRange = content.range(of: "title:\"") else {
            return nil
        }

        var idx = titleRange.upperBound
        var extracted = ""
        var escaped = false
        while idx < content.endIndex {
            let ch = content[idx]
            if escaped {
                switch ch {
                case "n": extracted.append("\n")
                case "t": extracted.append("\t")
                case "\"": extracted.append("\"")
                case "\\": extracted.append("\\")
                default: extracted.append(ch)
                }
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                break
            } else {
                extracted.append(ch)
            }
            idx = content.index(after: idx)
        }

        let trimmed = extracted.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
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

    private func formatRelativeTime(_ date: Date) -> String {
        guard date.timeIntervalSince1970 > 0 else { return "" }
        let diff = Date().timeIntervalSince(date)
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(Int(diff / 60)) 分钟前" }
        if diff < 86400 { return "\(Int(diff / 3600)) 小时前" }
        if diff < 86400 * 7 { return "\(Int(diff / 86400)) 天前" }
        let df = DateFormatter()
        df.dateFormat = "MM-dd"
        return df.string(from: date)
    }

    private func computeChangeSignature() -> String {
        let paths = [
            agyDirectoryURL.appendingPathComponent("conversation_summaries.db").path,
            agyDirectoryURL.appendingPathComponent("conversation_summaries.db-wal").path,
            agyDirectoryURL.appendingPathComponent("settings.json").path,
            agyDirectoryURL.appendingPathComponent("annotations").path,
        ]
        return paths.map { path in
            guard let attrs = try? fileManager.attributesOfItem(atPath: path) else { return "0:0" }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(Int64(mtime * 1000)):\(size)"
        }.joined(separator: "|")
    }
}
