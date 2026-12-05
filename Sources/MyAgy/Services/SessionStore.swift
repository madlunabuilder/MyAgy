import Foundation

extension Notification.Name {
    static let sessionStoreDidChange = Notification.Name("MyAgy.SessionStoreDidChange")
}

private struct UserPreferences: Codable {
    var theme: ThemeID = .claudeCode
    var presetMode: String = "custom"
    var terminalFontSize: Int = 13
    var uiFontFamily: String = ""
    var uiFontSize: Int = 13
    var terminalFontFamily: String = ""
    var customTitles: [String: String] = [:]
    var pinnedIds: Set<String> = []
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
    var defaultCardCollapsed: Bool? = nil
    var archiveCardCollapsed: Bool? = nil
    var todoFloatingCardCollapsed: Bool = false
    var pomodoroFocusMinutes: Int = 25
    var pomodoroShortBreakMinutes: Int = 5
    var pomodoroLongBreakMinutes: Int = 15
    var pomodoroSoundEnabled: Bool = true
    var isGlobalPrivacyEnabled: Bool = false
    var privateWorkspacePaths: Set<String> = []
    var privateArchiveFolderIds: Set<String> = []
    var privateSessionIds: Set<String> = []

    enum CodingKeys: String, CodingKey {
        case theme, presetMode, terminalFontSize
        case uiFontFamily, uiFontSize, terminalFontFamily
        case customTitles, pinnedIds, deletedIds, archivedIds, archiveFolders, archiveAssignments
        case customWorkspaces, workspaceOverrides, hiddenWorkspaces, workspacePathAliases
        case collapsedWorkspacePaths, collapsedArchiveFolderIds, defaultCardCollapsed, archiveCardCollapsed
        case todoFloatingCardCollapsed
        case pomodoroFocusMinutes, pomodoroShortBreakMinutes, pomodoroLongBreakMinutes, pomodoroSoundEnabled
        case isGlobalPrivacyEnabled, privateWorkspacePaths, privateArchiveFolderIds, privateSessionIds
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        theme = (try? c.decode(ThemeID.self, forKey: .theme)) ?? .claudeCode
        presetMode = (try? c.decode(String.self, forKey: .presetMode)) ?? "custom"
        terminalFontSize = (try? c.decode(Int.self, forKey: .terminalFontSize)) ?? 13
        uiFontFamily = (try? c.decode(String.self, forKey: .uiFontFamily)) ?? ""
        uiFontSize = max(11, min(16, (try? c.decode(Int.self, forKey: .uiFontSize)) ?? 13))
        terminalFontFamily = (try? c.decode(String.self, forKey: .terminalFontFamily)) ?? ""
        customTitles = (try? c.decode([String: String].self, forKey: .customTitles)) ?? [:]
        pinnedIds = (try? c.decode(Set<String>.self, forKey: .pinnedIds)) ?? []
        deletedIds = (try? c.decode(Set<String>.self, forKey: .deletedIds)) ?? []
        archivedIds = (try? c.decode(Set<String>.self, forKey: .archivedIds)) ?? []
        archiveFolders = (try? c.decode([ArchiveFolder].self, forKey: .archiveFolders)) ?? []
        archiveAssignments = (try? c.decode([String: String].self, forKey: .archiveAssignments)) ?? [:]
        customWorkspaces = (try? c.decode([String].self, forKey: .customWorkspaces)) ?? []
        workspaceOverrides = (try? c.decode([String: String].self, forKey: .workspaceOverrides)) ?? [:]
        hiddenWorkspaces = (try? c.decode(Set<String>.self, forKey: .hiddenWorkspaces)) ?? []
        workspacePathAliases = (try? c.decode([String: String].self, forKey: .workspacePathAliases)) ?? [:]
        collapsedWorkspacePaths = (try? c.decode(Set<String>.self, forKey: .collapsedWorkspacePaths)) ?? []
        collapsedArchiveFolderIds = (try? c.decode(Set<String>.self, forKey: .collapsedArchiveFolderIds)) ?? []
        defaultCardCollapsed = try? c.decodeIfPresent(Bool.self, forKey: .defaultCardCollapsed)
        archiveCardCollapsed = try? c.decodeIfPresent(Bool.self, forKey: .archiveCardCollapsed)
        todoFloatingCardCollapsed = (try? c.decode(Bool.self, forKey: .todoFloatingCardCollapsed)) ?? false
        pomodoroFocusMinutes = max(1, min(90, (try? c.decode(Int.self, forKey: .pomodoroFocusMinutes)) ?? 25))
        pomodoroShortBreakMinutes = max(1, min(30, (try? c.decode(Int.self, forKey: .pomodoroShortBreakMinutes)) ?? 5))
        pomodoroLongBreakMinutes = max(1, min(60, (try? c.decode(Int.self, forKey: .pomodoroLongBreakMinutes)) ?? 15))
        pomodoroSoundEnabled = (try? c.decode(Bool.self, forKey: .pomodoroSoundEnabled)) ?? true
        isGlobalPrivacyEnabled = (try? c.decode(Bool.self, forKey: .isGlobalPrivacyEnabled)) ?? false
        let rawPrivateWorkspaces = (try? c.decode(Set<String>.self, forKey: .privateWorkspacePaths)) ?? []
        privateWorkspacePaths = Set(rawPrivateWorkspaces.compactMap { AgyDataService.normalizeWorkspacePath($0) })
        privateArchiveFolderIds = (try? c.decode(Set<String>.self, forKey: .privateArchiveFolderIds)) ?? []
        privateSessionIds = (try? c.decode(Set<String>.self, forKey: .privateSessionIds)) ?? []
    }
}

