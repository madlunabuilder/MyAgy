import Foundation

extension Notification.Name {
    static let sessionStoreDidChange = Notification.Name("MyAgy.SessionStoreDidChange")
}

private struct UserPreferences: Codable {
    var theme: ThemeID = .claudeCode
    var presetMode: String = "custom"
    var barStyle: String = "full"
    var terminalFontSize: Int = 13
    var uiFontFamily: String = ""
    var uiFontSize: Int = 13
    var terminalFontFamily: String = ""
    var customTitles: [String: String] = [:]
    var pinnedIds: Set<String> = []
    var deletedIds: Set<String> = []
    var customWorkspaces: [String] = []
    var workspaceOverrides: [String: String] = [:]

    enum CodingKeys: String, CodingKey {
        case theme, presetMode, barStyle, terminalFontSize
        case uiFontFamily, uiFontSize, terminalFontFamily
        case customTitles, pinnedIds, deletedIds, customWorkspaces, workspaceOverrides
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        theme = (try? c.decode(ThemeID.self, forKey: .theme)) ?? .claudeCode
        presetMode = (try? c.decode(String.self, forKey: .presetMode)) ?? "custom"
        barStyle = (try? c.decode(String.self, forKey: .barStyle)) ?? "full"
        terminalFontSize = (try? c.decode(Int.self, forKey: .terminalFontSize)) ?? 13
        uiFontFamily = (try? c.decode(String.self, forKey: .uiFontFamily)) ?? ""
        uiFontSize = max(11, min(16, (try? c.decode(Int.self, forKey: .uiFontSize)) ?? 13))
        terminalFontFamily = (try? c.decode(String.self, forKey: .terminalFontFamily)) ?? ""
        customTitles = (try? c.decode([String: String].self, forKey: .customTitles)) ?? [:]
        pinnedIds = (try? c.decode(Set<String>.self, forKey: .pinnedIds)) ?? []
        deletedIds = (try? c.decode(Set<String>.self, forKey: .deletedIds)) ?? []
        customWorkspaces = (try? c.decode([String].self, forKey: .customWorkspaces)) ?? []
        workspaceOverrides = (try? c.decode([String: String].self, forKey: .workspaceOverrides)) ?? [:]
    }
}

final class SessionStore {
    private let fileManager = FileManager.default
    private let agyDataService: AgyDataService
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let isolatedMode: Bool

    private var preferences = UserPreferences()
    private var discoveredConversations: [DiscoveredConversation] = []
    private var trustedWorkspaces: [String] = []
    private var pendingSessions: [SessionItem] = []
    private var pendingRenamedIds: Set<String> = []
    private var pendingBaselines: [String: (ids: Set<String>, createdAt: Date)] = [:]

    private(set) var workspaceGroups: [WorkspaceGroup] = []
    private(set) var defaultWorkspaceSessions: [SessionItem] = []
    private(set) var selectedSessionId: String?

    var currentTheme: AppTheme {
        let effectiveId: ThemeID = (preferences.presetMode == "default") ? .basic : preferences.theme
        return effectiveId.theme
    }

    var selectedThemeId: ThemeID {
        preferences.theme
    }

    var presetMode: String {
        preferences.presetMode
    }

    var barStyle: String {
        preferences.barStyle
    }

    var terminalFontSize: Int {
        preferences.terminalFontSize
    }

    var uiFontFamily: String {
        preferences.uiFontFamily
    }

    var uiFontSize: Int {
        preferences.uiFontSize
    }

    var terminalFontFamily: String {
        preferences.terminalFontFamily
    }

    var allSessions: [SessionItem] {
        workspaceGroups.flatMap { $0.sessions } + defaultWorkspaceSessions
    }

    var pendingSessionIds: [String] {
        pendingSessions.map(\.id)
    }

    var onChange: (() -> Void)?

    let storageDirectoryURL: URL
    let preferencesFileURL: URL
    let sharedOverridesURL: URL
    let sharedLiveStateURL: URL

