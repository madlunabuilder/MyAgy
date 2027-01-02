import CoreGraphics
import Foundation

struct SavedWindowFrame: Codable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var isValid: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite && width >= 400 && height >= 300
    }
}

enum TerminalWidthMode: String, Codable, CaseIterable, Equatable, Identifiable {
    case full
    case wide
    case medium
    case compact
    case custom

    static let customWidthRange: ClosedRange<Int> = 640...1440
    static let defaultCustomWidth: Int = 960

    var id: String { rawValue }

    var title: String {
        switch self {
        case .full: return "铺满"
        case .wide: return "宽"
        case .medium: return "适中"
        case .compact: return "紧凑"
        case .custom: return "自定义"
        }
    }

    var subtitle: String {
        switch self {
        case .full: return "自适应窗口"
        case .wide: return "1160 pt"
        case .medium: return "960 pt"
        case .compact: return "760 pt"
        case .custom: return "自由调节"
        }
    }

    var presetWidth: Int? {
        switch self {
        case .full: return nil
        case .wide: return 1160
        case .medium: return 960
        case .compact: return 760
        case .custom: return nil
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = TerminalWidthMode(rawValue: raw) ?? .full
    }

    static func clampedCustomWidth(_ width: Int) -> Int {
        max(customWidthRange.lowerBound, min(customWidthRange.upperBound, width))
    }

    static func resolvedMaxWidth(mode: TerminalWidthMode, customWidth: Int, presetMode: String) -> CGFloat? {
        guard presetMode != "default" else { return nil }
        switch mode {
        case .full:
            return nil
        case .wide:
            return 1160
        case .medium:
            return 960
        case .compact:
            return 760
        case .custom:
            return CGFloat(clampedCustomWidth(customWidth))
        }
    }
}

struct StatusBarDisplayConfig: Equatable {
    var showCPU: Bool = true
    var showMemory: Bool = true
    var showTemperature: Bool = true
    var showCLIVersion: Bool = true

    var needsSystemMetricsSampling: Bool {
        showCPU || showMemory || showTemperature
    }
}

struct UserPreferences: Codable {
    var theme: ThemeID = .claudeCode
    var presetMode: String = "custom"
    var terminalFontSize: Int = 13
    var uiFontFamily: String = ""
    var uiFontSize: Int = 13
    var terminalFontFamily: String = ""
    var terminalWidthMode: TerminalWidthMode = .full
    var terminalCustomWidth: Int = TerminalWidthMode.defaultCustomWidth
    var showStatusBarCPU: Bool = true
    var showStatusBarMemory: Bool = true
    var showStatusBarTemperature: Bool = true
    var showStatusBarCLIVersion: Bool = true
    var customTitles: [String: String] = [:]
    var pinnedIds: Set<String> = []
    var pinnedWorkspacePaths: Set<String> = []
    var deletedIds: Set<String> = []
    var archivedIds: Set<String> = []
    var archiveFolders: [ArchiveFolder] = []
    var archiveAssignments: [String: String] = [:]
    var customWorkspaces: [String] = []
    var workspaceOverrides: [String: String] = [:]
    var hiddenWorkspaces: Set<String> = []
    var workspacePathAliases: [String: String] = [:]
    var collapsedWorkspacePaths: Set<String> = []
    var collapsedArchiveFolderIds: Set<String> = []
    var collapsedCloudProjectKeys: Set<String> = []
    var pinnedCardCollapsed: Bool = false
    var cloudCardCollapsed: Bool = false
    var defaultCardCollapsed: Bool? = nil
    var archiveCardCollapsed: Bool? = nil
    var sidebarCollapsed: Bool = false
    var todoFloatingCardCollapsed: Bool = false
    var pomodoroFocusMinutes: Int = 25
    var pomodoroShortBreakMinutes: Int = 5
    var pomodoroLongBreakMinutes: Int = 15
    var pomodoroSoundEnabled: Bool = true
    var isGlobalPrivacyEnabled: Bool = false
    var privateWorkspacePaths: Set<String> = []
    var privateArchiveFolderIds: Set<String> = []
    var privateCloudProjectKeys: Set<String> = []
    var privateSessionIds: Set<String> = []
    var cloudSessions: [CloudSessionRecord] = []
    var cloudProjects: [String] = []
    var sessionModels: [String: String] = [:]
    var mainWindowFrame: SavedWindowFrame? = nil
    var customDisplayName: String? = nil

