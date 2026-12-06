import Foundation
import SQLite3

enum MetricsScope: String, CaseIterable, Identifiable {
    case currentSession = "当前会话"
    case today = "今日累计"
    case allTime = "历史累计"
    var id: String { rawValue }
}

struct DailyTokenPoint: Identifiable {
    let id: String          // "yyyy-MM-dd"
    let dateLabel: String   // "MM-dd"
    var totalTokens: Int
    var costUSD: Double
}

struct ModelPricing {
    let displayName: String
    let inputPerM: Double
    let cacheReadPerM: Double
    let cacheWritePerM: Double
    let outputPerM: Double
}

struct ModelTokenSummary: Identifiable {
    let id: String
    let displayName: String
    var inputTokens: Int = 0
    var cacheReadTokens: Int = 0
    var cacheWriteTokens: Int = 0
    var outputTokens: Int = 0
    var costUSD: Double = 0
    var uncachedCostUSD: Double = 0
    var steps: Int = 0

    var totalTokens: Int {
        inputTokens + cacheReadTokens + cacheWriteTokens + outputTokens
    }
}

struct ParsedStep {
    let model: String
    let date: Date
    let inputTokens: Int
    let cacheReadTokens: Int
    let cacheWriteTokens: Int
    let outputTokens: Int
    let speedTokS: Double?

    func computeCosts(pricing: ModelPricing) -> (costUSD: Double, uncachedCostUSD: Double) {
        let cost = (
            Double(inputTokens) * pricing.inputPerM +
            Double(cacheReadTokens) * pricing.cacheReadPerM +
            Double(cacheWriteTokens) * pricing.cacheWritePerM +
            Double(outputTokens) * pricing.outputPerM
        ) / 1_000_000.0
        let uncached = (
            Double(inputTokens + cacheReadTokens + cacheWriteTokens) * pricing.inputPerM +
            Double(outputTokens) * pricing.outputPerM
        ) / 1_000_000.0
        return (cost, uncached)
    }
}

struct TokenSnapshot {
    var scope: MetricsScope = .currentSession
    var sessionTitle: String = "当前会话"
    var activeModelName: String = "—"
    var activePhase: String = ""
    var contextUsedPct: Double = 0
    var contextUsedFmt: String = ""
    var contextSizeFmt: String = ""
    var currentTokS: Double? = nil
    var avgTokS: Double? = nil
    var peakTokS: Double? = nil
    var inputTokens: Int = 0
    var cacheReadTokens: Int = 0
    var cacheWriteTokens: Int = 0
    var outputTokens: Int = 0
    var totalCostUSD: Double = 0
    var uncachedCostUSD: Double = 0
    var savedByCacheUSD: Double = 0
    var modelBreakdown: [ModelTokenSummary] = []
    var dailySeries: [DailyTokenPoint] = []
    var conversationCount: Int = 0
    var updatedAt: Date = Date()

    var totalTokens: Int {
        inputTokens + cacheReadTokens + cacheWriteTokens + outputTokens
    }

    var cacheHitRatePct: Double {
        let totalIn = inputTokens + cacheReadTokens
        guard totalIn > 0 else { return 0 }
        return Double(cacheReadTokens) * 100.0 / Double(totalIn)
    }

    var savedRatePct: Double {
        guard uncachedCostUSD > 0 else { return 0 }
        return savedByCacheUSD * 100.0 / uncachedCostUSD
    }
}

func pricingForModel(_ rawModel: String) -> ModelPricing {
    let m = rawModel.lowercased()
    if m.contains("opus") {
        return ModelPricing(displayName: "Claude Opus 5.5", inputPerM: 4.00, cacheReadPerM: 0.20, cacheWritePerM: 5.00, outputPerM: 20.00)
    }
    if m.contains("sonnet") || m.contains("claude") {
        return ModelPricing(displayName: "Claude Sonnet 5.5", inputPerM: 2.00, cacheReadPerM: 0.10, cacheWritePerM: 2.50, outputPerM: 10.00)
    }
    if m.contains("neon") {
        return ModelPricing(displayName: "Gemini 4 Neon", inputPerM: 3.00, cacheReadPerM: 0.15, cacheWritePerM: 3.00, outputPerM: 15.00)
    }
    if m.contains("carbon") {
        return ModelPricing(displayName: "Gemini 4 Carbon", inputPerM: 2.00, cacheReadPerM: 0.10, cacheWritePerM: 2.00, outputPerM: 10.00)
    }
    if m.contains("argon") {
        return ModelPricing(displayName: "Gemini 4 Argon", inputPerM: 2.00, cacheReadPerM: 0.10, cacheWritePerM: 2.00, outputPerM: 10.00)
    }
    if m.contains("hydrogen") {
        return ModelPricing(displayName: "Gemini 4 Hydrogen", inputPerM: 1.50, cacheReadPerM: 0.075, cacheWritePerM: 1.50, outputPerM: 7.50)
    }
    if m.contains("flash") {
        return ModelPricing(displayName: "Gemini 3.8 Flash", inputPerM: 0.75, cacheReadPerM: 0.075, cacheWritePerM: 0.75, outputPerM: 3.75)
    }
    if m.contains("gpt") {
        return ModelPricing(displayName: "GPT-OSS 120B", inputPerM: 0.20, cacheReadPerM: 0.05, cacheWritePerM: 0.20, outputPerM: 0.60)
    }
    let clean = rawModel.isEmpty ? "Other Model" : rawModel
    return ModelPricing(displayName: clean, inputPerM: 2.00, cacheReadPerM: 0.20, cacheWritePerM: 2.00, outputPerM: 12.00)
}

