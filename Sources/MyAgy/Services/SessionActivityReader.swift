import Foundation

enum SessionActivityReader {
    private static let allowedCharSet = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
    )

    static func agentState(conversationId: String) -> (state: String, updatedAt: Double)? {
        guard !conversationId.isEmpty,
              conversationId.count <= 80,
              conversationId.unicodeScalars.allSatisfy({ allowedCharSet.contains($0) }) else {
            return nil
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let envDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let stateDir: String
        if let envDir, !envDir.isEmpty {
            stateDir = (envDir as NSString).appendingPathComponent("conv_state")
        } else {
            stateDir = (home as NSString).appendingPathComponent(".cache/agy-statusline/conv_state")
        }

        let filePath = (stateDir as NSString).appendingPathComponent("\(conversationId).json")
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: filePath)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = obj["agent_state"] as? String,
              let updatedNum = obj["updated_at"] as? NSNumber else {
            return nil
        }
        return (state: state, updatedAt: updatedNum.doubleValue)
    }
}
