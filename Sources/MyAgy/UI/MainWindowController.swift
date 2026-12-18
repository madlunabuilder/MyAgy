import AppKit
import SwiftTerm

final class MainWindowController: NSWindowController, NSWindowDelegate, SidebarViewControllerDelegate, TerminalWorkspaceViewControllerDelegate {
    private let sessionStore: SessionStore
    private let terminalManager: TerminalSessionManager
    private let metricsStore: TokenMetricsStore
    private let toolboxContainer: ToolboxContainer

    private let splitViewController = NSSplitViewController()
    private let containerController: MainContainerViewController
    private let sidebarController = SidebarViewController()
    private let workspaceController = TerminalWorkspaceViewController()
    private let inspectorState = RightInspectorState()
    private let inspectorController: RightInspectorViewController
    private let settingsState = SettingsState()
    private let settingsController: SettingsWindowController

    private var sidebarItem: NSSplitViewItem!
    private var inspectorItem: NSSplitViewItem!
    private var inspectorCollapseObserver: NSKeyValueObservation?

    private var activeInspectorTab: RightInspectorTab? = nil
    private var explicitlyHibernatedIds: Set<String> = []
    private var refreshTimer: Timer?
    private var pollTickCount: Int = 0
    private var lastSidebarSignature: String = ""

    private let pollQueue = DispatchQueue(label: "com.myagy.background-poll", qos: .utility)
    private var isPolling = false
    private var isTerminating = false
    private var isUpdatingAppearance = false
    private var isWindowVisible = true
    private var isApplyingInitialWindowFrame = false
    private var isSuppressingStateChangeWorkspaceRefresh = false
    private var cachedConversationStates: [String: ConversationLiveState] = [:]
    private var cachedAccountName: String?

    init(
        sessionStore: SessionStore,
        terminalManager: TerminalSessionManager,
        metricsStore: TokenMetricsStore
    ) {
        self.sessionStore = sessionStore
        self.terminalManager = terminalManager
        self.metricsStore = metricsStore
        self.toolboxContainer = ToolboxContainer(
            storageDirectoryURL: sessionStore.storageDirectoryURL,
            pomodoroConfigProvider: { [weak sessionStore] in
                sessionStore?.pomodoroConfig ?? PomodoroConfig()
            },
            onPomodoroConfigChanged: { [weak sessionStore] config in
                sessionStore?.setPomodoroConfig(config)
            }
        )
        self.containerController = MainContainerViewController(splitViewController: splitViewController)
        self.inspectorController = RightInspectorViewController(state: inspectorState, metricsStore: metricsStore)
        self.settingsController = SettingsWindowController(state: settingsState)
        self.settingsState.toolbox = self.toolboxContainer

        terminalManager.preferencesPath = sessionStore.preferencesFileURL.path

        let initialTheme = sessionStore.currentTheme
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "MyAgy"
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 820, height: 520)
        window.appearance = NSAppearance(named: initialTheme.isDark ? .darkAqua : .aqua)
        window.backgroundColor = initialTheme.terminalBackground

        super.init(window: window)