enum SessionInheritedPrivacyReason: Equatable {
    case workspace
    case archiveFolder
}

struct PrivacyState: Equatable {
    var isGlobalPrivacyEnabled: Bool = false
    var privateWorkspacePaths: Set<String> = []
    var privateArchiveFolderIds: Set<String> = []
    var privateSessionIds: Set<String> = []
    var archiveAssignments: [String: String] = [:]

    func isAccountPrivate() -> Bool {
        isGlobalPrivacyEnabled
    }

    func isWorkspaceExplicitlyPrivate(_ path: String) -> Bool {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return false }
        return privateWorkspacePaths.contains(normalized)
    }

    func isWorkspacePrivate(_ path: String) -> Bool {
        isGlobalPrivacyEnabled || isWorkspaceExplicitlyPrivate(path)
    }

    func isArchiveFolderExplicitlyPrivate(_ folderId: String) -> Bool {
        privateArchiveFolderIds.contains(folderId)
    }

    func isArchiveFolderPrivate(_ folderId: String) -> Bool {
        isGlobalPrivacyEnabled || isArchiveFolderExplicitlyPrivate(folderId)
    }

    func isSessionExplicitlyPrivate(_ sessionId: String) -> Bool {
        privateSessionIds.contains(sessionId)
    }

    func sessionInheritedPrivacyReason(_ session: SessionItem) -> SessionInheritedPrivacyReason? {
        if session.isArchived,
           let folderId = archiveAssignments[session.id],
           privateArchiveFolderIds.contains(folderId) {
            return .archiveFolder
        }
        if let wsPath = session.workspacePath,
           let normalized = AgyDataService.normalizeWorkspacePath(wsPath),
           privateWorkspacePaths.contains(normalized) {
            return .workspace
        }
        return nil
    }

    func isSessionPrivate(_ session: SessionItem) -> Bool {
        if isGlobalPrivacyEnabled { return true }
        if privateSessionIds.contains(session.id) { return true }
        return sessionInheritedPrivacyReason(session) != nil
    }
}

final class SessionStore {
    static let privacyMask = "******"

    private let fileManager = FileManager.default
    private let agyDataService: AgyDataService
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let isolatedMode: Bool
    private let persistenceQueue = DispatchQueue(label: "com.myagy.session-persistence", qos: .utility)

    private var preferences = UserPreferences()
    private var discoveredConversations: [DiscoveredConversation] = []
    private var trustedWorkspaces: [String] = []
    private var pendingSessions: [SessionItem] = []
    private var pendingRenamedIds: Set<String> = []
    private var pendingBaselines: [String: (ids: Set<String>, createdAt: Date)] = [:]

    private var cachedSharedOverridesStamp: String?
    private var cachedSharedOverrides: [String: [String: Any]] = [:]

