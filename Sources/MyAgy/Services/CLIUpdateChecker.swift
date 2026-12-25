import Foundation

/// Lightweight, zero-cache asynchronous checker for Antigravity CLI (`agy`) updates.
/// Uses an ephemeral URLSession with `urlCache = nil` to avoid resident memory overhead.
enum CLIUpdateChecker {
    private static let manifestBaseURL = "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests"
    private static let fallbackReleasesURL = "https://antigravity.google/api/releases.json"
    static let changelogURLString = "https://antigravity.google/docs/changelog/?tab=cli"

    private static let lock = NSLock()
    private static var isChecking = false
    private static var lastCheckedUptime: TimeInterval = 0
    private static var cachedRemoteVersion: String?
    private static let checkCooldownSeconds: TimeInterval = 1800 // 30 min

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    static var platformManifestFilename: String {
        #if arch(arm64)
        return "darwin_arm64.json"
        #else
        return "darwin_amd64.json"
        #endif
    }

    static var primaryManifestURL: URL? {
        URL(string: "\(manifestBaseURL)/\(platformManifestFilename)")
    }

    static var fallbackCatalogURL: URL? {
        URL(string: fallbackReleasesURL)
    }

    /// Parses the official CLI auto-updater manifest JSON: `{"version": "1.6.4", ...}`.
    static func parseManifestVersion(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["version"] as? String else {
            return nil
        }
        return AccountService.normalizedCLIVersionNumber(raw)
    }

    /// Parses the fallback releases catalog JSON: `{"latest": {"cli": {"version": "1.5.30"}}}`.
    static func parseReleasesCatalogVersion(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let latest = obj["latest"] as? [String: Any],
              let cli = latest["cli"] as? [String: Any],
              let raw = cli["version"] as? String else {
            return nil
        }
        return AccountService.normalizedCLIVersionNumber(raw)
    }

    /// Returns `true` strictly when `candidate` represents a newer semantic version than `current`.
    static func isVersion(_ candidate: String?, newerThan current: String?) -> Bool {
        guard let candNorm = AccountService.normalizedCLIVersionNumber(candidate),
              let curNorm = AccountService.normalizedCLIVersionNumber(current),
              let candParsed = ParsedSemver(candNorm),
              let curParsed = ParsedSemver(curNorm) else {
            return false
        }
        return candParsed > curParsed
    }

    /// Asynchronously fetches the latest published CLI version without blocking the caller.
    /// Delivers the normalized version string (or `nil` on failure) on the main queue.
    static func checkLatestVersion(force: Bool = false, completion: @escaping (String?) -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if isChecking {
            lock.unlock()
            return
        }
        if !force,
           lastCheckedUptime > 0,
           (now - lastCheckedUptime) < checkCooldownSeconds,
           let cached = cachedRemoteVersion {
            lock.unlock()
            DispatchQueue.main.async {
                completion(cached)
            }
            return
        }
        isChecking = true
        lock.unlock()

        func finish(with version: String?) {
            lock.lock()
            isChecking = false
            if let version {
                cachedRemoteVersion = version
                lastCheckedUptime = ProcessInfo.processInfo.systemUptime
            }
            lock.unlock()
            DispatchQueue.main.async {
                completion(version)
            }
        }

        guard let primaryURL = primaryManifestURL else {
            fetchFallback(completion: finish)
            return
        }

        var req = URLRequest(url: primaryURL)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("MyAgy/1.0", forHTTPHeaderField: "User-Agent")

        session.dataTask(with: req) { data, response, error in
            if error == nil,
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let data,
               let version = parseManifestVersion(data) {
                finish(with: version)
                return
            }
            fetchFallback(completion: finish)
        }.resume()
    }

    private static func fetchFallback(completion: @escaping (String?) -> Void) {
        guard let url = fallbackCatalogURL else {
            completion(nil)
            return
        }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("MyAgy/1.0", forHTTPHeaderField: "User-Agent")

        session.dataTask(with: req) { data, response, error in
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data,
                  let version = parseReleasesCatalogVersion(data) else {
                completion(nil)
                return
            }
            completion(version)
        }.resume()
    }

    private struct ParsedSemver: Comparable {
        let numbers: [Int]
        let prerelease: [String]

        init?(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let parts = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let mainParts = parts[0].split(separator: ".")
            guard !mainParts.isEmpty else { return nil }
            var nums: [Int] = []
            nums.reserveCapacity(mainParts.count)
            for part in mainParts {
                guard let n = Int(part), n >= 0 else { return nil }
                nums.append(n)
            }
            self.numbers = nums
            if parts.count > 1 && !parts[1].isEmpty {
                self.prerelease = parts[1].split(separator: ".").map(String.init)
            } else {
                self.prerelease = []
            }
        }

        static func < (lhs: ParsedSemver, rhs: ParsedSemver) -> Bool {
            let maxCount = max(lhs.numbers.count, rhs.numbers.count)
            for idx in 0..<maxCount {
                let l = idx < lhs.numbers.count ? lhs.numbers[idx] : 0
                let r = idx < rhs.numbers.count ? rhs.numbers[idx] : 0
                if l != r { return l < r }
            }
            if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty {
                return false
            }
            // A prerelease version has lower precedence than a normal version (1.7.0-beta.1 < 1.7.0)
            if lhs.prerelease.isEmpty { return false }
            if rhs.prerelease.isEmpty { return true }

            let preCount = max(lhs.prerelease.count, rhs.prerelease.count)
            for idx in 0..<preCount {
                if idx >= lhs.prerelease.count { return true }
                if idx >= rhs.prerelease.count { return false }
                let l = lhs.prerelease[idx]
                let r = rhs.prerelease[idx]
                if l == r { continue }
                if let ln = Int(l), let rn = Int(r) {
                    return ln < rn
                }
                return l.localizedStandardCompare(r) == .orderedAscending
            }
            return false
        }
    }
}
