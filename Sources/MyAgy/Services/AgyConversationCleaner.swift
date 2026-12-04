import Foundation

enum AgyConversationCleaner {
    private static let idRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^[A-Za-z0-9-]{8,64}$"#,
        options: []
    )

    static func delete(conversationId: String, completion: @escaping (Bool, String) -> Void) {
        let nsId = conversationId as NSString
        guard let regex = idRegex,
              regex.firstMatch(in: conversationId, options: [], range: NSRange(location: 0, length: nsId.length)) != nil else {
            DispatchQueue.main.async {
                completion(false, "非法会话 ID")
            }
            return
        }

        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        guard let agyPath = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            DispatchQueue.main.async {
                completion(false, "未找到 agy 可执行文件")
            }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: agyPath)
            process.arguments = ["conversations", "clean", "--yes", conversationId]

            var env = ProcessInfo.processInfo.environment
            let localBin = "\(home)/.local/bin"
            let currentPath = env["PATH"] ?? ""
            if currentPath.isEmpty {
                env["PATH"] = "\(localBin):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            } else if !currentPath.split(separator: ":").contains(Substring(localBin)) {
                env["PATH"] = "\(localBin):\(currentPath)"
            }
            process.environment = env

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            let sem = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in
                sem.signal()
            }

            var collectedData = Data()
            let readGroup = DispatchGroup()

            do {
                try process.run()
            } catch {
                DispatchQueue.main.async {
                    completion(false, "无法启动 agy：\(error.localizedDescription)")
                }
                return
            }

            readGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                collectedData = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
                try? pipe.fileHandleForReading.close()
                readGroup.leave()
            }

            let waitResult = sem.wait(timeout: .now() + 30.0)
            let timedOut = (waitResult == .timedOut)
            if timedOut {
                process.terminate()
                if sem.wait(timeout: .now() + 2.0) == .timedOut, process.isRunning {
                    _ = kill(process.processIdentifier, SIGKILL)
                    _ = sem.wait(timeout: .now() + 1.0)
                }
            }
            _ = readGroup.wait(timeout: .now() + 2.0)

            let output = String(decoding: collectedData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let ok = !timedOut && process.terminationStatus == 0
            let message = timedOut ? "删除超时（超过 30 秒）" : output

            DispatchQueue.main.async {
                completion(ok, message)
            }
        }
    }

    static func deleteMany(
        conversationIds: [String],
        completion: @escaping (_ failed: [(id: String, output: String)]) -> Void
    ) {
        guard !conversationIds.isEmpty else {
            DispatchQueue.main.async {
                completion([])
            }
            return
        }

        func runNext(index: Int, failed: [(id: String, output: String)]) {
            guard index < conversationIds.count else {
                completion(failed)
                return
            }
            let cid = conversationIds[index]
            delete(conversationId: cid) { ok, output in
                var nextFailed = failed
                if !ok {
                    nextFailed.append((id: cid, output: output))
                }
                runNext(index: index + 1, failed: nextFailed)
            }
        }

        runNext(index: 0, failed: [])
    }
}