    private(set) var workspaceGroups: [WorkspaceGroup] = []
    private(set) var defaultWorkspaceSessions: [SessionItem] = []
    private(set) var archiveFolderGroups: [ArchiveFolderGroup] = []
    private(set) var unfiledArchivedSessions: [SessionItem] = []
    private(set) var allSessions: [SessionItem] = []
    private var sessionsById: [String: SessionItem] = [:]
    private(set) var selectedSessionId: String?

    var archiveFolders: [ArchiveFolder] {
        preferences.archiveFolders
    }

    var currentTheme: AppTheme {
        preferences.theme.theme
    }

    var selectedThemeId: ThemeID {
        preferences.theme
    }

    var presetMode: String {
        preferences.presetMode
    }

    var collapsedWorkspacePaths: Set<String> {
        preferences.collapsedWorkspacePaths
    }

    var collapsedArchiveFolderIds: Set<String> {
        preferences.collapsedArchiveFolderIds
    }

    var isDefaultCardCollapsed: Bool {
        if let value = preferences.defaultCardCollapsed {
            return value
        }
        if !isolatedMode, let legacy = UserDefaults.standard.object(forKey: "MyAgy.defaultCardCollapsed") as? Bool {
            return legacy
        }
        return false
    }

    var isArchiveCardCollapsed: Bool {
        if let value = preferences.archiveCardCollapsed {
            return value
        }
        if !isolatedMode, let legacy = UserDefaults.standard.object(forKey: "MyAgy.archiveCardCollapsed") as? Bool {
            return legacy
        }
        return true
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

    var isTodoFloatingCardCollapsed: Bool {
        preferences.todoFloatingCardCollapsed
    }

    var isGlobalPrivacyEnabled: Bool {
        preferences.isGlobalPrivacyEnabled
    }

    var privateWorkspacePaths: Set<String> {
        preferences.privateWorkspacePaths
    }

    var privateArchiveFolderIds: Set<String> {
        preferences.privateArchiveFolderIds
    }

    var privateSessionIds: Set<String> {
        preferences.privateSessionIds
    }

    var privacyState: PrivacyState {
        PrivacyState(
            isGlobalPrivacyEnabled: preferences.isGlobalPrivacyEnabled,
            privateWorkspacePaths: preferences.privateWorkspacePaths,
            privateArchiveFolderIds: preferences.privateArchiveFolderIds,
            privateSessionIds: preferences.privateSessionIds,
            archiveAssignments: preferences.archiveAssignments
        )
    }

    var privacySignature: String {
        let globalPart = preferences.isGlobalPrivacyEnabled ? "1" : "0"
        let wsPart = preferences.privateWorkspacePaths.sorted().joined(separator: ",")
        let folderPart = preferences.privateArchiveFolderIds.sorted().joined(separator: ",")
        let sessionPart = preferences.privateSessionIds.sorted().joined(separator: ",")
        return "P:\(globalPart)|W:\(wsPart)|F:\(folderPart)|S:\(sessionPart)"
    }

    func isAccountPrivate() -> Bool {
        preferences.isGlobalPrivacyEnabled
    }

    func isWorkspaceExplicitlyPrivate(_ path: String) -> Bool {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return false }
        return preferences.privateWorkspacePaths.contains(normalized)
    }

    func isWorkspacePrivate(_ path: String) -> Bool {
        preferences.isGlobalPrivacyEnabled || isWorkspaceExplicitlyPrivate(path)
    }

    func isArchiveFolderExplicitlyPrivate(_ folderId: String) -> Bool {
        preferences.privateArchiveFolderIds.contains(folderId)
    }

    func isArchiveFolderPrivate(_ folderId: String) -> Bool {
        preferences.isGlobalPrivacyEnabled || isArchiveFolderExplicitlyPrivate(folderId)
    }

    func isSessionExplicitlyPrivate(_ sessionId: String) -> Bool {
        preferences.privateSessionIds.contains(sessionId)
    }

    func sessionInheritedPrivacyReason(_ session: SessionItem) -> SessionInheritedPrivacyReason? {
        if session.isArchived,
           let folderId = preferences.archiveAssignments[session.id],
           preferences.privateArchiveFolderIds.contains(folderId) {
            return .archiveFolder
        }
        if let wsPath = session.workspacePath,
           let normalized = AgyDataService.normalizeWorkspacePath(wsPath),
           preferences.privateWorkspacePaths.contains(normalized) {
            return .workspace
        }
        return nil
    }

