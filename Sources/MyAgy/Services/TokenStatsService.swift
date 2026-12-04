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
}

struct CachedTranscript {
    let size: UInt64
    let modDate: Date
    let convId: String
    let steps: [ParsedStep]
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
    let f = NumberFormatter()
    f.numberStyle = .decimal
    return f.string(from: NSNumber(value: n)) ?? "\(n)"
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

private func readJSONDict(at path: String) -> [String: Any] {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return [:]
    }
    return obj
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

private func isUnescapedByte(_ bytes: [UInt8], at index: Int) -> Bool {
    var slashCount = 0
    var j = index - 1
    while j >= 0 && bytes[j] == 0x5C {
        slashCount += 1
        j -= 1
    }
    return (slashCount % 2) == 0
}

private func extractJSONString(_ line: String, key: String) -> String? {
    let bytes = Array(line.utf8)
    let keyBytes = Array(key.utf8)
    let n = bytes.count
    let kLen = keyBytes.count
    guard kLen > 0, n >= kLen + 5 else { return nil }

    var i = 0
    while i + kLen + 1 < n {
        if bytes[i] == 0x22, isUnescapedByte(bytes, at: i) {
            let afterKey = i + 1 + kLen
            if afterKey < n && bytes[afterKey] == 0x22 {
                var matched = true
                for k in 0..<kLen {
                    if bytes[i + 1 + k] != keyBytes[k] {
                        matched = false
                        break
                    }
                }
                if matched {
                    var p = afterKey + 1
                    while p < n && (bytes[p] == 0x20 || bytes[p] == 0x09 || bytes[p] == 0x0D || bytes[p] == 0x0A) {
                        p += 1
                    }
                    if p < n && bytes[p] == 0x3A { // ':'
                        p += 1
                        while p < n && (bytes[p] == 0x20 || bytes[p] == 0x09 || bytes[p] == 0x0D || bytes[p] == 0x0A) {
                            p += 1
                        }
                        if p < n && bytes[p] == 0x22 { // '"'
                            let valStart = p + 1
                            var q = valStart
                            while q < n {
                                if bytes[q] == 0x5C { // '\'
                                    q += 2
                                    continue
                                }
                                if bytes[q] == 0x22 {
                                    return String(decoding: bytes[valStart..<q], as: UTF8.self)
                                }
                                q += 1
                            }
                            return nil
                        }
                    }
                }
            }
        }
        i += 1
    }
    return nil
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
    let parsedOffset: UInt64
    var lite: [LiteStep]
    var steps: [ParsedStep]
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
                snapshotsByScope[.currentSession] = nil
            }
        }
    }
    var selectedSessionTitle: String? = nil

    private(set) var snapshotsByScope: [MetricsScope: TokenSnapshot] = [:]

    private let cacheQueue = DispatchQueue(label: "com.myagy.tokenmetrics", qos: .utility)
    private var fileCache: [String: TranscriptCacheEntry] = [:]
    private let livePath: String
    private let dbPath: String
    private let brainDirs: [String]
    private var isRefreshing = false
    private var pendingRefresh = false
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

    func updateLiveSpeedOnly() {
        let live = readJSONDict(at: livePath)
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
            if let onComplete {
                pendingCompletions.append(onComplete)
            }
            return
        }
        isRefreshing = true
        let targetSessionId = self.selectedSessionId
        let targetSessionTitle = self.selectedSessionTitle

        cacheQueue.async { [weak self] in
            guard let self else { return }
            var all: [MetricsScope: TokenSnapshot] = [:]
            for sc in MetricsScope.allCases {
                all[sc] = self.computeSnapshot(
                    scope: sc,
                    preferredSessionId: targetSessionId,
                    preferredSessionTitle: targetSessionTitle
                )
            }

            DispatchQueue.main.async {
                self.snapshotsByScope = all
                self.snapshot = all[self.scope] ?? self.snapshot
                self.todayCostUSD = all[.today]?.totalCostUSD ?? 0
                self.updateLiveSpeedOnly()
                self.isRefreshing = false

                onComplete?()
                let queued = self.pendingCompletions
                self.pendingCompletions.removeAll()
                for cb in queued {
                    cb()
                }
                if self.pendingRefresh {
                    self.pendingRefresh = false
                    self.refresh(force: true)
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
            computeSnapshot(
                scope: scope,
                preferredSessionId: sid,
                preferredSessionTitle: stitle
            )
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

    private func parseTranscriptFile(convId: String, path: String) -> CachedTranscript? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let sizeNum = attrs[.size] as? NSNumber,
              let modDate = attrs[.modificationDate] as? Date else {
            return nil
        }
        let fileSize = sizeNum.uint64Value
        if let cached = fileCache[path], cached.size == fileSize, cached.modDate == modDate {
            return CachedTranscript(size: cached.size, modDate: cached.modDate, convId: convId, steps: cached.steps)
        }

        let startOffset: UInt64
        var liteSteps: [LiteStep]
        if let cached = fileCache[path], fileSize >= cached.parsedOffset, fileSize >= cached.size {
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
                    let lineStr = String(decoding: lineSlice, as: UTF8.self)
                    let src = extractJSONString(lineStr, key: "source") ?? ""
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
                        let createdRaw = extractJSONString(lineStr, key: "created_at")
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

        fileCache[path] = TranscriptCacheEntry(
            size: fileSize,
            modDate: modDate,
            parsedOffset: newParsedOffset,
            lite: liteSteps,
            steps: parsed
        )
        return CachedTranscript(size: fileSize, modDate: modDate, convId: convId, steps: parsed)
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

    private func computeSnapshot(
        scope: MetricsScope,
        preferredSessionId: String?,
        preferredSessionTitle: String?
    ) -> TokenSnapshot {
        let live = readJSONDict(at: livePath)
        let liveCid = (live["conversation_id"] as? String) ?? ""

        var targetCid = ""
        if let pref = preferredSessionId, !pref.isEmpty, !pref.hasPrefix("pending-") {
            targetCid = pref
        } else if !liveCid.isEmpty {
            targetCid = liveCid
        } else {
            targetCid = latestConversationIdFromDB()
        }

        let allFiles = discoverTranscriptFiles()
        let startOfToday = Calendar.current.startOfDay(for: Date())

        var snap = TokenSnapshot()
        snap.scope = scope
        if targetCid == liveCid || liveCid.isEmpty {
            snap.activeModelName = (live["model_name"] as? String) ?? "—"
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

        var breakdownMap: [String: ModelTokenSummary] = [:]
        var dayMap: [String: (tokens: Int, cost: Double)] = [:]
        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.timeZone = TimeZone.current
        dayFmt.dateFormat = "yyyy-MM-dd"
        if scope == .allTime {
            for offset in stride(from: -11, through: 0, by: 1) {
                if let d = Calendar.current.date(byAdding: .day, value: offset, to: startOfToday) {
                    dayMap[dayFmt.string(from: d)] = (0, 0)
                }
            }
        }

        var speedSamples: [Double] = []
        var lastTranscriptSpeed: Double? = nil
        var activeConvIds: Set<String> = []
        var lastModelInTarget: String? = nil

        let filesToScan: [(String, String)]
        if scope == .currentSession {
            if !targetCid.isEmpty {
                filesToScan = allFiles.filter { $0.convId == targetCid }
            } else if let first = allFiles.first {
                filesToScan = [first]
            } else {
                filesToScan = []
            }
        } else {
            filesToScan = allFiles
        }

        for (cid, path) in filesToScan {
            guard let parsed = parseTranscriptFile(convId: cid, path: path) else { continue }
            var matchedInFile = false
            for step in parsed.steps {
                if scope == .today && step.date < startOfToday {
                    continue
                }
                matchedInFile = true
                let pricing = pricingForModel(step.model)
                let key = pricing.displayName
                if cid == targetCid {
                    lastModelInTarget = pricing.displayName
                }

                var summary = breakdownMap[key] ?? ModelTokenSummary(id: key, displayName: key)
                summary.inputTokens += step.inputTokens
                summary.cacheReadTokens += step.cacheReadTokens
                summary.cacheWriteTokens += step.cacheWriteTokens
                summary.outputTokens += step.outputTokens
                summary.steps += 1

                let stepCost = (
                    Double(step.inputTokens) * pricing.inputPerM +
                    Double(step.cacheReadTokens) * pricing.cacheReadPerM +
                    Double(step.cacheWriteTokens) * pricing.cacheWritePerM +
                    Double(step.outputTokens) * pricing.outputPerM
                ) / 1_000_000.0
                let stepUncached = (
                    Double(step.inputTokens + step.cacheReadTokens + step.cacheWriteTokens) * pricing.inputPerM +
                    Double(step.outputTokens) * pricing.outputPerM
                ) / 1_000_000.0

                summary.costUSD += stepCost
                summary.uncachedCostUSD += stepUncached
                breakdownMap[key] = summary

                snap.inputTokens += step.inputTokens
                snap.cacheReadTokens += step.cacheReadTokens
                snap.cacheWriteTokens += step.cacheWriteTokens
                snap.outputTokens += step.outputTokens
                snap.totalCostUSD += stepCost
                snap.uncachedCostUSD += stepUncached

                if scope == .allTime {
                    let dk = dayFmt.string(from: step.date)
                    let stepTok = step.inputTokens + step.cacheReadTokens + step.cacheWriteTokens + step.outputTokens
                    let prev = dayMap[dk] ?? (0, 0)
                    dayMap[dk] = (prev.tokens + stepTok, prev.cost + stepCost)
                }

                if let spd = step.speedTokS {
                    speedSamples.append(spd)
                    if cid == targetCid || scope != .currentSession {
                        lastTranscriptSpeed = spd
                    }
                }
            }
            if matchedInFile {
                activeConvIds.insert(cid)
            }
        }

        if snap.activeModelName == "—", let lastModelInTarget {
            snap.activeModelName = lastModelInTarget
        }

        snap.conversationCount = activeConvIds.count
        snap.savedByCacheUSD = max(0, snap.uncachedCostUSD - snap.totalCostUSD)
        snap.modelBreakdown = breakdownMap.values.sorted { $0.costUSD > $1.costUSD }
        if scope == .allTime {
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

        if let liveTokS = (live["tok_s"] as? NSNumber)?.doubleValue,
           let updated = (live["updated_at"] as? NSNumber)?.doubleValue,
           Date().timeIntervalSince1970 - updated <= 600,
           (scope == .currentSession && targetCid == liveCid) || lastTranscriptSpeed == nil {
            snap.currentTokS = liveTokS
        } else {
            snap.currentTokS = lastTranscriptSpeed
        }

        if !speedSamples.isEmpty {
            let sum = speedSamples.reduce(0, +)
            snap.avgTokS = sum / Double(speedSamples.count)
            snap.peakTokS = speedSamples.max()
            if snap.currentTokS == nil {
                snap.currentTokS = speedSamples.last
            }
        }
        snap.updatedAt = Date()
        return snap
    }
}