    init(dataDirectoryOverride: String? = nil, agyDirectoryOverride: String? = nil) {
        self.agyDataService = AgyDataService(agyDirectoryOverride: agyDirectoryOverride)

        let envDir = ProcessInfo.processInfo.environment["MYAGY_DATA_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isOverride = (dataDirectoryOverride?.isEmpty == false) || (envDir?.isEmpty == false)
        self.isolatedMode = isOverride

        let resolvedPath: String
        if let override = dataDirectoryOverride, !override.isEmpty {
            resolvedPath = override
        } else if let envDir, !envDir.isEmpty {
            resolvedPath = envDir
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            resolvedPath = appSupport.appendingPathComponent("MyAgy", isDirectory: true).path
        }

        self.storageDirectoryURL = URL(fileURLWithPath: resolvedPath, isDirectory: true)
        self.preferencesFileURL = storageDirectoryURL.appendingPathComponent("preferences.json", isDirectory: false)

        if isOverride {
            self.sharedOverridesURL = storageDirectoryURL.appendingPathComponent("conv_overrides.json", isDirectory: false)
            self.sharedLiveStateURL = storageDirectoryURL.appendingPathComponent("live_state.json", isDirectory: false)
        } else {
            let statuslineDir = fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent(".cache/agy-statusline", isDirectory: true)
            self.sharedOverridesURL = statuslineDir.appendingPathComponent("conv_overrides.json", isDirectory: false)
            self.sharedLiveStateURL = statuslineDir.appendingPathComponent("live_state.json", isDirectory: false)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        self.decoder = JSONDecoder()
    }

    func load() {
        loadPreferences()
        reloadFromCLI(force: true)
    }

    @discardableResult
    func reloadFromCLI(force: Bool = false) -> Bool {
        if !force && !agyDataService.hasExternalDataChanged() {
            return false
        }
        let result = agyDataService.discover()
        trustedWorkspaces = result.trustedWorkspaces

        if let convs = result.conversations {
            // Guard: never wipe existing sessions on transient empty query when DB exists
            if !convs.isEmpty || discoveredConversations.isEmpty || !agyDataService.databaseFileExists {
                discoveredConversations = convs
            }
        }
        rebuildGroupedSessions()
        notifyChanged()
        return true
    }

    func selectSession(id: String?) {
        if let id, session(withId: id) == nil {
            return
        }
        guard selectedSessionId != id else { return }
        selectedSessionId = id
        notifyChanged()
    }

    func session(withId id: String?) -> SessionItem? {
        guard let id else { return nil }
        return allSessions.first(where: { $0.id == id })
    }

    @discardableResult
    func createNewAgySession(workspacePath: String?, title: String? = nil) -> SessionItem {
        let normalizedWorkspace = workspacePath.flatMap { AgyDataService.normalizeWorkspacePath($0) }
        if let normalizedWorkspace {
            addCustomWorkspaceInternal(normalizedWorkspace)
        }

        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedTitle: String
        if !trimmedTitle.isEmpty {
            resolvedTitle = trimmedTitle
        } else if let normalizedWorkspace {
            let folder = URL(fileURLWithPath: normalizedWorkspace).lastPathComponent
            resolvedTitle = "新会话 · \(folder)"
        } else {
            resolvedTitle = "新默认会话"
        }

        let item = SessionItem(
            id: "pending-\(UUID().uuidString)",
            agyConversationId: nil,
            title: resolvedTitle,
            workspacePath: normalizedWorkspace,
            originalWorkspacePath: normalizedWorkspace,
            isWorkspaceOverridden: false,
            isPinned: false,
            stepCount: 0,
            lastModifiedAt: Date(),
            relativeTimeText: "刚刚"
        )
        pendingSessions.insert(item, at: 0)
        pendingBaselines[item.id] = (Set(discoveredConversations.map(\.id)), Date())
        selectedSessionId = item.id
        rebuildGroupedSessions()
        savePreferences()
        notifyChanged()
        return item
    }

    func removePendingSession(id: String) {
        let before = pendingSessions.count
        pendingSessions.removeAll(where: { $0.id == id })
        pendingBaselines.removeValue(forKey: id)
        pendingRenamedIds.remove(id)
        if pendingSessions.count != before {
            if selectedSessionId == id {
                selectedSessionId = nil
            }
            rebuildGroupedSessions()
            notifyChanged()
        }
    }

    func isDiscoveredConversation(_ id: String) -> Bool {
        discoveredConversations.contains(where: { $0.id == id }) && !preferences.deletedIds.contains(id)
    }

    func heuristicConversationId(forPending pendingId: String, excluding claimed: Set<String>) -> String? {
        guard let pending = pendingSessions.first(where: { $0.id == pendingId }),
              let baseline = pendingBaselines[pendingId] else {
            return nil
        }
        let sameWorkspacePendingCount = pendingSessions.filter { $0.workspacePath == pending.workspacePath }.count
        guard sameWorkspacePendingCount == 1 else { return nil }

        let cutoff = baseline.createdAt.addingTimeInterval(-5.0)
        let candidates = discoveredConversations.filter { conv in
            !baseline.ids.contains(conv.id)
                && !claimed.contains(conv.id)
                && !preferences.deletedIds.contains(conv.id)
                && conv.workspacePath == pending.workspacePath
                && conv.lastModifiedAt >= cutoff
        }
        return candidates.count == 1 ? candidates[0].id : nil
    }

    @discardableResult
    func adoptPendingSession(pendingId: String, conversationId: String) -> Bool {
        guard let idx = pendingSessions.firstIndex(where: { $0.id == pendingId }),
              isDiscoveredConversation(conversationId) else {
            return false
        }
        let pending = pendingSessions[idx]

        if pendingRenamedIds.contains(pendingId) {
            preferences.customTitles[conversationId] = pending.title
            saveSharedOverride(cid: conversationId, title: pending.title, workspaceOverride: nil)
        }
        if preferences.pinnedIds.remove(pendingId) != nil {
            preferences.pinnedIds.insert(conversationId)
        }

        pendingSessions.remove(at: idx)
        pendingBaselines.removeValue(forKey: pendingId)
        pendingRenamedIds.remove(pendingId)

        if selectedSessionId == pendingId {
            selectedSessionId = conversationId
        }

        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
        return true
    }

    func renameSession(id: String, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = pendingSessions.firstIndex(where: { $0.id == id }) {
            if !trimmed.isEmpty {
                pendingSessions[idx].title = trimmed
                pendingRenamedIds.insert(id)
            }
        } else {
            if trimmed.isEmpty {
                preferences.customTitles.removeValue(forKey: id)
            } else {
                preferences.customTitles[id] = trimmed
            }
            savePreferences()
            saveSharedOverride(cid: id, title: trimmed, workspaceOverride: nil)
        }
        rebuildGroupedSessions()
        notifyChanged()
    }

    func toggleMoveToDefaultWorkspace(id: String) {
        guard let item = session(withId: id) else { return }
        if item.isWorkspaceOverridden {
            preferences.workspaceOverrides.removeValue(forKey: id)
            saveSharedOverride(cid: id, title: nil, workspaceOverride: "")
        } else if item.workspacePath != nil {
            preferences.workspaceOverrides[id] = "__default__"
            saveSharedOverride(cid: id, title: nil, workspaceOverride: "__default__")
        } else {
            return
        }
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    func togglePin(id: String) {
        if preferences.pinnedIds.contains(id) {
            preferences.pinnedIds.remove(id)
        } else {
            preferences.pinnedIds.insert(id)
        }
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    func markDeleted(id: String) {
        preferences.deletedIds.insert(id)
        if selectedSessionId == id {
            selectedSessionId = nil
        }
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    func unmarkDeleted(id: String) {
        preferences.deletedIds.remove(id)
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    func addCustomWorkspace(path: String) {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return }
        addCustomWorkspaceInternal(normalized)
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    func removeCustomWorkspace(path: String) {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return }
        preferences.customWorkspaces.removeAll(where: { $0 == normalized })
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    func setTheme(_ themeId: ThemeID) {
        preferences.presetMode = "custom"
        preferences.theme = themeId
        savePreferences()
        notifyChanged()
    }

    func setPresetMode(_ mode: String) {
        preferences.presetMode = (mode == "default") ? "default" : "custom"
        savePreferences()
        notifyChanged()
    }

    func setBarStyle(_ style: String) {
        guard ["full", "compact", "hidden"].contains(style) else { return }
        preferences.presetMode = "custom"
        preferences.barStyle = style
        savePreferences()
        notifyChanged()
    }

    func adjustFontSize(_ delta: Int) {
        let next = max(9, min(28, preferences.terminalFontSize + delta))
        guard next != preferences.terminalFontSize else { return }
        preferences.terminalFontSize = next
        savePreferences()
        notifyChanged()
    }

    func setUIFontFamily(_ family: String) {
        preferences.presetMode = "custom"
        preferences.uiFontFamily = family
        savePreferences()
        notifyChanged()
    }

    func adjustUIFontSize(_ delta: Int) {
        let next = max(11, min(16, preferences.uiFontSize + delta))
        guard next != preferences.uiFontSize else { return }
        preferences.presetMode = "custom"
        preferences.uiFontSize = next
        savePreferences()
        notifyChanged()
    }

    func setTerminalFontFamily(_ family: String) {
        preferences.presetMode = "custom"
        preferences.terminalFontFamily = family
        savePreferences()
        notifyChanged()
    }

    // MARK: - Private

    private func addCustomWorkspaceInternal(_ normalized: String) {
        if !preferences.customWorkspaces.contains(normalized) {
            preferences.customWorkspaces.append(normalized)
        }
    }

    private func readSharedOverrides() -> [String: [String: Any]] {
        guard let data = try? Data(contentsOf: sharedOverridesURL),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var out: [String: [String: Any]] = [:]
        for (k, v) in raw {
            if let sub = v as? [String: Any] {
                out[k] = sub
            }
        }
        return out
    }

    private func saveSharedOverride(cid: String, title: String?, workspaceOverride: String?) {
        guard !cid.hasPrefix("pending-") else { return }
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: sharedOverridesURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = obj
        }

        var entry = (root[cid] as? [String: Any]) ?? [:]
        if let t = title {
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                entry.removeValue(forKey: "title")
            } else {
                entry["title"] = trimmed
            }
        }
        if let wsOv = workspaceOverride {
            if wsOv.isEmpty {
                entry.removeValue(forKey: "workspace_override")
            } else {
                entry["workspace_override"] = wsOv
            }
        }
        if entry.isEmpty {
            root.removeValue(forKey: cid)
        } else {
            root[cid] = entry
        }

        try? fileManager.createDirectory(at: sharedOverridesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted]) {
            try? data.write(to: sharedOverridesURL, options: .atomic)
        }
    }

    private func rebuildGroupedSessions() {
        let sharedOverrides = readSharedOverrides()

        var sessions: [SessionItem] = pendingSessions.map { item in
            var copy = item
            copy.isPinned = preferences.pinnedIds.contains(item.id)
            return copy
        }

        for conv in discoveredConversations {
            if preferences.deletedIds.contains(conv.id) {
                continue
            }
            let shared = sharedOverrides[conv.id]
            let sharedTitle = (shared?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let localTitle = preferences.customTitles[conv.id]
            let title = (localTitle?.isEmpty == false ? localTitle! : (sharedTitle?.isEmpty == false ? sharedTitle! : conv.title))

            let wsOv = preferences.workspaceOverrides[conv.id] ?? (shared?["workspace_override"] as? String)
            let isOverridden: Bool
            let effectiveWorkspace: String?
            if let wsOv, !wsOv.isEmpty {
                effectiveWorkspace = (wsOv == "__default__") ? nil : AgyDataService.normalizeWorkspacePath(wsOv)
                isOverridden = true
            } else {
                effectiveWorkspace = conv.workspacePath
                isOverridden = false
            }

            let isPinned = preferences.pinnedIds.contains(conv.id)
            sessions.append(
                SessionItem(
                    id: conv.id,
                    agyConversationId: conv.id,
                    title: title,
                    workspacePath: effectiveWorkspace,
                    originalWorkspacePath: conv.workspacePath,
                    isWorkspaceOverridden: isOverridden,
                    isPinned: isPinned,
                    stepCount: conv.stepCount,
                    lastModifiedAt: conv.lastModifiedAt,
                    relativeTimeText: conv.relativeTimeText
                )
            )
        }

        var workspaceSet: Set<String> = []
        for s in sessions {
            if let ws = s.workspacePath {
                workspaceSet.insert(ws)
            }
        }
        for ws in trustedWorkspaces {
            workspaceSet.insert(ws)
        }
        for ws in preferences.customWorkspaces {
            workspaceSet.insert(ws)
        }

        var groups: [WorkspaceGroup] = workspaceSet.map { path in
            let folderName = URL(fileURLWithPath: path).lastPathComponent
            let groupSessions = sortSessions(sessions.filter { $0.workspacePath == path })
            return WorkspaceGroup(
                path: path,
                name: folderName.isEmpty ? path : folderName,
                displayPath: SessionItem.abbreviatePath(path),
                sessions: groupSessions
            )
        }

        groups.sort { lhs, rhs in
            let lLatest = lhs.sessions.first?.lastModifiedAt ?? .distantPast
            let rLatest = rhs.sessions.first?.lastModifiedAt ?? .distantPast
            if lLatest != rLatest {
                return lLatest > rLatest
            }
            if lhs.sessions.isEmpty != rhs.sessions.isEmpty {
                return !lhs.sessions.isEmpty
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        self.workspaceGroups = groups
        self.defaultWorkspaceSessions = sortSessions(sessions.filter { $0.workspacePath == nil })

        if let selected = selectedSessionId,
           !allSessions.contains(where: { $0.id == selected }) {
            selectedSessionId = nil
        }
    }

    private func sortSessions(_ items: [SessionItem]) -> [SessionItem] {
        items.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned && !rhs.isPinned
            }
            if lhs.lastModifiedAt != rhs.lastModifiedAt {
                return lhs.lastModifiedAt > rhs.lastModifiedAt
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    private func loadPreferences() {
        ensureStorageDirectory()
        guard fileManager.fileExists(atPath: preferencesFileURL.path),
              let data = try? Data(contentsOf: preferencesFileURL),
              let decoded = try? decoder.decode(UserPreferences.self, from: data) else {
            return
        }
        preferences = decoded
    }

    private func savePreferences() {
        ensureStorageDirectory()
        guard let data = try? encoder.encode(preferences) else { return }
        try? data.write(to: preferencesFileURL, options: .atomic)
    }

    private func ensureStorageDirectory() {
        try? fileManager.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
    }

    private func notifyChanged() {
        onChange?()
        NotificationCenter.default.post(name: .sessionStoreDidChange, object: self)
    }
}
