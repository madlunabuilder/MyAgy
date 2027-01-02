import AppKit
import Darwin
import SwiftTerm

final class MainWindowController: NSWindowController, NSWindowDelegate, SidebarViewControllerDelegate, TerminalWorkspaceViewControllerDelegate {
    private let sessionStore: SessionStore
    private let terminalManager: TerminalSessionManager
    private let metricsStore: TokenMetricsStore
    private let toolboxContainer: ToolboxContainer

    private let splitViewController = NSSplitViewController()
    private let mainSplitView = MainCanvasSplitView()
    private let containerController: MainContainerViewController
    private let sidebarController = SidebarViewController()
    private let workspaceController = TerminalWorkspaceViewController()
    private let inspectorState = RightInspectorState()
    private let inspectorController: RightInspectorViewController
    private let settingsState = SettingsState()
    private let settingsController: SettingsWindowController

    private var sidebarItem: NSSplitViewItem!
    private var inspectorItem: NSSplitViewItem!
    private var sidebarCollapseObserver: NSKeyValueObservation?
    private var inspectorCollapseObserver: NSKeyValueObservation?
    private var splitTabKeyMonitor: Any?

    private var activeInspectorTab: RightInspectorTab? = nil
    private var isSplitModeEnabled: Bool = false
    private var activePane: WorkspacePaneSlot = .primary
    private var primarySessionId: String? = nil
    private var secondarySessionId: String? = nil
    private var sidebarWasVisibleBeforeSplit: Bool = false
    private var suppressSidebarCollapsePersistence: Bool = false
    private var explicitlyHibernatedIds: Set<String> = []
    private var refreshTimer: Timer?
    private var windowFrameSaveWorkItem: DispatchWorkItem?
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
    private var cachedCLIVersion: String?
    private var latestRemoteCLIVersion: String?
    private var hasTriggeredInitialCLIUpdateCheck = false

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
        window.backgroundColor = initialTheme.sidebarBackground

        super.init(window: window)

        sidebarController.delegate = self
        workspaceController.delegate = self

