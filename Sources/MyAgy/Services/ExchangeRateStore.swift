import Foundation

enum CurrencyCode: String, CaseIterable, Codable, Identifiable {
    case cny = "CNY"
    case usd = "USD"
    case jpy = "JPY"
    case aud = "AUD"
    case eur = "EUR"
    case hkd = "HKD"
    case tryLira = "TRY"
    case ars = "ARS"

    var id: String { rawValue }

    var chineseName: String {
        switch self {
        case .cny: return "人民币"
        case .usd: return "美元"
        case .jpy: return "日元"
        case .aud: return "澳元"
        case .eur: return "欧元"
        case .hkd: return "港币"
        case .tryLira: return "土耳其里拉"
        case .ars: return "阿根廷比索"
        }
    }

    var symbol: String {
        switch self {
        case .cny: return "¥"
        case .usd: return "$"
        case .jpy: return "¥"
        case .aud: return "A$"
        case .eur: return "€"
        case .hkd: return "HK$"
        case .tryLira: return "₺"
        case .ars: return "ARS$"
        }
    }

    var pickerLabel: String {
        "\(rawValue) \(chineseName)"
    }

    static var foreignCurrencies: [CurrencyCode] {
        allCases.filter { $0 != .cny }
    }
}

struct ExchangeRateCache: Codable, Equatable {
    let base: String
    let rates: [String: Double]
    let updatedAt: Date
    let providerName: String

    func rate(for code: CurrencyCode) -> Double? {
        if code == .cny { return 1.0 }
        guard let value = rates[code.rawValue], value.isFinite, value > 0 else {
            return nil
        }
        return value
    }
}

enum ExchangeRateService {
    static let primaryURL = URL(string: "https://open.er-api.com/v6/latest/CNY")!
    static let fallbackURL = URL(string: "https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@latest/v1/currencies/cny.min.json")!

    /// Dedicated ephemeral session with URLCache explicitly disabled to eliminate resident memory cache.
    static func makeEphemeralSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        cfg.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: cfg)
    }

    static func parsePrimaryJSON(_ data: Data, now: Date = Date()) -> ExchangeRateCache? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let result = obj["result"] as? String, result.lowercased() != "success" {
            return nil
        }
        guard let rawRates = obj["rates"] as? [String: Any] else {
            return nil
        }
        return extractFixedCurrencies(from: rawRates, lowercaseKeys: false, providerName: "ExchangeRate-API", now: now)
    }

    static func parseFallbackJSON(_ data: Data, now: Date = Date()) -> ExchangeRateCache? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawRates = obj["cny"] as? [String: Any] else {
            return nil
        }
        return extractFixedCurrencies(from: rawRates, lowercaseKeys: true, providerName: "Currency API", now: now)
    }

    static func convert(
        amount: Double,
        from: CurrencyCode,
        to: CurrencyCode,
        rates: [String: Double]
    ) -> Double? {
        guard amount.isFinite else { return nil }
        if from == to { return amount }
        let fromRate = (from == .cny) ? 1.0 : (rates[from.rawValue] ?? 0)
        let toRate = (to == .cny) ? 1.0 : (rates[to.rawValue] ?? 0)
        guard fromRate > 0, toRate > 0 else { return nil }
        return (amount / fromRate) * toRate
    }

    private static func extractFixedCurrencies(
        from dict: [String: Any],
        lowercaseKeys: Bool,
        providerName: String,
        now: Date
    ) -> ExchangeRateCache? {
        var filtered: [String: Double] = [CurrencyCode.cny.rawValue: 1.0]
        for code in CurrencyCode.foreignCurrencies {
            let key = lowercaseKeys ? code.rawValue.lowercased() : code.rawValue
            guard let num = dict[key] as? NSNumber else {
                return nil
            }
            let val = num.doubleValue
            guard val.isFinite, val > 0 else {
                return nil
            }
            filtered[code.rawValue] = val
        }
        return ExchangeRateCache(
            base: CurrencyCode.cny.rawValue,
            rates: filtered,
            updatedAt: now,
            providerName: providerName
        )
    }
}

final class ExchangeRateStore: ObservableObject {
    @Published private(set) var cache: ExchangeRateCache? = nil
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var errorMessage: String? = nil

    @Published var sourceCurrency: CurrencyCode = .cny
    @Published var targetCurrency: CurrencyCode = .usd
    @Published var sourceAmountText: String = "100"
    @Published var targetAmountText: String = ""

    let cacheFileURL: URL

    private let persistenceQueue = DispatchQueue(label: "com.myagy.fx-persistence", qos: .utility)
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var hasLoadedCache = false
    private var lastEditedSide: EditedSide = .source
    private var activeTask: URLSessionDataTask?
    private var lazySession: URLSession?
    private var fetchGeneration: UInt64 = 0
    private let fetchOverride: ((@escaping (Result<ExchangeRateCache, Error>) -> Void) -> Void)?