    enum CodingKeys: String, CodingKey {
        case theme, presetMode, terminalFontSize
        case uiFontFamily, uiFontSize, terminalFontFamily
        case terminalWidthMode, terminalCustomWidth
        case showStatusBarCPU, showStatusBarMemory, showStatusBarTemperature, showStatusBarCLIVersion
        case customTitles, pinnedIds, pinnedWorkspacePaths, deletedIds, archivedIds, archiveFolders, archiveAssignments
        case customWorkspaces, workspaceOverrides, hiddenWorkspaces, workspacePathAliases
        case collapsedWorkspacePaths, collapsedArchiveFolderIds, collapsedCloudProjectKeys
        case pinnedCardCollapsed, cloudCardCollapsed, defaultCardCollapsed, archiveCardCollapsed
        case sidebarCollapsed, todoFloatingCardCollapsed
        case pomodoroFocusMinutes, pomodoroShortBreakMinutes, pomodoroLongBreakMinutes, pomodoroSoundEnabled
        case isGlobalPrivacyEnabled, privateWorkspacePaths, privateArchiveFolderIds, privateCloudProjectKeys, privateSessionIds
        case cloudSessions, cloudProjects
        case sessionModels, mainWindowFrame, customDisplayName
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        theme = c.decodeOrDefault(.theme, .claudeCode)
        presetMode = c.decodeOrDefault(.presetMode, "custom")
        terminalFontSize = c.decodeOrDefault(.terminalFontSize, 13)
        uiFontFamily = c.decodeOrDefault(.uiFontFamily, "")
        uiFontSize = max(11, min(16, c.decodeOrDefault(.uiFontSize, 13)))
        terminalFontFamily = c.decodeOrDefault(.terminalFontFamily, "")
        terminalWidthMode = c.decodeOrDefault(.terminalWidthMode, .full)
        terminalCustomWidth = TerminalWidthMode.clampedCustomWidth(
            c.decodeOrDefault(.terminalCustomWidth, TerminalWidthMode.defaultCustomWidth)
        )
        showStatusBarCPU = c.decodeOrDefault(.showStatusBarCPU, true)
        showStatusBarMemory = c.decodeOrDefault(.showStatusBarMemory, true)
        showStatusBarTemperature = c.decodeOrDefault(.showStatusBarTemperature, true)
        showStatusBarCLIVersion = c.decodeOrDefault(.showStatusBarCLIVersion, true)
        customTitles = c.decodeOrDefault(.customTitles, [:])
        pinnedIds = c.decodeOrDefault(.pinnedIds, [])
        let rawPinnedWorkspaces: Set<String> = c.decodeOrDefault(.pinnedWorkspacePaths, [])
        pinnedWorkspacePaths = Set(rawPinnedWorkspaces.compactMap { AgyDataService.normalizeWorkspacePath($0) })
        deletedIds = c.decodeOrDefault(.deletedIds, [])
        archivedIds = c.decodeOrDefault(.archivedIds, [])
        archiveFolders = c.decodeOrDefault(.archiveFolders, [])
        archiveAssignments = c.decodeOrDefault(.archiveAssignments, [:])
        customWorkspaces = c.decodeOrDefault(.customWorkspaces, [])
        workspaceOverrides = c.decodeOrDefault(.workspaceOverrides, [:])
        hiddenWorkspaces = c.decodeOrDefault(.hiddenWorkspaces, [])
        workspacePathAliases = c.decodeOrDefault(.workspacePathAliases, [:])
        collapsedWorkspacePaths = c.decodeOrDefault(.collapsedWorkspacePaths, [])
        collapsedArchiveFolderIds = c.decodeOrDefault(.collapsedArchiveFolderIds, [])
        collapsedCloudProjectKeys = c.decodeOrDefault(.collapsedCloudProjectKeys, [])
        pinnedCardCollapsed = c.decodeOrDefault(.pinnedCardCollapsed, false)
        cloudCardCollapsed = c.decodeOrDefault(.cloudCardCollapsed, false)
        defaultCardCollapsed = try? c.decodeIfPresent(Bool.self, forKey: .defaultCardCollapsed)
        archiveCardCollapsed = try? c.decodeIfPresent(Bool.self, forKey: .archiveCardCollapsed)
        sidebarCollapsed = c.decodeOrDefault(.sidebarCollapsed, false)
        todoFloatingCardCollapsed = c.decodeOrDefault(.todoFloatingCardCollapsed, false)
        pomodoroFocusMinutes = max(1, min(90, c.decodeOrDefault(.pomodoroFocusMinutes, 25)))
        pomodoroShortBreakMinutes = max(1, min(30, c.decodeOrDefault(.pomodoroShortBreakMinutes, 5)))
        pomodoroLongBreakMinutes = max(1, min(60, c.decodeOrDefault(.pomodoroLongBreakMinutes, 15)))
        pomodoroSoundEnabled = c.decodeOrDefault(.pomodoroSoundEnabled, true)
        isGlobalPrivacyEnabled = c.decodeOrDefault(.isGlobalPrivacyEnabled, false)
        let rawPrivateWorkspaces: Set<String> = c.decodeOrDefault(.privateWorkspacePaths, [])
        privateWorkspacePaths = Set(rawPrivateWorkspaces.compactMap { AgyDataService.normalizeWorkspacePath($0) })
        privateArchiveFolderIds = c.decodeOrDefault(.privateArchiveFolderIds, [])
        privateCloudProjectKeys = c.decodeOrDefault(.privateCloudProjectKeys, [])
        privateSessionIds = c.decodeOrDefault(.privateSessionIds, [])
        cloudSessions = c.decodeOrDefault(.cloudSessions, [])
        let rawCloudProjects: [String] = c.decodeOrDefault(.cloudProjects, [])
        var seenProjects: Set<String> = []
        var cleanProjects: [String] = []
        for raw in rawCloudProjects {
            if let norm = CloudSessionRecord.normalizeProjectName(raw), seenProjects.insert(norm).inserted {
                cleanProjects.append(norm)
            }
        }
        cloudProjects = cleanProjects
        sessionModels = c.decodeOrDefault(.sessionModels, [:])
        if let f = try? c.decodeIfPresent(SavedWindowFrame.self, forKey: .mainWindowFrame), f.isValid {
            mainWindowFrame = f
        } else {
            mainWindowFrame = nil
        }
        if let rawName = try? c.decodeIfPresent(String.self, forKey: .customDisplayName) {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            customDisplayName = trimmed.isEmpty ? nil : trimmed
        } else {
            customDisplayName = nil
        }
    }
}

private extension KeyedDecodingContainer {
    func decodeOrDefault<T: Decodable>(_ key: K, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

struct SharedSessionOverride: Equatable {
    var title: String?
    var workspaceOverride: String?

    var isEmpty: Bool {
        (title?.isEmpty ?? true) && (workspaceOverride?.isEmpty ?? true)
    }
}

struct SharedOverrideMutation {
    let cid: String
    let title: String?
    let workspaceOverride: String?
}

final class SessionPreferencesRepository {
    let storageDirectoryURL: URL
    let preferencesFileURL: URL
    let sharedOverridesURL: URL
    let useAsyncPersistence: Bool

    private let persistenceQueue = DispatchQueue(label: "com.myagy.session-persistence", qos: .utility)
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private var prefsWriteGeneration: UInt64 = 0
    private var pendingPrefsSnapshot: UserPreferences?
    private var pendingPrefsWorkItem: DispatchWorkItem?

    private let sharedLock = NSLock()
    private var inMemorySharedOverrides: [String: SharedSessionOverride] = [:]
    private var lastSharedOverridesStamp: String?
    private var overrideWriteGeneration: UInt64 = 0
    private var inFlightOverrideWrites: Int = 0

    init(
        storageDirectoryURL: URL,
        sharedOverridesURL: URL,
        useAsyncPersistence: Bool
    ) {
        self.storageDirectoryURL = storageDirectoryURL
        self.preferencesFileURL = storageDirectoryURL.appendingPathComponent("preferences.json", isDirectory: false)
        self.sharedOverridesURL = sharedOverridesURL
        self.useAsyncPersistence = useAsyncPersistence

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    // MARK: - Preferences

    func loadPreferences() -> UserPreferences {
        let fm = FileManager.default
        try? fm.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
        guard fm.fileExists(atPath: preferencesFileURL.path),
              let data = try? Data(contentsOf: preferencesFileURL),
              !data.isEmpty else {
            return UserPreferences()
        }
        if let decoded = try? decoder.decode(UserPreferences.self, from: data) {
            return decoded
        }
        backupCorruptPreferencesFile(fileManager: fm)
        return UserPreferences()
    }

    func savePreferences(_ snapshot: UserPreferences) {
        if !useAsyncPersistence {
            persistenceQueue.sync {
                self.writePreferencesSync(snapshot)
            }
            return
        }

        prefsWriteGeneration &+= 1
        let capturedGen = prefsWriteGeneration
        pendingPrefsSnapshot = snapshot
        pendingPrefsWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.writePreferencesSync(snapshot)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.prefsWriteGeneration == capturedGen else { return }
                self.pendingPrefsSnapshot = nil
                self.pendingPrefsWorkItem = nil
            }
        }
        pendingPrefsWorkItem = workItem
        persistenceQueue.asyncAfter(deadline: .now() + 0.15, execute: workItem)
    }

    func flushPendingWrites() {
        pendingPrefsWorkItem?.cancel()
        pendingPrefsWorkItem = nil
        let pending = pendingPrefsSnapshot
        pendingPrefsSnapshot = nil

        if let pending {
            persistenceQueue.sync {
                self.writePreferencesSync(pending)
            }
        } else {
            persistenceQueue.sync {}
        }
    }

    private func writePreferencesSync(_ snapshot: UserPreferences) {
        try? FileManager.default.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: preferencesFileURL, options: .atomic)
    }

