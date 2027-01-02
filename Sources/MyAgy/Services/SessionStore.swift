import CoreGraphics
import Foundation

extension Notification.Name {
    static let sessionStoreDidChange = Notification.Name("MyAgy.SessionStoreDidChange")
}

enum SessionInheritedPrivacyReason: Equatable {
    case workspace
    case archiveFolder
    case cloudProject
}

struct PrivacyState: Equatable {
    var isGlobalPrivacyEnabled: Bool = false
    var privateWorkspacePaths: Set<String> = []
    var privateArchiveFolderIds: Set<String> = []
    var privateCloudProjectKeys: Set<String> = []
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

    func isCloudProjectExplicitlyPrivate(_ projectKey: String) -> Bool {
        privateCloudProjectKeys.contains(projectKey)
    }

    func isCloudProjectPrivate(_ projectKey: String) -> Bool {
        isGlobalPrivacyEnabled || isCloudProjectExplicitlyPrivate(projectKey)
    }

    func isSessionExplicitlyPrivate(_ sessionId: String) -> Bool {
        privateSessionIds.contains(sessionId)
    }

    func sessionInheritedPrivacyReason(_ session: SessionItem) -> SessionInheritedPrivacyReason? {
        if session.isCloud {
            if session.cloudLaunchMode != .agentView,
               privateCloudProjectKeys.contains(session.cloudProjectKey) {
                return .cloudProject
            }
            return nil
        }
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

    private let agyDataService: AgyDataService
    private let repository: SessionPreferencesRepository
    private let isolatedMode: Bool

    private var preferences = UserPreferences()
    private var discoveredConversations: [DiscoveredConversation] = []
    private var trustedWorkspaces: [String] = []
    private var pendingSessions: [SessionItem] = []
    private var pendingRenamedIds: Set<String> = []
    private var pendingBaselines: [String: (ids: Set<String>, createdAt: Date)] = [:]
    private var adoptedConversationIds: Set<String> = []
    private var adoptedHistoryByPendingId: [String: String] = [:]

    // Privacy rollback snapshots for in-flight deletions (restored if AgyConversationCleaner fails).
    private var rollbackPrivateSessionIds: Set<String> = []
    private var rollbackWorkspacePrivacyBySessionId: [String: Set<String>] = [:]

    private(set) var workspaceGroups: [WorkspaceGroup] = []
    private(set) var defaultWorkspaceSessions: [SessionItem] = []
    private(set) var archiveFolderGroups: [ArchiveFolderGroup] = []
    private(set) var unfiledArchivedSessions: [SessionItem] = []
    private(set) var cloudProjectGroups: [CloudProjectGroup] = []
    private(set) var cloudAgentViewSession: SessionItem? = nil
    private(set) var allSessions: [SessionItem] = []
    private var sessionsById: [String: SessionItem] = [:]
    private(set) var selectedSessionId: String?

    var onChange: (() -> Void)?

    var storageDirectoryURL: URL { repository.storageDirectoryURL }
    var preferencesFileURL: URL { repository.preferencesFileURL }
    var sharedOverridesURL: URL { repository.sharedOverridesURL }

    // MARK: - Preference Accessors

    var archiveFolders: [ArchiveFolder] { preferences.archiveFolders }
    var currentTheme: AppTheme { preferences.theme.theme }
    var selectedThemeId: ThemeID { preferences.theme }
    var presetMode: String { preferences.presetMode }
    var collapsedWorkspacePaths: Set<String> { preferences.collapsedWorkspacePaths }
    var collapsedArchiveFolderIds: Set<String> { preferences.collapsedArchiveFolderIds }
    var collapsedCloudProjectKeys: Set<String> { preferences.collapsedCloudProjectKeys }
    var terminalFontSize: Int { preferences.terminalFontSize }
    var uiFontFamily: String { preferences.uiFontFamily }
    var uiFontSize: Int { preferences.uiFontSize }
    var terminalFontFamily: String { preferences.terminalFontFamily }
    var terminalWidthMode: TerminalWidthMode { preferences.terminalWidthMode }
    var terminalCustomWidth: Int { preferences.terminalCustomWidth }
    var effectiveTerminalMaxWidth: CGFloat? {
        TerminalWidthMode.resolvedMaxWidth(
            mode: preferences.terminalWidthMode,
            customWidth: preferences.terminalCustomWidth,
            presetMode: preferences.presetMode
        )
    }
    var statusBarDisplayConfig: StatusBarDisplayConfig {
        StatusBarDisplayConfig(
            showCPU: preferences.showStatusBarCPU,
            showMemory: preferences.showStatusBarMemory,
            showTemperature: preferences.showStatusBarTemperature,
            showCLIVersion: preferences.showStatusBarCLIVersion
        )
    }
    var isSidebarCollapsed: Bool { preferences.sidebarCollapsed }
    var isPinnedCardCollapsed: Bool { preferences.pinnedCardCollapsed }
    var isCloudCardCollapsed: Bool { preferences.cloudCardCollapsed }
    var isTodoFloatingCardCollapsed: Bool { preferences.todoFloatingCardCollapsed }
    var pinnedWorkspacePaths: Set<String> { preferences.pinnedWorkspacePaths }
    var isGlobalPrivacyEnabled: Bool { preferences.isGlobalPrivacyEnabled }
    var privateWorkspacePaths: Set<String> { preferences.privateWorkspacePaths }
    var privateArchiveFolderIds: Set<String> { preferences.privateArchiveFolderIds }
    var privateCloudProjectKeys: Set<String> { preferences.privateCloudProjectKeys }
    var privateSessionIds: Set<String> { preferences.privateSessionIds }
    var pendingSessionIds: [String] { pendingSessions.map(\.id) }
    var unboundCloudSessionIds: [String] {
        preferences.cloudSessions.compactMap { rec in
            guard rec.launchMode != .agentView, (rec.conversationId?.isEmpty ?? true) else { return nil }
            return rec.id
        }
    }
    var mainWindowFrame: SavedWindowFrame? { preferences.mainWindowFrame }
    var customDisplayName: String? {
        guard let trimmed = preferences.customDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    func effectiveDisplayName(fallbackAccountName: String?) -> String? {
        if let custom = customDisplayName {
            return custom
        }
        guard let trimmed = fallbackAccountName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    func setCustomDisplayName(_ rawName: String?) {
        let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalized: String? = trimmed.isEmpty ? nil : trimmed
        guard preferences.customDisplayName != normalized else { return }
        preferences.customDisplayName = normalized
        repository.savePreferences(preferences)
    }

    var isDefaultCardCollapsed: Bool {
        if let value = preferences.defaultCardCollapsed { return value }
        if !isolatedMode, let legacy = UserDefaults.standard.object(forKey: "MyAgy.defaultCardCollapsed") as? Bool {
            return legacy
        }
        return false
    }

    var isArchiveCardCollapsed: Bool {
        if let value = preferences.archiveCardCollapsed { return value }
        if !isolatedMode, let legacy = UserDefaults.standard.object(forKey: "MyAgy.archiveCardCollapsed") as? Bool {
            return legacy
        }
        return true
    }

    var pomodoroConfig: PomodoroConfig {
        PomodoroConfig.clamped(
            focusMinutes: preferences.pomodoroFocusMinutes,
            shortBreakMinutes: preferences.pomodoroShortBreakMinutes,
            longBreakMinutes: preferences.pomodoroLongBreakMinutes,
            soundEnabled: preferences.pomodoroSoundEnabled
        )
    }

    var privacyState: PrivacyState {
        PrivacyState(
            isGlobalPrivacyEnabled: preferences.isGlobalPrivacyEnabled,
            privateWorkspacePaths: preferences.privateWorkspacePaths,
            privateArchiveFolderIds: preferences.privateArchiveFolderIds,
            privateCloudProjectKeys: preferences.privateCloudProjectKeys,
            privateSessionIds: preferences.privateSessionIds,
            archiveAssignments: preferences.archiveAssignments
        )
    }

    var privacySignature: String {
        let globalPart = preferences.isGlobalPrivacyEnabled ? "1" : "0"
        let wsPart = preferences.privateWorkspacePaths.sorted().joined(separator: ",")
        let folderPart = preferences.privateArchiveFolderIds.sorted().joined(separator: ",")
        let cloudPart = preferences.privateCloudProjectKeys.sorted().joined(separator: ",")
        let sessionPart = preferences.privateSessionIds.sorted().joined(separator: ",")
        return "P:\(globalPart)|W:\(wsPart)|F:\(folderPart)|C:\(cloudPart)|S:\(sessionPart)"
    }

    // MARK: - Privacy Queries (Single Source of Truth via PrivacyState)

    func isAccountPrivate() -> Bool { privacyState.isAccountPrivate() }
    func isWorkspaceExplicitlyPrivate(_ path: String) -> Bool { privacyState.isWorkspaceExplicitlyPrivate(path) }
    func isWorkspacePrivate(_ path: String) -> Bool { privacyState.isWorkspacePrivate(path) }
    func isArchiveFolderExplicitlyPrivate(_ folderId: String) -> Bool { privacyState.isArchiveFolderExplicitlyPrivate(folderId) }
    func isArchiveFolderPrivate(_ folderId: String) -> Bool { privacyState.isArchiveFolderPrivate(folderId) }
    func isCloudProjectExplicitlyPrivate(_ key: String) -> Bool { privacyState.isCloudProjectExplicitlyPrivate(key) }
    func isCloudProjectPrivate(_ key: String) -> Bool { privacyState.isCloudProjectPrivate(key) }
    func isSessionExplicitlyPrivate(_ sessionId: String) -> Bool { privacyState.isSessionExplicitlyPrivate(sessionId) }
    func sessionInheritedPrivacyReason(_ session: SessionItem) -> SessionInheritedPrivacyReason? {
        privacyState.sessionInheritedPrivacyReason(session)
    }
    func isSessionPrivate(_ session: SessionItem) -> Bool { privacyState.isSessionPrivate(session) }

    // MARK: - Init & Lifecycle

    init(
        dataDirectoryOverride: String? = nil,
        agyDirectoryOverride: String? = nil,
        useAsyncPersistence: Bool? = nil
    ) {
        self.agyDataService = AgyDataService(agyDirectoryOverride: agyDirectoryOverride)

        let envDir = ProcessInfo.processInfo.environment["MYAGY_DATA_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isOverride = (dataDirectoryOverride?.isEmpty == false) || (envDir?.isEmpty == false)
        self.isolatedMode = isOverride

        let fm = FileManager.default
        let resolvedPath: String
        if let override = dataDirectoryOverride, !override.isEmpty {
            resolvedPath = override
        } else if let envDir, !envDir.isEmpty {
            resolvedPath = envDir
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            resolvedPath = appSupport.appendingPathComponent("MyAgy", isDirectory: true).path
        }

        let storageURL = URL(fileURLWithPath: resolvedPath, isDirectory: true)
        let overridesDir = StatuslineIPCPolicy.resolveStatuslineCacheDirectory(
            dataDirectoryOverride: isOverride ? resolvedPath : nil
        )
        let sharedOverridesURL = overridesDir.appendingPathComponent("conv_overrides.json", isDirectory: false)
        self.repository = SessionPreferencesRepository(
            storageDirectoryURL: storageURL,
            sharedOverridesURL: sharedOverridesURL,
            useAsyncPersistence: useAsyncPersistence ?? !isOverride
        )
    }

    /// Fast startup path: loads local preferences & shared overrides cache without blocking main thread on SQLite.
    func loadPreferencesOnly() {
        preferences = repository.loadPreferences()
        repository.refreshSharedOverridesFromDisk(force: true)
        rebuildGroupedSessions()
    }

    func load() {
        loadPreferencesOnly()
        reloadFromCLI(force: true)
    }

    @discardableResult
    func reloadFromCLI(force: Bool = false) -> Bool {
        repository.refreshSharedOverridesFromDisk(force: force)
        guard let result = agyDataService.discoverIfChanged(force: force) else {
            return false
        }
        applyDiscoveredResult(result)
        return true
    }

    func discoverExternalDataOffMain(force: Bool) -> (conversations: [DiscoveredConversation]?, trustedWorkspaces: [String])? {
        repository.refreshSharedOverridesFromDisk(force: force)
        return agyDataService.discoverIfChanged(force: force)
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
        repository.flushPendingWrites()
    }

    // MARK: - Selection & Lookup

    func selectSession(id: String?, notify: Bool = true) {
        if let id, sessionsById[id] == nil { return }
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

    // MARK: - Privacy Mutations

    func toggleGlobalPrivacy() {
        setGlobalPrivacyEnabled(!preferences.isGlobalPrivacyEnabled)
    }

    func setGlobalPrivacyEnabled(_ enabled: Bool) {
        guard preferences.isGlobalPrivacyEnabled != enabled else { return }
        preferences.isGlobalPrivacyEnabled = enabled
        commitPreferences(rebuild: false)
    }

    func toggleWorkspacePrivacy(path: String) {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return }
        if preferences.privateWorkspacePaths.contains(normalized) {
            preferences.privateWorkspacePaths.remove(normalized)
        } else {
            preferences.privateWorkspacePaths.insert(normalized)
        }
        commitPreferences(rebuild: false)
    }

    func toggleArchiveFolderPrivacy(folderId: String) {
        guard preferences.archiveFolders.contains(where: { $0.id == folderId }) else { return }
        if preferences.privateArchiveFolderIds.contains(folderId) {
            preferences.privateArchiveFolderIds.remove(folderId)
        } else {
            preferences.privateArchiveFolderIds.insert(folderId)
        }
        commitPreferences(rebuild: false)
    }

    func toggleSessionPrivacy(id: String) {
        if preferences.privateSessionIds.contains(id) {
            preferences.privateSessionIds.remove(id)
        } else {
            preferences.privateSessionIds.insert(id)
        }
        commitPreferences(rebuild: false)
    }

    // MARK: - Pending Sessions & Adoption

    @discardableResult
    func createNewAgySession(workspacePath: String?, title: String? = nil) -> SessionItem {
        let normalizedWorkspace = workspacePath.flatMap { AgyDataService.normalizeWorkspacePath($0) }
        if let normalizedWorkspace {
            preferences.hiddenWorkspaces.remove(normalizedWorkspace)
            preferences.workspacePathAliases.removeValue(forKey: normalizedWorkspace)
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
        commitPreferences(rebuild: true)
        return item
    }

    func removePendingSession(id: String) {
        let before = pendingSessions.count
        pendingSessions.removeAll(where: { $0.id == id })
        pendingBaselines.removeValue(forKey: id)
        pendingRenamedIds.remove(id)

        let removedPinned = preferences.pinnedIds.remove(id) != nil
        let removedOverride = preferences.workspaceOverrides.removeValue(forKey: id) != nil
        let removedArchive = preferences.archivedIds.remove(id) != nil
        let removedAssign = preferences.archiveAssignments.removeValue(forKey: id) != nil
        let removedPrivacy = preferences.privateSessionIds.remove(id) != nil
        let removedModel = preferences.sessionModels.removeValue(forKey: id) != nil

        if removedPinned || removedOverride || removedArchive || removedAssign || removedPrivacy || removedModel {
            repository.savePreferences(preferences)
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
                && !adoptedConversationIds.contains(conv.id)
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

        let migratedTitle: String? = pendingRenamedIds.contains(pendingId) ? pending.title : nil
        if let migratedTitle {
            preferences.customTitles[conversationId] = migratedTitle
        }
        let migratedWsOverride = preferences.workspaceOverrides.removeValue(forKey: pendingId)
        if let migratedWsOverride {
            preferences.workspaceOverrides[conversationId] = migratedWsOverride
        }
        if migratedTitle != nil || migratedWsOverride != nil {
            repository.updateSharedOverride(
                cid: conversationId,
                title: migratedTitle,
                workspaceOverride: migratedWsOverride
            )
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
        if let pendingModel = preferences.sessionModels.removeValue(forKey: pendingId),
           preferences.sessionModels[conversationId] == nil {
            preferences.sessionModels[conversationId] = pendingModel
        }

        pendingSessions.remove(at: idx)
        pendingBaselines.removeValue(forKey: pendingId)
        pendingRenamedIds.remove(pendingId)

        // Prevent any sibling pending session from heuristically hijacking this already-adopted conversation.
        adoptedConversationIds.insert(conversationId)
        adoptedHistoryByPendingId[pendingId] = conversationId
        for otherPid in Array(pendingBaselines.keys) {
            pendingBaselines[otherPid]?.ids.insert(conversationId)
        }

        if selectedSessionId == pendingId {
            selectedSessionId = conversationId
        }

        commitPreferences(rebuild: true)
        return true
    }

    /// Resolves a possibly-adopted pending session ID to its latest conversation ID.
    func resolveLatestSessionId(_ id: String) -> String {
        var current = id
        var visited: Set<String> = []
        while let next = adoptedHistoryByPendingId[current], visited.insert(current).inserted {
            current = next
        }
        return current
    }

    // MARK: - Cloud Sessions & Cloud Projects

    @discardableResult
    func createCloudSession(
        projectName: String? = nil,
        launchMode: CloudLaunchMode = .session,
        title: String? = nil,
        conversationId: String? = nil
    ) -> SessionItem {
        let normalizedProject = CloudSessionRecord.normalizeProjectName(projectName)
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedTitle: String
        if !cleanTitle.isEmpty {
            resolvedTitle = cleanTitle
        } else if let normalizedProject {
            resolvedTitle = "新云端会话 · \(normalizedProject)"
        } else if launchMode == .newProject {
            resolvedTitle = "新建云端项目会话"
        } else {
            resolvedTitle = "新云端会话"
        }

        let now = Date().timeIntervalSince1970
        let record = CloudSessionRecord(
            id: "cloud-\(UUID().uuidString)",
            title: resolvedTitle,
            projectName: normalizedProject,
            conversationId: conversationId,
            launchMode: launchMode,
            createdAt: now,
            lastModifiedAt: now
        )
        preferences.cloudSessions.insert(record, at: 0)
        if let normalizedProject, !preferences.cloudProjects.contains(normalizedProject) {
            preferences.cloudProjects.append(normalizedProject)
        }
        preferences.collapsedCloudProjectKeys.remove(record.projectKey)
        preferences.cloudCardCollapsed = false
        selectedSessionId = record.id
        commitPreferences(rebuild: true)
        return session(withId: record.id) ?? makeSessionItem(from: record, now: Date())
    }

    @discardableResult
    func ensureCloudAgentViewSession() -> SessionItem {
        let now = Date()
        let item = SessionItem(
            id: CloudSessionRecord.agentViewSessionId,
            agyConversationId: nil,
            title: "云端总览 (Agent View)",
            workspacePath: nil,
            originalWorkspacePath: nil,
            isWorkspaceOverridden: false,
            isPinned: false,
            stepCount: 0,
            lastModifiedAt: now,
            relativeTimeText: "刚刚",
            isArchived: false,
            isWaitingForBackgroundTask: false,
            isCloud: true,
            cloudProjectName: nil,
            cloudLaunchMode: .agentView
        )
        cloudAgentViewSession = item
        selectedSessionId = item.id
        rebuildGroupedSessions()
        notifyChanged()
        return item
    }

    func dismissCloudAgentViewSession() {
        guard cloudAgentViewSession != nil else { return }
        cloudAgentViewSession = nil
        if selectedSessionId == CloudSessionRecord.agentViewSessionId {
            selectedSessionId = nil
        }
        rebuildGroupedSessions()
        notifyChanged()
    }

    @discardableResult
    func addCloudProject(name: String) -> String? {
        guard let normalized = CloudSessionRecord.normalizeProjectName(name) else { return nil }
        if !preferences.cloudProjects.contains(normalized) {
            preferences.cloudProjects.append(normalized)
        }
        preferences.collapsedCloudProjectKeys.remove(normalized)
        preferences.cloudCardCollapsed = false
        commitPreferences(rebuild: true)
        return normalized
    }

    @discardableResult
    func renameCloudProject(oldName: String, newName: String) -> Bool {
        guard let oldNorm = CloudSessionRecord.normalizeProjectName(oldName),
              let newNorm = CloudSessionRecord.normalizeProjectName(newName),
              oldNorm != newNorm else {
            return false
        }
        var changed = false
        if let idx = preferences.cloudProjects.firstIndex(of: oldNorm) {
            if preferences.cloudProjects.contains(newNorm) {
                preferences.cloudProjects.remove(at: idx)
            } else {
                preferences.cloudProjects[idx] = newNorm
            }
            changed = true
        }
        for i in preferences.cloudSessions.indices where preferences.cloudSessions[i].projectName == oldNorm {
            preferences.cloudSessions[i].projectName = newNorm
            changed = true
        }
        if preferences.collapsedCloudProjectKeys.remove(oldNorm) != nil {
            preferences.collapsedCloudProjectKeys.insert(newNorm)
            changed = true
        }
        if preferences.privateCloudProjectKeys.remove(oldNorm) != nil {
            preferences.privateCloudProjectKeys.insert(newNorm)
            changed = true
        }
        guard changed else { return false }
        if !preferences.cloudProjects.contains(newNorm) {
            preferences.cloudProjects.append(newNorm)
        }
        commitPreferences(rebuild: true)
        return true
    }

    @discardableResult
    func removeCloudProject(key: String) -> [String] {
        let removedIds = preferences.cloudSessions
            .filter { $0.projectKey == key }
            .map(\.id)
        let removedSet = Set(removedIds)
        preferences.cloudSessions.removeAll { $0.projectKey == key }
        if key != CloudSessionRecord.defaultProjectKey {
            preferences.cloudProjects.removeAll { $0 == key }
        }
        preferences.collapsedCloudProjectKeys.remove(key)
        preferences.privateCloudProjectKeys.remove(key)
        for sid in removedIds {
            preferences.pinnedIds.remove(sid)
            preferences.privateSessionIds.remove(sid)
            preferences.sessionModels.removeValue(forKey: sid)
        }
        if let selected = selectedSessionId, removedSet.contains(selected) {
            selectedSessionId = nil
        }
        commitPreferences(rebuild: true)
        return removedIds
    }

    func removeCloudSession(id: String) {
        if id == CloudSessionRecord.agentViewSessionId {
            dismissCloudAgentViewSession()
            return
        }
        let before = preferences.cloudSessions.count
        preferences.cloudSessions.removeAll { $0.id == id }
        guard preferences.cloudSessions.count != before else { return }
        preferences.pinnedIds.remove(id)
        preferences.privateSessionIds.remove(id)
        preferences.sessionModels.removeValue(forKey: id)
        if selectedSessionId == id {
            selectedSessionId = nil
        }
        commitPreferences(rebuild: true)
    }

    @discardableResult
    func bindCloudConversationId(sessionId: String, conversationId: String, modelId: String? = nil) -> Bool {
        let cleanCid = conversationId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCid.isEmpty,
              let idx = preferences.cloudSessions.firstIndex(where: { $0.id == sessionId }) else {
            return false
        }
        let existingCid = preferences.cloudSessions[idx].conversationId
        var changed = false
        if existingCid != cleanCid {
            preferences.cloudSessions[idx].conversationId = cleanCid
            preferences.cloudSessions[idx].lastModifiedAt = Date().timeIntervalSince1970
            if preferences.cloudSessions[idx].launchMode == .newProject {
                preferences.cloudSessions[idx].launchMode = .session
            }
            changed = true
        }
        if let cleanModel = AgyDataService.sanitizeModelSpec(modelId) {
            if preferences.sessionModels[cleanCid] != cleanModel {
                preferences.sessionModels[cleanCid] = cleanModel
                changed = true
            }
        }
        guard changed else { return false }
        commitPreferences(rebuild: true)
        return true
    }

    func toggleCloudProjectPrivacy(key: String) {
        if preferences.privateCloudProjectKeys.contains(key) {
            preferences.privateCloudProjectKeys.remove(key)
        } else {
            preferences.privateCloudProjectKeys.insert(key)
        }
        commitPreferences(rebuild: false)
    }

    // MARK: - Session Mutations

    func renameSession(id: String, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cloudIdx = preferences.cloudSessions.firstIndex(where: { $0.id == id }) {
            let fallback: String
            if let proj = preferences.cloudSessions[cloudIdx].projectName {
                fallback = "云端会话 · \(proj)"
            } else {
                fallback = "云端会话"
            }
            preferences.cloudSessions[cloudIdx].title = trimmed.isEmpty ? fallback : trimmed
            preferences.cloudSessions[cloudIdx].lastModifiedAt = Date().timeIntervalSince1970
            commitPreferences(rebuild: true)
            return
        }
        if let idx = pendingSessions.firstIndex(where: { $0.id == id }) {
            if !trimmed.isEmpty {
                pendingSessions[idx].title = trimmed
                pendingRenamedIds.insert(id)
            }
            rebuildGroupedSessions()
            notifyChanged()
            return
        }

        if trimmed.isEmpty {
            preferences.customTitles.removeValue(forKey: id)
        } else {
            preferences.customTitles[id] = trimmed
        }
        repository.updateSharedOverride(cid: id, title: trimmed, workspaceOverride: nil)
        commitPreferences(rebuild: true)
    }

    func toggleMoveToDefaultWorkspace(id: String) {
        guard let item = session(withId: id) else { return }
        if item.isWorkspaceOverridden {
            preferences.workspaceOverrides.removeValue(forKey: id)
            repository.updateSharedOverride(cid: id, title: nil, workspaceOverride: "")
        } else if item.workspacePath != nil {
            preferences.workspaceOverrides[id] = "__default__"
            repository.updateSharedOverride(cid: id, title: nil, workspaceOverride: "__default__")
        } else {
            return
        }
        commitPreferences(rebuild: true)
    }

    func isWorkspacePinned(_ path: String) -> Bool {
        guard let norm = AgyDataService.normalizeWorkspacePath(path) else { return false }
        return preferences.pinnedWorkspacePaths.contains(norm)
    }

    func toggleWorkspacePin(path: String) {
        guard let norm = AgyDataService.normalizeWorkspacePath(path) else { return }
        if preferences.pinnedWorkspacePaths.contains(norm) {
            preferences.pinnedWorkspacePaths.remove(norm)
        } else {
            preferences.pinnedWorkspacePaths.insert(norm)
        }
        commitPreferences(rebuild: true)
    }

    func togglePin(id: String) {
        if preferences.pinnedIds.contains(id) {
            preferences.pinnedIds.remove(id)
        } else {
            preferences.pinnedIds.insert(id)
        }
        commitPreferences(rebuild: true)
    }

    func markDeleted(id: String) {
        let deletedWorkspacePath = session(withId: id)?.workspacePath
        preferences.deletedIds.insert(id)
        if preferences.privateSessionIds.remove(id) != nil {
            rollbackPrivateSessionIds.insert(id)
        }
        if let ws = deletedWorkspacePath {
            let hasOtherActive = allSessions.contains { !$0.isArchived && $0.id != id && $0.workspacePath == ws }
            if !hasOtherActive {
                preferences.customWorkspaces.removeAll(where: { $0 == ws })
            }
        }
        if selectedSessionId == id {
            selectedSessionId = nil
        }
        commitPreferences(rebuild: true)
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
                if rollbackPrivateSessionIds.remove(id) != nil {
                    preferences.privateSessionIds.insert(id)
                }
                if let wsPaths = rollbackWorkspacePrivacyBySessionId.removeValue(forKey: id) {
                    preferences.privateWorkspacePaths.formUnion(wsPaths)
                    preferences.hiddenWorkspaces.subtract(wsPaths)
                }
            }
        }
        guard changed else { return }
        commitPreferences(rebuild: true)
    }

    /// Called after AgyConversationCleaner confirms permanent deletion; purges rollback snapshots and orphan metadata.
    func confirmDeleted(ids: [String]) {
        guard !ids.isEmpty else { return }
        var prefsChanged = false
        for id in ids {
            rollbackPrivateSessionIds.remove(id)
            rollbackWorkspacePrivacyBySessionId.removeValue(forKey: id)
            if preferences.pinnedIds.remove(id) != nil { prefsChanged = true }
            if preferences.archivedIds.remove(id) != nil { prefsChanged = true }
            if preferences.archiveAssignments.removeValue(forKey: id) != nil { prefsChanged = true }
            if preferences.customTitles.removeValue(forKey: id) != nil { prefsChanged = true }
            if preferences.workspaceOverrides.removeValue(forKey: id) != nil { prefsChanged = true }
            if preferences.sessionModels.removeValue(forKey: id) != nil { prefsChanged = true }
        }
        if prefsChanged {
            repository.savePreferences(preferences)
        }
    }

    // MARK: - Archive Management

    func archiveSession(id: String, folderId: String?) {
        let resolvedFolderId: String? = {
            if let folderId, preferences.archiveFolders.contains(where: { $0.id == folderId }) {
                return folderId
            }
            return nil
        }()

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
        commitPreferences(rebuild: true)
    }

    func unarchiveSession(id: String) {
        let targetSession = session(withId: id)
        let removedArchive = preferences.archivedIds.remove(id) != nil
        let removedAssign = preferences.archiveAssignments.removeValue(forKey: id) != nil
        guard removedArchive || removedAssign else { return }

        if let rawWs = targetSession?.workspacePath,
           let ws = AgyDataService.normalizeWorkspacePath(rawWs) {
            if WorkspaceFileService.directoryExists(at: ws) {
                preferences.hiddenWorkspaces.remove(ws)
            } else {
                preferences.workspaceOverrides[id] = "__default__"
                repository.updateSharedOverride(cid: id, title: nil, workspaceOverride: "__default__")
            }
        }

        commitPreferences(rebuild: true)
    }

    @discardableResult
    func archiveWorkspace(path: String) -> ArchiveFolder? {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return nil }

        let folder: ArchiveFolder
        if let existing = preferences.archiveFolders.first(where: {
            guard let src = $0.sourceWorkspacePath else { return false }
            return AgyDataService.normalizeWorkspacePath(src) == normalized
        }) {
            folder = existing
        } else {
            let rawName = URL(fileURLWithPath: normalized).lastPathComponent
            let folderName = rawName.isEmpty ? normalized : rawName
            let created = ArchiveFolder(
                id: UUID().uuidString,
                name: folderName,
                createdAt: Date().timeIntervalSince1970,
                sourceWorkspacePath: normalized
            )
            preferences.archiveFolders.append(created)
            folder = created
        }

        let workspaceSessions = allSessions.filter { !$0.isArchived && $0.workspacePath == normalized }
        for session in workspaceSessions {
            preferences.archivedIds.insert(session.id)
            preferences.archiveAssignments[session.id] = folder.id
        }

        preferences.hiddenWorkspaces.insert(normalized)
        preferences.customWorkspaces.removeAll(where: { $0 == normalized })
        preferences.collapsedWorkspacePaths.remove(normalized)
        preferences.pinnedWorkspacePaths.remove(normalized)

        if preferences.privateWorkspacePaths.remove(normalized) != nil {
            preferences.privateArchiveFolderIds.insert(folder.id)
        }

        commitPreferences(rebuild: true)
        return folder
    }

    func unarchiveFolder(id: String) {
        guard let folder = preferences.archiveFolders.first(where: { $0.id == id }) else { return }
        let folderSessions = archiveFolderGroups.first(where: { $0.folder.id == id })?.sessions ?? []
        let normalizedSource = folder.sourceWorkspacePath.flatMap { AgyDataService.normalizeWorkspacePath($0) }

        // User-created virtual folder with no sessions is a no-op.
        if normalizedSource == nil && folderSessions.isEmpty {
            return
        }

        var liveWorkspaces = Set(
            workspaceGroups
                .map(\.path)
                .filter { !preferences.hiddenWorkspaces.contains($0) && WorkspaceFileService.directoryExists(at: $0) }
        )

        let canRestoreToWorkspace: (String) -> Bool = { ws in
            liveWorkspaces.contains(ws)
                || (!self.preferences.hiddenWorkspaces.contains(ws) && WorkspaceFileService.directoryExists(at: ws))
        }

        var overrideBatch: [SharedOverrideMutation] = []

        if let sourcePath = normalizedSource {
            let sourceExists = WorkspaceFileService.directoryExists(at: sourcePath)
            if sourceExists {
                preferences.hiddenWorkspaces.remove(sourcePath)
                if !preferences.customWorkspaces.contains(sourcePath) {
                    preferences.customWorkspaces.append(sourcePath)
                }
                if preferences.privateArchiveFolderIds.contains(folder.id) {
                    preferences.privateWorkspacePaths.insert(sourcePath)
                }
                liveWorkspaces.insert(sourcePath)
            }

            for session in folderSessions {
                preferences.archivedIds.remove(session.id)
                preferences.archiveAssignments.removeValue(forKey: session.id)

                let sessionWs = session.workspacePath.flatMap { AgyDataService.normalizeWorkspacePath($0) }
                let origWs = session.originalWorkspacePath.flatMap { AgyDataService.normalizeWorkspacePath($0) }
                let belongsToSource = (sessionWs == sourcePath) || (session.isWorkspaceOverridden && origWs == sourcePath)

                if belongsToSource {
                    if sourceExists {
                        if preferences.workspaceOverrides[session.id] == "__default__" || session.isWorkspaceOverridden {
                            preferences.workspaceOverrides.removeValue(forKey: session.id)
                            overrideBatch.append(SharedOverrideMutation(cid: session.id, title: nil, workspaceOverride: ""))
                        }
                    } else {
                        preferences.workspaceOverrides[session.id] = "__default__"
                        overrideBatch.append(SharedOverrideMutation(cid: session.id, title: nil, workspaceOverride: "__default__"))
                    }
                } else if let ws = sessionWs {
                    if !canRestoreToWorkspace(ws) {
                        preferences.workspaceOverrides[session.id] = "__default__"
                        overrideBatch.append(SharedOverrideMutation(cid: session.id, title: nil, workspaceOverride: "__default__"))
                    }
                }
            }
        } else {
            for session in folderSessions {
                preferences.archivedIds.remove(session.id)
                preferences.archiveAssignments.removeValue(forKey: session.id)

                if let ws = session.workspacePath.flatMap({ AgyDataService.normalizeWorkspacePath($0) }),
                   !canRestoreToWorkspace(ws) {
                    preferences.workspaceOverrides[session.id] = "__default__"
                    overrideBatch.append(SharedOverrideMutation(cid: session.id, title: nil, workspaceOverride: "__default__"))
                }
            }
        }

        preferences.archiveFolders.removeAll(where: { $0.id == id })
        let remainingKeys = preferences.archiveAssignments.compactMap { ($0.value == id) ? $0.key : nil }
        for key in remainingKeys {
            preferences.archiveAssignments.removeValue(forKey: key)
        }
        preferences.collapsedArchiveFolderIds.remove(id)
        preferences.privateArchiveFolderIds.remove(id)

        if !overrideBatch.isEmpty {
            repository.updateSharedOverrides(overrideBatch)
        }
        commitPreferences(rebuild: true)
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
        commitPreferences(rebuild: true)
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
        commitPreferences(rebuild: true)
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
        if preferences.collapsedArchiveFolderIds.remove(id) != nil { changed = true }
        if preferences.privateArchiveFolderIds.remove(id) != nil { changed = true }
        guard changed else { return }
        commitPreferences(rebuild: true)
    }

    // MARK: - Workspace Management & Alias Chains

    func addCustomWorkspace(path: String) {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return }
        addCustomWorkspaceInternal(normalized)
        commitPreferences(rebuild: true)
    }

    func removeCustomWorkspace(path: String) {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return }
        preferences.customWorkspaces.removeAll(where: { $0 == normalized })
        preferences.collapsedWorkspacePaths.remove(normalized)
        preferences.privateWorkspacePaths.remove(normalized)
        preferences.pinnedWorkspacePaths.remove(normalized)
        preferences.hiddenWorkspaces.insert(normalized)
        commitPreferences(rebuild: true)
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

        var overrideBatch: [SharedOverrideMutation] = []
        for (cid, rawOv) in preferences.workspaceOverrides {
            if rawOv != "__default__",
               AgyDataService.normalizeWorkspacePath(rawOv) == oldNorm {
                preferences.workspaceOverrides[cid] = newNorm
                overrideBatch.append(SharedOverrideMutation(cid: cid, title: nil, workspaceOverride: newNorm))
            }
        }
        if !overrideBatch.isEmpty {
            repository.updateSharedOverrides(overrideBatch)
        }

        if preferences.collapsedWorkspacePaths.remove(oldNorm) != nil {
            preferences.collapsedWorkspacePaths.insert(newNorm)
        }
        if preferences.privateWorkspacePaths.remove(oldNorm) != nil {
            preferences.privateWorkspacePaths.insert(newNorm)
        }
        if preferences.pinnedWorkspacePaths.remove(oldNorm) != nil {
            preferences.pinnedWorkspacePaths.insert(newNorm)
        }

        for idx in preferences.archiveFolders.indices {
            if let src = preferences.archiveFolders[idx].sourceWorkspacePath,
               AgyDataService.normalizeWorkspacePath(src) == oldNorm {
                preferences.archiveFolders[idx].sourceWorkspacePath = newNorm
            }
        }

        for idx in pendingSessions.indices where pendingSessions[idx].originalWorkspacePath == oldNorm || pendingSessions[idx].workspacePath == oldNorm {
            if pendingSessions[idx].workspacePath == oldNorm {
                pendingSessions[idx].workspacePath = newNorm
            }
            if pendingSessions[idx].originalWorkspacePath == oldNorm {
                pendingSessions[idx].originalWorkspacePath = newNorm
            }
        }

        commitPreferences(rebuild: true)
    }

    @discardableResult
    func handleWorkspaceDeleted(path: String) -> [(id: String, conversationId: String)] {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return [] }

        let folderSessions = allSessions.filter { !$0.isArchived && $0.workspacePath == normalized }
        var conversationsToClean: [(id: String, conversationId: String)] = []
        var deletedIdsSet: Set<String> = []

        var removedWorkspacePrivacy: Set<String> = []
        if preferences.privateWorkspacePaths.remove(normalized) != nil {
            removedWorkspacePrivacy.insert(normalized)
        }
        let aliasedSources = preferences.workspacePathAliases.compactMap { ($0.value == normalized) ? $0.key : nil }
        for source in aliasedSources {
            preferences.hiddenWorkspaces.insert(source)
            if preferences.privateWorkspacePaths.remove(source) != nil {
                removedWorkspacePrivacy.insert(source)
            }
            preferences.workspacePathAliases.removeValue(forKey: source)
        }
        preferences.workspacePathAliases.removeValue(forKey: normalized)

        for session in folderSessions {
            deletedIdsSet.insert(session.id)
            let wasSessionPrivate = (preferences.privateSessionIds.remove(session.id) != nil)
            if session.id.hasPrefix("pending-") {
                pendingSessions.removeAll(where: { $0.id == session.id })
                pendingBaselines.removeValue(forKey: session.id)
                pendingRenamedIds.remove(session.id)
                preferences.pinnedIds.remove(session.id)
                preferences.workspaceOverrides.removeValue(forKey: session.id)
                preferences.sessionModels.removeValue(forKey: session.id)
            } else {
                preferences.deletedIds.insert(session.id)
                if wasSessionPrivate {
                    rollbackPrivateSessionIds.insert(session.id)
                }
                if !removedWorkspacePrivacy.isEmpty {
                    rollbackWorkspacePrivacyBySessionId[session.id] = removedWorkspacePrivacy
                }
                let cid = session.agyConversationId ?? session.id
                conversationsToClean.append((id: session.id, conversationId: cid))
            }
        }

        if let selected = selectedSessionId, deletedIdsSet.contains(selected) {
            selectedSessionId = nil
        }

        preferences.customWorkspaces.removeAll(where: { $0 == normalized })
        preferences.collapsedWorkspacePaths.remove(normalized)
        preferences.pinnedWorkspacePaths.remove(normalized)
        preferences.hiddenWorkspaces.insert(normalized)

        commitPreferences(rebuild: true)
        return conversationsToClean
    }

    // MARK: - Window Frame & Per-Session Models

    func setMainWindowFrame(_ frame: SavedWindowFrame) {
        guard frame.isValid else { return }
        if let cur = preferences.mainWindowFrame,
           abs(cur.x - frame.x) < 0.5,
           abs(cur.y - frame.y) < 0.5,
           abs(cur.width - frame.width) < 0.5,
           abs(cur.height - frame.height) < 0.5 {
            return
        }
        preferences.mainWindowFrame = frame
        repository.savePreferences(preferences)
    }

    func recordedModel(forSessionId id: String) -> String? {
        AgyDataService.sanitizeModelSpec(preferences.sessionModels[id])
    }

    func setSessionModel(id: String, model: String?) {
        guard let clean = AgyDataService.sanitizeModelSpec(model) else { return }
        let key = session(withId: id)?.agyConversationId ?? id
        let needsKeyUpdate = (preferences.sessionModels[key] != clean)
        let needsStaleRemoval = (key != id && preferences.sessionModels[id] != nil)
        guard needsKeyUpdate || needsStaleRemoval else { return }
        preferences.sessionModels[key] = clean
        if key != id {
            preferences.sessionModels.removeValue(forKey: id)
        }
        repository.savePreferences(preferences)
    }

    func resolveLaunchModel(
        for session: SessionItem,
        cacheDirectoryOverride: String? = nil
    ) -> String? {
        if let cid = session.agyConversationId, !cid.isEmpty {
            if let liveModel = AgyDataService.sanitizeModelSpec(
                SessionActivityReader.conversationState(
                    conversationId: cid,
                    cacheDirectoryOverride: cacheDirectoryOverride
                )?.modelId
            ) {
                setSessionModel(id: cid, model: liveModel)
                return liveModel
            }
            if let saved = AgyDataService.sanitizeModelSpec(preferences.sessionModels[cid]) {
                return saved
            }
            if let transcriptModel = agyDataService.loadLastConversationModelFromTranscript(conversationId: cid) {
                setSessionModel(id: cid, model: transcriptModel)
                return transcriptModel
            }
        }
        if let savedById = AgyDataService.sanitizeModelSpec(preferences.sessionModels[session.id]) {
            return savedById
        }
        if session.id.hasPrefix("pending-"),
           let pendingModel = AgyDataService.sanitizeModelSpec(
               PendingSessionMapReader.entry(
                   forPendingId: session.id,
                   cacheDirectoryOverride: cacheDirectoryOverride
               )?.modelId
           ) {
            setSessionModel(id: session.id, model: pendingModel)
            return pendingModel
        }
        if let defaultModel = agyDataService.loadDefaultModelFromSettings() {
            setSessionModel(id: session.agyConversationId ?? session.id, model: defaultModel)
            return defaultModel
        }
        return nil
    }

    // MARK: - UI & Appearance Preferences

    func setCollapsedWorkspacePaths(_ paths: Set<String>) {
        guard preferences.collapsedWorkspacePaths != paths else { return }
        preferences.collapsedWorkspacePaths = paths
        repository.savePreferences(preferences)
    }

    func setCollapsedArchiveFolderIds(_ ids: Set<String>) {
        guard preferences.collapsedArchiveFolderIds != ids else { return }
        preferences.collapsedArchiveFolderIds = ids
        repository.savePreferences(preferences)
    }

    func setCollapsedCloudProjectKeys(_ keys: Set<String>) {
        guard preferences.collapsedCloudProjectKeys != keys else { return }
        preferences.collapsedCloudProjectKeys = keys
        repository.savePreferences(preferences)
    }

    func setPinnedCardCollapsed(_ collapsed: Bool) {
        guard preferences.pinnedCardCollapsed != collapsed else { return }
        preferences.pinnedCardCollapsed = collapsed
        repository.savePreferences(preferences)
    }

    func setCloudCardCollapsed(_ collapsed: Bool) {
        guard preferences.cloudCardCollapsed != collapsed else { return }
        preferences.cloudCardCollapsed = collapsed
        repository.savePreferences(preferences)
    }

    func setDefaultCardCollapsed(_ collapsed: Bool) {
        guard preferences.defaultCardCollapsed != collapsed else { return }
        preferences.defaultCardCollapsed = collapsed
        repository.savePreferences(preferences)
    }

    func setArchiveCardCollapsed(_ collapsed: Bool) {
        guard preferences.archiveCardCollapsed != collapsed else { return }
        preferences.archiveCardCollapsed = collapsed
        repository.savePreferences(preferences)
    }

    func setSidebarCollapsed(_ collapsed: Bool) {
        guard preferences.sidebarCollapsed != collapsed else { return }
        preferences.sidebarCollapsed = collapsed
        repository.savePreferences(preferences)
    }

    func setTodoFloatingCardCollapsed(_ collapsed: Bool) {
        guard preferences.todoFloatingCardCollapsed != collapsed else { return }
        preferences.todoFloatingCardCollapsed = collapsed
        repository.savePreferences(preferences)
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
        repository.savePreferences(preferences)
    }

    func setTheme(_ themeId: ThemeID) {
        preferences.presetMode = "custom"
        preferences.theme = themeId
        commitPreferences(rebuild: false)
    }

    func setPresetMode(_ mode: String) {
        preferences.presetMode = (mode == "default") ? "default" : "custom"
        commitPreferences(rebuild: false)
    }

    func adjustFontSize(_ delta: Int) {
        let next = max(9, min(28, preferences.terminalFontSize + delta))
        guard next != preferences.terminalFontSize else { return }
        preferences.presetMode = "custom"
        preferences.terminalFontSize = next
        commitPreferences(rebuild: false)
    }

    func setUIFontFamily(_ family: String) {
        preferences.presetMode = "custom"
        preferences.uiFontFamily = family
        commitPreferences(rebuild: false)
    }

    func adjustUIFontSize(_ delta: Int) {
        let next = max(11, min(16, preferences.uiFontSize + delta))
        guard next != preferences.uiFontSize else { return }
        preferences.presetMode = "custom"
        preferences.uiFontSize = next
        commitPreferences(rebuild: false)
    }

    func setTerminalFontFamily(_ family: String) {
        preferences.presetMode = "custom"
        preferences.terminalFontFamily = family
        commitPreferences(rebuild: false)
    }

    func setShowStatusBarCPU(_ show: Bool) {
        guard preferences.showStatusBarCPU != show else { return }
        preferences.showStatusBarCPU = show
        repository.savePreferences(preferences)
    }

    func setShowStatusBarMemory(_ show: Bool) {
        guard preferences.showStatusBarMemory != show else { return }
        preferences.showStatusBarMemory = show
        repository.savePreferences(preferences)
    }

    func setShowStatusBarTemperature(_ show: Bool) {
        guard preferences.showStatusBarTemperature != show else { return }
        preferences.showStatusBarTemperature = show
        repository.savePreferences(preferences)
    }

    func setShowStatusBarCLIVersion(_ show: Bool) {
        guard preferences.showStatusBarCLIVersion != show else { return }
        preferences.showStatusBarCLIVersion = show
        repository.savePreferences(preferences)
    }

    func setTerminalWidthMode(_ mode: TerminalWidthMode) {
        preferences.presetMode = "custom"
        preferences.terminalWidthMode = mode
        if let fixed = mode.presetWidth {
            preferences.terminalCustomWidth = TerminalWidthMode.clampedCustomWidth(fixed)
        }
        commitPreferences(rebuild: false)
    }

    func setTerminalCustomWidth(_ width: Int) {
        let clamped = TerminalWidthMode.clampedCustomWidth(width)
        preferences.presetMode = "custom"
        preferences.terminalWidthMode = .custom
        preferences.terminalCustomWidth = clamped
        commitPreferences(rebuild: false)
    }

    // MARK: - Private Grouping & Helpers

    private func commitPreferences(rebuild: Bool) {
        repository.savePreferences(preferences)
        if rebuild {
            rebuildGroupedSessions()
        }
        notifyChanged()
    }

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

    private func rebuildGroupedSessions() {
        let sharedOverrides = repository.currentSharedOverrides()

        var sessions: [SessionItem] = []
        sessions.reserveCapacity(pendingSessions.count + discoveredConversations.count)
        for item in pendingSessions {
            var copy = item
            copy.isPinned = preferences.pinnedIds.contains(item.id)
            copy.isArchived = preferences.archivedIds.contains(item.id)
            if let wsOv = preferences.workspaceOverrides[item.id], !wsOv.isEmpty {
                copy.workspacePath = (wsOv == "__default__") ? nil : resolveWorkspaceAlias(wsOv)
                copy.isWorkspaceOverridden = true
            } else {
                copy.workspacePath = item.originalWorkspacePath
                copy.isWorkspaceOverridden = false
            }
            sessions.append(copy)
        }

        for conv in discoveredConversations {
            if preferences.deletedIds.contains(conv.id) { continue }
            let shared = sharedOverrides[conv.id]
            let localTitle = preferences.customTitles[conv.id]
            let title: String
            if let localTitle, !localTitle.isEmpty {
                title = localTitle
            } else if let sharedTitle = shared?.title, !sharedTitle.isEmpty {
                title = sharedTitle
            } else {
                title = conv.title
            }

            let resolvedConvWorkspace = resolveWorkspaceAlias(conv.workspacePath)
            let wsOv = preferences.workspaceOverrides[conv.id] ?? shared?.workspaceOverride
            let isOverridden: Bool
            let effectiveWorkspace: String?
            if let wsOv, !wsOv.isEmpty {
                effectiveWorkspace = (wsOv == "__default__") ? nil : resolveWorkspaceAlias(wsOv)
                isOverridden = true
            } else {
                effectiveWorkspace = resolvedConvWorkspace
                isOverridden = false
            }

            sessions.append(
                SessionItem(
                    id: conv.id,
                    agyConversationId: conv.id,
                    title: title,
                    workspacePath: effectiveWorkspace,
                    originalWorkspacePath: resolvedConvWorkspace,
                    isWorkspaceOverridden: isOverridden,
                    isPinned: preferences.pinnedIds.contains(conv.id),
                    stepCount: conv.stepCount,
                    lastModifiedAt: conv.lastModifiedAt,
                    relativeTimeText: conv.relativeTimeText,
                    isArchived: preferences.archivedIds.contains(conv.id),
                    isWaitingForBackgroundTask: conv.notFullyIdle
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
            } else if let ws = s.workspacePath {
                workspaceSet.insert(ws)
                activeByWorkspace[ws, default: []].append(s)
            } else {
                defaultActive.append(s)
            }
        }
        // Only keep explicitly added customWorkspaces that still have active sessions or exist on disk.
        // Do not inject empty workspaces from CLI's historical trustedWorkspaces or archived-only sessions.
        for ws in preferences.customWorkspaces where !preferences.hiddenWorkspaces.contains(ws) {
            if activeByWorkspace[ws] != nil || WorkspaceFileService.directoryExists(at: ws) {
                workspaceSet.insert(ws)
            }
        }

        // Compute true latest activity per workspace (max across all sessions, not sessions.first which may be an old pinned session).
        var decoratedGroups: [(group: WorkspaceGroup, latestAt: Date)] = workspaceSet.map { path in
            let folderName = URL(fileURLWithPath: path).lastPathComponent
            let groupSessions = sortSessions(activeByWorkspace[path] ?? [])
            let latestAt = groupSessions.map(\.lastModifiedAt).max() ?? .distantPast
            let group = WorkspaceGroup(
                path: path,
                name: folderName.isEmpty ? path : folderName,
                displayPath: SessionItem.abbreviatePath(path),
                sessions: groupSessions,
                isPinned: preferences.pinnedWorkspacePaths.contains(path)
            )
            return (group, latestAt)
        }

        decoratedGroups.sort { lhs, rhs in
            if lhs.latestAt != rhs.latestAt {
                return lhs.latestAt > rhs.latestAt
            }
            if lhs.group.sessions.isEmpty != rhs.group.sessions.isEmpty {
                return !lhs.group.sessions.isEmpty
            }
            return lhs.group.name.localizedCaseInsensitiveCompare(rhs.group.name) == .orderedAscending
        }
        let groups = decoratedGroups.map(\.group)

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
        let rebuiltCloudGroups = buildCloudProjectGroups(now: Date())

        self.workspaceGroups = groups
        self.defaultWorkspaceSessions = sortedDefault
        self.archiveFolderGroups = folderGroups
        self.unfiledArchivedSessions = unfiledSessions
        self.cloudProjectGroups = rebuiltCloudGroups

        var flat: [SessionItem] = []
        let cloudSessionsFlat = rebuiltCloudGroups.flatMap(\.sessions)
        let agentViewExtra: [SessionItem] = cloudAgentViewSession.map { [$0] } ?? []
        flat.reserveCapacity(sessions.count + cloudSessionsFlat.count + agentViewExtra.count)
        var byId: [String: SessionItem] = [:]
        byId.reserveCapacity(sessions.count + cloudSessionsFlat.count + agentViewExtra.count)
        for s in groups.flatMap(\.sessions)
            + sortedDefault
            + folderGroups.flatMap(\.sessions)
            + unfiledSessions
            + cloudSessionsFlat
            + agentViewExtra {
            flat.append(s)
            byId[s.id] = s
        }
        self.allSessions = flat
        self.sessionsById = byId

        if let selected = selectedSessionId, byId[selected] == nil {
            selectedSessionId = nil
        }
    }

    private func makeSessionItem(from record: CloudSessionRecord, now: Date) -> SessionItem {
        let modified = Date(timeIntervalSince1970: record.lastModifiedAt)
        return SessionItem(
            id: record.id,
            agyConversationId: record.conversationId,
            title: record.title,
            workspacePath: nil,
            originalWorkspacePath: nil,
            isWorkspaceOverridden: false,
            isPinned: preferences.pinnedIds.contains(record.id),
            stepCount: 0,
            lastModifiedAt: modified,
            relativeTimeText: SessionItem.relativeText(for: modified, now: now),
            isArchived: false,
            isWaitingForBackgroundTask: false,
            isCloud: true,
            cloudProjectName: record.projectName,
            cloudLaunchMode: record.launchMode
        )
    }

    private func buildCloudProjectGroups(now: Date) -> [CloudProjectGroup] {
        var sessionsByKey: [String: [SessionItem]] = [:]
        var projectKeys: [String] = []
        var seenKeys: Set<String> = []

        for record in preferences.cloudSessions {
            let item = makeSessionItem(from: record, now: now)
            let key = record.projectKey
            sessionsByKey[key, default: []].append(item)
            if seenKeys.insert(key).inserted {
                projectKeys.append(key)
            }
        }
        for proj in preferences.cloudProjects {
            if let norm = CloudSessionRecord.normalizeProjectName(proj),
               seenKeys.insert(norm).inserted {
                projectKeys.append(norm)
            }
        }

        let decorated: [(group: CloudProjectGroup, latestAt: Date)] = projectKeys.map { key in
            let items = sortSessions(sessionsByKey[key] ?? [])
            let latestAt = items.map(\.lastModifiedAt).max() ?? .distantPast
            let isDefault = (key == CloudSessionRecord.defaultProjectKey)
            let group = CloudProjectGroup(
                key: key,
                name: isDefault ? CloudSessionRecord.defaultProjectDisplayName : key,
                projectName: isDefault ? nil : key,
                sessions: items
            )
            return (group, latestAt)
        }

        return decorated.sorted { lhs, rhs in
            if lhs.group.isDefaultProject != rhs.group.isDefaultProject {
                return lhs.group.isDefaultProject
            }
            if lhs.latestAt != rhs.latestAt {
                return lhs.latestAt > rhs.latestAt
            }
            if lhs.group.sessions.isEmpty != rhs.group.sessions.isEmpty {
                return !lhs.group.sessions.isEmpty
            }
            return lhs.group.name.localizedCaseInsensitiveCompare(rhs.group.name) == .orderedAscending
        }.map(\.group)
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

    private func notifyChanged() {
        onChange?()
        NotificationCenter.default.post(name: .sessionStoreDidChange, object: self)
    }
}