func formatCompactTokens(_ n: Int) -> String {
    if n >= 1_000_000_000 {
        return String(format: "%.2fB", Double(n) / 1_000_000_000.0)
    }
    if n >= 1_000_000 {
        return String(format: "%.2fM", Double(n) / 1_000_000.0)
    }
    if n >= 1_000 {
        return String(format: "%.1fK", Double(n) / 1_000.0)
    }
    return "\(n)"
}

func formatCommaNumber(_ n: Int) -> String {
    if n > -1000 && n < 1000 {
        return "\(n)"
    }
    let negative = n < 0
    let digits = Array(String(n.magnitude).utf8)
    let len = digits.count
    var out: [UInt8] = []
    out.reserveCapacity(len + (len - 1) / 3 + (negative ? 1 : 0))
    if negative { out.append(0x2D) }
    for i in 0..<len {
        if i > 0 && (len - i) % 3 == 0 {
            out.append(0x2C)
        }
        out.append(digits[i])
    }
    return String(decoding: out, as: UTF8.self)
}

func formatUSD(_ usd: Double) -> String {
    if usd < 0.01 && usd > 0 {
        return String(format: "$%.4f", usd)
    }
    return String(format: "$%.2f", usd)
}

func formatCNY(_ usd: Double) -> String {
    let cny = usd * 7.25
    if cny < 0.01 && cny > 0 {
        return String(format: "¥%.3f", cny)
    }
    return String(format: "¥%.2f", cny)
}

private let dayKeyLock = NSLock()
private let cachedDayKeyFormatter: DateFormatter = {
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.timeZone = TimeZone.current
    df.dateFormat = "yyyy-MM-dd"
    return df
}()

func formatLocalDayKey(_ date: Date) -> String {
    dayKeyLock.lock()
    defer { dayKeyLock.unlock() }
    if cachedDayKeyFormatter.timeZone != TimeZone.current {
        cachedDayKeyFormatter.timeZone = TimeZone.current
    }
    return cachedDayKeyFormatter.string(from: date)
}

private let liveDictCacheLock = NSLock()
private var cachedLivePath: String = ""
private var cachedLiveStamp: String = ""
private var cachedLiveDict: [String: Any] = [:]

func readCachedJSONDict(at path: String) -> [String: Any] {
    let fm = FileManager.default
    guard let attrs = try? fm.attributesOfItem(atPath: path) else {
        liveDictCacheLock.lock()
        if cachedLivePath == path {
            cachedLiveStamp = ""
            cachedLiveDict = [:]
        }
        liveDictCacheLock.unlock()
        return [:]
    }
    let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
    let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    let stamp = "\(Int64(mtime * 1000)):\(size)"

    liveDictCacheLock.lock()
    if cachedLivePath == path && cachedLiveStamp == stamp {
        let hit = cachedLiveDict
        liveDictCacheLock.unlock()
        return hit
    }
    liveDictCacheLock.unlock()

    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return [:]
    }

    liveDictCacheLock.lock()
    cachedLivePath = path
    cachedLiveStamp = stamp
    cachedLiveDict = obj
    liveDictCacheLock.unlock()
    return obj
}

func invalidateCachedJSONDict(at path: String) {
    liveDictCacheLock.lock()
    if cachedLivePath == path {
        cachedLiveStamp = ""
        cachedLiveDict = [:]
    }
    liveDictCacheLock.unlock()
}

private let isoDateLock = NSLock()
private let isoFormatterWithFractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()
private let isoFormatterBasic: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

private func parseISO8601Date(_ str: String?) -> Date? {
    guard let str, !str.isEmpty else { return nil }
    isoDateLock.lock()
    defer { isoDateLock.unlock() }
    if str.contains(".") {
        if let d = isoFormatterWithFractional.date(from: str) { return d }
        return isoFormatterBasic.date(from: str)
    } else {
        if let d = isoFormatterBasic.date(from: str) { return d }
        return isoFormatterWithFractional.date(from: str)
    }
}

private let sourceKeyBytes: [UInt8] = Array("source".utf8)
private let createdAtKeyBytes: [UInt8] = Array("created_at".utf8)

internal func extractTopLevelJSONString(from slice: Data.SubSequence, keyBytes: [UInt8]) -> String? {
    let kLen = keyBytes.count
    guard kLen > 0, slice.count >= kLen + 5 else { return nil }
    return slice.withUnsafeBytes { rawBuf -> String? in
        let bytes = rawBuf.bindMemory(to: UInt8.self)
        let n = bytes.count
        var braceDepth = 0
        var bracketDepth = 0
        var i = 0

        while i < n {
            let b = bytes[i]
            switch b {
            case 0x7B: // '{'
                braceDepth += 1
                i += 1
            case 0x7D: // '}'
                braceDepth -= 1
                i += 1
            case 0x5B: // '['
                bracketDepth += 1
                i += 1
            case 0x5D: // ']'
                bracketDepth -= 1
                i += 1
            case 0x22: // '"'
                let strStart = i + 1
                var end = strStart
                var keyHasEscape = false
                while end < n {
                    let c = bytes[end]
                    if c == 0x5C { // '\'
                        keyHasEscape = true
                        end += 2
                        continue
                    }
                    if c == 0x22 {
                        break
                    }
                    end += 1
                }
                guard end < n else { return nil }

                if braceDepth == 1 && bracketDepth == 0 && !keyHasEscape && (end - strStart) == kLen {
                    var matched = true
                    for k in 0..<kLen {
                        if bytes[strStart + k] != keyBytes[k] {
                            matched = false
                            break
                        }
                    }
                    if matched {
                        var p = end + 1
                        while p < n && (bytes[p] == 0x20 || bytes[p] == 0x09 || bytes[p] == 0x0D || bytes[p] == 0x0A) {
                            p += 1
                        }
                        if p < n && bytes[p] == 0x3A { // ':' -> confirmed object key
                            p += 1
                            while p < n && (bytes[p] == 0x20 || bytes[p] == 0x09 || bytes[p] == 0x0D || bytes[p] == 0x0A) {
                                p += 1
                            }
                            guard p < n && bytes[p] == 0x22 else { return nil }
                            let valStart = p + 1
                            var q = valStart
                            var valHasEscape = false
                            while q < n {
                                if bytes[q] == 0x5C {
                                    valHasEscape = true
                                    q += 2
                                    continue
                                }
                                if bytes[q] == 0x22 {
                                    if !valHasEscape {
                                        let valPtr = UnsafeBufferPointer(rebasing: bytes[valStart..<q])
                                        return String(decoding: valPtr, as: UTF8.self)
                                    }
                                    // Decode JSON string literal accurately when escape sequences exist.
                                    let rawLiteral = Data(bytes[p...q])
                                    if let decoded = try? JSONDecoder().decode(String.self, from: rawLiteral) {
                                        return decoded
                                    }
                                    let valPtr = UnsafeBufferPointer(rebasing: bytes[valStart..<q])
                                    return String(decoding: valPtr, as: UTF8.self)
                                }
                                q += 1
                            }
                            return nil
                        }
                    }
                }
                i = end + 1
            default:
                i += 1
            }
        }
        return nil
    }
}