    private func backupCorruptPreferencesFile(fileManager: FileManager) {
        let ts = Int(Date().timeIntervalSince1970)
        var backupURL = storageDirectoryURL.appendingPathComponent("preferences.json.corrupt.\(ts)", isDirectory: false)
        if fileManager.fileExists(atPath: backupURL.path) {
            backupURL = storageDirectoryURL.appendingPathComponent(
                "preferences.json.corrupt.\(ts).\(UUID().uuidString.prefix(8))",
                isDirectory: false
            )
        }
        try? fileManager.copyItem(at: preferencesFileURL, to: backupURL)
    }

    // MARK: - Authoritative In-Memory Shared Overrides

    func currentSharedOverrides() -> [String: SharedSessionOverride] {
        sharedLock.lock()
        let copy = inMemorySharedOverrides
        sharedLock.unlock()
        return copy
    }

    /// Loads or refreshes `conv_overrides.json` from disk.
    /// Safe to call from `pollQueue` off-main; skips overwriting memory while local writes are in flight.
    func refreshSharedOverridesFromDisk(force: Bool = false) {
        let path = sharedOverridesURL.path
        let diskStamp = StatuslineIPCPolicy.fileStampString(atPath: path)

        sharedLock.lock()
        if inFlightOverrideWrites > 0 {
            sharedLock.unlock()
            return
        }
        if !force && lastSharedOverridesStamp == diskStamp {
            sharedLock.unlock()
            return
        }
        let genBeforeRead = overrideWriteGeneration
        sharedLock.unlock()

        let parsed: [String: SharedSessionOverride]
        if diskStamp == "0:0" {
            parsed = [:]
        } else if let data = try? Data(contentsOf: sharedOverridesURL),
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var out: [String: SharedSessionOverride] = [:]
            out.reserveCapacity(raw.count)
            for (k, v) in raw {
                guard let sub = v as? [String: Any] else { continue }
                let title = (sub["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let wsOv = (sub["workspace_override"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let item = SharedSessionOverride(
                    title: (title?.isEmpty == false) ? title : nil,
                    workspaceOverride: (wsOv?.isEmpty == false) ? wsOv : nil
                )
                if !item.isEmpty {
                    out[k] = item
                }
            }
            parsed = out
        } else {
            return
        }

        sharedLock.lock()
        // Never clobber newer local mutations that happened while reading disk
        if overrideWriteGeneration == genBeforeRead && inFlightOverrideWrites == 0 {
            inMemorySharedOverrides = parsed
            lastSharedOverridesStamp = diskStamp
        }
        sharedLock.unlock()
    }