    func isSessionPrivate(_ session: SessionItem) -> Bool {
        if preferences.isGlobalPrivacyEnabled { return true }
        if preferences.privateSessionIds.contains(session.id) { return true }
        return sessionInheritedPrivacyReason(session) != nil
    }

    func toggleGlobalPrivacy() {
        setGlobalPrivacyEnabled(!preferences.isGlobalPrivacyEnabled)
    }

    func setGlobalPrivacyEnabled(_ enabled: Bool) {
        guard preferences.isGlobalPrivacyEnabled != enabled else { return }
        preferences.isGlobalPrivacyEnabled = enabled
        savePreferences()
        notifyChanged()
    }

    func toggleWorkspacePrivacy(path: String) {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return }
        if preferences.privateWorkspacePaths.contains(normalized) {
            preferences.privateWorkspacePaths.remove(normalized)
        } else {
            preferences.privateWorkspacePaths.insert(normalized)
        }
        savePreferences()
        notifyChanged()
    }

    func toggleArchiveFolderPrivacy(folderId: String) {
        guard preferences.archiveFolders.contains(where: { $0.id == folderId }) else { return }
        if preferences.privateArchiveFolderIds.contains(folderId) {
            preferences.privateArchiveFolderIds.remove(folderId)
        } else {
            preferences.privateArchiveFolderIds.insert(folderId)
        }
        savePreferences()
        notifyChanged()
    }

    func toggleSessionPrivacy(id: String) {
        if preferences.privateSessionIds.contains(id) {
            preferences.privateSessionIds.remove(id)
        } else {
            preferences.privateSessionIds.insert(id)
        }
        savePreferences()
        notifyChanged()
    }

    var pomodoroConfig: PomodoroConfig {
        PomodoroConfig.clamped(
            focusMinutes: preferences.pomodoroFocusMinutes,
            shortBreakMinutes: preferences.pomodoroShortBreakMinutes,
            longBreakMinutes: preferences.pomodoroLongBreakMinutes,
            soundEnabled: preferences.pomodoroSoundEnabled
        )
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
        guard let result = agyDataService.discoverIfChanged(force: force) else {
            return false
        }
        applyDiscoveredResult(result)
        return true
    }

    func discoverExternalDataOffMain(force: Bool) -> (conversations: [DiscoveredConversation]?, trustedWorkspaces: [String])? {
        agyDataService.discoverIfChanged(force: force)
    }

    func applyDiscoveredResult(_ result: (conversations: [DiscoveredConversation]?, trustedWorkspaces: [String])) {
        trustedWorkspaces = result.trustedWorkspaces

        if let convs = result.conversations {
            // Guard: never wipe existing sessions on transient empty query when DB exists
            if !convs.isEmpty || discoveredConversations.isEmpty || !agyDataService.databaseFileExists {
                discoveredConversations = convs
            }
        }
        rebuildGroupedSessions()
        notifyChanged()
    }

    func flushPendingWrites() {
        persistenceQueue.sync {}
    }

    func selectSession(id: String?, notify: Bool = true) {
        if let id, sessionsById[id] == nil {
            return
        }
        guard selectedSessionId != id else { return }
        selectedSessionId = id
        if notify {
            notifyChanged()
        } else {
            NotificationCenter.default.post(name: .sessionStoreDidChange, object: self)
        }
    }

    func session(withId id: String?) -> SessionItem? {
        guard let id else { return nil }
        return sessionsById[id]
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
        let removedArchive = preferences.archivedIds.remove(id) != nil
        let removedAssign = preferences.archiveAssignments.removeValue(forKey: id) != nil
        let removedPrivacy = preferences.privateSessionIds.remove(id) != nil
        if removedArchive || removedAssign || removedPrivacy {
            savePreferences()
        }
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
                && resolveWorkspaceAlias(conv.workspacePath) == pending.workspacePath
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
        if preferences.archivedIds.remove(pendingId) != nil {
            preferences.archivedIds.insert(conversationId)
        }
        if let assignedFolderId = preferences.archiveAssignments.removeValue(forKey: pendingId) {
            preferences.archiveAssignments[conversationId] = assignedFolderId
        }
        if preferences.privateSessionIds.remove(pendingId) != nil {
            preferences.privateSessionIds.insert(conversationId)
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
        preferences.privateSessionIds.remove(id)
        if selectedSessionId == id {
            selectedSessionId = nil
        }
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    func unmarkDeleted(id: String) {
        unmarkDeleted(ids: [id])
    }

    func unmarkDeleted(ids: [String]) {
        guard !ids.isEmpty else { return }
        var changed = false
        for id in ids {
            if preferences.deletedIds.remove(id) != nil {
                changed = true
            }
        }
        guard changed else { return }
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    func archiveSession(id: String, folderId: String?) {
        let resolvedFolderId: String?
        if let folderId, preferences.archiveFolders.contains(where: { $0.id == folderId }) {
            resolvedFolderId = folderId
        } else {
            resolvedFolderId = nil
        }

        let alreadyArchived = preferences.archivedIds.contains(id)
        let existingFolderId = preferences.archiveAssignments[id]
        if alreadyArchived && existingFolderId == resolvedFolderId {
            return
        }

        preferences.archivedIds.insert(id)
        if let resolvedFolderId {
            preferences.archiveAssignments[id] = resolvedFolderId
        } else {
            preferences.archiveAssignments.removeValue(forKey: id)
        }
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    func unarchiveSession(id: String) {
        let removedArchive = preferences.archivedIds.remove(id) != nil
        let removedAssign = preferences.archiveAssignments.removeValue(forKey: id) != nil
        guard removedArchive || removedAssign else { return }
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    @discardableResult
    func createArchiveFolder(name: String) -> ArchiveFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folder = ArchiveFolder(
            id: UUID().uuidString,
            name: trimmed,
            createdAt: Date().timeIntervalSince1970
        )
        preferences.archiveFolders.append(folder)
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
        return folder
    }

    func renameArchiveFolder(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = preferences.archiveFolders.firstIndex(where: { $0.id == id }),
              preferences.archiveFolders[idx].name != trimmed else {
            return
        }
        preferences.archiveFolders[idx].name = trimmed
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    func deleteArchiveFolder(id: String) {
        let beforeCount = preferences.archiveFolders.count
        preferences.archiveFolders.removeAll(where: { $0.id == id })
        var changed = (preferences.archiveFolders.count != beforeCount)
        let keysToRemove = preferences.archiveAssignments.compactMap { ($0.value == id) ? $0.key : nil }
        for key in keysToRemove {
            preferences.archiveAssignments.removeValue(forKey: key)
            changed = true
        }
        if preferences.collapsedArchiveFolderIds.remove(id) != nil {
            changed = true
        }
        if preferences.privateArchiveFolderIds.remove(id) != nil {
            changed = true
        }
        guard changed else { return }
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
        preferences.collapsedWorkspacePaths.remove(normalized)
        preferences.privateWorkspacePaths.remove(normalized)
        preferences.hiddenWorkspaces.insert(normalized)
        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    func handleWorkspaceRenamed(from oldPath: String, to newPath: String) {
        guard let oldNorm = AgyDataService.normalizeWorkspacePath(oldPath),
              let newNorm = AgyDataService.normalizeWorkspacePath(newPath),
              oldNorm != newNorm else {
            return
        }

        for (key, value) in preferences.workspacePathAliases where value == oldNorm {
            if key == newNorm {
                preferences.workspacePathAliases.removeValue(forKey: key)
            } else {
                preferences.workspacePathAliases[key] = newNorm
            }
        }
        preferences.workspacePathAliases.removeValue(forKey: newNorm)
        preferences.workspacePathAliases[oldNorm] = newNorm

        preferences.hiddenWorkspaces.remove(newNorm)
        preferences.hiddenWorkspaces.insert(oldNorm)

        preferences.customWorkspaces.removeAll(where: { $0 == oldNorm })
        if !preferences.customWorkspaces.contains(newNorm) {
            preferences.customWorkspaces.append(newNorm)
        }

        for (cid, rawOv) in preferences.workspaceOverrides {
            if rawOv != "__default__",
               AgyDataService.normalizeWorkspacePath(rawOv) == oldNorm {
                preferences.workspaceOverrides[cid] = newNorm
                saveSharedOverride(cid: cid, title: nil, workspaceOverride: newNorm)
            }
        }

        if preferences.collapsedWorkspacePaths.remove(oldNorm) != nil {
            preferences.collapsedWorkspacePaths.insert(newNorm)
        }
        if preferences.privateWorkspacePaths.remove(oldNorm) != nil {
            preferences.privateWorkspacePaths.insert(newNorm)
        }

        for idx in pendingSessions.indices where pendingSessions[idx].workspacePath == oldNorm {
            pendingSessions[idx].workspacePath = newNorm
            pendingSessions[idx].originalWorkspacePath = newNorm
        }

        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
    }

    @discardableResult
    func handleWorkspaceDeleted(path: String) -> [(id: String, conversationId: String)] {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return [] }

        let folderSessions = allSessions.filter { !$0.isArchived && $0.workspacePath == normalized }
        var conversationsToClean: [(id: String, conversationId: String)] = []
        var deletedIdsSet: Set<String> = []

        for session in folderSessions {
            deletedIdsSet.insert(session.id)
            preferences.privateSessionIds.remove(session.id)
            if session.id.hasPrefix("pending-") {
                pendingSessions.removeAll(where: { $0.id == session.id })
                pendingBaselines.removeValue(forKey: session.id)
                pendingRenamedIds.remove(session.id)
                preferences.pinnedIds.remove(session.id)
            } else {
                preferences.deletedIds.insert(session.id)
                let cid = session.agyConversationId ?? session.id
                conversationsToClean.append((id: session.id, conversationId: cid))
            }
        }

        if let selected = selectedSessionId, deletedIdsSet.contains(selected) {
            selectedSessionId = nil
        }

        preferences.customWorkspaces.removeAll(where: { $0 == normalized })
        preferences.collapsedWorkspacePaths.remove(normalized)
        preferences.privateWorkspacePaths.remove(normalized)
        preferences.hiddenWorkspaces.insert(normalized)

        let aliasedSources = preferences.workspacePathAliases.compactMap { ($0.value == normalized) ? $0.key : nil }
        for source in aliasedSources {
            preferences.hiddenWorkspaces.insert(source)
            preferences.privateWorkspacePaths.remove(source)
            preferences.workspacePathAliases.removeValue(forKey: source)
        }
        preferences.workspacePathAliases.removeValue(forKey: normalized)

        savePreferences()
        rebuildGroupedSessions()
        notifyChanged()
        return conversationsToClean
    }

    func setCollapsedWorkspacePaths(_ paths: Set<String>) {
        guard preferences.collapsedWorkspacePaths != paths else { return }
        preferences.collapsedWorkspacePaths = paths
        savePreferences()
    }

    func setCollapsedArchiveFolderIds(_ ids: Set<String>) {
        guard preferences.collapsedArchiveFolderIds != ids else { return }
        preferences.collapsedArchiveFolderIds = ids
        savePreferences()
    }

    func setDefaultCardCollapsed(_ collapsed: Bool) {
        guard preferences.defaultCardCollapsed != collapsed else { return }
        preferences.defaultCardCollapsed = collapsed
        savePreferences()
    }

    func setArchiveCardCollapsed(_ collapsed: Bool) {
        guard preferences.archiveCardCollapsed != collapsed else { return }
        preferences.archiveCardCollapsed = collapsed
        savePreferences()
    }

    func setTodoFloatingCardCollapsed(_ collapsed: Bool) {
        guard preferences.todoFloatingCardCollapsed != collapsed else { return }
        preferences.todoFloatingCardCollapsed = collapsed
        savePreferences()
    }

    func setPomodoroConfig(_ config: PomodoroConfig) {
        let clamped = PomodoroConfig.clamped(
            focusMinutes: config.focusMinutes,
            shortBreakMinutes: config.shortBreakMinutes,
            longBreakMinutes: config.longBreakMinutes,
            soundEnabled: config.soundEnabled
        )
        guard preferences.pomodoroFocusMinutes != clamped.focusMinutes
            || preferences.pomodoroShortBreakMinutes != clamped.shortBreakMinutes
            || preferences.pomodoroLongBreakMinutes != clamped.longBreakMinutes
            || preferences.pomodoroSoundEnabled != clamped.soundEnabled else {
            return
        }
        preferences.pomodoroFocusMinutes = clamped.focusMinutes
        preferences.pomodoroShortBreakMinutes = clamped.shortBreakMinutes
        preferences.pomodoroLongBreakMinutes = clamped.longBreakMinutes
        preferences.pomodoroSoundEnabled = clamped.soundEnabled
        savePreferences()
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

    func adjustFontSize(_ delta: Int) {
        let next = max(9, min(28, preferences.terminalFontSize + delta))
        guard next != preferences.terminalFontSize else { return }
        preferences.presetMode = "custom"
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
        preferences.hiddenWorkspaces.remove(normalized)
        preferences.workspacePathAliases.removeValue(forKey: normalized)
        if !preferences.customWorkspaces.contains(normalized) {
            preferences.customWorkspaces.append(normalized)
        }
    }

    private func resolveWorkspaceAlias(_ rawPath: String?) -> String? {
        guard let rawPath, var current = AgyDataService.normalizeWorkspacePath(rawPath) else {
            return nil
        }
        var visited: Set<String> = [current]
        for _ in 0..<8 {
            guard let next = preferences.workspacePathAliases[current],
                  let normalizedNext = AgyDataService.normalizeWorkspacePath(next),
                  visited.insert(normalizedNext).inserted else {
                break
            }
            current = normalizedNext
        }
        return current
    }

    private func readSharedOverrides() -> [String: [String: Any]] {
        let path = sharedOverridesURL.path
        guard let attrs = try? fileManager.attributesOfItem(atPath: path) else {
            cachedSharedOverridesStamp = nil
            cachedSharedOverrides = [:]
            return [:]
        }
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let stamp = "\(Int64(mtime * 1000)):\(size)"
        if stamp == cachedSharedOverridesStamp {
            return cachedSharedOverrides
        }

        guard let data = try? Data(contentsOf: sharedOverridesURL),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var out: [String: [String: Any]] = [:]
        out.reserveCapacity(raw.count)
        for (k, v) in raw {
            if let sub = v as? [String: Any] {
                out[k] = sub
            }
        }
        cachedSharedOverridesStamp = stamp
        cachedSharedOverrides = out
        return out
    }

    private func saveSharedOverride(cid: String, title: String?, workspaceOverride: String?) {
        guard !cid.hasPrefix("pending-") else { return }
        let url = sharedOverridesURL
        let work = {
            let fm = FileManager.default
            var root: [String: Any] = [:]
            if let data = try? Data(contentsOf: url),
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

            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted]) {
                try? data.write(to: url, options: .atomic)
            }
        }
        cachedSharedOverridesStamp = nil
        if isolatedMode {
            persistenceQueue.sync(execute: work)
        } else {
            persistenceQueue.async(execute: work)
        }
    }

    private func rebuildGroupedSessions() {
        let sharedOverrides = readSharedOverrides()

        var sessions: [SessionItem] = []
        sessions.reserveCapacity(pendingSessions.count + discoveredConversations.count)
        for item in pendingSessions {
            var copy = item
            copy.isPinned = preferences.pinnedIds.contains(item.id)
            copy.isArchived = preferences.archivedIds.contains(item.id)
            sessions.append(copy)
        }

        for conv in discoveredConversations {
            if preferences.deletedIds.contains(conv.id) {
                continue
            }
            let shared = sharedOverrides[conv.id]
            let sharedTitle = (shared?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let localTitle = preferences.customTitles[conv.id]
            let title = (localTitle?.isEmpty == false ? localTitle! : (sharedTitle?.isEmpty == false ? sharedTitle! : conv.title))

            let resolvedConvWorkspace = resolveWorkspaceAlias(conv.workspacePath)
            let wsOv = preferences.workspaceOverrides[conv.id] ?? (shared?["workspace_override"] as? String)
            let isOverridden: Bool
            let effectiveWorkspace: String?
            if let wsOv, !wsOv.isEmpty {
                effectiveWorkspace = (wsOv == "__default__") ? nil : resolveWorkspaceAlias(wsOv)
                isOverridden = true
            } else {
                effectiveWorkspace = resolvedConvWorkspace
                isOverridden = false
            }

            let isPinned = preferences.pinnedIds.contains(conv.id)
            let isArchived = preferences.archivedIds.contains(conv.id)
            sessions.append(
                SessionItem(
                    id: conv.id,
                    agyConversationId: conv.id,
                    title: title,
                    workspacePath: effectiveWorkspace,
                    originalWorkspacePath: resolvedConvWorkspace,
                    isWorkspaceOverridden: isOverridden,
                    isPinned: isPinned,
                    stepCount: conv.stepCount,
                    lastModifiedAt: conv.lastModifiedAt,
                    relativeTimeText: conv.relativeTimeText,
                    isArchived: isArchived
                )
            )
        }

        var activeByWorkspace: [String: [SessionItem]] = [:]
        var defaultActive: [SessionItem] = []
        var archivedSessions: [SessionItem] = []
        var workspaceSet: Set<String> = []

        for s in sessions {
            if s.isArchived {
                archivedSessions.append(s)
                if let ws = s.workspacePath, !preferences.hiddenWorkspaces.contains(ws) {
                    workspaceSet.insert(ws)
                }
            } else if let ws = s.workspacePath {
                workspaceSet.insert(ws)
                activeByWorkspace[ws, default: []].append(s)
            } else {
                defaultActive.append(s)
            }
        }
        for ws in trustedWorkspaces {
            if let resolved = resolveWorkspaceAlias(ws), !preferences.hiddenWorkspaces.contains(resolved) {
                workspaceSet.insert(resolved)
            }
        }
        for ws in preferences.customWorkspaces where !preferences.hiddenWorkspaces.contains(ws) {
            workspaceSet.insert(ws)
        }

        var groups: [WorkspaceGroup] = workspaceSet.map { path in
            let folderName = URL(fileURLWithPath: path).lastPathComponent
            let groupSessions = sortSessions(activeByWorkspace[path] ?? [])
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

        let validFolderIds = Set(preferences.archiveFolders.map(\.id))
        var archivedByFolder: [String: [SessionItem]] = [:]
        var unfiledRaw: [SessionItem] = []
        for s in archivedSessions {
            if let fid = preferences.archiveAssignments[s.id], validFolderIds.contains(fid) {
                archivedByFolder[fid, default: []].append(s)
            } else {
                unfiledRaw.append(s)
            }
        }

        let folderGroups: [ArchiveFolderGroup] = preferences.archiveFolders.map { folder in
            ArchiveFolderGroup(folder: folder, sessions: sortSessions(archivedByFolder[folder.id] ?? []))
        }
        let unfiledSessions = sortSessions(unfiledRaw)
        let sortedDefault = sortSessions(defaultActive)

        self.workspaceGroups = groups
        self.defaultWorkspaceSessions = sortedDefault
        self.archiveFolderGroups = folderGroups
        self.unfiledArchivedSessions = unfiledSessions

        var flat: [SessionItem] = []
        flat.reserveCapacity(sessions.count)
        var byId: [String: SessionItem] = [:]
        byId.reserveCapacity(sessions.count)
        for g in groups {
            for s in g.sessions {
                flat.append(s)
                byId[s.id] = s
            }
        }
        for s in sortedDefault {
            flat.append(s)
            byId[s.id] = s
        }
        for fg in folderGroups {
            for s in fg.sessions {
                flat.append(s)
                byId[s.id] = s
            }
        }
        for s in unfiledSessions {
            flat.append(s)
            byId[s.id] = s
        }
        self.allSessions = flat
        self.sessionsById = byId

        if let selected = selectedSessionId, byId[selected] == nil {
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
        let snapshot = preferences
        let dirURL = storageDirectoryURL
        let fileURL = preferencesFileURL
        let enc = encoder
        let work = {
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            guard let data = try? enc.encode(snapshot) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
        if isolatedMode {
            persistenceQueue.sync(execute: work)
        } else {
            persistenceQueue.async(execute: work)
        }
    }

    private func ensureStorageDirectory() {
        try? fileManager.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
    }

    private func notifyChanged() {
        onChange?()
        NotificationCenter.default.post(name: .sessionStoreDidChange, object: self)
    }
}
