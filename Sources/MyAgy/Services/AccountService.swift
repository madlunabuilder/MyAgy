import Foundation

enum AccountService {
    private static let authRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"applyAuthResult:\s*email=([^\s,]+)|OAuth:\s*authenticated successfully as\s+([^\s,]+)|(Logging out current user)"#,
        options: []
    )
    private static let cacheLock = NSLock()
    private static var cachedAccountSignature: String?
    private static var cachedAccountName: String?
    private static var cachedVersionSignature: String?
    private static var cachedCLIVersion: String?
    private static let cachedHomePath = FileManager.default.homeDirectoryForCurrentUser.path

    private static func fileStamp(at path: String, fm: FileManager) -> String {
        guard let attrs = try? fm.attributesOfItem(atPath: path) else { return "0:0" }
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(Int64(mtime * 1000)):\(size)"
    }

    static func resolveAccountName() -> String? {
        let fm = FileManager.default
        let home = cachedHomePath
        let envAgyDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let agyDir: String
        let liveStatePath: String
        if let overrideDir = envAgyDir, !overrideDir.isEmpty {
            agyDir = overrideDir
            liveStatePath = (overrideDir as NSString).appendingPathComponent("live_state.json")
        } else {
            agyDir = (home as NSString).appendingPathComponent(".gemini/antigravity-cli")
            liveStatePath = (home as NSString).appendingPathComponent(".cache/agy-statusline/live_state.json")
        }

        let cliLogPath = (agyDir as NSString).appendingPathComponent("cli.log")
        let logDirPath = (agyDir as NSString).appendingPathComponent("log")
        let quickSig = "\(agyDir)|\(fileStamp(at: cliLogPath, fm: fm))|\(fileStamp(at: logDirPath, fm: fm))|\(fileStamp(at: liveStatePath, fm: fm))"

        cacheLock.lock()
        if cachedAccountSignature == quickSig {
            let result = cachedAccountName
            cacheLock.unlock()
            return result
        }
        cacheLock.unlock()

        let resolved = computeAccountName(
            fm: fm,
            cliLogPath: cliLogPath,
            logDirPath: logDirPath,
            liveStatePath: liveStatePath
        )

        cacheLock.lock()
        cachedAccountSignature = quickSig
        cachedAccountName = resolved
        cacheLock.unlock()
        return resolved
    }

    private static func computeAccountName(
        fm: FileManager,
        cliLogPath: String,
        logDirPath: String,
        liveStatePath: String
    ) -> String? {
        // Collect log candidates: cli.log first, then top 3 newest log/cli-*.log deduplicated by realpath
        var logCandidates: [String] = []
        var seenRealPaths: Set<String> = []

        if fm.fileExists(atPath: cliLogPath) {
            let rp = URL(fileURLWithPath: cliLogPath).resolvingSymlinksInPath().path
            seenRealPaths.insert(rp)
            logCandidates.append(cliLogPath)
        }

        if let entries = try? fm.contentsOfDirectory(atPath: logDirPath) {
            var dated: [(TimeInterval, String)] = []
            for name in entries where name.hasPrefix("cli-") && name.hasSuffix(".log") {
                let fp = (logDirPath as NSString).appendingPathComponent(name)
                let mtime: TimeInterval
                if let attrs = try? fm.attributesOfItem(atPath: fp),
                   let modDate = attrs[.modificationDate] as? Date {
                    mtime = modDate.timeIntervalSince1970
                } else {
                    mtime = 0
                }
                dated.append((mtime, fp))
            }
            dated.sort { $0.0 > $1.0 }
            for (_, fp) in dated.prefix(3) {
                let rp = URL(fileURLWithPath: fp).resolvingSymlinksInPath().path
                if !seenRealPaths.contains(rp) {
                    seenRealPaths.insert(rp)
                    logCandidates.append(fp)
                }
            }
        }

        if let regex = authRegex {
            for path in logCandidates {
                guard let text = readLogSample(atPath: path) else { continue }
                let nsText = text as NSString
                let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
                guard let lastMatch = matches.last else { continue }

                let logoutRange = lastMatch.range(at: 3)
                if logoutRange.location != NSNotFound {
                    return "未登录"
                }
                let r1 = lastMatch.range(at: 1)
                let r2 = lastMatch.range(at: 2)
                let emailRaw: String
                if r1.location != NSNotFound {
                    emailRaw = nsText.substring(with: r1)
                } else if r2.location != NSNotFound {
                    emailRaw = nsText.substring(with: r2)
                } else {
                    emailRaw = ""
                }
                let trimmed = emailRaw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let prefix = trimmed.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
                    if !prefix.isEmpty {
                        return prefix
                    }
                }
            }
        }

        if let data = try? Data(contentsOf: URL(fileURLWithPath: liveStatePath)),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cached = (obj["account_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cached.isEmpty {
            return cached
        }

        return nil
    }

    static func normalizedCLIVersionNumber(_ rawVersion: String?) -> String? {
        guard let rawVersion else { return nil }
        let firstLine = rawVersion
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        guard !firstLine.isEmpty else { return nil }

        let token = firstLine.split(separator: " ").last.map(String.init) ?? firstLine
        let cleaned = token.hasPrefix("v") || token.hasPrefix("V")
            ? String(token.dropFirst())
            : token
        return cleaned.isEmpty ? nil : cleaned
    }

    static func formatCLIVersionLabel(_ rawVersion: String?) -> String {
        guard let cleaned = normalizedCLIVersionNumber(rawVersion) else {
            return "Antigravity CLI 未检测到"
        }
        return "Antigravity CLI v\(cleaned)"
    }

    static func formatCompactCLIVersion(_ rawVersion: String?) -> String {
        guard let cleaned = normalizedCLIVersionNumber(rawVersion) else {
            return "--"
        }
        return "v\(cleaned)"
    }

    static func resolveCLIVersion(forceRefresh: Bool = false) -> String? {
        let fm = FileManager.default
        let home = cachedHomePath
        let candidates = [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        guard let agyPath = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            cacheLock.lock()
            cachedVersionSignature = nil
            cachedCLIVersion = nil
            cacheLock.unlock()
            return nil
        }

        let resolvedBinary = URL(fileURLWithPath: agyPath).resolvingSymlinksInPath().path
        let sig = "\(resolvedBinary)|\(fileStamp(at: resolvedBinary, fm: fm))"
        if !forceRefresh {
            cacheLock.lock()
            if cachedVersionSignature == sig {
                let version = cachedCLIVersion
                cacheLock.unlock()
                return version
            }
            cacheLock.unlock()
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: agyPath)
        process.arguments = ["--version"]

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

        do {
            try process.run()
        } catch {
            return nil
        }

        var collectedData = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            collectedData = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            try? pipe.fileHandleForReading.close()
            readGroup.leave()
        }

        let timedOut = (sem.wait(timeout: .now() + 5.0) == .timedOut)
        if timedOut {
            process.terminate()
            if sem.wait(timeout: .now() + 1.0) == .timedOut, process.isRunning {
                _ = kill(process.processIdentifier, SIGKILL)
                _ = sem.wait(timeout: .now() + 0.5)
            }
        }
        _ = readGroup.wait(timeout: .now() + 1.0)

        guard !timedOut, process.terminationStatus == 0 else { return nil }
        let output = String(decoding: collectedData, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })

        cacheLock.lock()
        cachedVersionSignature = sig
        cachedCLIVersion = output
        cacheLock.unlock()
        return output
    }

    private static func readLogSample(atPath path: String) -> String? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }

        let size: UInt64
        do {
            size = try fh.seekToEnd()
        } catch {
            return nil
        }

        let data: Data
        do {
            if size <= 262_144 {
                try fh.seek(toOffset: 0)
                data = try fh.readToEnd() ?? Data()
            } else {
                try fh.seek(toOffset: 0)
                let head = (try fh.read(upToCount: 65_536)) ?? Data()
                let tailOffset = size > 196_608 ? size - 196_608 : 0
                try fh.seek(toOffset: tailOffset)
                let tail = (try fh.read(upToCount: 196_608)) ?? Data()
                var combined = Data(capacity: head.count + 1 + tail.count)
                combined.append(head)
                combined.append(0x0A)
                combined.append(tail)
                data = combined
            }
        } catch {
            return nil
        }

        return String(decoding: data, as: UTF8.self)
    }
}