private struct TranscriptRollup {
    let timeZoneId: String
    let inputTokens: Int
    let cacheReadTokens: Int
    let cacheWriteTokens: Int
    let outputTokens: Int
    let totalCostUSD: Double
    let uncachedCostUSD: Double
    let modelBreakdown: [String: ModelTokenSummary]
    let dayBuckets: [String: (tokens: Int, cost: Double)]
    let speedSum: Double
    let speedCount: Int
    let speedPeak: Double?
    let lastSpeedSample: (speed: Double, date: Date)?
    let lastModel: String?
    let minDate: Date?
    let maxDate: Date?
    let hasSteps: Bool

    static func build(from steps: [ParsedStep], timeZoneId: String) -> TranscriptRollup {
        var input = 0
        var cacheRead = 0
        var cacheWrite = 0
        var output = 0
        var cost = 0.0
        var uncached = 0.0
        var breakdown: [String: ModelTokenSummary] = [:]
        var days: [String: (tokens: Int, cost: Double)] = [:]
        var speedSum = 0.0
        var speedCount = 0
        var speedPeak: Double? = nil
        var lastSpeedSample: (speed: Double, date: Date)? = nil
        var lastModel: String? = nil
        var minDate: Date? = nil
        var maxDate: Date? = nil

        for step in steps {
            if let md = minDate {
                if step.date < md { minDate = step.date }
            } else {
                minDate = step.date
            }
            if let mx = maxDate {
                if step.date > mx { maxDate = step.date }
            } else {
                maxDate = step.date
            }

            let pricing = pricingForModel(step.model)
            let key = pricing.displayName
            lastModel = key

            let (stepCost, stepUncached) = step.computeCosts(pricing: pricing)

            var summary = breakdown[key] ?? ModelTokenSummary(id: key, displayName: key)
            summary.inputTokens += step.inputTokens
            summary.cacheReadTokens += step.cacheReadTokens
            summary.cacheWriteTokens += step.cacheWriteTokens
            summary.outputTokens += step.outputTokens
            summary.steps += 1
            summary.costUSD += stepCost
            summary.uncachedCostUSD += stepUncached
            breakdown[key] = summary

            input += step.inputTokens
            cacheRead += step.cacheReadTokens
            cacheWrite += step.cacheWriteTokens
            output += step.outputTokens
            cost += stepCost
            uncached += stepUncached

            let dk = formatLocalDayKey(step.date)
            let stepTok = step.inputTokens + step.cacheReadTokens + step.cacheWriteTokens + step.outputTokens
            let prev = days[dk] ?? (0, 0)
            days[dk] = (prev.tokens + stepTok, prev.cost + stepCost)

            if let spd = step.speedTokS {
                speedSum += spd
                speedCount += 1
                if let pk = speedPeak {
                    if spd > pk { speedPeak = spd }
                } else {
                    speedPeak = spd
                }
                if lastSpeedSample == nil || step.date >= lastSpeedSample!.date {
                    lastSpeedSample = (spd, step.date)
                }
            }
        }

        return TranscriptRollup(
            timeZoneId: timeZoneId,
            inputTokens: input,
            cacheReadTokens: cacheRead,
            cacheWriteTokens: cacheWrite,
            outputTokens: output,
            totalCostUSD: cost,
            uncachedCostUSD: uncached,
            modelBreakdown: breakdown,
            dayBuckets: days,
            speedSum: speedSum,
            speedCount: speedCount,
            speedPeak: speedPeak,
            lastSpeedSample: lastSpeedSample,
            lastModel: lastModel,
            minDate: minDate,
            maxDate: maxDate,
            hasSteps: !steps.isEmpty
        )
    }
}

private struct LiteStep {
    let source: String
    let model: String
    let status: String
    let date: Date?
    let input: Int
    let cacheRead: Int
    let cacheWrite: Int
    let output: Int
}

private struct TranscriptCacheEntry {
    let size: UInt64
    let modDate: Date
    var parsedOffset: UInt64
    var lite: [LiteStep]
    var steps: [ParsedStep]
    var rollup: TranscriptRollup
}

final class TokenMetricsStore: ObservableObject {
    @Published var scope: MetricsScope = .currentSession {
        didSet {
            if oldValue != scope {
                if let cached = snapshotsByScope[scope] {
                    snapshot = cached
                }
                refresh(force: false)
            }
        }
    }
    @Published var snapshot: TokenSnapshot = TokenSnapshot()
    @Published var isActivelyGenerating: Bool = false
    @Published var liveSpeedTokS: Double? = nil
    @Published var todayCostUSD: Double = 0

