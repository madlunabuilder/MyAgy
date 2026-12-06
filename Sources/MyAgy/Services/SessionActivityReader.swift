import Foundation

struct ConversationLiveState: Equatable {
    let state: String
    let updatedAt: Double
    let modelId: String?
    let modelName: String?
    let modelEffort: String?
    let phase: String?
    let usedPct: Double?
    let usedTokFmt: String?
    let cwSizeFmt: String?
    let tokS: Double?
}

enum SessionActivityReader {
    private struct CacheEntry {
        let mtimeMs: Int64
        let size: UInt64
        let value: ConversationLiveState?
    }

    private static let allowedCharSet = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
    )
    private static let cacheLock = NSLock()
    private static var fileCache: [String: CacheEntry] = [:]

    static func conversationState(
        conversationId: String,
        cacheDirectoryOverride: String? = nil
    ) -> ConversationLiveState? {
        guard !conversationId.isEmpty,
              conversationId.count <= 80,
              conversationId.unicodeScalars.allSatisfy({ allowedCharSet.contains($0) }) else {
            return nil
        }

        let fileURL = StatuslineIPCPolicy.resolveStatuslineCacheDirectory(dataDirectoryOverride: cacheDirectoryOverride)
            .appendingPathComponent("conv_state", isDirectory: true)
            .appendingPathComponent("\(conversationId).json", isDirectory: false)
        let filePath = fileURL.path

        guard let stamp = StatuslineIPCPolicy.fileStamp(atPath: filePath) else {
            cacheLock.lock()
            fileCache.removeValue(forKey: filePath)
            cacheLock.unlock()
            return nil
        }

        cacheLock.lock()
        if let cached = fileCache[filePath], cached.mtimeMs == stamp.mtimeMs && cached.size == stamp.size {
            let val = cached.value
            cacheLock.unlock()
            return val
        }
        cacheLock.unlock()

        let parsed: ConversationLiveState?
        if let data = try? Data(contentsOf: fileURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let state = obj["agent_state"] as? String,
           let updatedNum = obj["updated_at"] as? NSNumber {
            parsed = ConversationLiveState(
                state: state,
                updatedAt: updatedNum.doubleValue,
                modelId: nonEmptyString(obj["model_id"]),
                modelName: nonEmptyString(obj["model_name"]),
                modelEffort: nonEmptyString(obj["model_effort"]),
                phase: nonEmptyString(obj["phase"]),
                usedPct: (obj["used_pct"] as? NSNumber)?.doubleValue,
                usedTokFmt: nonEmptyString(obj["used_tok_fmt"]),
                cwSizeFmt: nonEmptyString(obj["cw_size_fmt"]),
                tokS: (obj["tok_s"] as? NSNumber)?.doubleValue
            )
        } else {
            parsed = nil
        }

        cacheLock.lock()
        if fileCache.count > 256 {
            fileCache.removeAll(keepingCapacity: true)
        }
        fileCache[filePath] = CacheEntry(mtimeMs: stamp.mtimeMs, size: stamp.size, value: parsed)
        cacheLock.unlock()
        return parsed
    }

    static func conversationStates(
        for conversationIds: [String],
        cacheDirectoryOverride: String? = nil
    ) -> [String: ConversationLiveState] {
        var result: [String: ConversationLiveState] = [:]
        result.reserveCapacity(conversationIds.count)
        for cid in conversationIds {
            if let info = conversationState(conversationId: cid, cacheDirectoryOverride: cacheDirectoryOverride) {
                result[cid] = info
            }
        }
        return result
    }

    static func agentState(
        conversationId: String,
        cacheDirectoryOverride: String? = nil
    ) -> (state: String, updatedAt: Double)? {
        guard let info = conversationState(conversationId: conversationId, cacheDirectoryOverride: cacheDirectoryOverride) else {
            return nil
        }
        return (state: info.state, updatedAt: info.updatedAt)
    }

    static func agentStates(
        for conversationIds: [String],
        cacheDirectoryOverride: String? = nil
    ) -> [String: (state: String, updatedAt: Double)] {
        var result: [String: (state: String, updatedAt: Double)] = [:]
        result.reserveCapacity(conversationIds.count)
        for cid in conversationIds {
            if let info = agentState(conversationId: cid, cacheDirectoryOverride: cacheDirectoryOverride) {
                result[cid] = info
            }
        }
        return result
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let str = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty else {
            return nil
        }
        return str
    }
}