        mainSplitView.isVertical = true
        mainSplitView.dividerStyle = .thin
        mainSplitView.applyTheme(initialTheme)
        splitViewController.splitView = mainSplitView

        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarController)
        sidebarItem.minimumThickness = 250
        sidebarItem.maximumThickness = 360
        sidebarItem.canCollapse = true
        sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        sidebarItem.isCollapsed = sessionStore.isSidebarCollapsed

        let workspaceItem = NSSplitViewItem(viewController: workspaceController)
        workspaceItem.minimumThickness = 380

        inspectorItem = NSSplitViewItem(viewController: inspectorController)
        inspectorItem.minimumThickness = 468
        inspectorItem.maximumThickness = 500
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
            archiveCardCollapsed: sessionStore.isArchiveCardCollapsed,
            pinnedCardCollapsed: sessionStore.isPinnedCardCollapsed,
            collapsedCloudProjects: sessionStore.collapsedCloudProjectKeys,
            cloudCardCollapsed: sessionStore.isCloudCardCollapsed
        )

        wireCallbacks()
        workspaceController.setSidebarCollapsed(sidebarItem.isCollapsed)
        workspaceController.setInspectorVisible(!inspectorItem.isCollapsed)
        sidebarController.setWindowVisible(isWindowVisible && !sidebarItem.isCollapsed)
        syncInspectorStateFromStore()
        applyCurrentAppearance()
        syncMetricsSessionTitle(applyImmediately: false)
        syncAccountDisplayToUI()
        refreshAllUI(wakeSelectedIfNeeded: false)
        refreshTodayTokenBadge()
        refreshAccount()
        startPollingTimer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        windowFrameSaveWorkItem?.cancel()
        sidebarCollapseObserver?.invalidate()
        inspectorCollapseObserver?.invalidate()
        removeSplitTabKeyMonitor()
        stopPollingTimer()
    }

    func performInitialDiscoveryAsync() {
        reloadFromCLIAsync(force: true)
    }

    func prepareForTermination() {
        windowFrameSaveWorkItem?.cancel()
        windowFrameSaveWorkItem = nil
        persistCurrentWindowFrameIfAppropriate(allowClosing: true)
        isTerminating = true
        sidebarCollapseObserver?.invalidate()
        sidebarCollapseObserver = nil
        inspectorCollapseObserver?.invalidate()
        inspectorCollapseObserver = nil
        removeSplitTabKeyMonitor()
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

    private func scheduleDebouncedWindowFrameSave() {
        guard !isApplyingInitialWindowFrame, !isTerminating else { return }
        windowFrameSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.windowFrameSaveWorkItem = nil
            self.persistCurrentWindowFrameIfAppropriate()
        }
        windowFrameSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func windowDidResize(_ notification: Notification) {
        scheduleDebouncedWindowFrameSave()
    }

    func windowDidMove(_ notification: Notification) {
        scheduleDebouncedWindowFrameSave()
    }

    func windowWillClose(_ notification: Notification) {
        windowFrameSaveWorkItem?.cancel()
        windowFrameSaveWorkItem = nil
        persistCurrentWindowFrameIfAppropriate(allowClosing: true)
        settingsController.closeSettings()
    }

    // MARK: - Menu & Global Actions

    @objc func newAgySession(_ sender: Any?) {
        let workspacePath = sessionStore.session(withId: sessionStore.selectedSessionId)?.workspacePath
            ?? sessionStore.workspaceGroups.first?.path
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
        if activeInspectorTab == .tokens {
            refreshTokenMetrics(force: true)
        } else {
            refreshTodayTokenBadge()
        }
        refreshAccount(forceCLIVersion: true)
    }

    @objc func toggleSidebar(_ sender: Any?) {
        setSidebarCollapsed(!sidebarItem.isCollapsed, animated: true, persistPreference: true)
    }

    private func setSidebarCollapsed(_ targetCollapsed: Bool, animated: Bool, persistPreference: Bool) {
        if !persistPreference {
            suppressSidebarCollapsePersistence = true
        }
        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.22
                context.allowsImplicitAnimation = true
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                sidebarItem.animator().isCollapsed = targetCollapsed
            }, completionHandler: { [weak self] in
                guard let self, !self.isTerminating else { return }
                self.handleSidebarCollapseStateChanged(
                    self.sidebarItem.isCollapsed,
                    syncTerminalLayout: true,
                    persistPreference: persistPreference
                )
                if !persistPreference {
                    self.suppressSidebarCollapsePersistence = false
                }
            })
        } else {
            sidebarItem.isCollapsed = targetCollapsed
            handleSidebarCollapseStateChanged(
                targetCollapsed,
                syncTerminalLayout: true,
                persistPreference: persistPreference
            )
            if !persistPreference {
                DispatchQueue.main.async { [weak self] in
                    self?.suppressSidebarCollapsePersistence = false
                }
            }
            return
        }
        handleSidebarCollapseStateChanged(
            targetCollapsed,
            syncTerminalLayout: false,
            persistPreference: persistPreference
        )
    }

    private func handleSidebarCollapseStateChanged(
        _ collapsed: Bool,
        syncTerminalLayout: Bool,
        persistPreference: Bool = true
    ) {
        workspaceController.setSidebarCollapsed(collapsed)
        if persistPreference && !suppressSidebarCollapsePersistence {
            sessionStore.setSidebarCollapsed(collapsed)
        }
        sidebarController.setWindowVisible(isWindowVisible && !collapsed)
        if syncTerminalLayout {
            workspaceController.refreshActiveTerminalLayout()
            let containerW = workspaceController.currentTerminalContainerWidth
            if containerW >= 160 && abs(settingsState.mainTerminalContainerWidth - containerW) >= 1.0 {
                settingsState.mainTerminalContainerWidth = containerW
            }
            if window?.isKeyWindow == true {
                workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
            }
        }
    }

    // MARK: - Split Mode

    private func sessionId(for slot: WorkspacePaneSlot) -> String? {
        switch slot {
        case .primary: return primarySessionId
        case .secondary: return secondarySessionId
        }
    }

    private func setSessionId(_ id: String?, for slot: WorkspacePaneSlot) {
        switch slot {
        case .primary: primarySessionId = id
        case .secondary: secondarySessionId = id
        }
    }

    private func syncSelectedSessionWithActivePane(notifySidebar: Bool) {
        let resolved: String? = isSplitModeEnabled
            ? (sessionId(for: activePane) ?? primarySessionId)
            : primarySessionId
        sessionStore.selectSession(id: resolved, notify: false)
        if notifySidebar {
            sidebarController.selectSessionIfNeeded(resolved)
        }
        if let resolved, let item = sessionStore.session(withId: resolved) {
            metricsStore.selectedSessionId = item.agyConversationId ?? item.id
            metricsStore.updateDisplayedSessionTitle(effectiveMetricsTitle(for: item))
        }
    }

    private func enterSplitMode() {
        guard !isSplitModeEnabled else { return }
        if primarySessionId == nil {
            primarySessionId = sessionStore.selectedSessionId
        }
        sidebarWasVisibleBeforeSplit = !sidebarItem.isCollapsed

        // Strategy A: adopt another already-running non-private session at 0 cost; otherwise open Quick Launcher.
        secondarySessionId = SplitSessionSelectionPolicy.defaultSecondarySessionId(
            excluding: primarySessionId,
            allSessions: sessionStore.allSessions,
            runningSessionIds: Set(terminalManager.runningSessionIds()),
            privacyState: sessionStore.privacyState,
            activityProvider: { [weak self] id in
                self?.activity(for: id) ?? .hibernated
            }
        )

        isSplitModeEnabled = true
        activePane = .primary
        installSplitTabKeyMonitor()

        ensureWindowWidthForSplitMode()
        if !sidebarItem.isCollapsed {
            setSidebarCollapsed(true, animated: true, persistPreference: false)
        }

        workspaceController.setSplitMode(true, activePane: activePane)
        syncSelectedSessionWithActivePane(notifySidebar: true)
        refreshWorkspace(wakeSelectedIfNeeded: false)
    }

    private func exitSplitMode(keepPane: WorkspacePaneSlot) {
        guard isSplitModeEnabled else { return }
        removeSplitTabKeyMonitor()
        let keptId: String?
        switch keepPane {
        case .primary:
            keptId = primarySessionId
        case .secondary:
            keptId = secondarySessionId ?? primarySessionId
        }

        primarySessionId = keptId
        secondarySessionId = nil
        isSplitModeEnabled = false
        activePane = .primary

        workspaceController.setSplitMode(false, activePane: .primary)

        let restoreCollapsed = !sidebarWasVisibleBeforeSplit
        sidebarWasVisibleBeforeSplit = false
        if sidebarItem.isCollapsed != restoreCollapsed {
            setSidebarCollapsed(restoreCollapsed, animated: true, persistPreference: false)
        }

        syncSelectedSessionWithActivePane(notifySidebar: true)
        refreshWorkspace(wakeSelectedIfNeeded: false)
    }

    private func installSplitTabKeyMonitor() {
        guard splitTabKeyMonitor == nil else { return }
        splitTabKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  !self.isTerminating,
                  self.isSplitModeEnabled,
                  event.window === self.window else {
                return event
            }
            let responder = self.window?.firstResponder
            let isEditingText = (responder is NSTextView) || (responder is NSTextField)
            let hasMarkedText = (responder as? NSTextInputClient)?.hasMarkedText() ?? false
            guard SplitPaneFocusKeyPolicy.shouldToggleSplitPaneFocus(
                isSplitMode: self.isSplitModeEnabled,
                keyCode: event.keyCode,
                modifierFlags: event.modifierFlags,
                isEditingTextInput: isEditingText,
                hasMarkedText: hasMarkedText
            ) else {
                return event
            }
            self.toggleSplitPaneFocus()
            return nil
        }
    }

    private func removeSplitTabKeyMonitor() {
        if let monitor = splitTabKeyMonitor {
            NSEvent.removeMonitor(monitor)
            splitTabKeyMonitor = nil
        }
    }

    private func toggleSplitPaneFocus() {
        guard isSplitModeEnabled else { return }
        let nextSlot = activePane.opposite
        workspaceDidFocusPane(nextSlot)
        if !workspaceController.focusTerminal(for: nextSlot) {
            window?.makeFirstResponder(nil)
        }
    }

    private func swapSplitPanes() {
        guard isSplitModeEnabled else { return }
        let oldPrimary = primarySessionId
        primarySessionId = secondarySessionId
        secondarySessionId = oldPrimary
        activePane = (activePane == .primary) ? .secondary : .primary
        workspaceController.setActivePane(activePane)
        syncSelectedSessionWithActivePane(notifySidebar: true)
        refreshWorkspace(wakeSelectedIfNeeded: false)
    }

    private func ensureWindowWidthForSplitMode() {
        guard let window else { return }
        let minSplitWindowWidth: CGFloat = 940
        guard window.frame.width < minSplitWindowWidth else { return }
        let screenFrame = (window.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let targetWidth = min(min(1120, screenFrame.width), max(window.frame.width, minSplitWindowWidth))
        guard targetWidth > window.frame.width + 2 else { return }
        var frame = window.frame
        frame.size.width = targetWidth
        if frame.maxX > screenFrame.maxX {
            frame.origin.x = max(screenFrame.minX, screenFrame.maxX - targetWidth)
        }
        window.setFrame(frame, display: true, animate: true)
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
        if isSplitModeEnabled {
            let otherSlot: WorkspacePaneSlot = (activePane == .primary) ? .secondary : .primary
            if sessionId(for: otherSlot) == id {
                activePane = otherSlot
                workspaceController.setActivePane(otherSlot)
                syncSelectedSessionWithActivePane(notifySidebar: false)
                _ = workspaceController.focusTerminal(for: otherSlot)
                syncMetricsSessionTitle(applyImmediately: true)
                syncToolboxWorkspaceContext()
                refreshFloatingTodos()
                if activeInspectorTab == .tokens {
                    refreshTokenMetrics(force: true)
                }
                return
            }
            explicitlyHibernatedIds.remove(id)
            setSessionId(id, for: activePane)
            syncSelectedSessionWithActivePane(notifySidebar: false)
            refreshWorkspace(wakeSelectedIfNeeded: true)
            if activeInspectorTab == .tokens {
                refreshTokenMetrics(force: true)
            }
            return
        }

        explicitlyHibernatedIds.remove(id)
        primarySessionId = id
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
        let targetSlot: WorkspacePaneSlot = isSplitModeEnabled ? activePane : .primary
        createNewSession(in: targetSlot, workspacePath: workspacePath)
    }

    private func createNewSession(in slot: WorkspacePaneSlot, workspacePath: String?) {
        let created = sessionStore.createNewAgySession(workspacePath: workspacePath)
        explicitlyHibernatedIds.remove(created.id)
        setSessionId(created.id, for: slot)
        if isSplitModeEnabled {
            activePane = slot
            workspaceController.setActivePane(slot)
        }
        metricsStore.selectedSessionId = created.id
        metricsStore.updateDisplayedSessionTitle(effectiveMetricsTitle(for: created))
        if let workspacePath {
            sidebarController.revealWorkspace(workspacePath)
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

    func sidebarDidRequestToggleWorkspacePin(_ path: String) {
        sessionStore.toggleWorkspacePin(path: path)
    }

    func sidebarDidRequestHibernateSession(_ id: String) {
        hibernateSession(id: id)
    }

    func sidebarDidRequestHibernateWorkspace(_ path: String) {
        hibernateWorkspace(path: path)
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

    func sidebarDidChangePinnedCardCollapsed(_ collapsed: Bool) {
        sessionStore.setPinnedCardCollapsed(collapsed)
    }

    func sidebarDidChangeArchiveCardCollapsed(_ collapsed: Bool) {
        sessionStore.setArchiveCardCollapsed(collapsed)
    }

    func sidebarDidRequestRefreshSessions() {
        reloadFromCLIAsync(force: true)
        if activeInspectorTab == .tokens {
            refreshTokenMetrics(force: true)
        } else {
            refreshTodayTokenBadge()
        }
        refreshAccount(forceCLIVersion: true)
    }

    func sidebarDidToggleGlobalPrivacy() {
        sessionStore.toggleGlobalPrivacy()
        handlePrivacyStateChanged()
    }

    func sidebarDidCommitCustomDisplayName(_ rawName: String) {
        sessionStore.setCustomDisplayName(rawName)
        syncAccountDisplayToUI()
        workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
    }

    func sidebarDidCancelEditingDisplayName() {
        workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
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

    func sidebarDidRequestNewCloudSession(projectName: String?, newProject: Bool) {
        let targetSlot: WorkspacePaneSlot = isSplitModeEnabled ? activePane : .primary
        let launchMode: CloudLaunchMode = newProject ? .newProject : .session
        let created = sessionStore.createCloudSession(projectName: projectName, launchMode: launchMode)
        explicitlyHibernatedIds.remove(created.id)
        setSessionId(created.id, for: targetSlot)
        if isSplitModeEnabled {
            activePane = targetSlot
            workspaceController.setActivePane(targetSlot)
        }
        metricsStore.selectedSessionId = created.agyConversationId ?? created.id
        metricsStore.updateDisplayedSessionTitle(effectiveMetricsTitle(for: created))
        refreshWorkspace(wakeSelectedIfNeeded: true)
    }

    func sidebarDidRequestOpenCloudAgentView() {
        let item = sessionStore.ensureCloudAgentViewSession()
        explicitlyHibernatedIds.remove(item.id)
        if isSplitModeEnabled {
            if primarySessionId == item.id {
                activePane = .primary
            } else if secondarySessionId == item.id {
                activePane = .secondary
            } else {
                setSessionId(item.id, for: activePane)
            }
            workspaceController.setActivePane(activePane)
            syncSelectedSessionWithActivePane(notifySidebar: false)
        } else {
            primarySessionId = item.id
            sessionStore.selectSession(id: item.id, notify: false)
        }
        metricsStore.selectedSessionId = item.id
        metricsStore.updateDisplayedSessionTitle(effectiveMetricsTitle(for: item))
        refreshSidebar()
        refreshWorkspace(wakeSelectedIfNeeded: true)
    }

    func sidebarDidRequestAddCloudProject() {
        let alert = NSAlert()
        alert.messageText = "新建 / 添加云端项目"
        alert.informativeText = "输入 Antigravity 云端项目名称（将通过 agy --remote-agent --project 启动）："
        alert.addButton(withTitle: "添加并新建会话")
        alert.addButton(withTitle: "仅添加项目")
        alert.addButton(withTitle: "取消")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.placeholderString = "例如：Backend Refactor"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        let handleResult: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            let rawName = input.stringValue
            if response == .alertFirstButtonReturn {
                if let name = self.sessionStore.addCloudProject(name: rawName) {
                    self.sidebarDidRequestNewCloudSession(projectName: name, newProject: false)
                    return
                }
            } else if response == .alertSecondButtonReturn {
                _ = self.sessionStore.addCloudProject(name: rawName)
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

    func sidebarDidRequestRenameCloudProject(_ projectName: String) {
        presentTextPrompt(
            title: "重命名云端项目",
            message: "输入新的云端项目名称（将更新该分组及旗下云端会话的 --project 参数）：",
            initial: projectName,
            confirmTitle: "保存"
        ) { [weak self] value in
            guard let self, let value else { return }
            _ = self.sessionStore.renameCloudProject(oldName: projectName, newName: value)
            self.refreshWorkspace(wakeSelectedIfNeeded: false)
        }
    }

    func sidebarDidRequestRemoveCloudProject(_ projectKey: String) {
        let isDefault = (projectKey == CloudSessionRecord.defaultProjectKey)
        let displayName = isDefault ? CloudSessionRecord.defaultProjectDisplayName : projectKey
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = isDefault ? "清空「\(displayName)」记录？" : "移除云端项目「\(displayName)」？"
        alert.informativeText = "将休眠并移除该项目在 MyAgy 中的本地记录；不会删除 Google 云端的真实项目与历史会话。"
        let removeBtn = alert.addButton(withTitle: isDefault ? "清空" : "移除")
        removeBtn.hasDestructiveAction = true
        alert.addButton(withTitle: "取消")

        presentSheetOrModal(alert) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else {
                self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())
                return
            }
            let removedIds = self.sessionStore.removeCloudProject(key: projectKey)
            self.isSuppressingStateChangeWorkspaceRefresh = true
            for sid in removedIds {
                self.explicitlyHibernatedIds.remove(sid)
                self.terminalManager.hibernateSession(id: sid)
                if self.primarySessionId == sid { self.primarySessionId = nil }
                if self.secondarySessionId == sid { self.secondarySessionId = nil }
            }
            self.isSuppressingStateChangeWorkspaceRefresh = false
            self.refreshWorkspace(wakeSelectedIfNeeded: false)
            self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())
        }
    }

    func sidebarDidRequestHibernateCloudProject(_ projectKey: String) {
        let targetIds = SidebarContextMenuBuilder.hibernatableCloudProjectSessionIds(
            in: sessionStore.allSessions,
            projectKey: projectKey,
            runtimeStateProvider: { [weak self] id in
                self?.terminalManager.runtimeState(for: id) ?? .hibernated
            }
        )
        guard !targetIds.isEmpty else { return }

        isSuppressingStateChangeWorkspaceRefresh = true
        for id in targetIds {
            explicitlyHibernatedIds.insert(id)
            terminalManager.hibernateSession(id: id)
        }
        isSuppressingStateChangeWorkspaceRefresh = false
        refreshAllUI(wakeSelectedIfNeeded: false)
    }

    func sidebarDidToggleCloudProjectPrivacy(_ projectKey: String) {
        sessionStore.toggleCloudProjectPrivacy(key: projectKey)
        handlePrivacyStateChanged()
    }

    func sidebarDidRequestCopyCloudConversationId(_ sessionId: String) {
        guard let cid = sessionStore.session(withId: sessionId)?.agyConversationId, !cid.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cid, forType: .string)
    }

    func sidebarDidRequestBindCloudConversationId(_ sessionId: String) {
        guard let session = sessionStore.session(withId: sessionId), session.isCloud else { return }
        presentTextPrompt(
            title: "绑定云端会话 ID",
            message: "输入要恢复的云端 Conversation ID（唤醒或重启时将使用 agy --remote-agent --conversation 恢复）：",
            initial: session.agyConversationId ?? "",
            confirmTitle: "保存"
        ) { [weak self] value in
            guard let self, let value else { return }
            if self.sessionStore.bindCloudConversationId(sessionId: sessionId, conversationId: value) {
                self.refreshWorkspace(wakeSelectedIfNeeded: false)
            }
        }
    }

    func sidebarDidRequestRemoveCloudSession(_ sessionId: String) {
        guard let session = sessionStore.session(withId: sessionId), session.isCloud else { return }
        if session.cloudLaunchMode == .agentView {
            explicitlyHibernatedIds.remove(sessionId)
            isSuppressingStateChangeWorkspaceRefresh = true
            terminalManager.hibernateSession(id: sessionId)
            isSuppressingStateChangeWorkspaceRefresh = false
            if primarySessionId == sessionId { primarySessionId = nil }
            if secondarySessionId == sessionId { secondarySessionId = nil }
            sessionStore.dismissCloudAgentViewSession()
            refreshWorkspace(wakeSelectedIfNeeded: false)
            workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "移除云端会话「\(session.title)」？"
        alert.informativeText = "仅从 MyAgy 侧边栏移除并关闭本地终端连接，不会删除 Google 云端保存的对话记录。"
        let removeBtn = alert.addButton(withTitle: "移除")
        removeBtn.hasDestructiveAction = true
        alert.addButton(withTitle: "取消")

        presentSheetOrModal(alert) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else {
                self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())
                return
            }
            self.explicitlyHibernatedIds.remove(sessionId)
            self.isSuppressingStateChangeWorkspaceRefresh = true
            self.terminalManager.hibernateSession(id: sessionId)
            self.isSuppressingStateChangeWorkspaceRefresh = false
            if self.primarySessionId == sessionId { self.primarySessionId = nil }
            if self.secondarySessionId == sessionId { self.secondarySessionId = nil }
            self.sessionStore.removeCloudSession(id: sessionId)
            self.refreshWorkspace(wakeSelectedIfNeeded: false)
            self.workspaceController.focusActiveTerminal(from: self.terminalManager.allMountedTerminalViews())
        }
    }

    func sidebarDidChangeCollapsedCloudProjects(_ keys: Set<String>) {
        sessionStore.setCollapsedCloudProjectKeys(keys)
    }

    func sidebarDidChangeCloudCardCollapsed(_ collapsed: Bool) {
        sessionStore.setCloudCardCollapsed(collapsed)
    }

    private func handlePrivacyStateChanged() {
        syncAccountDisplayToUI()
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

    func workspaceDidRequestToggleSidebar() {
        toggleSidebar(nil)
    }

    func workspaceDidRequestToggleSplitMode() {
        if isSplitModeEnabled {
            exitSplitMode(keepPane: activePane)
        } else {
            enterSplitMode()
        }
    }

    func workspaceDidRequestCloseSecondaryPane() {
        exitSplitMode(keepPane: .primary)
    }

    func workspaceDidRequestSwapSplitPanes() {
        swapSplitPanes()
    }

    func workspaceDidFocusPane(_ slot: WorkspacePaneSlot) {
        guard isSplitModeEnabled, activePane != slot else { return }
        activePane = slot
        workspaceController.setActivePane(slot)
        syncSelectedSessionWithActivePane(notifySidebar: true)
        syncMetricsSessionTitle(applyImmediately: true)
        syncToolboxWorkspaceContext()
        refreshFloatingTodos()
        if activeInspectorTab == .tokens {
            refreshTokenMetrics(force: true)
        }
    }

    func workspaceDidRequestToggleHibernateSession(in slot: WorkspacePaneSlot) {
        let targetSlot: WorkspacePaneSlot = isSplitModeEnabled ? slot : .primary
        guard let id = sessionId(for: targetSlot) ?? (targetSlot == .primary ? sessionStore.selectedSessionId : nil) else {
            return
        }
        if isSplitModeEnabled && activePane != targetSlot {
            activePane = targetSlot
            workspaceController.setActivePane(targetSlot)
            syncSelectedSessionWithActivePane(notifySidebar: true)
        }
        if terminalManager.runtimeState(for: id) == .running {
            hibernateSession(id: id)
        } else {
            wakeSession(id: id, in: targetSlot)
        }
    }

    func workspaceDidRequestNewSession(in slot: WorkspacePaneSlot, workspacePath: String?) {
        let targetSlot: WorkspacePaneSlot = isSplitModeEnabled ? slot : .primary
        createNewSession(in: targetSlot, workspacePath: workspacePath)
    }

    func workspaceDidSelectSessionFromSplitLauncher(_ sessionId: String) {
        guard isSplitModeEnabled else {
            sidebarDidSelectSession(sessionId)
            return
        }
        if primarySessionId == sessionId {
            workspaceDidFocusPane(.primary)
            _ = workspaceController.focusTerminal(for: .primary)
            return
        }
        explicitlyHibernatedIds.remove(sessionId)
        activePane = .secondary
        secondarySessionId = sessionId
        workspaceController.setActivePane(.secondary)
        syncSelectedSessionWithActivePane(notifySidebar: true)
        refreshWorkspace(wakeSelectedIfNeeded: true)
        if activeInspectorTab == .tokens {
            refreshTokenMetrics(force: true)
        }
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
        inspectorController.setDrawerVisible(true)
        workspaceController.setInspectorVisible(true)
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
        inspectorController.setDrawerVisible(false)
        workspaceController.setInspectorVisible(false)
        metricsStore.evictInactiveCaches()
        inspectorItem.animator().isCollapsed = true
        updateSidebarInspectorBadges()
        workspaceController.focusActiveTerminal(from: terminalManager.allMountedTerminalViews())
    }

    private func syncCollapsedInspectorState() {
        guard inspectorItem.isCollapsed,
              activeInspectorTab != nil || inspectorState.isVisible || inspectorController.hasMountedHostingViewForTesting else {
            return
        }
        activeInspectorTab = nil
        inspectorController.setDrawerVisible(false)
        workspaceController.setInspectorVisible(false)
        metricsStore.evictInactiveCaches()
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
        terminalManager.onOpenLocalFile = { [weak self] target in
            guard let self, !self.isTerminating else { return }
            self.handleOpenTerminalLocalFile(target)
        }
        terminalManager.onRevealFileInFinder = { [weak self] target in
            guard let self, !self.isTerminating else { return }
            TerminalFileLinkResolver.revealInFinder(target)
        }
        terminalManager.onStateChange = { [weak self] sessionId, _ in
            guard let self, !self.isTerminating else { return }
            self.lastSidebarSignature = self.sidebarSignature()
            self.sidebarController.refreshVisibleSessionCells()
            if !self.isSuppressingStateChangeWorkspaceRefresh,
               (self.sessionStore.selectedSessionId == sessionId
                || self.primarySessionId == sessionId
                || self.secondarySessionId == sessionId) {
                self.refreshWorkspace(wakeSelectedIfNeeded: false)
            }
        }

        sidebarCollapseObserver = sidebarItem.observe(\.isCollapsed, options: [.new]) { [weak self] _, change in
            guard let self, let collapsed = change.newValue else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isTerminating else { return }
                self.handleSidebarCollapseStateChanged(collapsed, syncTerminalLayout: true)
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
            self.sidebarController.setWindowVisible(visible && !self.sidebarItem.isCollapsed)
            if visible {
                self.workspaceController.refreshGreetingIfVisible()
                if changed {
                    self.runBackgroundPollTick()
                    self.startPollingTimer()
                }
            } else {
                self.stopPollingTimer()
                if changed {
                    DispatchQueue.global(qos: .utility).async {
                        malloc_zone_pressure_relief(nil, 0)
                    }
                }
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
        containerController.bottomBar.onRequestCLIUpdateCheck = { [weak self] in
            self?.refreshAccount(forceCLIVersion: true)
            self?.checkCLIUpdateAsync(force: true)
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
        settingsState.onSetShowStatusBarCPU = { [weak self] show in
            guard let self else { return }
            self.sessionStore.setShowStatusBarCPU(show)
            self.applyStatusBarDisplayConfig()
        }
        settingsState.onSetShowStatusBarMemory = { [weak self] show in
            guard let self else { return }
            self.sessionStore.setShowStatusBarMemory(show)
            self.applyStatusBarDisplayConfig()
        }
        settingsState.onSetShowStatusBarTemperature = { [weak self] show in
            guard let self else { return }
            self.sessionStore.setShowStatusBarTemperature(show)
            self.applyStatusBarDisplayConfig()
        }
        settingsState.onSetShowStatusBarCLIVersion = { [weak self] show in
            guard let self else { return }
            self.sessionStore.setShowStatusBarCLIVersion(show)
            self.applyStatusBarDisplayConfig()
        }
    }

    private func applyStatusBarDisplayConfig() {
        let cfg = sessionStore.statusBarDisplayConfig
        settingsState.showStatusBarCPU = cfg.showCPU
        settingsState.showStatusBarMemory = cfg.showMemory
        settingsState.showStatusBarTemperature = cfg.showTemperature
        settingsState.showStatusBarCLIVersion = cfg.showCLIVersion
        containerController.bottomBar.updateDisplayConfig(cfg)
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
        let unboundCloudIds = sessionStore.unboundCloudSessionIds
        let runningIds = terminalManager.runningSessionIds()
        let runningCids = runningIds.compactMap { sessionStore.session(withId: $0)?.agyConversationId }
        let livePath = metricsStore.liveStateFilePath
        let shouldCheckAccount = (tick % 10 == 0)
        let shouldCheckCLIVersion = shouldCheckAccount || (cachedCLIVersion == nil && tick % 2 == 0)
        let shouldRefreshTodayCost = (activeInspectorTab != .tokens && tick % 10 == 0)
        let store = sessionStore

        pollQueue.async { [weak self] in
            let discovered = store.discoverExternalDataOffMain(force: false)
            let pendingMappings = pendingIds.isEmpty ? [:] : PendingSessionMapReader.conversationIds(forPendingIds: pendingIds)
            var cloudMapEntries: [String: PendingSessionMapEntry] = [:]
            for cidKey in unboundCloudIds {
                if let entry = PendingSessionMapReader.entry(forPendingId: cidKey) {
                    cloudMapEntries[cidKey] = entry
                }
            }
            let convStates = runningCids.isEmpty ? [:] : SessionActivityReader.conversationStates(for: runningCids)
            let liveDict = readCachedJSONDict(at: livePath)
            let resolvedAccount: String?? = shouldCheckAccount ? .some(AccountService.resolveAccountName()) : nil
            let resolvedCLIVersion: String?? = shouldCheckCLIVersion ? .some(AccountService.resolveCLIVersion(forceRefresh: false)) : nil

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
                    let beforeWorkspaceSig = self.displayedWorkspaceSignature()
                    self.sessionStore.applyDiscoveredResult(discovered)
                    if self.displayedWorkspaceSignature() != beforeWorkspaceSig {
                        self.refreshWorkspace(wakeSelectedIfNeeded: false)
                    } else if self.settingsController.isOpen {
                        self.syncToolboxWorkspaceContext()
                    }
                    didReloadSidebar = true
                }

                self.reconcilePendingSessions(mappedIds: pendingMappings)
                self.reconcileCloudSessions(entries: cloudMapEntries)
                self.metricsStore.applyLiveState(liveDict)
                self.refreshCurrentSessionStatusBadge()

                let sig = self.sidebarSignature()
                if sig != self.lastSidebarSignature {
                    self.lastSidebarSignature = sig
                    if !didReloadSidebar {
                        self.sidebarController.refreshVisibleSessionCells()
                    }
                }

                if let account = resolvedAccount {
                    self.applyResolvedAccount(name: account, cliVersion: resolvedCLIVersion ?? self.cachedCLIVersion)
                } else if let cliVersion = resolvedCLIVersion {
                    self.applyResolvedCLIVersion(cliVersion)
                }

                if self.activeInspectorTab == .tokens {
                    self.refreshTokenMetrics(force: false)
                } else if shouldRefreshTodayCost {
                    self.refreshTodayTokenBadge()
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

    private var effectiveDisplayName: String? {
        sessionStore.effectiveDisplayName(fallbackAccountName: cachedAccountName)
    }

    private func syncAccountDisplayToUI() {
        let displayName = effectiveDisplayName
        sidebarController.updateAccount(
            name: displayName,
            customName: sessionStore.customDisplayName
        )
        workspaceController.updateGreetingContext(
            accountName: displayName,
            isAccountPrivate: sessionStore.privacyState.isAccountPrivate()
        )
    }

    private func applyResolvedAccount(name: String?, cliVersion: String?) {
        cachedAccountName = name
        applyResolvedCLIVersion(cliVersion)
        syncAccountDisplayToUI()
    }

    private func applyResolvedCLIVersion(_ cliVersion: String?) {
        if let valid = AccountService.normalizedCLIVersionNumber(cliVersion) {
            cachedCLIVersion = valid
            containerController.bottomBar.updateCLIVersion(valid)
            syncCLIUpdateAvailability()
            if !hasTriggeredInitialCLIUpdateCheck {
                hasTriggeredInitialCLIUpdateCheck = true
                checkCLIUpdateAsync(force: false)
            }
        } else if cachedCLIVersion == nil {
            containerController.bottomBar.updateCLIVersion(nil)
            containerController.bottomBar.updateAvailableCLIVersion(nil)
        }
    }

    private func checkCLIUpdateAsync(force: Bool) {
        CLIUpdateChecker.checkLatestVersion(force: force) { [weak self] remoteVersion in
            guard let self, !self.isTerminating else { return }
            if let remoteVersion {
                self.latestRemoteCLIVersion = remoteVersion
            }
            self.syncCLIUpdateAvailability()
        }
    }

    private func syncCLIUpdateAvailability() {
        guard let local = cachedCLIVersion,
              let remote = latestRemoteCLIVersion,
              CLIUpdateChecker.isVersion(remote, newerThan: local) else {
            containerController.bottomBar.updateAvailableCLIVersion(nil)
            return
        }
        containerController.bottomBar.updateAvailableCLIVersion(remote)
    }

    private func displayedWorkspaceSignature() -> String {
        let pId = isSplitModeEnabled ? primarySessionId : sessionStore.selectedSessionId
        let sId = isSplitModeEnabled ? secondarySessionId : nil
        let p = sessionStore.session(withId: pId)
        let s = sessionStore.session(withId: sId)
        let pSig = p.map { "\($0.id)|\($0.title)|\($0.workspacePath ?? "")|\($0.isWaitingForBackgroundTask)|\($0.isArchived)" } ?? "nil"
        let sSig = s.map { "\($0.id)|\($0.title)|\($0.workspacePath ?? "")|\($0.isWaitingForBackgroundTask)|\($0.isArchived)" } ?? "nil"
        let needsCount = (p == nil) || (isSplitModeEnabled && s == nil)
        let extra = needsCount ? "|\(sessionStore.allSessions.count)" : ""
        return "\(isSplitModeEnabled)|\(pSig)|\(sSig)\(extra)"
    }

    private func refreshTokenMetrics(force: Bool) {
        metricsStore.refresh(force: force) { [weak self] in
            self?.updateSidebarInspectorBadges()
        }
    }

    private func refreshTodayTokenBadge() {
        metricsStore.refreshTodayBadgeOnly { [weak self] in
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
        let statusBarCfg = sessionStore.statusBarDisplayConfig
        settingsState.showStatusBarCPU = statusBarCfg.showCPU
        settingsState.showStatusBarMemory = statusBarCfg.showMemory
        settingsState.showStatusBarTemperature = statusBarCfg.showTemperature
        settingsState.showStatusBarCLIVersion = statusBarCfg.showCLIVersion
    }

    private func applyCurrentAppearance() {
        let isDefaultPreset = (sessionStore.presetMode == "default")
        AppFonts.uiFamily = isDefaultPreset ? "" : sessionStore.uiFontFamily
        AppFonts.uiSize = isDefaultPreset ? 13 : sessionStore.uiFontSize
        let effectiveTerminalFamily = isDefaultPreset ? "" : sessionStore.terminalFontFamily
        let effectiveTerminalSize = isDefaultPreset ? 13 : sessionStore.terminalFontSize

        let theme = sessionStore.currentTheme
        window?.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        window?.backgroundColor = theme.sidebarBackground
        mainSplitView.applyTheme(theme)
        sidebarController.applyTheme(theme)
        workspaceController.applyTheme(theme)
        inspectorController.applyTheme(theme)
        settingsController.applyTheme(theme)
        containerController.bottomBar.applyTheme(theme)
        containerController.bottomBar.updateDisplayConfig(sessionStore.statusBarDisplayConfig)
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
            tokenBadge = formatChineseRate(speed, compact: true)
        } else if metricsStore.todayCostUSD > 0 {
            tokenBadge = "今日 \(formatCNY(metricsStore.todayCostUSD))"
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
                if primarySessionId == pid {
                    primarySessionId = cid
                }
                if secondarySessionId == pid {
                    secondarySessionId = cid
                }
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

    private func reconcileCloudSessions(entries: [String: PendingSessionMapEntry]) {
        guard !entries.isEmpty else { return }
        var changed = false
        for (sessionId, entry) in entries {
            if sessionStore.bindCloudConversationId(
                sessionId: sessionId,
                conversationId: entry.conversationId,
                modelId: entry.modelId
            ) {
                changed = true
                if sessionStore.selectedSessionId == sessionId {
                    metricsStore.selectedSessionId = entry.conversationId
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
        if isSplitModeEnabled {
            let primarySession = sessionStore.session(withId: primarySessionId)
            let secondarySession = sessionStore.session(withId: secondarySessionId)
            workspaceController.updateSessionStatus(currentSessionStatusBadge(for: primarySession), for: .primary)
            workspaceController.updateSessionStatus(currentSessionStatusBadge(for: secondarySession), for: .secondary)
        } else {
            let session = sessionStore.session(withId: primarySessionId ?? sessionStore.selectedSessionId)
            workspaceController.updateSessionStatus(currentSessionStatusBadge(for: session), for: .primary)
        }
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
            cloudProjects: sessionStore.cloudProjectGroups,
            cloudAgentViewSession: sessionStore.cloudAgentViewSession,
            selectedSessionId: sessionStore.selectedSessionId,
            privacyState: sessionStore.privacyState,
            activityProvider: { [weak self] id in
                self?.activity(for: id) ?? .hibernated
            }
        )
    }

    private func refreshWorkspace(wakeSelectedIfNeeded: Bool) {
        let totalCount = sessionStore.allSessions.count
        let shouldAllowTerminalFocus = wakeSelectedIfNeeded || !sidebarController.isTextInputFocused

        if !isSplitModeEnabled {
            primarySessionId = sessionStore.selectedSessionId
            guard let session = sessionStore.session(withId: primarySessionId) else {
                primarySessionId = nil
                workspaceController.showSession(
                    nil,
                    terminalView: nil,
                    runtimeState: .hibernated,
                    allMountedViews: terminalManager.allMountedTerminalViews(),
                    totalDiscoveredCount: totalCount,
                    isPrivate: false,
                    shouldFocusTerminal: shouldAllowTerminalFocus
                )
                syncMetricsSessionTitle(applyImmediately: true)
                syncToolboxWorkspaceContext()
                refreshFloatingTodos()
                return
            }

            let model = buildPaneRenderModel(
                for: session,
                slot: .primary,
                totalDiscoveredCount: totalCount,
                wakeIfNeeded: wakeSelectedIfNeeded
            )
            let expectedMetricsId = session.agyConversationId ?? session.id
            if metricsStore.selectedSessionId != expectedMetricsId {
                metricsStore.selectedSessionId = expectedMetricsId
            }
            workspaceController.showSession(
                model.session,
                terminalView: model.terminalView,
                runtimeState: model.runtimeState,
                allMountedViews: terminalManager.allMountedTerminalViews(),
                totalDiscoveredCount: totalCount,
                isPrivate: model.isPrivate,
                statusBadge: model.statusBadge,
                shouldFocusTerminal: shouldAllowTerminalFocus
            )
            syncMetricsSessionTitle(applyImmediately: true)
            syncToolboxWorkspaceContext()
            refreshFloatingTodos()
            return
        }

        // Split mode: validate both slots independently (clear deleted/archived/duplicate slots).
        if let pId = primarySessionId,
           sessionStore.session(withId: pId) == nil {
            primarySessionId = nil
        }
        if let sId = secondarySessionId,
           (sessionStore.session(withId: sId) == nil || sId == primarySessionId) {
            secondarySessionId = nil
        }

        let primarySession = sessionStore.session(withId: primarySessionId)
        let secondarySession = sessionStore.session(withId: secondarySessionId)

        let primaryModel = buildPaneRenderModel(
            for: primarySession,
            slot: .primary,
            totalDiscoveredCount: totalCount,
            wakeIfNeeded: wakeSelectedIfNeeded && activePane == .primary
        )
        let secondaryModel = buildPaneRenderModel(
            for: secondarySession,
            slot: .secondary,
            totalDiscoveredCount: totalCount,
            wakeIfNeeded: wakeSelectedIfNeeded && activePane == .secondary
        )

        let quickCandidates: [SplitQuickPickCandidate]
        let primaryWsPath: String?
        let primaryWsLabel: String?
        if secondarySession == nil {
            quickCandidates = SplitSessionSelectionPolicy.quickPickCandidates(
                excluding: primarySessionId,
                allSessions: sessionStore.allSessions,
                privacyState: sessionStore.privacyState,
                activityProvider: { [weak self] id in
                    self?.activity(for: id) ?? .hibernated
                }
            )
            primaryWsPath = primarySession?.workspacePath
            if let ws = primaryWsPath {
                if sessionStore.isWorkspacePrivate(ws) {
                    primaryWsLabel = SessionStore.privacyMask
                } else {
                    let folder = URL(fileURLWithPath: ws).lastPathComponent
                    primaryWsLabel = folder.isEmpty ? ws : folder
                }
            } else {
                primaryWsLabel = nil
            }
        } else {
            quickCandidates = []
            primaryWsPath = nil
            primaryWsLabel = nil
        }

        syncSelectedSessionWithActivePane(notifySidebar: false)
        let focusSlot: WorkspacePaneSlot? = (shouldAllowTerminalFocus && (window?.isKeyWindow == true || wakeSelectedIfNeeded)) ? activePane : nil
        workspaceController.showSplitPanes(
            primary: primaryModel,
            secondary: secondaryModel,
            allMountedViews: terminalManager.allMountedTerminalViews(),
            quickLauncherCandidates: quickCandidates,
            primaryWorkspacePath: primaryWsPath,
            primaryWorkspaceDisplayName: primaryWsLabel,
            focusSlot: focusSlot
        )
        syncMetricsSessionTitle(applyImmediately: true)
        syncToolboxWorkspaceContext()
        refreshFloatingTodos()
    }

    private func buildPaneRenderModel(
        for session: SessionItem?,
        slot: WorkspacePaneSlot,
        totalDiscoveredCount: Int,
        wakeIfNeeded: Bool
    ) -> WorkspacePaneRenderModel {
        guard let session else {
            return WorkspacePaneRenderModel(
                session: nil,
                terminalView: nil,
                runtimeState: .hibernated,
                totalDiscoveredCount: totalDiscoveredCount,
                isPrivate: false,
                statusBadge: nil
            )
        }
        var viewToShow = terminalManager.activeTerminalView(for: session.id)
        if viewToShow == nil && wakeIfNeeded && !explicitlyHibernatedIds.contains(session.id) {
            let expectedFrame = workspaceController.expectedTerminalFrame(
                for: terminalManager.currentResolvedTerminalFont,
                in: slot
            )
            isSuppressingStateChangeWorkspaceRefresh = true
            viewToShow = terminalManager.startOrGetTerminal(for: session, initialFrame: expectedFrame)
            isSuppressingStateChangeWorkspaceRefresh = false
        }
        return WorkspacePaneRenderModel(
            session: session,
            terminalView: viewToShow,
            runtimeState: terminalManager.runtimeState(for: session.id),
            totalDiscoveredCount: totalDiscoveredCount,
            isPrivate: sessionStore.isSessionPrivate(session),
            statusBadge: currentSessionStatusBadge(for: session)
        )
    }

    private func handleOpenTerminalLocalFile(_ target: TerminalFileLinkTarget) {
        TerminalFileLinkResolver.openWithDefaultApp(target)
    }

    private func handleSessionExitedCleanly(id: String) {
        explicitlyHibernatedIds.insert(id)
        if id.hasPrefix("cloud-") {
            pollQueue.async { [weak self] in
                let entry = PendingSessionMapReader.entry(forPendingId: id)
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.isTerminating else { return }
                    if let entry {
                        self.reconcileCloudSessions(entries: [id: entry])
                    }
                    self.refreshAllUI(wakeSelectedIfNeeded: false)
                }
            }
            return
        }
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

    private func hibernateWorkspace(path: String) {
        let targetIds = SidebarContextMenuBuilder.hibernatableWorkspaceSessionIds(
            in: sessionStore.allSessions,
            workspacePath: path,
            runtimeStateProvider: { [weak self] id in
                self?.terminalManager.runtimeState(for: id) ?? .hibernated
            }
        )
        guard !targetIds.isEmpty else { return }

        var pendingIdsToRemove: [String] = []
        isSuppressingStateChangeWorkspaceRefresh = true
        for id in targetIds {
            explicitlyHibernatedIds.insert(id)
            terminalManager.hibernateSession(id: id)
            if id.hasPrefix("pending-") {
                pendingIdsToRemove.append(id)
            }
        }
        isSuppressingStateChangeWorkspaceRefresh = false

        for pid in pendingIdsToRemove {
            explicitlyHibernatedIds.remove(pid)
            sessionStore.removePendingSession(id: pid)
        }
        refreshAllUI(wakeSelectedIfNeeded: false)
    }

    private func wakeSession(id: String, in preferredSlot: WorkspacePaneSlot? = nil) {
        guard let session = sessionStore.session(withId: id) else { return }
        explicitlyHibernatedIds.remove(id)
        let targetSlot: WorkspacePaneSlot
        if isSplitModeEnabled {
            if let preferredSlot {
                targetSlot = preferredSlot
            } else if secondarySessionId == id {
                targetSlot = .secondary
            } else if primarySessionId == id {
                targetSlot = .primary
            } else {
                targetSlot = activePane
            }
            activePane = targetSlot
            setSessionId(id, for: targetSlot)
            workspaceController.setActivePane(targetSlot)
            syncSelectedSessionWithActivePane(notifySidebar: true)
        } else {
            targetSlot = .primary
            primarySessionId = id
            sessionStore.selectSession(id: id)
        }
        let expectedFrame = workspaceController.expectedTerminalFrame(
            for: terminalManager.currentResolvedTerminalFont,
            in: targetSlot
        )
        isSuppressingStateChangeWorkspaceRefresh = true
        _ = terminalManager.startOrGetTerminal(for: session, initialFrame: expectedFrame)
        isSuppressingStateChangeWorkspaceRefresh = false
        refreshWorkspace(wakeSelectedIfNeeded: false)
    }

    private func restartSession(id: String) {
        guard let session = sessionStore.session(withId: id) else { return }
        explicitlyHibernatedIds.remove(id)
        let targetSlot: WorkspacePaneSlot
        if isSplitModeEnabled {
            if secondarySessionId == id {
                targetSlot = .secondary
            } else if primarySessionId == id {
                targetSlot = .primary
            } else {
                targetSlot = activePane
            }
            activePane = targetSlot
            setSessionId(id, for: targetSlot)
            workspaceController.setActivePane(targetSlot)
            syncSelectedSessionWithActivePane(notifySidebar: false)
        } else {
            targetSlot = .primary
            primarySessionId = id
            sessionStore.selectSession(id: id, notify: false)
        }
        let expectedFrame = workspaceController.expectedTerminalFrame(
            for: terminalManager.currentResolvedTerminalFont,
            in: targetSlot
        )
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

/// Seamless canvas-colored main split view so three-column rounded cards float with uniform 10pt gutters
/// without a dark vertical hairline slicing across the top/bottom margins, while remaining fully draggable.
private final class MainCanvasSplitView: NSSplitView {
    private var canvasColor: NSColor = ThemeID.claudeCode.theme.sidebarBackground

    override var dividerThickness: CGFloat { 1.0 }

    override var dividerColor: NSColor { canvasColor }

    func applyTheme(_ theme: AppTheme) {
        canvasColor = theme.sidebarBackground
        needsDisplay = true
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
            bottomBar.heightAnchor.constraint(equalToConstant: 28),
        ])
    }
}