    var selectedSessionId: String? = nil {
        didSet {
            if oldValue != selectedSessionId {
                selectionEpoch &+= 1
                snapshotsByScope[.currentSession] = nil
            }
        }
    }
    var selectedSessionTitle: String? = nil

    private(set) var snapshotsByScope: [MetricsScope: TokenSnapshot] = [:]

    private let cacheQueue = DispatchQueue(label: "com.myagy.tokenmetrics", qos: .utility)
    private var fileCache: [String: TranscriptCacheEntry] = [:]
    private let livePath: String
    private let statuslineCacheDir: String
    private let dbPath: String
    private let brainDirs: [String]
    private var isRefreshing = false
    private var pendingRefresh = false
    private var pendingForceRefresh = false
    private var selectionEpoch: UInt64 = 0
    private var pendingCompletions: [() -> Void] = []
    private var lastActiveAt: Date? = nil

    init(agyDirectoryOverride: String? = nil, liveStatePathOverride: String? = nil) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let envDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let cliBase: String
        if let override = agyDirectoryOverride, !override.isEmpty {
            cliBase = override
        } else if let envDir, !envDir.isEmpty {
            cliBase = envDir
        } else {
            cliBase = home + "/.gemini/antigravity-cli"
        }

        if let liveOverride = liveStatePathOverride, !liveOverride.isEmpty {
            self.livePath = liveOverride
        } else if (agyDirectoryOverride?.isEmpty == false) || (envDir?.isEmpty == false) {
            self.livePath = cliBase + "/live_state.json"
        } else {
            self.livePath = home + "/.cache/agy-statusline/live_state.json"
        }