        sidebarController.delegate = self
        workspaceController.delegate = self

        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarController)
        sidebarItem.minimumThickness = 250
        sidebarItem.maximumThickness = 360
        sidebarItem.canCollapse = true

        let workspaceItem = NSSplitViewItem(viewController: workspaceController)
        workspaceItem.minimumThickness = 380

        inspectorItem = NSSplitViewItem(viewController: inspectorController)
        inspectorItem.minimumThickness = 448
        inspectorItem.maximumThickness = 480
        inspectorItem.canCollapse = true
        inspectorItem.isCollapsed = true

        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(workspaceItem)
        splitViewController.addSplitViewItem(inspectorItem)

        isApplyingInitialWindowFrame = true
        window.contentViewController = containerController
        restoreInitialWindowFrame(on: window)
        window.delegate = self
        isApplyingInitialWindowFrame = false

        sidebarController.restoreExpansionState(
            collapsedWorkspaces: sessionStore.collapsedWorkspacePaths,
            collapsedArchiveFolders: sessionStore.collapsedArchiveFolderIds,
            defaultCardCollapsed: sessionStore.isDefaultCardCollapsed,
            archiveCardCollapsed: sessionStore.isArchiveCardCollapsed
        )

        wireCallbacks()
        syncInspectorStateFromStore()
        applyCurrentAppearance()
        syncMetricsSessionTitle(applyImmediately: false)
        refreshAllUI(wakeSelectedIfNeeded: false)
        refreshTokenMetrics(force: true)
        refreshAccount()
        startPollingTimer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        inspectorCollapseObserver?.invalidate()
        stopPollingTimer()
    }

    func performInitialDiscoveryAsync() {
        reloadFromCLIAsync(force: true)
    }

    func prepareForTermination() {
        persistCurrentWindowFrameIfAppropriate(allowClosing: true)
        isTerminating = true
        inspectorCollapseObserver?.invalidate()
        inspectorCollapseObserver = nil
        stopPollingTimer()
        settingsController.closeSettings()
        toolboxContainer.flushAndStopForTermination()
        containerController.bottomBar.stopTimers()
        window?.orderOut(nil)
    }

    // MARK: - Window Frame Persistence (NSWindowDelegate)

    static func clampedWindowFrame(
        _ saved: SavedWindowFrame,
        minSize: NSSize,
        availableScreens: [NSRect]
    ) -> NSRect {
        let rawRect = NSRect(
            x: CGFloat(saved.x),
            y: CGFloat(saved.y),
            width: CGFloat(saved.width),
            height: CGFloat(saved.height)
        )
        let screenFrame: NSRect
        if availableScreens.isEmpty {
            screenFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        } else {
            var bestFrame = availableScreens[0]
            var bestArea: CGFloat = -1
            for candidate in availableScreens {
                let inter = candidate.intersection(rawRect)
                let area = inter.isNull ? 0 : (inter.width * inter.height)
                if area > bestArea {
                    bestArea = area
                    bestFrame = candidate
                }
            }
            screenFrame = bestFrame
        }

        let targetW = min(max(minSize.width, rawRect.width), screenFrame.width)
        let targetH = min(max(minSize.height, rawRect.height), screenFrame.height)
        let maxX = max(screenFrame.minX, screenFrame.maxX - targetW)
        let maxY = max(screenFrame.minY, screenFrame.maxY - targetH)
        let targetX = min(max(rawRect.origin.x, screenFrame.minX), maxX)
        let targetY = min(max(rawRect.origin.y, screenFrame.minY), maxY)
        return NSRect(x: targetX, y: targetY, width: targetW, height: targetH)
    }

    private func restoreInitialWindowFrame(on window: NSWindow) {
        if let saved = sessionStore.mainWindowFrame, saved.isValid {
            let screens = NSScreen.screens.map(\.visibleFrame)
            let fallbackScreens = screens.isEmpty
                ? [NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)]
                : screens
            let clamped = Self.clampedWindowFrame(saved, minSize: window.minSize, availableScreens: fallbackScreens)
            window.setFrame(clamped, display: false)
        } else {
            window.setContentSize(NSSize(width: 1120, height: 740))
            window.center()
        }
    }

    private func persistCurrentWindowFrameIfAppropriate(allowClosing: Bool = false) {
        guard !isApplyingInitialWindowFrame,
              let window,
              !window.isMiniaturized,
              (allowClosing || (!isTerminating && window.isVisible)) else {
            return
        }
        let frame = window.frame
        sessionStore.setMainWindowFrame(
            SavedWindowFrame(
                x: Double(frame.origin.x),
                y: Double(frame.origin.y),
                width: Double(frame.size.width),
                height: Double(frame.size.height)
            )
        )
    }

    func windowDidResize(_ notification: Notification) {
        persistCurrentWindowFrameIfAppropriate()
    }

    func windowDidMove(_ notification: Notification) {
        persistCurrentWindowFrameIfAppropriate()
    }

    func windowWillClose(_ notification: Notification) {
        persistCurrentWindowFrameIfAppropriate(allowClosing: true)
        settingsController.closeSettings()
    }

    // MARK: - Menu & Global Actions

    @objc func newAgySession(_ sender: Any?) {
        let workspacePath = sessionStore.session(withId: sessionStore.selectedSessionId)?.workspacePath
        sidebarDidRequestNewSession(workspacePath: workspacePath)
    }

    @objc func addWorkspaceFolder(_ sender: Any?) {
        sidebarDidRequestAddWorkspace()
    }

    @objc func renameSelectedSession(_ sender: Any?) {
        guard let id = sessionStore.selectedSessionId else { return }
        presentRenameAlert(for: id)
    }

    @objc func hibernateSelectedSession(_ sender: Any?) {
        guard let id = sessionStore.selectedSessionId else { return }
        hibernateSession(id: id)
    }

    @objc func refreshDataNow(_ sender: Any?) {
        reloadFromCLIAsync(force: true)
        refreshTokenMetrics(force: true)
        refreshAccount(forceCLIVersion: true)
    }

    @objc func toggleSidebar(_ sender: Any?) {
        splitViewController.toggleSidebar(sender)
    }

    @objc func toggleTokensInspector(_ sender: Any?) {
        toggleInspector(.tokens)
    }

    @objc func openSettingsWindow(_ sender: Any?) {
        openSettings(category: nil, toolboxTab: nil)
    }

    @objc func openToolboxSettings(_ sender: Any?) {
        openSettings(category: .toolbox, toolboxTab: nil)
    }

    @objc func selectSessionByIndex(_ sender: NSMenuItem) {
        let index = sender.tag - 1
        let sessions = sessionStore.allSessions
        guard index >= 0, index < sessions.count else { return }
        let targetId = sessions[index].id
        sidebarController.selectSessionIfNeeded(targetId)
        sidebarDidSelectSession(targetId)
    }

    // MARK: - SidebarViewControllerDelegate

    func sidebarDidSelectSession(_ id: String) {
        explicitlyHibernatedIds.remove(id)
        sessionStore.selectSession(id: id, notify: false)
        if let item = sessionStore.session(withId: id) {
            metricsStore.selectedSessionId = item.agyConversationId ?? item.id
            metricsStore.updateDisplayedSessionTitle(effectiveMetricsTitle(for: item))
        }
        refreshWorkspace(wakeSelectedIfNeeded: true)
        if activeInspectorTab == .tokens {
            refreshTokenMetrics(force: true)
        }
    }

    func sidebarDidRequestNewSession(workspacePath: String?) {
        let created = sessionStore.createNewAgySession(workspacePath: workspacePath)
        explicitlyHibernatedIds.remove(created.id)
        metricsStore.selectedSessionId = created.id
        metricsStore.updateDisplayedSessionTitle(effectiveMetricsTitle(for: created))
        if let workspacePath {
            sidebarController.revealWorkspace(workspacePath)
        } else {
            sidebarController.revealDefaultWorkspace()
        }
        refreshWorkspace(wakeSelectedIfNeeded: true)
    }

    func sidebarDidRequestAddWorkspace() {
        let currentDir = sessionStore.session(withId: sessionStore.selectedSessionId)?.workspacePath
        pickFolder(initialPath: currentDir) { [weak self] url in
            guard let self, let url else { return }
            self.sessionStore.addCustomWorkspace(path: url.path)
        }
    }

    func sidebarDidRequestRemoveWorkspace(_ path: String) {
        sidebarController.handleWorkspaceRemoved(path)
        sessionStore.removeCustomWorkspace(path: path)
        toolboxContainer.handleWorkspaceRemovedOrDeleted(path: path)
        refreshFloatingTodos()
        syncToolboxWorkspaceContext()
    }

    func sidebarDidRequestRenameWorkspace(_ path: String) {
        if WorkspaceFileService.isProtectedPath(path) {
            presentErrorAlert(
                title: "无法更改名称",
                message: WorkspaceFileError.protectedPath(path).localizedDescription
            )
            return
        }
        guard WorkspaceFileService.directoryExists(at: path) else {
            presentErrorAlert(
                title: "无法更改名称",
                message: WorkspaceFileError.sourceNotFound(path).localizedDescription
            )
            return
        }

        let currentName = URL(fileURLWithPath: path).lastPathComponent
        presentTextPrompt(
            title: "更改工作区文件夹名称",
            message: "将直接重命名本地文件夹：\n\(SessionItem.abbreviatePath(path))",
            initial: currentName,
            confirmTitle: "重命名"
        ) { [weak self] value in
            guard let self, let value else { return }
            switch WorkspaceFileService.renameDirectory(at: path, toNewName: value) {
            case .success(let newPath):
                if newPath != path {
                    self.sidebarController.handleWorkspaceRenamed(from: path, to: newPath)
                    self.sessionStore.handleWorkspaceRenamed(from: path, to: newPath)
                    self.toolboxContainer.handleWorkspaceRenamed(from: path, to: newPath)
                    self.refreshAllUI(wakeSelectedIfNeeded: false)
                }
            case .failure(let error):
                self.presentErrorAlert(title: "更改名称失败", message: error.localizedDescription)
            }
        }
    }

    func sidebarDidRequestDeleteWorkspace(_ path: String) {
        if WorkspaceFileService.isProtectedPath(path) {
            presentErrorAlert(
                title: "无法删除文件夹",
                message: WorkspaceFileError.protectedPath(path).localizedDescription
            )
            return
        }

        let folderName = URL(fileURLWithPath: path).lastPathComponent
        let existsOnDisk = WorkspaceFileService.directoryExists(at: path)
        let affectedSessions = sessionStore.allSessions.filter { !$0.isArchived && $0.workspacePath == path }
        let runningCount = affectedSessions.filter { terminalManager.runtimeState(for: $0.id) == .running }.count

        let alert = NSAlert()
        alert.alertStyle = .warning
        if existsOnDisk {
            alert.messageText = "删除本地文件夹「\(folderName)」？"
            var lines: [String] = [
                "路径：\(SessionItem.abbreviatePath(path))",
                "该本地文件夹将直接移至废纸篓（可在废纸篓中恢复）。"
            ]
            if !affectedSessions.isEmpty {
                lines.append("其中的 \(affectedSessions.count) 个会话也会一并通过 agy conversations clean 永久删除，无法恢复。")
            }
            if runningCount > 0 {
                lines.append("其中 \(runningCount) 个运行中的终端会话将先关闭。")
            }
            alert.informativeText = lines.joined(separator: "\n")
            let deleteBtn = alert.addButton(withTitle: "删除")
            deleteBtn.hasDestructiveAction = true
        } else {
            alert.messageText = "移除已不存在的文件夹「\(folderName)」？"
            var lines: [String] = [
                "路径：\(SessionItem.abbreviatePath(path))",
                "本地磁盘上已找不到此文件夹，将从工作区列表移除。"
            ]
            if !affectedSessions.isEmpty {
                lines.append("其中的 \(affectedSessions.count) 个会话也会一并永久删除，无法恢复。")
            }
            alert.informativeText = lines.joined(separator: "\n")
            let removeBtn = alert.addButton(withTitle: "删除")
            removeBtn.hasDestructiveAction = true
        }
        alert.addButton(withTitle: "取消")

        let handleConfirm: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                // Hibernate ALL running sessions in this workspace (including archived) so no PTY holds an open cwd handle.
                let allWorkspaceSessions = self.sessionStore.allSessions.filter { $0.workspacePath == path }
                for session in allWorkspaceSessions {
                    self.explicitlyHibernatedIds.remove(session.id)
                    self.terminalManager.hibernateSession(id: session.id)
                }

                DispatchQueue.global(qos: .userInitiated).async {
                    let result = WorkspaceFileService.deleteDirectory(at: path, useTrash: true)
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        switch result {
                        case .success:
                            self.sidebarController.handleWorkspaceRemoved(path)
                            let conversationsToClean = self.sessionStore.handleWorkspaceDeleted(path: path)
                            self.toolboxContainer.handleWorkspaceRemovedOrDeleted(path: path)
                            self.refreshWorkspace(wakeSelectedIfNeeded: false)

                            if !conversationsToClean.isEmpty {
                                let cidToId = Dictionary(uniqueKeysWithValues: conversationsToClean.map { ($0.conversationId, $0.id) })
                                AgyConversationCleaner.deleteMany(conversationIds: conversationsToClean.map(\.conversationId)) { [weak self] failed in
                                    guard let self else { return }
                                    let failedCids = Set(failed.map(\.id))
                                    let succeededIds = conversationsToClean
                                        .filter { !failedCids.contains($0.conversationId) }
                                        .map(\.id)
                                    self.sessionStore.confirmDeleted(ids: succeededIds)
                                    if failed.isEmpty {
                                        self.reloadFromCLIAsync(force: true)
                                    } else {
                                        let restoreIds = failed.compactMap { cidToId[$0.id] }
                                        self.sessionStore.unmarkDeleted(ids: restoreIds)
                                        self.reloadFromCLIAsync(force: true)
                                        let firstMsg = failed.first?.output ?? ""
                                        let snippet = firstMsg.isEmpty ? "命令执行失败" : String(firstMsg.prefix(400))
                                        self.presentErrorAlert(
                                            title: "部分会话删除失败（\(failed.count)/\(conversationsToClean.count)）",
                                            message: snippet
                                        )
                                    }
                                }
                            }
                        case .failure(let error):
                            self.presentErrorAlert(title: "删除本地文件夹失败", message: error.localizedDescription)
                        }
                        self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())
                    }
                }
                return
            }
            self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())
        }

        presentSheetOrModal(alert, handler: handleConfirm)
    }

    private func presentSheetOrModal(
        _ alert: NSAlert,
        handler: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handler)
        } else {
            let response = alert.runModal()
            handler?(response)
        }
    }

    private func presentErrorAlert(title: String, message: String) {
        let errAlert = NSAlert()
        errAlert.alertStyle = .critical
        errAlert.messageText = title
        errAlert.informativeText = message
        errAlert.addButton(withTitle: "好")
        presentSheetOrModal(errAlert)
    }

    func sidebarDidRequestOpenWorkspaceInFinder(_ path: String) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    func sidebarDidRequestRenameSession(_ id: String) {
        presentRenameAlert(for: id)
    }

    func sidebarDidRequestTogglePin(_ id: String) {
        sessionStore.togglePin(id: id)
    }

    func sidebarDidRequestHibernateSession(_ id: String) {
        hibernateSession(id: id)
    }

    func sidebarDidRequestRestartSession(_ id: String) {
        let resolvedId = sessionStore.resolveLatestSessionId(id)
        restartSession(id: resolvedId)
    }

    func sidebarDidRequestDeleteSession(_ id: String) {
        guard let session = sessionStore.session(withId: id) else { return }
        let isPending = id.hasPrefix("pending-")

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除会话「\(session.title)」？"
        alert.informativeText = isPending
            ? "该会话尚未产生对话记录，将直接移除。"
            : "将通过 agy conversations clean 永久删除这个会话的对话记录，无法恢复。"
        let deleteBtn = alert.addButton(withTitle: "删除")
        deleteBtn.hasDestructiveAction = true
        alert.addButton(withTitle: "取消")

        let handleConfirm: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else {
                self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())
                return
            }

            let resolvedId = self.sessionStore.resolveLatestSessionId(id)
            let resolvedSession = self.sessionStore.session(withId: resolvedId)
            let isStillPending = resolvedId.hasPrefix("pending-")

            self.explicitlyHibernatedIds.remove(id)
            self.explicitlyHibernatedIds.remove(resolvedId)
            self.isSuppressingStateChangeWorkspaceRefresh = true
            self.terminalManager.hibernateSession(id: resolvedId)
            self.isSuppressingStateChangeWorkspaceRefresh = false

            if isStillPending {
                self.sessionStore.removePendingSession(id: resolvedId)
                self.refreshWorkspace(wakeSelectedIfNeeded: false)
                self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())
                return
            }

            self.sessionStore.markDeleted(id: resolvedId)
            self.refreshWorkspace(wakeSelectedIfNeeded: false)
            self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())

            let cid = resolvedSession?.agyConversationId ?? resolvedId
            AgyConversationCleaner.delete(conversationId: cid) { [weak self] ok, output in
                guard let self else { return }
                if ok {
                    self.sessionStore.confirmDeleted(ids: [resolvedId])
                    self.reloadFromCLIAsync(force: true)
                } else {
                    self.sessionStore.unmarkDeleted(id: resolvedId)
                    self.refreshWorkspace(wakeSelectedIfNeeded: false)
                    let snippet = output.isEmpty ? "命令执行失败" : String(output.prefix(500))
                    self.presentErrorAlert(title: "删除失败", message: snippet)
                }
            }
        }

        presentSheetOrModal(alert, handler: handleConfirm)
    }

    func sidebarDidRequestToggleInspector(_ tab: RightInspectorTab) {
        toggleInspector(tab)
    }

    func sidebarDidRequestOpenSettings() {
        openSettings(category: nil, toolboxTab: nil)
    }

    func sidebarDidRequestArchiveWorkspace(_ path: String) {
        guard let normalized = AgyDataService.normalizeWorkspacePath(path) else { return }
        let targetSessions = sessionStore.allSessions.filter { !$0.isArchived && $0.workspacePath == normalized }
        isSuppressingStateChangeWorkspaceRefresh = true
        for session in targetSessions {
            if terminalManager.runtimeState(for: session.id) != .hibernated {
                explicitlyHibernatedIds.insert(session.id)
                terminalManager.hibernateSession(id: session.id)
            }
        }
        isSuppressingStateChangeWorkspaceRefresh = false

        sidebarController.handleWorkspaceRemoved(normalized)
        sessionStore.archiveWorkspace(path: normalized)
        refreshWorkspace(wakeSelectedIfNeeded: false)
        workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
    }

    func sidebarDidRequestArchiveSession(_ id: String, folderId: String?) {
        sessionStore.archiveSession(id: id, folderId: folderId)
        refreshWorkspace(wakeSelectedIfNeeded: false)
    }

    func sidebarDidRequestUnarchiveSession(_ id: String) {
        sessionStore.unarchiveSession(id: id)
        refreshWorkspace(wakeSelectedIfNeeded: false)
    }

    func sidebarDidRequestUnarchiveFolder(_ folderId: String) {
        sessionStore.unarchiveFolder(id: folderId)
        refreshWorkspace(wakeSelectedIfNeeded: false)
        workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
    }

    func sidebarDidRequestCreateArchiveFolder(assigningSessionId: String?) {
        presentTextPrompt(
            title: "新建归档文件夹",
            message: "输入虚拟文件夹名称：",
            initial: "新建文件夹",
            confirmTitle: "创建"
        ) { [weak self] value in
            guard let self, let value else { return }
            if let folder = self.sessionStore.createArchiveFolder(name: value) {
                if let sid = assigningSessionId {
                    let resolvedSid = self.sessionStore.resolveLatestSessionId(sid)
                    self.sessionStore.archiveSession(id: resolvedSid, folderId: folder.id)
                }
                self.refreshWorkspace(wakeSelectedIfNeeded: false)
            }
        }
    }

    func sidebarDidRequestRenameArchiveFolder(_ folderId: String) {
        guard let folder = sessionStore.archiveFolders.first(where: { $0.id == folderId }) else { return }
        presentTextPrompt(
            title: "重命名归档文件夹",
            message: "输入新的文件夹名称：",
            initial: folder.name,
            confirmTitle: "保存"
        ) { [weak self] value in
            guard let self, let value else { return }
            self.sessionStore.renameArchiveFolder(id: folderId, name: value)
            self.refreshWorkspace(wakeSelectedIfNeeded: false)
        }
    }

    func sidebarDidRequestDeleteArchiveFolder(_ folderId: String) {
        guard let group = sessionStore.archiveFolderGroups.first(where: { $0.folder.id == folderId }) else { return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除文件夹「\(group.folder.name)」？"
        alert.informativeText = "其中的 \(group.sessions.count) 个会话会移回「未分类」，不会删除会话。"
        let deleteBtn = alert.addButton(withTitle: "删除")
        deleteBtn.hasDestructiveAction = true
        alert.addButton(withTitle: "取消")

        let handleConfirm: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                self.sessionStore.deleteArchiveFolder(id: folderId)
                self.refreshWorkspace(wakeSelectedIfNeeded: false)
            }
            self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())
        }

        presentSheetOrModal(alert, handler: handleConfirm)
    }

    func sidebarDidChangeCollapsedWorkspaces(_ paths: Set<String>) {
        sessionStore.setCollapsedWorkspacePaths(paths)
    }

    func sidebarDidChangeCollapsedArchiveFolders(_ folderIds: Set<String>) {
        sessionStore.setCollapsedArchiveFolderIds(folderIds)
    }

    func sidebarDidChangeDefaultCardCollapsed(_ collapsed: Bool) {
        sessionStore.setDefaultCardCollapsed(collapsed)
    }

    func sidebarDidChangeArchiveCardCollapsed(_ collapsed: Bool) {
        sessionStore.setArchiveCardCollapsed(collapsed)
    }

    func sidebarDidRequestRefreshSessions() {
        reloadFromCLIAsync(force: true)
        refreshTokenMetrics(force: true)
        refreshAccount(forceCLIVersion: true)
    }

    func sidebarDidToggleGlobalPrivacy() {
        sessionStore.toggleGlobalPrivacy()
        handlePrivacyStateChanged()
    }

    func sidebarDidToggleWorkspacePrivacy(_ path: String) {
        sessionStore.toggleWorkspacePrivacy(path: path)
        handlePrivacyStateChanged()
    }

    func sidebarDidToggleArchiveFolderPrivacy(_ folderId: String) {
        sessionStore.toggleArchiveFolderPrivacy(folderId: folderId)
        handlePrivacyStateChanged()
    }

    func sidebarDidToggleSessionPrivacy(_ id: String) {
        sessionStore.toggleSessionPrivacy(id: id)
        handlePrivacyStateChanged()
    }

    func sidebarDidDismissSearch() {
        workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
    }

    private func handlePrivacyStateChanged() {
        workspaceController.updateGreetingContext(
            accountName: cachedAccountName,
            isAccountPrivate: sessionStore.privacyState.isAccountPrivate()
        )
        syncMetricsSessionTitle(applyImmediately: true)
        refreshWorkspace(wakeSelectedIfNeeded: false)
        workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
    }

    private func effectiveMetricsTitle(for session: SessionItem?) -> String? {
        if let session {
            return sessionStore.isSessionPrivate(session) ? SessionStore.privacyMask : session.title
        }
        return sessionStore.isGlobalPrivacyEnabled ? SessionStore.privacyMask : nil
    }

    private func syncMetricsSessionTitle(applyImmediately: Bool) {
        let selected = sessionStore.session(withId: sessionStore.selectedSessionId)
        let title = effectiveMetricsTitle(for: selected)
        if applyImmediately {
            if metricsStore.selectedSessionTitle != title {
                metricsStore.updateDisplayedSessionTitle(title)
            }
        } else {
            metricsStore.selectedSessionTitle = title
        }
    }

    // MARK: - TerminalWorkspaceViewControllerDelegate

    func workspaceDidRequestToggleHibernateCurrentSession() {
        guard let id = sessionStore.selectedSessionId else { return }
        if terminalManager.runtimeState(for: id) == .running {
            hibernateSession(id: id)
        } else {
            wakeSession(id: id)
        }
    }

    func workspaceDidRequestNewSession() {
        sidebarDidRequestNewSession(workspacePath: nil)
    }

    func workspaceDidToggleFloatingTodoCollapsed() {
        sessionStore.setTodoFloatingCardCollapsed(!sessionStore.isTodoFloatingCardCollapsed)
        refreshFloatingTodos()
        workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
    }

    func workspaceDidCompleteFloatingTodo(id: String) {
        toolboxContainer.todoStore.toggleComplete(id: id)
        workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
    }

    func workspaceDidRequestOpenTodoPanel() {
        openToolboxTab(.todo)
    }

    // MARK: - Settings Window & Tokens Drawer

    private func openToolboxTab(_ tab: ToolboxTab) {
        openSettings(category: .toolbox, toolboxTab: tab)
    }

    private func openSettings(category: SettingsCategory?, toolboxTab: ToolboxTab?) {
        syncInspectorStateFromStore()
        syncToolboxWorkspaceContext()
        let containerW = workspaceController.currentTerminalContainerWidth
        if containerW >= 160 {
            settingsState.mainTerminalContainerWidth = containerW
        }
        settingsController.open(category: category, toolboxTab: toolboxTab, relativeTo: window)
        updateBottomBarPomodoro()
        updateSidebarInspectorBadges()
    }

    private func toggleInspector(_ tab: RightInspectorTab) {
        if !inspectorItem.isCollapsed && activeInspectorTab == tab {
            collapseInspector()
            return
        }
        showInspector(tab)
    }

    private func showInspector(_ tab: RightInspectorTab) {
        activeInspectorTab = tab
        inspectorState.activeTab = tab
        inspectorState.isVisible = true
        syncInspectorStateFromStore()

        if inspectorItem.isCollapsed {
            ensureWindowWidthForInspector()
            inspectorItem.animator().isCollapsed = false
        }

        if tab == .tokens {
            refreshTokenMetrics(force: true)
        }
        updateSidebarInspectorBadges()
    }

    private func collapseInspector() {
        activeInspectorTab = nil
        inspectorState.isVisible = false
        inspectorItem.animator().isCollapsed = true
        updateSidebarInspectorBadges()
        workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
    }

    private func syncCollapsedInspectorState() {
        guard inspectorItem.isCollapsed,
              activeInspectorTab != nil || inspectorState.isVisible else {
            return
        }
        activeInspectorTab = nil
        inspectorState.isVisible = false
        updateSidebarInspectorBadges()
        workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
    }

    private func ensureWindowWidthForInspector() {
        guard let window else { return }
        let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let targetWidth = min(screenFrame.width - 24, max(window.frame.width, 1220))
        guard targetWidth > window.frame.width else { return }
        var frame = window.frame
        frame.size.width = targetWidth
        if frame.maxX > screenFrame.maxX {
            frame.origin.x = max(screenFrame.minX, screenFrame.maxX - targetWidth)
        }
        window.setFrame(frame, display: true, animate: true)
    }

    // MARK: - Private Helpers

    private func wireCallbacks() {
        sessionStore.onChange = { [weak self] in
            guard let self, !self.isUpdatingAppearance else { return }
            self.refreshSidebar()
        }
        terminalManager.modelProvider = { [weak self] session in
            self?.sessionStore.resolveLaunchModel(for: session)
        }
        terminalManager.onSessionExitedCleanly = { [weak self] sessionId in
            guard let self, !self.isTerminating else { return }
            self.handleSessionExitedCleanly(id: sessionId)
        }
        terminalManager.onStateChange = { [weak self] sessionId, _ in
            guard let self, !self.isTerminating else { return }
            self.lastSidebarSignature = self.sidebarSignature()
            self.sidebarController.refreshVisibleSessionCells()
            if !self.isSuppressingStateChangeWorkspaceRefresh,
               self.sessionStore.selectedSessionId == sessionId {
                self.refreshWorkspace(wakeSelectedIfNeeded: false)
            }
        }

        inspectorCollapseObserver = inspectorItem.observe(\.isCollapsed, options: [.new]) { [weak self] _, change in
            guard let self, let collapsed = change.newValue, collapsed else { return }
            DispatchQueue.main.async { [weak self] in
                self?.syncCollapsedInspectorState()
            }
        }

        inspectorState.onClose = { [weak self] in
            self?.collapseInspector()
        }
        settingsController.onWindowClosed = { [weak self] in
            guard let self else { return }
            self.updateBottomBarPomodoro()
            self.updateSidebarInspectorBadges()
            guard !self.isTerminating else { return }
            if let mainWindow = self.window, mainWindow.isVisible {
                mainWindow.makeKeyAndOrderFront(nil)
            }
            self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())
        }
        workspaceController.onTerminalContainerWidthChanged = { [weak self] width in
            guard let self else { return }
            if abs(self.settingsState.mainTerminalContainerWidth - width) >= 1.0 {
                self.settingsState.mainTerminalContainerWidth = width
            }
        }
        settingsState.onSelectCategory = { [weak self] category in
            guard let self else { return }
            if category == .toolbox {
                self.syncToolboxWorkspaceContext()
            } else if category == .terminal {
                let containerW = self.workspaceController.currentTerminalContainerWidth
                if containerW >= 160 {
                    self.settingsState.mainTerminalContainerWidth = containerW
                }
            }
            self.updateBottomBarPomodoro()
        }
        settingsState.onSelectToolboxTab = { [weak self] tab in
            guard let self else { return }
            self.settingsState.activeToolboxTab = tab
            self.updateBottomBarPomodoro()
            self.updateSidebarInspectorBadges()
        }
        toolboxContainer.onTodoStoreChanged = { [weak self] in
            guard let self, !self.isTerminating else { return }
            self.refreshFloatingTodos()
            self.updateSidebarInspectorBadges()
        }
        toolboxContainer.onPomodoroStatusChanged = { [weak self] _ in
            guard let self, !self.isTerminating else { return }
            self.updateBottomBarPomodoro()
            self.updateSidebarInspectorBadges()
        }
        containerController.bottomBar.onWindowOcclusionChanged = { [weak self] visible in
            guard let self else { return }
            let changed = (visible != self.isWindowVisible)
            self.isWindowVisible = visible
            self.toolboxContainer.setWindowVisible(visible)
            self.sidebarController.setWindowVisible(visible)
            if visible {
                self.workspaceController.refreshGreetingIfVisible()
                if changed {
                    self.runBackgroundPollTick()
                    self.startPollingTimer()
                }
            } else {
                self.stopPollingTimer()
            }
        }
        containerController.bottomBar.onPomodoroTogglePause = { [weak self] in
            self?.toolboxContainer.pomodoroStoreIfLoaded?.toggleStartPause()
        }
        containerController.bottomBar.onPomodoroCancel = { [weak self] in
            self?.toolboxContainer.pomodoroStoreIfLoaded?.cancelSession()
        }
        containerController.bottomBar.onPomodoroOpenPanel = { [weak self] in
            self?.openToolboxTab(.pomodoro)
        }
        settingsState.onSetPresetMode = { [weak self] mode in
            guard let self else { return }
            self.withAppearanceUpdate {
                self.sessionStore.setPresetMode(mode)
            }
        }
        settingsState.onSelectTheme = { [weak self] themeId in
            guard let self else { return }
            self.withAppearanceUpdate {
                self.sessionStore.setTheme(themeId)
            }
        }
        settingsState.onAdjustFontSize = { [weak self] delta in
            guard let self else { return }
            self.withAppearanceUpdate {
                self.sessionStore.adjustFontSize(delta)
            }
        }
        settingsState.onSetUIFontFamily = { [weak self] family in
            guard let self else { return }
            self.withAppearanceUpdate {
                self.sessionStore.setUIFontFamily(family)
            }
        }
        settingsState.onAdjustUIFontSize = { [weak self] delta in
            guard let self else { return }
            self.withAppearanceUpdate {
                self.sessionStore.adjustUIFontSize(delta)
            }
        }
        settingsState.onSetTerminalFontFamily = { [weak self] family in
            guard let self else { return }
            self.withAppearanceUpdate {
                self.sessionStore.setTerminalFontFamily(family)
            }
        }
        settingsState.onSetTerminalWidthMode = { [weak self] mode in
            guard let self else { return }
            self.withAppearanceUpdate {
                self.sessionStore.setTerminalWidthMode(mode)
            }
        }
        settingsState.onSetTerminalCustomWidth = { [weak self] width in
            guard let self else { return }
            self.withAppearanceUpdate {
                self.sessionStore.setTerminalCustomWidth(width)
            }
        }
    }

    private func withAppearanceUpdate(_ mutation: () -> Void) {
        isUpdatingAppearance = true
        mutation()
        isUpdatingAppearance = false
        syncInspectorStateFromStore()
        applyCurrentAppearance()
    }

    private func startPollingTimer() {
        stopPollingTimer()
        let timer = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.runBackgroundPollTick()
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func stopPollingTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func runBackgroundPollTick() {
        guard !isTerminating, !isPolling else { return }
        isPolling = true
        pollTickCount += 1

        let tick = pollTickCount
        let pendingIds = sessionStore.pendingSessionIds
        let runningIds = terminalManager.runningSessionIds()
        let runningCids = runningIds.compactMap { sessionStore.session(withId: $0)?.agyConversationId }
        let livePath = metricsStore.liveStateFilePath
        let shouldCheckAccount = (tick % 10 == 0)
        let shouldRefreshTodayCost = (activeInspectorTab != .tokens && tick % 10 == 0)
        let store = sessionStore

        pollQueue.async { [weak self] in
            let discovered = store.discoverExternalDataOffMain(force: false)
            let pendingMappings = pendingIds.isEmpty ? [:] : PendingSessionMapReader.conversationIds(forPendingIds: pendingIds)
            let convStates = runningCids.isEmpty ? [:] : SessionActivityReader.conversationStates(for: runningCids)
            let liveDict = readCachedJSONDict(at: livePath)
            let accountPair: (String?, String?)? = shouldCheckAccount
                ? (AccountService.resolveAccountName(), AccountService.resolveCLIVersion(forceRefresh: false))
                : nil

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isPolling = false
                guard !self.isTerminating else { return }

                self.cachedConversationStates = convStates
                for (cid, info) in convStates {
                    if let mid = info.modelId, !mid.isEmpty {
                        self.sessionStore.setSessionModel(id: cid, model: mid)
                    }
                }

                var didReloadSidebar = false
                if let discovered {
                    self.sessionStore.applyDiscoveredResult(discovered)
                    self.refreshWorkspace(wakeSelectedIfNeeded: false)
                    didReloadSidebar = true
                }

                self.reconcilePendingSessions(mappedIds: pendingMappings)
                self.metricsStore.applyLiveState(liveDict)
                self.refreshCurrentSessionStatusBadge()

                let sig = self.sidebarSignature()
                if sig != self.lastSidebarSignature {
                    self.lastSidebarSignature = sig
                    if !didReloadSidebar {
                        self.sidebarController.refreshVisibleSessionCells()
                    }
                }

                if let (account, cliVersion) = accountPair {
                    self.applyResolvedAccount(name: account, cliVersion: cliVersion)
                }

                if self.activeInspectorTab == .tokens || shouldRefreshTodayCost {
                    self.refreshTokenMetrics(force: false)
                } else {
                    self.updateSidebarInspectorBadges()
                }
            }
        }
    }

    private func reloadFromCLIAsync(force: Bool) {
        let store = sessionStore
        pollQueue.async { [weak self] in
            guard let discovered = store.discoverExternalDataOffMain(force: force) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isTerminating else { return }
                self.sessionStore.applyDiscoveredResult(discovered)
                self.refreshWorkspace(wakeSelectedIfNeeded: false)
            }
        }
    }

    private func refreshAccount(forceCLIVersion: Bool = false) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let account = AccountService.resolveAccountName()
            let cliVersion = AccountService.resolveCLIVersion(forceRefresh: forceCLIVersion)
            DispatchQueue.main.async {
                guard let self, !self.isTerminating else { return }
                self.applyResolvedAccount(name: account, cliVersion: cliVersion)
            }
        }
    }

    private func applyResolvedAccount(name: String?, cliVersion: String?) {
        cachedAccountName = name
        sidebarController.updateAccount(name: name)
        containerController.bottomBar.updateCLIVersion(cliVersion)
        workspaceController.updateGreetingContext(
            accountName: name,
            isAccountPrivate: sessionStore.privacyState.isAccountPrivate()
        )
    }

    private func refreshTokenMetrics(force: Bool) {
        metricsStore.refresh(force: force) { [weak self] in
            self?.updateSidebarInspectorBadges()
        }
    }

    private func syncInspectorStateFromStore() {
        inspectorState.presetMode = sessionStore.presetMode
        inspectorState.uiFontFamily = sessionStore.uiFontFamily
        inspectorState.uiFontSize = sessionStore.uiFontSize

        settingsState.presetMode = sessionStore.presetMode
        settingsState.selectedThemeId = sessionStore.selectedThemeId
        settingsState.terminalFontSize = sessionStore.terminalFontSize
        settingsState.uiFontFamily = sessionStore.uiFontFamily
        settingsState.uiFontSize = sessionStore.uiFontSize
        settingsState.terminalFontFamily = sessionStore.terminalFontFamily
        settingsState.terminalWidthMode = sessionStore.terminalWidthMode
        settingsState.terminalCustomWidth = sessionStore.terminalCustomWidth
    }

    private func applyCurrentAppearance() {
        let isDefaultPreset = (sessionStore.presetMode == "default")
        AppFonts.uiFamily = isDefaultPreset ? "" : sessionStore.uiFontFamily
        AppFonts.uiSize = isDefaultPreset ? 13 : sessionStore.uiFontSize
        let effectiveTerminalFamily = isDefaultPreset ? "" : sessionStore.terminalFontFamily
        let effectiveTerminalSize = isDefaultPreset ? 13 : sessionStore.terminalFontSize

        let theme = sessionStore.currentTheme
        window?.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        window?.backgroundColor = theme.terminalBackground
        sidebarController.applyTheme(theme)
        workspaceController.applyTheme(theme)
        inspectorController.applyTheme(theme)
        settingsController.applyTheme(theme)
        containerController.bottomBar.applyTheme(theme)
        terminalManager.updateAppearance(
            theme: theme,
            fontSize: effectiveTerminalSize,
            presetMode: sessionStore.presetMode,
            fontFamily: effectiveTerminalFamily
        )
        workspaceController.setMaxTerminalContentWidth(sessionStore.effectiveTerminalMaxWidth)
        workspaceController.refreshActiveTerminalLayout()
        updateSidebarInspectorBadges()
    }

    private func updateSidebarInspectorBadges() {
        let speed = metricsStore.liveSpeedTokS
        let isActiveGen = metricsStore.isActivelyGenerating && speed != nil
        let tokenBadge: String
        if isActiveGen, let speed {
            tokenBadge = speed >= 1000.0 ? String(format: "%.1fk t/s", speed / 1000.0) : "\(Int(round(speed))) t/s"
        } else if metricsStore.todayCostUSD > 0 {
            tokenBadge = "今日 \(formatUSD(metricsStore.todayCostUSD))"
        } else {
            tokenBadge = "查看"
        }

        let themeName = sessionStore.presetMode == "default" ? "默认" : sessionStore.selectedThemeId.displayName
        let settingsBadgeInfo: (text: String, accent: Bool, pomodoroMini: String?) = {
            if let snap = toolboxContainer.pomodoroStoreIfLoaded?.currentSnapshot, snap.isActiveSession {
                let prefix = (snap.runState == .paused) ? "⏸" : "🍅"
                return ("\(prefix) \(snap.formattedTime)", snap.runState == .running, snap.formattedTime)
            }
            if let todoStore = toolboxContainer.todoStoreIfLoaded {
                let pending = todoStore.totalIncompleteCount()
                if pending > 0 {
                    return ("\(pending) 待办", false, nil)
                }
            }
            return (themeName, false, nil)
        }()
        if settingsState.pomodoroSidebarBadge != settingsBadgeInfo.pomodoroMini {
            settingsState.pomodoroSidebarBadge = settingsBadgeInfo.pomodoroMini
        }
        sidebarController.updateInspectorButtons(
            activeTab: activeInspectorTab,
            isSettingsOpen: settingsController.isOpen,
            tokenBadge: tokenBadge,
            tokenBadgeAccent: isActiveGen,
            settingsBadge: settingsBadgeInfo.text,
            settingsBadgeAccent: settingsBadgeInfo.accent,
            settingsTooltip: "设置 (⌘,) · 主题：\(themeName)"
        )
    }

    private func updateBottomBarPomodoro() {
        let suppressed = (settingsController.isOpen && settingsState.selectedCategory == .toolbox && settingsState.activeToolboxTab == .pomodoro)
        containerController.bottomBar.updatePomodoro(
            snapshot: toolboxContainer.pomodoroStoreIfLoaded?.currentSnapshot,
            suppressedByPanel: suppressed
        )
    }

    private func syncToolboxWorkspaceContext() {
        let selectedSession = sessionStore.session(withId: sessionStore.selectedSessionId)
        let wsPath = TodoStore.normalizeWorkspacePath(selectedSession?.workspacePath)
        let wsName: String? = wsPath.map { path in
            sessionStore.isWorkspacePrivate(path)
                ? SessionStore.privacyMask
                : URL(fileURLWithPath: path).lastPathComponent
        }
        let known = sessionStore.workspaceGroups.map { group in
            ToolboxWorkspaceOption(
                path: group.path,
                name: sessionStore.isWorkspacePrivate(group.path) ? SessionStore.privacyMask : group.name
            )
        }
        if settingsState.isGlobalPrivacyEnabled != sessionStore.isGlobalPrivacyEnabled {
            settingsState.isGlobalPrivacyEnabled = sessionStore.isGlobalPrivacyEnabled
        }
        if settingsState.privateWorkspacePaths != sessionStore.privateWorkspacePaths {
            settingsState.privateWorkspacePaths = sessionStore.privateWorkspacePaths
        }
        if settingsState.currentWorkspacePath != wsPath {
            settingsState.currentWorkspacePath = wsPath
        }
        if settingsState.currentWorkspaceName != wsName {
            settingsState.currentWorkspaceName = wsName
        }
        if settingsState.knownWorkspaces != known {
            settingsState.knownWorkspaces = known
        }
    }

    private func refreshFloatingTodos() {
        let selectedSession = sessionStore.session(withId: sessionStore.selectedSessionId)
        if let selectedSession, sessionStore.isSessionPrivate(selectedSession) {
            workspaceController.updateFloatingTodos(
                items: [],
                hasWorkspace: false,
                isCollapsed: sessionStore.isTodoFloatingCardCollapsed
            )
            return
        }
        let wsPath = TodoStore.normalizeWorkspacePath(selectedSession?.workspacePath)
        guard let wsPath else {
            workspaceController.updateFloatingTodos(
                items: [],
                hasWorkspace: false,
                isCollapsed: sessionStore.isTodoFloatingCardCollapsed
            )
            return
        }
        let items = toolboxContainer.loadTodoStoreIfPersisted()?.incompleteItems(forWorkspace: wsPath) ?? []
        workspaceController.updateFloatingTodos(
            items: items,
            hasWorkspace: true,
            isCollapsed: sessionStore.isTodoFloatingCardCollapsed
        )
    }

    private func refreshAllUI(wakeSelectedIfNeeded: Bool) {
        refreshSidebar()
        refreshWorkspace(wakeSelectedIfNeeded: wakeSelectedIfNeeded)
    }

    private func reconcilePendingSessions(mappedIds: [String: String]) {
        var changed = false
        var claimed: Set<String> = []
        for pid in sessionStore.pendingSessionIds {
            let mapped = mappedIds[pid]
            var cid: String? = nil
            if let mapped, !claimed.contains(mapped), sessionStore.isDiscoveredConversation(mapped) {
                cid = mapped
            } else if mapped == nil, terminalManager.runtimeState(for: pid) != .hibernated {
                cid = sessionStore.heuristicConversationId(forPending: pid, excluding: claimed)
            }
            guard let cid else { continue }
            claimed.insert(cid)

            let hasPendingTerminal = (terminalManager.activeTerminalView(for: pid) != nil)
            if hasPendingTerminal && !terminalManager.rekeySession(from: pid, to: cid) {
                claimed.remove(cid)
                continue
            }
            let wasExplicitlyHibernated = (explicitlyHibernatedIds.remove(pid) != nil)
            if wasExplicitlyHibernated {
                explicitlyHibernatedIds.insert(cid)
            }
            if sessionStore.adoptPendingSession(pendingId: pid, conversationId: cid) {
                changed = true
                if sessionStore.selectedSessionId == cid, let item = sessionStore.session(withId: cid) {
                    metricsStore.selectedSessionId = cid
                    metricsStore.updateDisplayedSessionTitle(effectiveMetricsTitle(for: item))
                }
            } else {
                claimed.remove(cid)
                if hasPendingTerminal {
                    terminalManager.rekeySession(from: cid, to: pid)
                }
                if wasExplicitlyHibernated {
                    explicitlyHibernatedIds.remove(cid)
                    explicitlyHibernatedIds.insert(pid)
                }
            }
        }
        if changed {
            refreshWorkspace(wakeSelectedIfNeeded: false)
        }
    }

    private func activity(for id: String) -> SessionActivity {
        let runtimeState = terminalManager.runtimeState(for: id)
        switch runtimeState {
        case .hibernated:
            return .hibernated
        case .exited(let code):
            return .exited(code)
        case .running:
            let session = sessionStore.session(withId: id)
            let info = session?.agyConversationId.flatMap { cachedConversationStates[$0] }
            guard let badge = WorkspaceSessionStatusFormatter.resolve(
                runtimeState: runtimeState,
                rawAgentState: info?.state,
                agentStateUpdatedAt: info?.updatedAt,
                isWaitingForBackgroundTask: session?.isWaitingForBackgroundTask ?? false
            ) else {
                return .ready
            }
            switch badge.kind {
            case .working, .toolUse, .reviewing:
                return .generating
            case .waiting:
                return .waiting
            case .ready, .error, .exited:
                return .ready
            }
        }
    }

    private func currentSessionStatusBadge(for session: SessionItem?) -> WorkspaceSessionStatusBadgeModel? {
        guard let session else { return nil }
        let runtimeState = terminalManager.runtimeState(for: session.id)
        let info = session.agyConversationId.flatMap { cachedConversationStates[$0] }
        return WorkspaceSessionStatusFormatter.resolve(
            runtimeState: runtimeState,
            rawAgentState: info?.state,
            agentStateUpdatedAt: info?.updatedAt,
            isWaitingForBackgroundTask: session.isWaitingForBackgroundTask
        )
    }

    private func refreshCurrentSessionStatusBadge() {
        let session = sessionStore.session(withId: sessionStore.selectedSessionId)
        workspaceController.updateSessionStatus(currentSessionStatusBadge(for: session))
    }

    private func sidebarSignature() -> String {
        let minuteBucket = Int(Date().timeIntervalSince1970 / 60)
        var parts: [String] = [
            "\(minuteBucket)",
            sessionStore.privacySignature,
            sidebarController.filterAndSearchSignature,
        ]
        for id in terminalManager.runningSessionIds().sorted() {
            parts.append("\(id):\(activity(for: id))")
        }
        return parts.joined(separator: "|")
    }

    private func refreshSidebar() {
        lastSidebarSignature = sidebarSignature()
        sidebarController.reloadSessions(
            workspaceGroups: sessionStore.workspaceGroups,
            defaultSessions: sessionStore.defaultWorkspaceSessions,
            archiveFolders: sessionStore.archiveFolderGroups,
            unfiledArchivedSessions: sessionStore.unfiledArchivedSessions,
            selectedSessionId: sessionStore.selectedSessionId,
            privacyState: sessionStore.privacyState,
            activityProvider: { [weak self] id in
                self?.activity(for: id) ?? .hibernated
            }
        )
    }

    private func refreshWorkspace(wakeSelectedIfNeeded: Bool) {
        let totalCount = sessionStore.allSessions.count
        guard let session = sessionStore.session(withId: sessionStore.selectedSessionId) else {
            workspaceController.showSession(
                nil,
                terminalView: nil,
                runtimeState: .hibernated,
                allMountedViews: terminalManager.allMountedTerminalViews(),
                totalDiscoveredCount: totalCount,
                isPrivate: false
            )
            syncMetricsSessionTitle(applyImmediately: true)
            syncToolboxWorkspaceContext()
            refreshFloatingTodos()
            return
        }

        var viewToShow = terminalManager.activeTerminalView(for: session.id)
        if viewToShow == nil && wakeSelectedIfNeeded && !explicitlyHibernatedIds.contains(session.id) {
            let expectedFrame = workspaceController.expectedTerminalFrame(for: terminalManager.currentResolvedTerminalFont)
            isSuppressingStateChangeWorkspaceRefresh = true
            viewToShow = terminalManager.startOrGetTerminal(for: session, initialFrame: expectedFrame)
            isSuppressingStateChangeWorkspaceRefresh = false
        }

        let latestState = terminalManager.runtimeState(for: session.id)
        let isPrivate = sessionStore.isSessionPrivate(session)
        let statusBadge = currentSessionStatusBadge(for: session)
        let expectedMetricsId = session.agyConversationId ?? session.id
        if metricsStore.selectedSessionId != expectedMetricsId {
            metricsStore.selectedSessionId = expectedMetricsId
        }
        workspaceController.showSession(
            session,
            terminalView: viewToShow,
            runtimeState: latestState,
            allMountedViews: terminalManager.allMountedTerminalViews(),
            totalDiscoveredCount: totalCount,
            isPrivate: isPrivate,
            statusBadge: statusBadge
        )
        syncMetricsSessionTitle(applyImmediately: true)
        syncToolboxWorkspaceContext()
        refreshFloatingTodos()
    }

    private func handleSessionExitedCleanly(id: String) {
        explicitlyHibernatedIds.insert(id)
        guard id.hasPrefix("pending-") else { return }

        let store = sessionStore
        pollQueue.async { [weak self] in
            let discovered = store.discoverExternalDataOffMain(force: true)
            let mapped = PendingSessionMapReader.conversationId(forPendingId: id)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isTerminating else { return }
                if let discovered {
                    self.sessionStore.applyDiscoveredResult(discovered)
                }
                if let mapped {
                    self.reconcilePendingSessions(mappedIds: [id: mapped])
                } else {
                    self.reconcilePendingSessions(mappedIds: [:])
                }
                let resolvedId = self.sessionStore.resolveLatestSessionId(id)
                if resolvedId.hasPrefix("pending-") {
                    // User opened a new session and exited before any conversation was created.
                    self.explicitlyHibernatedIds.remove(resolvedId)
                    self.sessionStore.removePendingSession(id: resolvedId)
                    self.refreshWorkspace(wakeSelectedIfNeeded: false)
                } else {
                    self.explicitlyHibernatedIds.insert(resolvedId)
                    self.refreshAllUI(wakeSelectedIfNeeded: false)
                }
            }
        }
    }

    private func hibernateSession(id: String) {
        explicitlyHibernatedIds.insert(id)
        isSuppressingStateChangeWorkspaceRefresh = true
        terminalManager.hibernateSession(id: id)
        isSuppressingStateChangeWorkspaceRefresh = false
        if id.hasPrefix("pending-") {
            sessionStore.removePendingSession(id: id)
        }
        refreshWorkspace(wakeSelectedIfNeeded: false)
    }

    private func wakeSession(id: String) {
        guard let session = sessionStore.session(withId: id) else { return }
        explicitlyHibernatedIds.remove(id)
        sessionStore.selectSession(id: id)
        let expectedFrame = workspaceController.expectedTerminalFrame(for: terminalManager.currentResolvedTerminalFont)
        isSuppressingStateChangeWorkspaceRefresh = true
        _ = terminalManager.startOrGetTerminal(for: session, initialFrame: expectedFrame)
        isSuppressingStateChangeWorkspaceRefresh = false
        refreshWorkspace(wakeSelectedIfNeeded: false)
    }

    private func restartSession(id: String) {
        guard let session = sessionStore.session(withId: id) else { return }
        explicitlyHibernatedIds.remove(id)
        sessionStore.selectSession(id: id, notify: false)
        let expectedFrame = workspaceController.expectedTerminalFrame(for: terminalManager.currentResolvedTerminalFont)
        isSuppressingStateChangeWorkspaceRefresh = true
        _ = terminalManager.restartSession(session: session, initialFrame: expectedFrame)
        isSuppressingStateChangeWorkspaceRefresh = false
        refreshSidebar()
        refreshWorkspace(wakeSelectedIfNeeded: false)
    }

    private func presentTextPrompt(
        title: String,
        message: String,
        initial: String,
        confirmTitle: String,
        completion: @escaping (String?) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "取消")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.stringValue = initial
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        let handleResult: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                completion(input.stringValue)
            } else {
                completion(nil)
            }
            self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())
        }

        if let window {
            alert.beginSheetModal(for: window, completionHandler: handleResult)
            input.selectText(nil)
        } else {
            handleResult(alert.runModal())
        }
    }

    private func presentRenameAlert(for sessionId: String) {
        guard let session = sessionStore.session(withId: sessionId) else { return }

        presentTextPrompt(
            title: "重命名会话",
            message: "输入新的显示名称（清空可恢复原始标题）：",
            initial: session.title,
            confirmTitle: "保存"
        ) { [weak self] value in
            guard let self, let value else { return }
            let resolvedId = self.sessionStore.resolveLatestSessionId(sessionId)
            self.sessionStore.renameSession(id: resolvedId, newTitle: value)
            if let updated = self.sessionStore.session(withId: resolvedId),
               self.sessionStore.selectedSessionId == resolvedId {
                self.metricsStore.updateDisplayedSessionTitle(self.effectiveMetricsTitle(for: updated))
                if self.activeInspectorTab == .tokens {
                    self.refreshTokenMetrics(force: false)
                }
            }
            self.refreshWorkspace(wakeSelectedIfNeeded: false)
        }
    }

    private func pickFolder(initialPath: String?, completion: @escaping (URL?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "添加工作区目录"
        if let initialPath, FileManager.default.fileExists(atPath: initialPath) {
            panel.directoryURL = URL(fileURLWithPath: initialPath)
        }

        if let window {
            panel.beginSheetModal(for: window) { response in
                completion(response == .OK ? panel.url : nil)
            }
        } else {
            let response = panel.runModal()
            completion(response == .OK ? panel.url : nil)
        }
    }
}

private final class MainContainerViewController: NSViewController {
    let splitViewController: NSSplitViewController
    let bottomBar = BottomStatusBarView()

    init(splitViewController: NSSplitViewController) {
        self.splitViewController = splitViewController
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1120, height: 740))
        root.wantsLayer = true
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        addChild(splitViewController)
        let splitView = splitViewController.view
        splitView.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(splitView)
        view.addSubview(bottomBar)

        NSLayoutConstraint.activate([
            splitView.topAnchor.constraint(equalTo: view.topAnchor),
            splitView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 24),
        ])
    }
}
