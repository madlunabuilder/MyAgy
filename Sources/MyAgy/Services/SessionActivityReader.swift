import Foundation

enum SessionActivityReader {
    private struct CacheEntry {
        let mtimeMs: Int64
        let size: UInt64
        let value: (state: String, updatedAt: Double)?
    }

    private static let allowedCharSet = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
    )
    private static let cachedHomePath = FileManager.default.homeDirectoryForCurrentUser.path
    private static let cacheLock = NSLock()
    private static var fileCache: [String: CacheEntry] = [:]

    private static func resolveStateDir() -> String {
        let envDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let envDir, !envDir.isEmpty {
            return (envDir as NSString).appendingPathComponent("conv_state")
        }
        return (cachedHomePath as NSString).appendingPathComponent(".cache/agy-statusline/conv_state")
    }

    static func agentState(conversationId: String) -> (state: String, updatedAt: Double)? {
        guard !conversationId.isEmpty,
              conversationId.count <= 80,
              conversationId.unicodeScalars.allSatisfy({ allowedCharSet.contains($0) }) else {
            return nil
        }

        let filePath = (resolveStateDir() as NSString).appendingPathComponent("\(conversationId).json")
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: filePath) else {
            cacheLock.lock()
            fileCache.removeValue(forKey: filePath)
            cacheLock.unlock()
            return nil
        }

        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let mtimeMs = Int64(mtime * 1000)

        cacheLock.lock()
        if let cached = fileCache[filePath], cached.mtimeMs == mtimeMs && cached.size == size {
            let val = cached.value
            cacheLock.unlock()
            return val
        }
        cacheLock.unlock()

        let parsed: (state: String, updatedAt: Double)?
        if let data = try? Data(contentsOf: URL(fileURLWithPath: filePath)),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let state = obj["agent_state"] as? String,
           let updatedNum = obj["updated_at"] as? NSNumber {
            parsed = (state: state, updatedAt: updatedNum.doubleValue)
        } else {
            parsed = nil
        }

        cacheLock.lock()
        if fileCache.count > 256 {
            fileCache.removeAll(keepingCapacity: true)
        }
        fileCache[filePath] = CacheEntry(mtimeMs: mtimeMs, size: size, value: parsed)
        cacheLock.unlock()
        return parsed
    }

    static func agentStates(for conversationIds: [String]) -> [String: (state: String, updatedAt: Double)] {
        var result: [String: (state: String, updatedAt: Double)] = [:]
        result.reserveCapacity(conversationIds.count)
        for cid in conversationIds {
            if let info = agentState(conversationId: cid) {
                result[cid] = info
            }
        }
        return result
    }
}