        self.statuslineCacheDir = (self.livePath as NSString).deletingLastPathComponent
        self.dbPath = cliBase + "/conversation_summaries.db"
        if (agyDirectoryOverride?.isEmpty == false) || (envDir?.isEmpty == false) {
            self.brainDirs = [cliBase + "/brain"]
        } else {
            self.brainDirs = [
                cliBase + "/brain",
                home + "/.gemini/antigravity/brain"
            ]
        }
    }

    var liveStateFilePath: String { livePath }

    func updateDisplayedSessionTitle(_ title: String?) {
        selectedSessionTitle = title
        let resolved: String
        if let title, !title.isEmpty {
            resolved = title
        } else {
            let live = readCachedJSONDict(at: livePath)
            let liveTitle = (live["conversation_title"] as? String) ?? ""
            resolved = liveTitle.isEmpty ? "当前会话" : liveTitle
        }
        if var curSnap = snapshotsByScope[.currentSession], curSnap.sessionTitle != resolved {
            curSnap.sessionTitle = resolved
            snapshotsByScope[.currentSession] = curSnap
        }
        if scope == .currentSession && snapshot.sessionTitle != resolved {
            snapshot.sessionTitle = resolved
        }
    }

    func applyLiveState(_ live: [String: Any]) {
        let now = Date()
        let agentState = ((live["agent_state"] as? String) ?? "idle").lowercased()
        let updated = (live["updated_at"] as? NSNumber)?.doubleValue ?? 0
        let age = now.timeIntervalSince1970 - updated
        let liveTokS = (live["tok_s"] as? NSNumber)?.doubleValue

        let isBusyNow = (agentState == "working" || agentState == "thinking" || agentState == "tool_use" || agentState == "reviewing") && age <= 15.0
        if isBusyNow {
            lastActiveAt = now
        }

        let withinBuffer = (lastActiveAt != nil) && (now.timeIntervalSince(lastActiveAt!) <= 8.0)
        let newActive = (isBusyNow || withinBuffer) && (liveTokS != nil || snapshot.currentTokS != nil)
        let newSpeed = liveTokS ?? snapshot.currentTokS

        if isActivelyGenerating != newActive {
            isActivelyGenerating = newActive
        }
        if liveSpeedTokS != newSpeed {
            liveSpeedTokS = newSpeed
        }
    }

    func refresh(force: Bool, onComplete: (() -> Void)? = nil) {
        if isRefreshing {
            pendingRefresh = true
            if force {
                pendingForceRefresh = true
            }
            if let onComplete {
                pendingCompletions.append(onComplete)
            }
            return
        }
        isRefreshing = true
        let capturedEpoch = self.selectionEpoch
        let targetSessionId = self.selectedSessionId
        let targetSessionTitle = self.selectedSessionTitle

        cacheQueue.async { [weak self] in
            guard let self else { return }
            if force {
                invalidateCachedJSONDict(at: self.livePath)
            }
            let live = readCachedJSONDict(at: self.livePath)
            let all = self.computeAllSnapshots(
                live: live,
                preferredSessionId: targetSessionId,
                preferredSessionTitle: targetSessionTitle
            )

            DispatchQueue.main.async {
                let epochMatches = (self.selectionEpoch == capturedEpoch)

                if let todaySnap = all[.today] {
                    self.snapshotsByScope[.today] = todaySnap
                }
                if let allTimeSnap = all[.allTime] {
                    self.snapshotsByScope[.allTime] = allTimeSnap
                }
                if epochMatches, let curSnap = all[.currentSession] {
                    self.snapshotsByScope[.currentSession] = curSnap
                }

                if self.scope != .currentSession || epochMatches {
                    if let nextSnap = self.snapshotsByScope[self.scope] {
                        self.snapshot = nextSnap
                    }
                }

                let nextTodayCost = all[.today]?.totalCostUSD ?? 0
                if self.todayCostUSD != nextTodayCost {
                    self.todayCostUSD = nextTodayCost
                }
                self.applyLiveState(live)

                let needsFollowUp = !epochMatches || self.pendingRefresh
                let nextForce = self.pendingForceRefresh
                if needsFollowUp {
                    self.pendingRefresh = false
                    self.pendingForceRefresh = false
                }
                self.isRefreshing = false

                if needsFollowUp {
                    self.refresh(force: nextForce)
                    onComplete?()
                } else {
                    let queued = self.pendingCompletions
                    self.pendingCompletions.removeAll()
                    onComplete?()
                    for cb in queued {
                        cb()
                    }
                }
            }
        }
    }

    func computeSnapshotSync(
        scope: MetricsScope,
        preferredSessionId: String? = nil,
        preferredSessionTitle: String? = nil
    ) -> TokenSnapshot {
        let sid = preferredSessionId ?? selectedSessionId
        let stitle = preferredSessionTitle ?? selectedSessionTitle
        return cacheQueue.sync {
            let live = readCachedJSONDict(at: livePath)
            let all = computeAllSnapshots(
                live: live,
                preferredSessionId: sid,
                preferredSessionTitle: stitle
            )
            return all[scope] ?? TokenSnapshot()
        }
    }

    func cachedStepCountForTesting(convId: String) -> Int? {
        cacheQueue.sync {
            let suffix = "/\(convId)/.system_generated/logs/transcript.jsonl"
            for (path, entry) in fileCache where path.hasSuffix(suffix) {
                return entry.steps.count
            }
            return nil
        }
    }

    private func discoverTranscriptFiles() -> [(convId: String, path: String)] {
        var seenConv: Set<String> = []
        var items: [(String, String)] = []
        let fm = FileManager.default

        for base in brainDirs {
            guard let entries = try? fm.contentsOfDirectory(atPath: base) else { continue }
            for entry in entries {
                if entry.hasPrefix(".") { continue }
                let logPath = "\(base)/\(entry)/.system_generated/logs/transcript.jsonl"
                if fm.fileExists(atPath: logPath) && !seenConv.contains(entry) {
                    seenConv.insert(entry)
                    items.append((entry, logPath))
                }
            }
        }
        return items
    }

    private func parseTranscriptEntry(
        convId: String,
        path: String,
        timeZoneId: String,
        startOfToday: Date
    ) -> TranscriptCacheEntry? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let sizeNum = attrs[.size] as? NSNumber,
              let modDate = attrs[.modificationDate] as? Date else {
            return nil
        }
        let fileSize = sizeNum.uint64Value
        let isHistoricalFile = modDate < startOfToday
        if var cached = fileCache[path], cached.size == fileSize, cached.modDate == modDate {
            if cached.rollup.timeZoneId == timeZoneId {
                // Evict raw steps once a file ages past today (only if no steps fall in today).
                let canEvict = isHistoricalFile && (cached.rollup.maxDate == nil || cached.rollup.maxDate! < startOfToday)
                if canEvict && (!cached.steps.isEmpty || !cached.lite.isEmpty || cached.parsedOffset != 0) {
                    cached.lite = []
                    cached.steps = []
                    cached.parsedOffset = 0
                    fileCache[path] = cached
                }
                return cached
            }
            // Timezone changed: rebuild rollup from steps if retained; otherwise fall through to re-parse.
            if !cached.steps.isEmpty || !cached.rollup.hasSteps {
                cached.rollup = TranscriptRollup.build(from: cached.steps, timeZoneId: timeZoneId)
                fileCache[path] = cached
                return cached
            }
        }

        let startOffset: UInt64
        var liteSteps: [LiteStep]
        if let cached = fileCache[path],
           cached.parsedOffset > 0,
           fileSize >= cached.parsedOffset,
           fileSize >= cached.size {
            startOffset = cached.parsedOffset
            liteSteps = cached.lite
        } else {
            startOffset = 0
            liteSteps = []
        }

        var newParsedOffset = startOffset
        if fileSize > startOffset {
            guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? fh.close() }
            let chunk: Data
            do {
                try fh.seek(toOffset: startOffset)
                chunk = (try fh.readToEnd()) ?? Data()
            } catch {
                return nil
            }

            if let lastNL = chunk.lastIndex(of: 0x0A) {
                let completeSlice = chunk[chunk.startIndex..<lastNL]
                newParsedOffset = startOffset + UInt64(lastNL - chunk.startIndex) + 1

                for lineSlice in completeSlice.split(separator: 0x0A, omittingEmptySubsequences: true) {
                    let src = extractTopLevelJSONString(from: lineSlice, keyBytes: sourceKeyBytes) ?? ""
                    if src == "MODEL" {
                        guard let obj = try? JSONSerialization.jsonObject(with: Data(lineSlice)) as? [String: Any] else {
                            continue
                        }
                        let objSrc = (obj["source"] as? String) ?? ""
                        let mod = (obj["model"] as? String) ?? ""
                        let status = (obj["status"] as? String) ?? ""
                        let dt = parseISO8601Date(obj["created_at"] as? String)
                        let inTok = (obj["input_tokens"] as? NSNumber)?.intValue ?? 0
                        let cacheRead = (obj["cache_read_tokens"] as? NSNumber)?.intValue
                            ?? (obj["cache_read_input_tokens"] as? NSNumber)?.intValue ?? 0
                        let cacheWrite = (obj["cache_creation_input_tokens"] as? NSNumber)?.intValue
                            ?? (obj["cache_write_tokens"] as? NSNumber)?.intValue ?? 0
                        let outTok = (obj["output_tokens"] as? NSNumber)?.intValue ?? 0
                        liteSteps.append(LiteStep(
                            source: objSrc,
                            model: mod,
                            status: status,
                            date: dt,
                            input: inTok,
                            cacheRead: cacheRead,
                            cacheWrite: cacheWrite,
                            output: outTok
                        ))
                    } else {
                        let createdRaw = extractTopLevelJSONString(from: lineSlice, keyBytes: createdAtKeyBytes)
                        let dt = parseISO8601Date(createdRaw)
                        liteSteps.append(LiteStep(
                            source: src,
                            model: "",
                            status: "",
                            date: dt,
                            input: 0,
                            cacheRead: 0,
                            cacheWrite: 0,
                            output: 0
                        ))
                    }
                }
            }
        }

        var parsed: [ParsedStep] = []
        parsed.reserveCapacity(liteSteps.count / 2 + 1)
        for i in 0..<liteSteps.count {
            let s = liteSteps[i]
            guard s.source == "MODEL", !s.model.isEmpty else { continue }
            guard let stepDate = s.date else { continue }

            var speed: Double? = nil
            if s.output >= 10 {
                if i + 1 < liteSteps.count {
                    let next = liteSteps[i + 1]
                    if next.source != "USER_EXPLICIT", let nextDate = next.date {
                        let dt = nextDate.timeIntervalSince(stepDate)
                        if dt >= 0.2 && dt <= 300.0 {
                            speed = Double(s.output) / dt
                        }
                    }
                } else if s.status == "DONE" {
                    let dt = modDate.timeIntervalSince(stepDate)
                    if dt >= 0.2 && dt <= 300.0 {
                        speed = Double(s.output) / dt
                    }
                }
            }

            parsed.append(ParsedStep(
                model: s.model,
                date: stepDate,
                inputTokens: s.input,
                cacheReadTokens: s.cacheRead,
                cacheWriteTokens: s.cacheWrite,
                outputTokens: s.output,
                speedTokS: speed
            ))
        }

        let rollup = TranscriptRollup.build(from: parsed, timeZoneId: timeZoneId)
        let shouldEvict = isHistoricalFile && (rollup.maxDate == nil || rollup.maxDate! < startOfToday)
        let entry = TranscriptCacheEntry(
            size: fileSize,
            modDate: modDate,
            parsedOffset: shouldEvict ? 0 : newParsedOffset,
            lite: shouldEvict ? [] : liteSteps,
            steps: shouldEvict ? [] : parsed,
            rollup: rollup
        )
        fileCache[path] = entry
        return entry
    }

    private func latestConversationIdFromDB() -> String {
        guard let handle = AgyDataService.openReadOnlySQLite(dbPath: dbPath) else { return "" }
        defer { AgyDataService.closeReadOnlySQLite(handle) }
        var cid = ""
        var stmt: OpaquePointer?
        let sql =
            "SELECT conversation_id FROM conversation_summaries " +
            "WHERE (nesting_depth = 0 OR nesting_depth IS NULL) " +
            "AND (killed = 0 OR killed = 'false' OR killed IS NULL) " +
            "AND conversation_id != '08331048-a4ec-4a25-b458-26d01ade8798' " +
            "ORDER BY last_modified_time DESC LIMIT 1;"
        if sqlite3_prepare_v2(handle.db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            if sqlite3_step(stmt) == SQLITE_ROW, let c0 = sqlite3_column_text(stmt, 0) {
                cid = String(cString: c0)
            }
            sqlite3_finalize(stmt)
        }
        return cid
    }

    private struct ScopeAccumulator {
        var snap: TokenSnapshot
        var breakdownMap: [String: ModelTokenSummary] = [:]
        var dayMap: [String: (tokens: Int, cost: Double)] = [:]
        var speedSum: Double = 0
        var speedCount: Int = 0
        var speedPeak: Double? = nil
        var lastTranscriptSpeedSample: (speed: Double, date: Date)? = nil
        var activeConvIds: Set<String> = []
        var lastModelInTarget: String? = nil

        mutating func mergeRollup(_ r: TranscriptRollup, cid: String, targetCid: String, trackDays: Bool) {
            guard r.hasSteps else { return }
            activeConvIds.insert(cid)
            if cid == targetCid, let lm = r.lastModel {
                lastModelInTarget = lm
            }
            snap.inputTokens += r.inputTokens
            snap.cacheReadTokens += r.cacheReadTokens
            snap.cacheWriteTokens += r.cacheWriteTokens
            snap.outputTokens += r.outputTokens
            snap.totalCostUSD += r.totalCostUSD
            snap.uncachedCostUSD += r.uncachedCostUSD

            for (key, item) in r.modelBreakdown {
                if var existing = breakdownMap[key] {
                    existing.inputTokens += item.inputTokens
                    existing.cacheReadTokens += item.cacheReadTokens
                    existing.cacheWriteTokens += item.cacheWriteTokens
                    existing.outputTokens += item.outputTokens
                    existing.costUSD += item.costUSD
                    existing.uncachedCostUSD += item.uncachedCostUSD
                    existing.steps += item.steps
                    breakdownMap[key] = existing
                } else {
                    breakdownMap[key] = item
                }
            }

            if trackDays {
                for (dk, val) in r.dayBuckets {
                    let prev = dayMap[dk] ?? (0, 0)
                    dayMap[dk] = (prev.tokens + val.tokens, prev.cost + val.cost)
                }
            }

            if r.speedCount > 0 {
                speedSum += r.speedSum
                speedCount += r.speedCount
                if let rPeak = r.speedPeak {
                    if let curPeak = speedPeak {
                        if rPeak > curPeak { speedPeak = rPeak }
                    } else {
                        speedPeak = rPeak
                    }
                }
            }
            if let sample = r.lastSpeedSample {
                if cid == targetCid || snap.scope != .currentSession {
                    if lastTranscriptSpeedSample == nil || sample.date >= lastTranscriptSpeedSample!.date {
                        lastTranscriptSpeedSample = sample
                    }
                }
            }
        }

        mutating func addStep(_ step: ParsedStep, cid: String, targetCid: String) {
            let pricing = pricingForModel(step.model)
            let key = pricing.displayName
            if cid == targetCid {
                lastModelInTarget = key
            }

            let (stepCost, stepUncached) = step.computeCosts(pricing: pricing)

            var summary = breakdownMap[key] ?? ModelTokenSummary(id: key, displayName: key)
            summary.inputTokens += step.inputTokens
            summary.cacheReadTokens += step.cacheReadTokens
            summary.cacheWriteTokens += step.cacheWriteTokens
            summary.outputTokens += step.outputTokens
            summary.steps += 1
            summary.costUSD += stepCost
            summary.uncachedCostUSD += stepUncached
            breakdownMap[key] = summary

            snap.inputTokens += step.inputTokens
            snap.cacheReadTokens += step.cacheReadTokens
            snap.cacheWriteTokens += step.cacheWriteTokens
            snap.outputTokens += step.outputTokens
            snap.totalCostUSD += stepCost
            snap.uncachedCostUSD += stepUncached

            if let spd = step.speedTokS {
                speedSum += spd
                speedCount += 1
                if let curPeak = speedPeak {
                    if spd > curPeak { speedPeak = spd }
                } else {
                    speedPeak = spd
                }
                if cid == targetCid || snap.scope != .currentSession {
                    if lastTranscriptSpeedSample == nil || step.date >= lastTranscriptSpeedSample!.date {
                        lastTranscriptSpeedSample = (spd, step.date)
                    }
                }
            }
        }

        mutating func finalize(
            live: [String: Any],
            liveCid: String,
            targetCid: String,
            now: Date,
            includeDailySeries: Bool
        ) -> TokenSnapshot {
            if (snap.activeModelName.isEmpty || snap.activeModelName == "—"), let lastModelInTarget {
                snap.activeModelName = lastModelInTarget
            }
            snap.conversationCount = activeConvIds.count
            snap.savedByCacheUSD = max(0, snap.uncachedCostUSD - snap.totalCostUSD)
            snap.modelBreakdown = breakdownMap.values.sorted { $0.costUSD > $1.costUSD }

            if includeDailySeries {
                let sortedKeys = dayMap.keys.sorted()
                let recentKeys = sortedKeys.count > 12 ? Array(sortedKeys.suffix(12)) : sortedKeys
                snap.dailySeries = recentKeys.map { k in
                    let val = dayMap[k] ?? (0, 0)
                    return DailyTokenPoint(
                        id: k,
                        dateLabel: String(k.dropFirst(5)),
                        totalTokens: val.tokens,
                        costUSD: val.cost
                    )
                }
            }

            let lastTranscriptSpeed = lastTranscriptSpeedSample?.speed
            let liveMatchesCurrent = (snap.scope == .currentSession && !targetCid.isEmpty && targetCid == liveCid)
            let liveFallbackForAggregate = (snap.scope != .currentSession && lastTranscriptSpeed == nil)
            if let liveTokS = (live["tok_s"] as? NSNumber)?.doubleValue,
               let updated = (live["updated_at"] as? NSNumber)?.doubleValue,
               now.timeIntervalSince1970 - updated <= 600,
               liveMatchesCurrent || liveFallbackForAggregate {
                snap.currentTokS = liveTokS
            } else {
                snap.currentTokS = lastTranscriptSpeed
            }

            if speedCount > 0 {
                snap.avgTokS = speedSum / Double(speedCount)
                snap.peakTokS = speedPeak
                if snap.currentTokS == nil {
                    snap.currentTokS = lastTranscriptSpeed
                }
            }
            snap.updatedAt = now
            return snap
        }
    }

    private func makeBaseSnapshot(
        scope: MetricsScope,
        live: [String: Any],
        liveCid: String,
        targetCid: String,
        preferredSessionId: String?,
        preferredSessionTitle: String?
    ) -> TokenSnapshot {
        var snap = TokenSnapshot()
        snap.scope = scope
        if scope == .currentSession {
            if !targetCid.isEmpty && targetCid == liveCid {
                let rawModel = (live["model_name"] as? String) ?? ""
                snap.activeModelName = rawModel.isEmpty ? "—" : rawModel
                snap.activePhase = (live["phase"] as? String) ?? ""
                snap.contextUsedPct = (live["used_pct"] as? NSNumber)?.doubleValue ?? 0
                snap.contextUsedFmt = (live["used_tok_fmt"] as? String) ?? ""
                snap.contextSizeFmt = (live["cw_size_fmt"] as? String) ?? ""
            } else if !targetCid.isEmpty,
                      let convLive = SessionActivityReader.conversationState(
                          conversationId: targetCid,
                          cacheDirectoryOverride: statuslineCacheDir
                      ) {
                let rawModel = convLive.modelName ?? convLive.modelId ?? ""
                snap.activeModelName = rawModel.isEmpty ? "—" : rawModel
                snap.activePhase = convLive.phase ?? ""
                snap.contextUsedPct = convLive.usedPct ?? 0
                snap.contextUsedFmt = convLive.usedTokFmt ?? ""
                snap.contextSizeFmt = convLive.cwSizeFmt ?? ""
            } else if let pref = preferredSessionId, pref.hasPrefix("pending-"),
                      let entry = PendingSessionMapReader.entry(
                          forPendingId: pref,
                          cacheDirectoryOverride: statuslineCacheDir
                      ) {
                let rawModel = entry.modelName ?? entry.modelId ?? ""
                snap.activeModelName = rawModel.isEmpty ? "—" : rawModel
            }
        } else if targetCid == liveCid || liveCid.isEmpty {
            let rawModel = (live["model_name"] as? String) ?? ""
            snap.activeModelName = rawModel.isEmpty ? "—" : rawModel
            snap.activePhase = (live["phase"] as? String) ?? ""
            snap.contextUsedPct = (live["used_pct"] as? NSNumber)?.doubleValue ?? 0
            snap.contextUsedFmt = (live["used_tok_fmt"] as? String) ?? ""
            snap.contextSizeFmt = (live["cw_size_fmt"] as? String) ?? ""
        }
        switch scope {
        case .currentSession:
            if let preferredSessionTitle, !preferredSessionTitle.isEmpty {
                snap.sessionTitle = preferredSessionTitle
            } else {
                let liveTitle = (live["conversation_title"] as? String) ?? ""
                snap.sessionTitle = liveTitle.isEmpty ? "当前会话" : liveTitle
            }
        case .today:
            snap.sessionTitle = "今日全部会话"
        case .allTime:
            snap.sessionTitle = "全部历史会话"
        }
        return snap
    }

    private func computeAllSnapshots(
        live: [String: Any],
        preferredSessionId: String?,
        preferredSessionTitle: String?
    ) -> [MetricsScope: TokenSnapshot] {
        let now = Date()
        let liveCid = (live["conversation_id"] as? String) ?? ""
        let timeZoneId = TimeZone.current.identifier

        let isExplicitPending = (preferredSessionId?.hasPrefix("pending-") == true)
        var targetCid = ""
        if let pref = preferredSessionId, !pref.isEmpty {
            if pref.hasPrefix("pending-") {
                targetCid = PendingSessionMapReader.entry(
                    forPendingId: pref,
                    cacheDirectoryOverride: statuslineCacheDir
                )?.conversationId ?? ""
            } else {
                targetCid = pref
            }
        } else if !liveCid.isEmpty {
            targetCid = liveCid
        } else {
            targetCid = latestConversationIdFromDB()
        }

        let allFiles = discoverTranscriptFiles()
        let activePathSet = Set(allFiles.map(\.path))
        if fileCache.count > activePathSet.count + 32 {
            for cachedPath in fileCache.keys where !activePathSet.contains(cachedPath) {
                fileCache.removeValue(forKey: cachedPath)
            }
        }

        let currentTargetCid = isExplicitPending
            ? targetCid
            : (targetCid.isEmpty ? (allFiles.first?.convId ?? "") : targetCid)
        let aggregateTargetCid = currentTargetCid.isEmpty ? (!liveCid.isEmpty ? liveCid : (allFiles.first?.convId ?? "")) : currentTargetCid
        let startOfToday = Calendar.current.startOfDay(for: now)

        var curAcc = ScopeAccumulator(snap: makeBaseSnapshot(
            scope: .currentSession,
            live: live,
            liveCid: liveCid,
            targetCid: currentTargetCid,
            preferredSessionId: preferredSessionId,
            preferredSessionTitle: preferredSessionTitle
        ))
        var todayAcc = ScopeAccumulator(snap: makeBaseSnapshot(
            scope: .today,
            live: live,
            liveCid: liveCid,
            targetCid: aggregateTargetCid,
            preferredSessionId: preferredSessionId,
            preferredSessionTitle: preferredSessionTitle
        ))
        var allAcc = ScopeAccumulator(snap: makeBaseSnapshot(
            scope: .allTime,
            live: live,
            liveCid: liveCid,
            targetCid: aggregateTargetCid,
            preferredSessionId: preferredSessionId,
            preferredSessionTitle: preferredSessionTitle
        ))

        for offset in stride(from: -11, through: 0, by: 1) {
            if let d = Calendar.current.date(byAdding: .day, value: offset, to: startOfToday) {
                allAcc.dayMap[formatLocalDayKey(d)] = (0, 0)
            }
        }

        for (cid, path) in allFiles {
            guard let entry = parseTranscriptEntry(
                convId: cid,
                path: path,
                timeZoneId: timeZoneId,
                startOfToday: startOfToday
            ) else {
                continue
            }
            let rollup = entry.rollup
            guard rollup.hasSteps else { continue }

            // 1. All-time: O(models + days) rollup merge
            allAcc.mergeRollup(rollup, cid: cid, targetCid: aggregateTargetCid, trackDays: true)

            // 2. Current session: O(models) rollup merge for target file only
            if !currentTargetCid.isEmpty && cid == currentTargetCid {
                curAcc.mergeRollup(rollup, cid: cid, targetCid: currentTargetCid, trackDays: false)
            }

            // 3. Today: O(1) skip for old files, O(models) merge for purely today files, step scan only for midnight-straddling files
            if let maxDate = rollup.maxDate, maxDate >= startOfToday {
                if let minDate = rollup.minDate, minDate >= startOfToday {
                    todayAcc.mergeRollup(rollup, cid: cid, targetCid: aggregateTargetCid, trackDays: false)
                } else {
                    var matchedToday = false
                    for step in entry.steps where step.date >= startOfToday {
                        matchedToday = true
                        todayAcc.addStep(step, cid: cid, targetCid: aggregateTargetCid)
                    }
                    if matchedToday {
                        todayAcc.activeConvIds.insert(cid)
                    }
                }
            }
        }

        return [
            .currentSession: curAcc.finalize(live: live, liveCid: liveCid, targetCid: currentTargetCid, now: now, includeDailySeries: false),
            .today: todayAcc.finalize(live: live, liveCid: liveCid, targetCid: aggregateTargetCid, now: now, includeDailySeries: false),
            .allTime: allAcc.finalize(live: live, liveCid: liveCid, targetCid: aggregateTargetCid, now: now, includeDailySeries: true),
        ]
    }
}