    func updateSharedOverride(cid: String, title: String?, workspaceOverride: String?) {
        updateSharedOverrides([SharedOverrideMutation(cid: cid, title: title, workspaceOverride: workspaceOverride)])
    }

    func updateSharedOverrides(_ mutations: [SharedOverrideMutation]) {
        let valid = mutations.filter { !$0.cid.hasPrefix("pending-") }
        guard !valid.isEmpty else { return }

        sharedLock.lock()
        overrideWriteGeneration &+= 1
        let capturedGen = overrideWriteGeneration
        inFlightOverrideWrites += 1
        for m in valid {
            var entry = inMemorySharedOverrides[m.cid] ?? SharedSessionOverride()
            if let t = m.title {
                let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                entry.title = trimmed.isEmpty ? nil : trimmed
            }
            if let wsOv = m.workspaceOverride {
                let trimmed = wsOv.trimmingCharacters(in: .whitespacesAndNewlines)
                entry.workspaceOverride = trimmed.isEmpty ? nil : trimmed
            }
            if entry.isEmpty {
                inMemorySharedOverrides.removeValue(forKey: m.cid)
            } else {
                inMemorySharedOverrides[m.cid] = entry
            }
        }
        sharedLock.unlock()

        let url = sharedOverridesURL
        let work = { [weak self] in
            let fm = FileManager.default
            var root: [String: Any] = [:]
            if let data = try? Data(contentsOf: url),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                root = obj
            }

            for m in valid {
                var entry = (root[m.cid] as? [String: Any]) ?? [:]
                if let t = m.title {
                    let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        entry.removeValue(forKey: "title")
                    } else {
                        entry["title"] = trimmed
                    }
                }
                if let wsOv = m.workspaceOverride {
                    let trimmed = wsOv.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        entry.removeValue(forKey: "workspace_override")
                    } else {
                        entry["workspace_override"] = trimmed
                    }
                }
                if entry.isEmpty {
                    root.removeValue(forKey: m.cid)
                } else {
                    root[m.cid] = entry
                }
            }

            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted]) {
                try? data.write(to: url, options: .atomic)
            }

            let newStamp = StatuslineIPCPolicy.fileStampString(atPath: url.path, fileManager: fm)
            if let self {
                self.sharedLock.lock()
                self.inFlightOverrideWrites = max(0, self.inFlightOverrideWrites - 1)
                if self.overrideWriteGeneration == capturedGen {
                    self.lastSharedOverridesStamp = newStamp
                }
                self.sharedLock.unlock()
            }
        }

        if useAsyncPersistence {
            persistenceQueue.async(execute: work)
        } else {
            persistenceQueue.sync(execute: work)
        }
    }
}