    private enum EditedSide {
        case source
        case target
    }

    private static let amountFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = false
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 4
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let rateFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = false
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 4
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let updatedAtFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    init(
        storageDirectoryURL: URL,
        fetchOverride: ((@escaping (Result<ExchangeRateCache, Error>) -> Void) -> Void)? = nil
    ) {
        self.cacheFileURL = storageDirectoryURL.appendingPathComponent("fx_cache.json", isDirectory: false)
        self.fetchOverride = fetchOverride

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    deinit {
        cancelInFlight()
    }

    func ensureCacheLoaded() {
        guard !hasLoadedCache else { return }
        hasLoadedCache = true
        guard let data = try? Data(contentsOf: cacheFileURL),
              let decoded = try? decoder.decode(ExchangeRateCache.self, from: data) else {
            return
        }
        cache = decoded
        recalculateFromLastEditedSide()
    }

    /// Strict policy: if local `fx_cache.json` exists, load in 0ms and NEVER auto-fetch;
    /// only auto-fetch on open when there is no local cache at all.
    @discardableResult
    func onPanelOpened() -> Bool {
        ensureCacheLoaded()
        if cache != nil {
            recalculateFromLastEditedSide()
            return false
        }
        refreshRates()
        return true
    }

    func refreshRates() {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        let gen = fetchGeneration

        if let fetchOverride {
            fetchOverride { [weak self] result in
                DispatchQueue.main.async {
                    self?.handleFetchResult(result, generation: gen)
                }
            }
            return
        }

        let session = obtainSession()
        let task = session.dataTask(with: ExchangeRateService.primaryURL) { [weak self] data, response, error in
            if let urlErr = error as? URLError, urlErr.code == .cancelled {
                return
            }
            if let data,
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let parsed = ExchangeRateService.parsePrimaryJSON(data) {
                DispatchQueue.main.async {
                    self?.handleFetchResult(.success(parsed), generation: gen)
                }
                return
            }

            // Primary failed -> fall back to secondary provider only if still on the same generation.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.fetchGeneration == gen else { return }
                let fallbackSession = self.obtainSession()
                let fallbackTask = fallbackSession.dataTask(with: ExchangeRateService.fallbackURL) { [weak self] fbData, fbResponse, fbError in
                    if let urlErr = fbError as? URLError, urlErr.code == .cancelled {
                        return
                    }
                    if let fbData,
                       let http = fbResponse as? HTTPURLResponse,
                       (200...299).contains(http.statusCode),
                       let parsed = ExchangeRateService.parseFallbackJSON(fbData) {
                        DispatchQueue.main.async {
                            self?.handleFetchResult(.success(parsed), generation: gen)
                        }
                        return
                    }
                    let err = fbError ?? error ?? NSError(
                        domain: "ExchangeRateService",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "汇率拉取失败，请检查网络连接后重试"]
                    )
                    DispatchQueue.main.async {
                        self?.handleFetchResult(.failure(err), generation: gen)
                    }
                }
                self.activeTask = fallbackTask
                fallbackTask.resume()
            }
        }
        activeTask = task
        task.resume()
    }

    func updateSourceAmount(_ text: String) {
        let sanitized = sanitizeNumericInput(text)
        sourceAmountText = sanitized
        lastEditedSide = .source
        recalculateTargetFromSource()
    }

    func updateTargetAmount(_ text: String) {
        let sanitized = sanitizeNumericInput(text)
        targetAmountText = sanitized
        lastEditedSide = .target
        recalculateSourceFromTarget()
    }

    func selectSourceCurrency(_ code: CurrencyCode) {
        guard sourceCurrency != code else { return }
        sourceCurrency = code
        recalculateFromLastEditedSide()
    }

    func selectTargetCurrency(_ code: CurrencyCode) {
        guard targetCurrency != code else { return }
        targetCurrency = code
        recalculateFromLastEditedSide()
    }

    func swapCurrencies() {
        let oldSource = sourceCurrency
        sourceCurrency = targetCurrency
        targetCurrency = oldSource
        recalculateFromLastEditedSide()
    }

    func selectForeignCurrencyAsTarget(_ code: CurrencyCode) {
        if sourceCurrency == code {
            sourceCurrency = .cny
        }
        targetCurrency = code
        lastEditedSide = .source
        if parseNumber(sourceAmountText) == nil {
            sourceAmountText = "100"
        }
        recalculateTargetFromSource()
    }

    func referenceRateSummary() -> String? {
        guard let rates = cache?.rates else { return nil }
        guard let forward = ExchangeRateService.convert(amount: 1, from: sourceCurrency, to: targetCurrency, rates: rates),
              let reverse = ExchangeRateService.convert(amount: 1, from: targetCurrency, to: sourceCurrency, rates: rates) else {
            return nil
        }
        let fwdStr = Self.formatRate(forward)
        let revStr = Self.formatRate(reverse)
        return "1 \(sourceCurrency.rawValue) = \(fwdStr) \(targetCurrency.rawValue) · 1 \(targetCurrency.rawValue) = \(revStr) \(sourceCurrency.rawValue)"
    }

    func formattedUpdatedAt() -> String {
        guard let date = cache?.updatedAt else { return "尚未更新" }
        return Self.updatedAtFormatter.string(from: date)
    }

    static func formatAmount(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        if abs(value) >= 1000 {
            amountFormatter.maximumFractionDigits = 2
        } else if abs(value) >= 1 {
            amountFormatter.maximumFractionDigits = 4
        } else {
            amountFormatter.maximumFractionDigits = 5
        }
        return amountFormatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    static func formatRate(_ value: Double) -> String {
        guard value.isFinite else { return "--" }
        if abs(value) >= 100 {
            rateFormatter.minimumFractionDigits = 2
            rateFormatter.maximumFractionDigits = 2
        } else if abs(value) >= 1 {
            rateFormatter.minimumFractionDigits = 2
            rateFormatter.maximumFractionDigits = 4
        } else {
            rateFormatter.minimumFractionDigits = 4
            rateFormatter.maximumFractionDigits = 5
        }
        return rateFormatter.string(from: NSNumber(value: value)) ?? String(format: "%.4f", value)
    }

    func cancelInFlight() {
        fetchGeneration &+= 1
        isLoading = false
        activeTask?.cancel()
        activeTask = nil
        lazySession?.invalidateAndCancel()
        lazySession = nil
    }

    func flushPendingWrites() {
        persistenceQueue.sync {}
    }

    // MARK: - Private

    private func obtainSession() -> URLSession {
        if let existing = lazySession {
            return existing
        }
        let created = ExchangeRateService.makeEphemeralSession()
        lazySession = created
        return created
    }

    private func handleFetchResult(_ result: Result<ExchangeRateCache, Error>, generation: UInt64) {
        guard generation == fetchGeneration else { return }
        activeTask = nil
        isLoading = false
        lazySession?.finishTasksAndInvalidate()
        lazySession = nil
        switch result {
        case .success(let newCache):
            cache = newCache
            errorMessage = nil
            recalculateFromLastEditedSide()
            persistCacheAsync(newCache)
        case .failure(let error):
            // Keep existing cache intact on error
            errorMessage = error.localizedDescription.isEmpty ? "汇率更新失败" : error.localizedDescription
        }
    }

    private func persistCacheAsync(_ snapshot: ExchangeRateCache) {
        let url = cacheFileURL
        let enc = encoder
        persistenceQueue.async {
            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let data = try enc.encode(snapshot)
                try data.write(to: url, options: .atomic)
            } catch {
                // Non-fatal
            }
        }
    }

    func saveCacheSyncForTesting(_ snapshot: ExchangeRateCache) throws {
        try FileManager.default.createDirectory(
            at: cacheFileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try encoder.encode(snapshot)
        try data.write(to: cacheFileURL, options: .atomic)
    }

    private func recalculateFromLastEditedSide() {
        switch lastEditedSide {
        case .source:
            recalculateTargetFromSource()
        case .target:
            recalculateSourceFromTarget()
        }
    }

    private func recalculateTargetFromSource() {
        guard let val = parseNumber(sourceAmountText) else {
            targetAmountText = ""
            return
        }
        guard let rates = cache?.rates,
              let converted = ExchangeRateService.convert(amount: val, from: sourceCurrency, to: targetCurrency, rates: rates) else {
            return
        }
        targetAmountText = Self.formatAmount(converted)
    }

    private func recalculateSourceFromTarget() {
        guard let val = parseNumber(targetAmountText) else {
            sourceAmountText = ""
            return
        }
        guard let rates = cache?.rates,
              let converted = ExchangeRateService.convert(amount: val, from: targetCurrency, to: sourceCurrency, rates: rates) else {
            return
        }
        sourceAmountText = Self.formatAmount(converted)
    }

    private func parseNumber(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "")
        guard !cleaned.isEmpty, let v = Double(cleaned), v.isFinite else { return nil }
        return v
    }

    private func sanitizeNumericInput(_ text: String) -> String {
        var result = ""
        var seenDot = false
        for ch in text {
            if ch >= "0" && ch <= "9" {
                result.append(ch)
            } else if ch == "." && !seenDot {
                seenDot = true
                result.append(ch)
            }
        }
        return result
    }
}
