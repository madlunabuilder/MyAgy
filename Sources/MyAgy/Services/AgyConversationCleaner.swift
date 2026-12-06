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

        guard let agyPath = SubprocessRunner.resolveAgyExecutablePath() else {
            DispatchQueue.main.async {
                completion(false, "未找到 agy 可执行文件")
            }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let result: SubprocessRunner.Output
            do {
                result = try SubprocessRunner.run(
                    executablePath: agyPath,
                    arguments: ["conversations", "clean", "--yes", conversationId],
                    environment: SubprocessRunner.augmentedEnvironment(),
                    mergeStderrIntoStdout: true,
                    timeout: 30.0,
                    gracePeriod: 2.0
                )
            } catch {
                DispatchQueue.main.async {
                    completion(false, "无法启动 agy：\(error.localizedDescription)")
                }
                return
            }

            let output = String(decoding: result.stdoutData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let ok = !result.timedOut && result.terminationStatus == 0
            let message = result.timedOut ? "删除超时（超过 30 秒）" : output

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
