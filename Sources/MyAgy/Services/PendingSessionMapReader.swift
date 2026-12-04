import Foundation

enum PendingSessionMapReader {
    private static let pendingIdRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^pending-[A-Za-z0-9-]{1,80}$"#,
        options: []
    )

    static func conversationId(forPendingId pendingId: String) -> String? {
        let nsId = pendingId as NSString
        guard let regex = pendingIdRegex,
              regex.firstMatch(in: pendingId, options: [], range: NSRange(location: 0, length: nsId.length)) != nil else {
            return nil
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let envDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let mapDir: String
        if let envDir, !envDir.isEmpty {
            mapDir = (envDir as NSString).appendingPathComponent("pending_map")
        } else {
            mapDir = (home as NSString).appendingPathComponent(".cache/agy-statusline/pending_map")
        }

        let filePath = (mapDir as NSString).appendingPathComponent("\(pendingId).json")
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: filePath)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cid = (obj["conversation_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !cid.isEmpty else {
            return nil
        }
        return cid
    }
}
