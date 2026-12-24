import Foundation

enum AccountService {
    private static let authRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"applyAuthResult:\s*email=([^\s,]+)|OAuth:\s*authenticated successfully as\s+([^\s,]+)|(Logging out current user)"#,
        options: []
    )
    private static let ansiEscapeRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\x1B\[[0-9;?]*[ -/]*[@-~]"#,
        options: []
    )
    private static let semverRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:^|[\s:/(])[vV]?(\d+\.\d+(?:\.\d+)*(?:-[0-9A-Za-z.-]+)?)(?:$|[\s),])"#,
        options: []
    )
    private static let cacheLock = NSLock()
    private static var cachedAccountSignature: String?
    private static var cachedAccountName: String?
    private static var cachedVersionSignature: String?
    private static var cachedCLIVersion: String?
    private static var failedVersionSignature: String?
    private static var nextVersionRetryUptime: TimeInterval = 0
    private static let cachedHomePath = FileManager.default.homeDirectoryForCurrentUser.path

    private static func resolvedFileStamp(at path: String, fm: FileManager) -> String {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return StatuslineIPCPolicy.fileStampString(atPath: resolved, fileManager: fm)
    }

    private static func collectLogCandidates(
        cliLogPath: String,
        logDirPath: String,
        fm: FileManager
    ) -> [(path: String, stamp: String)] {
        var candidates: [(path: String, stamp: String)] = []
        var seenRealPaths: Set<String> = []

        if fm.fileExists(atPath: cliLogPath) {
            let rp = URL(fileURLWithPath: cliLogPath).resolvingSymlinksInPath().path
            seenRealPaths.insert(rp)
            let stamp = StatuslineIPCPolicy.fileStampString(atPath: rp, fileManager: fm)
            candidates.append((rp, stamp))
        }

        if let entries = try? fm.contentsOfDirectory(atPath: logDirPath) {
            var dated: [(mtimeMs: Int64, path: String, stamp: String)] = []
            for name in entries where name.hasPrefix("cli-") && name.hasSuffix(".log") {
                let fp = (logDirPath as NSString).appendingPathComponent(name)
                let rp = URL(fileURLWithPath: fp).resolvingSymlinksInPath().path
                if let st = StatuslineIPCPolicy.fileStamp(atPath: rp, fileManager: fm) {
                    dated.append((st.mtimeMs, rp, "\(st.mtimeMs):\(st.size)"))
                } else {
                    dated.append((0, rp, "0:0"))
                }
            }
            dated.sort { $0.mtimeMs > $1.mtimeMs }
            for item in dated.prefix(3) {
                if seenRealPaths.insert(item.path).inserted {
                    candidates.append((item.path, item.stamp))
                }
            }
        }
        return candidates
    }

    static func resolveAccountName() -> String? {
        let fm = FileManager.default
        let home = cachedHomePath
        let envAgyDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let agyDir: String
        if let overrideDir = envAgyDir, !overrideDir.isEmpty {
            agyDir = overrideDir
        } else {
            agyDir = (home as NSString).appendingPathComponent(".gemini/antigravity-cli")
        }
        let liveStatePath = StatuslineIPCPolicy.resolveStatuslineCacheDirectory()
            .appendingPathComponent("live_state.json")
            .path

        let cliLogPath = (agyDir as NSString).appendingPathComponent("cli.log")
        let logDirPath = (agyDir as NSString).appendingPathComponent("log")
        let logCandidates = collectLogCandidates(cliLogPath: cliLogPath, logDirPath: logDirPath, fm: fm)
        let logSig = logCandidates.map { "\($0.path)=\($0.stamp)" }.joined(separator: ",")
        let quickSig = "\(agyDir)|\(logSig)|\(resolvedFileStamp(at: liveStatePath, fm: fm))"

        cacheLock.lock()
        if cachedAccountSignature == quickSig {
            let result = cachedAccountName
            cacheLock.unlock()
            return result
        }
        cacheLock.unlock()

        let resolved = computeAccountName(
            logCandidatePaths: logCandidates.map(\.path),
            liveStatePath: liveStatePath
        )

        cacheLock.lock()
        cachedAccountSignature = quickSig
        cachedAccountName = resolved
        cacheLock.unlock()
        return resolved
    }

    private static func computeAccountName(
        logCandidatePaths: [String],
        liveStatePath: String
    ) -> String? {
        if let regex = authRegex {
            for path in logCandidatePaths {
                let matched: String? = autoreleasepool {
                    guard let text = readLogSample(atPath: path) else { return nil }
                    let nsText = text as NSString
                    let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
                    guard let lastMatch = matches.last else { return nil }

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
                    guard !trimmed.isEmpty else { return nil }
                    let prefix = trimmed.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
                    return prefix.isEmpty ? nil : prefix
                }
                if let matched {
                    return matched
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
        let stripped: String
        if let ansi = ansiEscapeRegex {
            let ns = rawVersion as NSString
            stripped = ansi.stringByReplacingMatches(in: rawVersion, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
        } else {
            stripped = rawVersion
        }

        let lines = stripped
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }

        if let regex = semverRegex {
            for line in lines {
                let nsLine = line as NSString
                if let match = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: nsLine.length)),
                   match.range(at: 1).location != NSNotFound {
                    let matched = nsLine.substring(with: match.range(at: 1))
                    if !matched.isEmpty {
                        return matched
                    }
                }
            }
        }

        let firstLine = lines[0]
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
        guard let agyPath = SubprocessRunner.resolveAgyExecutablePath(fileManager: fm) else {
            cacheLock.lock()
            cachedVersionSignature = nil
            cachedCLIVersion = nil
            failedVersionSignature = nil
            nextVersionRetryUptime = 0
            cacheLock.unlock()
            return nil
        }

        let resolvedBinary = URL(fileURLWithPath: agyPath).resolvingSymlinksInPath().path
        let sig = "\(resolvedBinary)|\(StatuslineIPCPolicy.fileStampString(atPath: resolvedBinary, fileManager: fm))"
        let nowUptime = ProcessInfo.processInfo.systemUptime
        var previousGoodForSameSig: String?
        if !forceRefresh {
            cacheLock.lock()
            if cachedVersionSignature == sig, let version = cachedCLIVersion, !version.isEmpty {
                cacheLock.unlock()
                return version
            }
            if failedVersionSignature == sig && nowUptime < nextVersionRetryUptime {
                cacheLock.unlock()
                return nil
            }
            cacheLock.unlock()
        } else {
            cacheLock.lock()
            if cachedVersionSignature == sig {
                previousGoodForSameSig = cachedCLIVersion
            }
            cacheLock.unlock()
        }

        let env = SubprocessRunner.augmentedEnvironment()
        let extracted = probeCLIVersion(executablePath: agyPath, environment: env, mergeStderr: false)
            ?? probeCLIVersion(executablePath: agyPath, environment: env, mergeStderr: true)

        if let extracted {
            cacheLock.lock()
            cachedVersionSignature = sig
            cachedCLIVersion = extracted
            failedVersionSignature = nil
            nextVersionRetryUptime = 0
            cacheLock.unlock()
            return extracted
        }

        cacheLock.lock()
        failedVersionSignature = sig
        nextVersionRetryUptime = ProcessInfo.processInfo.systemUptime + 10.0
        cacheLock.unlock()
        return previousGoodForSameSig
    }

    private static func probeCLIVersion(
        executablePath: String,
        environment: [String: String],
        mergeStderr: Bool
    ) -> String? {
        guard let result = try? SubprocessRunner.run(
            executablePath: executablePath,
            arguments: ["--version"],
            environment: environment,
            mergeStderrIntoStdout: mergeStderr,
            timeout: 5.0,
            gracePeriod: 0.5
        ),
        !result.timedOut,
        result.terminationStatus == 0 else {
            return nil
        }

        let rawText = String(decoding: result.stdoutData, as: UTF8.self)
        guard let normalized = normalizedCLIVersionNumber(rawText) else {
            return nil
        }
        return normalized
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
