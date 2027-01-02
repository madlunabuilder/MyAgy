import Foundation

struct PendingSessionMapEntry: Equatable {
    let conversationId: String
    let modelId: String?
    let modelName: String?
}

enum PendingSessionMapReader {
    private static let pendingIdRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:pending|cloud)-[A-Za-z0-9-]{1,80}$"#,
        options: []
    )

    static func entry(
        forPendingId pendingId: String,
        cacheDirectoryOverride: String? = nil
    ) -> PendingSessionMapEntry? {
        let nsId = pendingId as NSString
        guard let regex = pendingIdRegex,
              regex.firstMatch(in: pendingId, options: [], range: NSRange(location: 0, length: nsId.length)) != nil else {
            return nil
        }

        let fileURL = StatuslineIPCPolicy.resolveStatuslineCacheDirectory(dataDirectoryOverride: cacheDirectoryOverride)
            .appendingPathComponent("pending_map", isDirectory: true)
            .appendingPathComponent("\(pendingId).json", isDirectory: false)
        guard let data = try? Data(contentsOf: fileURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cid = (obj["conversation_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !cid.isEmpty else {
            return nil
        }
        let rawModelId = (obj["model_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawModelName = (obj["model_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return PendingSessionMapEntry(
            conversationId: cid,
            modelId: (rawModelId?.isEmpty == false) ? rawModelId : nil,
            modelName: (rawModelName?.isEmpty == false) ? rawModelName : nil
        )
    }

    static func conversationId(
        forPendingId pendingId: String,
        cacheDirectoryOverride: String? = nil
    ) -> String? {
        entry(forPendingId: pendingId, cacheDirectoryOverride: cacheDirectoryOverride)?.conversationId
    }

    static func conversationIds(
        forPendingIds pendingIds: [String],
        cacheDirectoryOverride: String? = nil
    ) -> [String: String] {
        var result: [String: String] = [:]
        result.reserveCapacity(pendingIds.count)
        for pid in pendingIds {
            if let cid = conversationId(forPendingId: pid, cacheDirectoryOverride: cacheDirectoryOverride) {
                result[pid] = cid
            }
        }
        return result
    }
}
