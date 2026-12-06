import AppKit

protocol SidebarViewControllerDelegate: AnyObject {
    func sidebarDidSelectSession(_ id: String)
    func sidebarDidRequestNewSession(workspacePath: String?)
    func sidebarDidRequestAddWorkspace()
    func sidebarDidRequestRemoveWorkspace(_ path: String)
    func sidebarDidRequestRenameWorkspace(_ path: String)
    func sidebarDidRequestArchiveWorkspace(_ path: String)
    func sidebarDidRequestDeleteWorkspace(_ path: String)
    func sidebarDidRequestOpenWorkspaceInFinder(_ path: String)
    func sidebarDidRequestRenameSession(_ id: String)
    func sidebarDidRequestTogglePin(_ id: String)
    func sidebarDidRequestHibernateSession(_ id: String)
    func sidebarDidRequestRestartSession(_ id: String)
    func sidebarDidRequestDeleteSession(_ id: String)
    func sidebarDidRequestArchiveSession(_ id: String, folderId: String?)
    func sidebarDidRequestUnarchiveSession(_ id: String)
    func sidebarDidRequestCreateArchiveFolder(assigningSessionId: String?)
    func sidebarDidRequestUnarchiveFolder(_ folderId: String)
    func sidebarDidRequestRenameArchiveFolder(_ folderId: String)
    func sidebarDidRequestDeleteArchiveFolder(_ folderId: String)
    func sidebarDidChangeCollapsedWorkspaces(_ paths: Set<String>)
    func sidebarDidChangeCollapsedArchiveFolders(_ folderIds: Set<String>)
    func sidebarDidChangeDefaultCardCollapsed(_ collapsed: Bool)
    func sidebarDidChangeArchiveCardCollapsed(_ collapsed: Bool)
    func sidebarDidRequestToggleInspector(_ tab: RightInspectorTab)
    func sidebarDidRequestRefreshSessions()
    func sidebarDidToggleGlobalPrivacy()
    func sidebarDidToggleWorkspacePrivacy(_ path: String)
    func sidebarDidToggleArchiveFolderPrivacy(_ folderId: String)
    func sidebarDidToggleSessionPrivacy(_ id: String)
    func sidebarDidDismissSearch()
}

final class SidebarViewController: NSViewController, NSMenuDelegate, NSTextFieldDelegate {
    weak var delegate: SidebarViewControllerDelegate?

    private static let headerIconConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
    private static let searchDebounceDelay: TimeInterval = 0.06

    // Four framed sections
    private let actionsCard = FramedCardView()
    private let workspacesCard = FramedCardView()
    private let defaultWorkspaceCard = FramedCardView()
    private let archiveCard = FramedCardView()

    // Section 1: Account + Inspector nav buttons
    private let accountRowView = NSView()
    private let accountAvatarView = AccountAvatarView()
    private let accountNameLabel = NSTextField(labelWithString: "未检测到账户")
    private let accountPrivacyButton = AccountPrivacyToggleButton()
    private let accountDivider = NSView()
    private let tokenNavButton = SidebarNavButtonView(
        symbolName: "gauge.with.dots.needle.67percent",
        fallbackSymbol: "chart.bar",
        title: "统计",
        badge: "查看"
    )
    private let actionsDivider = NSView()
    private let themeNavButton = SidebarNavButtonView(
        symbolName: "paintbrush",
        fallbackSymbol: "paintbrush",
        title: "主题",
        badge: "Claude Code"
    )
    private let toolboxDivider = NSView()
    private let toolboxNavButton = SidebarNavButtonView(
        symbolName: "square.grid.2x2",
        fallbackSymbol: "wrench.and.screwdriver",
        title: "工具箱",
        badge: "打开"
    )

    // Section 2: Workspaces + Search/Filter
    private let workspacesHeaderLabel = NSTextField(labelWithString: "工作区")
    private let searchWorkspacesButton = SidebarHeaderIconButton(frame: .zero)
    private let refreshWorkspacesButton = SidebarHeaderIconButton(frame: .zero)
    private let addWorkspaceButton = SidebarHeaderIconButton(frame: .zero)
    private let filterWorkspacesButton = SidebarHeaderIconButton(frame: .zero)
    private let workspacesCollapseButton = SidebarHeaderIconButton(frame: .zero)
    private let workspacesDivider = NSView()
    private let searchBarContainer = NSView()
    private let searchInputBox = NSView()
    private let searchInputIcon = NSImageView()
    private let searchTextField = NSTextField()
    private let searchClearButton = SidebarHeaderIconButton(frame: .zero)
    private let filterStatusBar = NSView()
    private let filterStatusLabel = NSTextField(labelWithString: "")
    private let filterResetButton = SidebarHeaderIconButton(frame: .zero)
    private var searchBarHeightConstraint: NSLayoutConstraint?
    private var filterStatusBarHeightConstraint: NSLayoutConstraint?
    private let outlineScrollView = NSScrollView()
    private let outlineView = NSOutlineView()
    private let outlineEmptyLabel = NSTextField(labelWithString: "暂无工作区，点击右上角文件夹图标添加")

    // Section 3: Default Workspace
    private let defaultHeaderLabel = NSTextField(labelWithString: "默认工作区")
    private let defaultHintLabel = NSTextField(labelWithString: "未绑定")
    private let newDefaultSessionButton = SidebarHeaderIconButton(frame: .zero)
    private let defaultCollapseButton = SidebarHeaderIconButton(frame: .zero)
    private let defaultDivider = NSView()
    private let defaultScrollView = NSScrollView()
    private let defaultTableView = NSTableView()
    private let defaultEmptyLabel = NSTextField(labelWithString: "暂无未绑定目录的会话")

    // Section 4: Archive
    private let archiveHeaderLabel = NSTextField(labelWithString: "归档")
    private let archiveCountLabel = NSTextField(labelWithString: "(0)")
    private let newArchiveFolderButton = SidebarHeaderIconButton(frame: .zero)
    private let archiveCollapseButton = SidebarHeaderIconButton(frame: .zero)
    private let archiveDivider = NSView()
    private let archiveScrollView = NSScrollView()
    private let archiveOutlineView = NSOutlineView()
    private let archiveEmptyLabel = NSTextField(labelWithString: "暂无归档会话\n右键会话选择「归档」")

    private let outlineContextMenu = NSMenu()
    private let defaultContextMenu = NSMenu()
    private let archiveContextMenu = NSMenu()

    // Dedicated adapters & collapsible card controllers
    private let workspaceAdapter = WorkspaceOutlineAdapter()
    private let archiveAdapter = ArchiveOutlineAdapter()
    private let defaultAdapter = DefaultSessionsTableAdapter()
    private let defaultCardController = SidebarCollapsibleCardController(initialCollapsed: false)
    private let archiveCardController = SidebarCollapsibleCardController(initialCollapsed: true)

    // State
    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var activeInspectorTab: RightInspectorTab? = nil
    private var workspaceGroups: [WorkspaceGroup] = []
    private var defaultSessions: [SessionItem] = []
    private var archiveFolderGroups: [ArchiveFolderGroup] = []
    private var unfiledArchivedSessions: [SessionItem] = []
    private var selectedSessionId: String?
    private var privacyState: PrivacyState = PrivacyState()
    private var rawAccountName: String = ""
    private var activityProvider: (String) -> SessionActivity = { _ in .hibernated }
    private var animationsSuspended: Bool = false

    private var collapsedWorkspacePaths: Set<String> = []
    private var collapsedArchiveFolderIds: Set<String> = []

    private var activeFilter: SidebarSessionFilter = .all
    private var isSearchExpanded: Bool = false
    private var searchQuery: String = ""
    private var searchDebounceWorkItem: DispatchWorkItem?

    private var lastWorkspaceStructureKey: [String] = []
    private var lastDefaultStructureKey: [String] = []
    private var lastArchiveStructureKey: [String] = []
    private var lastBadgeSignature: String = ""
    private var lastAccountSignature: String = ""
    private var lastSelectionChangeEventNumber: Int?

    private var trimmedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isFlatMode: Bool {
        activeFilter != .all || !trimmedSearchQuery.isEmpty
    }

    var filterAndSearchSignature: String {
        "\(activeFilter.rawValue)|\(trimmedSearchQuery)"
    }

    // Internal testing hooks
    var selectedSessionIdForTesting: String? { selectedSessionId }
    var collapsedWorkspacePathsForTesting: Set<String> { collapsedWorkspacePaths }
    var collapsedArchiveFolderIdsForTesting: Set<String> { collapsedArchiveFolderIds }
    var workspaceOutlineViewForTesting: NSOutlineView { outlineView }
    var defaultTableViewForTesting: NSTableView { defaultTableView }
    var archiveOutlineViewForTesting: NSOutlineView { archiveOutlineView }

    deinit {
        searchDebounceWorkItem?.cancel()
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 270, height: 700))
        root.wantsLayer = true
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        wireAdapters()
        setupLayout()
        applyTheme(currentTheme)
    }

    // MARK: - Public Updates

    func setWindowVisible(_ visible: Bool) {
        let suspended = !visible
        guard animationsSuspended != suspended else { return }
        animationsSuspended = suspended
        workspaceAdapter.animationsSuspended = suspended
        archiveAdapter.animationsSuspended = suspended
        defaultAdapter.animationsSuspended = suspended

        let applyToTable: (NSTableView) -> Void = { table in
            table.enumerateAvailableRowViews { rowView, _ in
                (rowView.view(atColumn: 0) as? SessionItemCellView)?.setAnimationsSuspended(suspended)
            }
        }
        applyToTable(outlineView)
        if !defaultCardController.isCollapsed { applyToTable(defaultTableView) }
        if !archiveCardController.isCollapsed { applyToTable(archiveOutlineView) }
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        workspaceAdapter.currentTheme = theme
        archiveAdapter.currentTheme = theme
        defaultAdapter.currentTheme = theme

        view.layer?.backgroundColor = theme.sidebarBackground.cgColor
        applyFonts()

        actionsCard.applyTheme(theme)
        workspacesCard.applyTheme(theme)
        defaultWorkspaceCard.applyTheme(theme)
        archiveCard.applyTheme(theme)

        accountAvatarView.applyTheme(theme)
        accountNameLabel.textColor = theme.primaryText
        accountPrivacyButton.configure(isPrivacyMode: privacyState.isAccountPrivate(), theme: theme)
        accountDivider.layer?.backgroundColor = theme.borderColor.cgColor

        actionsDivider.layer?.backgroundColor = theme.borderColor.cgColor
        toolboxDivider.layer?.backgroundColor = theme.borderColor.cgColor
        tokenNavButton.applyTheme(theme, isActive: activeInspectorTab == .tokens)
        themeNavButton.applyTheme(theme, isActive: activeInspectorTab == .appearance)
        toolboxNavButton.applyTheme(theme, isActive: activeInspectorTab == .toolbox)

        workspacesHeaderLabel.textColor = theme.primaryText
        searchWorkspacesButton.applyTheme(theme)
        refreshWorkspacesButton.applyTheme(theme)
        addWorkspaceButton.applyTheme(theme)
        filterWorkspacesButton.applyTheme(theme)
        workspacesCollapseButton.applyTheme(theme)
        workspacesDivider.layer?.backgroundColor = theme.borderColor.cgColor
        applySearchAndFilterTheme(theme)
        outlineEmptyLabel.textColor = theme.secondaryText

        defaultHeaderLabel.textColor = theme.primaryText
        defaultHintLabel.textColor = theme.secondaryText
        newDefaultSessionButton.applyTheme(theme)
        defaultCollapseButton.applyTheme(theme)
        defaultDivider.layer?.backgroundColor = theme.borderColor.cgColor
        defaultEmptyLabel.textColor = theme.secondaryText

        archiveHeaderLabel.textColor = theme.primaryText
        archiveCountLabel.textColor = theme.secondaryText
        newArchiveFolderButton.applyTheme(theme)
        archiveCollapseButton.applyTheme(theme)
        archiveDivider.layer?.backgroundColor = theme.borderColor.cgColor
        archiveEmptyLabel.textColor = theme.secondaryText

        defaultTableView.rowHeight = (30.0 * AppFonts.scale).rounded()
        reloadOutlinePreservingExpansion()

        if archiveCardController.isCollapsed {
            archiveCardController.needsReloadOnExpand = true
        } else {
            archiveAdapter.rebuildNodes(folders: archiveFolderGroups, unfiled: unfiledArchivedSessions)
            reloadArchiveOutlinePreservingExpansion()
            archiveCardController.needsReloadOnExpand = false
        }

        if defaultCardController.isCollapsed {
            defaultCardController.needsReloadOnExpand = true
        } else {
            defaultAdapter.updateDisplayedSessions(defaultSessions)
            defaultTableView.reloadData()
            defaultCardController.needsReloadOnExpand = false
        }

        updateRowViewsTheme(outlineView, theme: theme)
        updateRowViewsTheme(archiveOutlineView, theme: theme)
        updateRowViewsTheme(defaultTableView, theme: theme)
        lastBadgeSignature = ""
        syncSelection(scrollToVisible: false)
    }

    func updateAccount(name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isPrivate = privacyState.isAccountPrivate()
        let sig = "\(trimmed)|\(isPrivate)"
        guard sig != lastAccountSignature else { return }
        rawAccountName = trimmed
        refreshAccountRow()
    }

    func updateInspectorButtons(
        activeTab: RightInspectorTab?,
        tokenBadge: String,
        tokenBadgeAccent: Bool,
        themeBadge: String,
        toolboxBadge: String = "打开",
        toolboxBadgeAccent: Bool = false
    ) {
        let sig = "\(String(describing: activeTab))|\(tokenBadge)|\(tokenBadgeAccent)|\(themeBadge)|\(toolboxBadge)|\(toolboxBadgeAccent)|\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)"
        guard sig != lastBadgeSignature else { return }
        lastBadgeSignature = sig

        self.activeInspectorTab = activeTab
        tokenNavButton.setBadge(tokenBadge, highlighted: tokenBadgeAccent)
        themeNavButton.setBadge(themeBadge, highlighted: false)
        toolboxNavButton.setBadge(toolboxBadge, highlighted: toolboxBadgeAccent)
        tokenNavButton.applyTheme(currentTheme, isActive: activeTab == .tokens)
        themeNavButton.applyTheme(currentTheme, isActive: activeTab == .appearance)
        toolboxNavButton.applyTheme(currentTheme, isActive: activeTab == .toolbox)
    }

    func reloadSessions(
        workspaceGroups: [WorkspaceGroup],
        defaultSessions: [SessionItem],
        archiveFolders: [ArchiveFolderGroup],
        unfiledArchivedSessions: [SessionItem],
        selectedSessionId: String?,
        privacyState: PrivacyState,
        activityProvider: @escaping (String) -> SessionActivity
    ) {
        let selectionChanged = (self.selectedSessionId != selectedSessionId)
        let privacyChanged = (self.privacyState != privacyState)
        self.workspaceGroups = workspaceGroups
        self.defaultSessions = defaultSessions
        self.archiveFolderGroups = archiveFolders
        self.unfiledArchivedSessions = unfiledArchivedSessions
        self.selectedSessionId = selectedSessionId
        self.privacyState = privacyState
        self.activityProvider = activityProvider

        syncAdapterContext()

        if privacyChanged {
            refreshAccountRow()
        }

        let nextDefaultKey = defaultSessions.map(\.id)
        let nextArchiveKey = archiveStructureKey(archiveFolders, unfiled: unfiledArchivedSessions)

        applyWorkspaceListUpdate(preserveSelection: false)

        // Default Workspace Card (never mutates displayedSessions while collapsed)
        if defaultCardController.isCollapsed {
            defaultCardController.needsReloadOnExpand = true
            lastDefaultStructureKey = nextDefaultKey
        } else {
            defaultAdapter.updateDisplayedSessions(defaultSessions)
            if nextDefaultKey != lastDefaultStructureKey || defaultCardController.needsReloadOnExpand {
                lastDefaultStructureKey = nextDefaultKey
                defaultCardController.needsReloadOnExpand = false
                defaultTableView.reloadData()
            } else {
                defaultAdapter.refreshVisibleCells(in: defaultTableView, now: Date())
            }
        }
        updateDefaultEmptyState()

        // Archive Card (never mutates archiveAdapter.rootNodes while collapsed)
        if archiveCardController.isCollapsed {
            archiveCardController.needsReloadOnExpand = true
            lastArchiveStructureKey = nextArchiveKey
        } else {
            archiveAdapter.rebuildNodes(folders: archiveFolders, unfiled: unfiledArchivedSessions)
            if nextArchiveKey != lastArchiveStructureKey || archiveCardController.needsReloadOnExpand {
                lastArchiveStructureKey = nextArchiveKey
                archiveCardController.needsReloadOnExpand = false
                reloadArchiveOutlinePreservingExpansion()
            } else {
                archiveAdapter.refreshVisibleCells(in: archiveOutlineView, now: Date())
            }
        }

        let archivedCount = archiveFolders.reduce(0) { $0 + $1.sessions.count } + unfiledArchivedSessions.count
        let countText = "(\(archivedCount))"
        if archiveCountLabel.stringValue != countText {
            archiveCountLabel.stringValue = countText
        }
        updateArchiveEmptyState()

        syncSelection(scrollToVisible: selectionChanged)
    }

    func selectSessionIfNeeded(_ sessionId: String?) {
        guard selectedSessionId != sessionId else { return }
        selectedSessionId = sessionId
        syncSelection(scrollToVisible: true)
    }

    func refreshVisibleSessionCells() {
        let now = Date()
        if activeFilter == .generating || activeFilter == .active {
            applyWorkspaceListUpdate(preserveSelection: true)
        } else {
            workspaceAdapter.refreshVisibleCells(in: outlineView, now: now)
        }
        if !defaultCardController.isCollapsed {
            defaultAdapter.refreshVisibleCells(in: defaultTableView, now: now)
        }
        if !archiveCardController.isCollapsed {
            archiveAdapter.refreshVisibleCells(in: archiveOutlineView, now: now)
        }
    }

    func restoreExpansionState(
        collapsedWorkspaces: Set<String>,
        collapsedArchiveFolders: Set<String>,
        defaultCardCollapsed: Bool,
        archiveCardCollapsed: Bool
    ) {
        self.collapsedWorkspacePaths = collapsedWorkspaces
        self.collapsedArchiveFolderIds = collapsedArchiveFolders
        setDefaultCollapsed(defaultCardCollapsed, notify: false)
        setArchiveCollapsed(archiveCardCollapsed, notify: false)
    }

    func revealWorkspace(_ path: String) {
        if collapsedWorkspacePaths.remove(path) != nil {
            if let node = workspaceAdapter.nodeForWorkspace(path: path) {
                workspaceAdapter.isRestoringExpansion = true
                outlineView.expandItem(node)
                workspaceAdapter.isRestoringExpansion = false
            }
            updateWorkspacesCollapseButton()
            delegate?.sidebarDidChangeCollapsedWorkspaces(collapsedWorkspacePaths)
            syncSelection(scrollToVisible: false)
        }
    }

    func revealArchiveFolder(_ folderId: String?) {
        guard let folderId else { return }
        if collapsedArchiveFolderIds.remove(folderId) != nil {
            if let node = archiveAdapter.nodeForFolder(id: folderId) {
                archiveAdapter.isRestoringExpansion = true
                archiveOutlineView.expandItem(node)
                archiveAdapter.isRestoringExpansion = false
            }
            delegate?.sidebarDidChangeCollapsedArchiveFolders(collapsedArchiveFolderIds)
            syncSelection(scrollToVisible: false)
        }
    }

    func handleWorkspaceRenamed(from oldPath: String, to newPath: String) {
        if collapsedWorkspacePaths.remove(oldPath) != nil {
            collapsedWorkspacePaths.insert(newPath)
        }
    }

    func handleWorkspaceRemoved(_ path: String) {
        collapsedWorkspacePaths.remove(path)
    }

    func revealDefaultWorkspace() {
        if defaultCardController.isCollapsed {
            setDefaultCollapsed(false, notify: true)
        }
    }

    func revealArchive() {
        if archiveCardController.isCollapsed {
            setArchiveCollapsed(false, notify: true)
        }
    }

    // MARK: - Testing Helpers

    func applySearchQueryForTesting(_ query: String, flushImmediately: Bool = true) {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        isSearchExpanded = !query.isEmpty
        searchQuery = query
        searchTextField.stringValue = query
        if flushImmediately {
            applyWorkspaceListUpdate(preserveSelection: true)
        }
    }

    @discardableResult
    func submitSearchEnterForTesting() -> Bool {
        flushPendingSearchIfNeeded()
        if isFlatMode, let first = workspaceAdapter.flatSessionNodes.first {
            commitUserSessionSelection(first.session.id)
            return true
        }
        return false
    }

    func setDefaultCollapsedForTesting(_ collapsed: Bool) {
        setDefaultCollapsed(collapsed, notify: false)
    }

    func setArchiveCollapsedForTesting(_ collapsed: Bool) {
        setArchiveCollapsed(collapsed, notify: false)
    }

    // MARK: - Adapter Wiring & Selection Single Source of Truth

    private func wireAdapters() {
        workspaceAdapter.onAddSessionInWorkspace = { [weak self] path in
            self?.delegate?.sidebarDidRequestNewSession(workspacePath: path)
        }
        workspaceAdapter.onUserSelectSession = { [weak self] id in
            self?.commitUserSessionSelection(id)
        }
        workspaceAdapter.onRowClickedSession = { [weak self] id in
            self?.handleSessionRowClick(id)
        }
        workspaceAdapter.onRowDoubleClickedSession = { [weak self] id in
            self?.handleSessionRowDoubleClick(id)
        }
        workspaceAdapter.onToggleWorkspaceHeader = { [weak self] groupNode in
            self?.toggleWorkspaceGroupExpansion(groupNode)
        }
        workspaceAdapter.onWorkspaceExpansionChanged = { [weak self] path, expanded in
            guard let self else { return }
            let changed = expanded
                ? (self.collapsedWorkspacePaths.remove(path) != nil)
                : self.collapsedWorkspacePaths.insert(path).inserted
            if changed {
                self.updateWorkspacesCollapseButton()
                self.delegate?.sidebarDidChangeCollapsedWorkspaces(self.collapsedWorkspacePaths)
            }
            if expanded {
                self.syncSelection(scrollToVisible: false)
            }
        }

        archiveAdapter.onUserSelectSession = { [weak self] id in
            self?.commitUserSessionSelection(id)
        }
        archiveAdapter.onRowClickedSession = { [weak self] id in
            self?.handleSessionRowClick(id)
        }
        archiveAdapter.onRowDoubleClickedSession = { [weak self] id in
            self?.handleSessionRowDoubleClick(id)
        }
        archiveAdapter.onToggleFolderHeader = { [weak self] folderNode in
            self?.toggleArchiveFolderExpansion(folderNode)
        }
        archiveAdapter.onFolderExpansionChanged = { [weak self] folderId, expanded in
            guard let self else { return }
            let changed = expanded
                ? (self.collapsedArchiveFolderIds.remove(folderId) != nil)
                : self.collapsedArchiveFolderIds.insert(folderId).inserted
            if changed {
                self.delegate?.sidebarDidChangeCollapsedArchiveFolders(self.collapsedArchiveFolderIds)
            }
            if expanded {
                self.syncSelection(scrollToVisible: false)
            }
        }
        archiveAdapter.onDropSessionToFolder = { [weak self] sessionId, folderId in
            self?.delegate?.sidebarDidRequestArchiveSession(sessionId, folderId: folderId)
        }

        defaultAdapter.onUserSelectSession = { [weak self] id in
            self?.commitUserSessionSelection(id)
        }
        defaultAdapter.onRowClickedSession = { [weak self] id in
            self?.handleSessionRowClick(id)
        }
        defaultAdapter.onRowDoubleClickedSession = { [weak self] id in
            self?.handleSessionRowDoubleClick(id)
        }
    }

    private func syncAdapterContext() {
        workspaceAdapter.currentTheme = currentTheme
        workspaceAdapter.privacyState = privacyState
        workspaceAdapter.activityProvider = activityProvider
        workspaceAdapter.animationsSuspended = animationsSuspended

        archiveAdapter.currentTheme = currentTheme
        archiveAdapter.privacyState = privacyState
        archiveAdapter.activityProvider = activityProvider
        archiveAdapter.animationsSuspended = animationsSuspended

        defaultAdapter.currentTheme = currentTheme
        defaultAdapter.privacyState = privacyState
        defaultAdapter.activityProvider = activityProvider
        defaultAdapter.animationsSuspended = animationsSuspended
    }

    /// Single source of truth for user-driven session selection (click or Search-Enter).
    /// Immediately updates `selectedSessionId` & row highlight across all 3 lists before notifying delegate.
    private func commitUserSessionSelection(_ id: String) {
        lastSelectionChangeEventNumber = NSApp.currentEvent?.eventNumber
        selectedSessionId = id
        syncSelection(scrollToVisible: false)
        delegate?.sidebarDidSelectSession(id)
    }

    private func handleSessionRowClick(_ id: String) {
        if let eventNum = NSApp.currentEvent?.eventNumber, eventNum == lastSelectionChangeEventNumber {
            return
        }
        guard selectedSessionId == id, case .hibernated = activityProvider(id) else { return }
        delegate?.sidebarDidSelectSession(id)
    }

    private func handleSessionRowDoubleClick(_ id: String) {
        if case .exited = activityProvider(id) {
            delegate?.sidebarDidRequestRestartSession(id)
        }
    }

    private func toggleWorkspaceGroupExpansion(_ groupNode: WorkspaceOutlineItem) {
        let expanding = !outlineView.isItemExpanded(groupNode)
        workspaceAdapter.isRestoringExpansion = true
        if expanding {
            collapsedWorkspacePaths.remove(groupNode.group.path)
            outlineView.expandItem(groupNode)
        } else {
            collapsedWorkspacePaths.insert(groupNode.group.path)
            outlineView.collapseItem(groupNode)
        }
        workspaceAdapter.isRestoringExpansion = false
        updateWorkspacesCollapseButton()
        delegate?.sidebarDidChangeCollapsedWorkspaces(collapsedWorkspacePaths)
        if expanding {
            syncSelection(scrollToVisible: false)
        }
    }

    private func toggleArchiveFolderExpansion(_ folderNode: ArchiveFolderOutlineItem) {
        let expanding = !archiveOutlineView.isItemExpanded(folderNode)
        archiveAdapter.isRestoringExpansion = true
        if expanding {
            collapsedArchiveFolderIds.remove(folderNode.group.folder.id)
            archiveOutlineView.expandItem(folderNode)
        } else {
            collapsedArchiveFolderIds.insert(folderNode.group.folder.id)
            archiveOutlineView.collapseItem(folderNode)
        }
        archiveAdapter.isRestoringExpansion = false
        delegate?.sidebarDidChangeCollapsedArchiveFolders(collapsedArchiveFolderIds)
        if expanding {
            syncSelection(scrollToVisible: false)
        }
    }

    // MARK: - List Diffing & Selection Sync

    private func applyWorkspaceListUpdate(preserveSelection: Bool) {
        let nextWorkspaceKey: [String]
        if isFlatMode {
            let entries = SidebarSessionQuery.filter(
                workspaceGroups: workspaceGroups,
                defaultSessions: defaultSessions,
                archiveFolders: archiveFolderGroups,
                unfiledArchivedSessions: unfiledArchivedSessions,
                filter: activeFilter,
                searchQuery: searchQuery,
                privacyState: privacyState,
                activityProvider: activityProvider
            )
            workspaceAdapter.rebuildFlatNodes(from: entries)
            nextWorkspaceKey = flatStructureKey(entries)
        } else {
            workspaceAdapter.rebuildGroupedNodes(from: workspaceGroups)
            nextWorkspaceKey = workspaceStructureKey(workspaceGroups)
        }

        if nextWorkspaceKey != lastWorkspaceStructureKey {
            lastWorkspaceStructureKey = nextWorkspaceKey
            reloadOutlinePreservingExpansion()
        } else {
            workspaceAdapter.refreshVisibleCells(in: outlineView, now: Date())
        }

        updateFilterAndSearchChrome()
        updateOutlineEmptyLabel()
        if preserveSelection {
            syncSelection(scrollToVisible: false)
        }
    }

    private func flatStructureKey(_ entries: [SidebarFlatSessionEntry]) -> [String] {
        var keys: [String] = ["FLAT", activeFilter.rawValue, trimmedSearchQuery]
        keys.reserveCapacity(entries.count + 3)
        for e in entries {
            keys.append("S:\(e.session.id):\(e.displaySourceLabel)")
        }
        return keys
    }

    private func workspaceStructureKey(_ groups: [WorkspaceGroup]) -> [String] {
        var keys: [String] = ["GROUPED"]
        keys.reserveCapacity(groups.count * 4 + 1)
        for g in groups {
            keys.append("G:\(g.path):\(g.name)")
            for s in g.sessions {
                keys.append("S:\(s.id)")
            }
        }
        return keys
    }

    private func archiveStructureKey(_ folders: [ArchiveFolderGroup], unfiled: [SessionItem]) -> [String] {
        var keys: [String] = []
        keys.reserveCapacity(folders.count * 2 + unfiled.count)
        for fg in folders {
            keys.append("F:\(fg.folder.id):\(fg.folder.name)")
            for s in fg.sessions {
                keys.append("S:\(s.id)")
            }
        }
        for s in unfiled {
            keys.append("U:\(s.id)")
        }
        return keys
    }

    private func syncSelection(scrollToVisible: Bool = false) {
        workspaceAdapter.isProgrammaticSelection = true
        archiveAdapter.isProgrammaticSelection = true
        defaultAdapter.isProgrammaticSelection = true
        defer {
            workspaceAdapter.isProgrammaticSelection = false
            archiveAdapter.isProgrammaticSelection = false
            defaultAdapter.isProgrammaticSelection = false
        }

        if let selectedSessionId, let node = workspaceAdapter.nodeForSession(id: selectedSessionId) {
            let row = outlineView.row(forItem: node)
            if row >= 0 {
                if outlineView.selectedRow != row {
                    outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
                if scrollToVisible { outlineView.scrollRowToVisible(row) }
                if archiveOutlineView.selectedRow >= 0 { archiveOutlineView.deselectAll(nil) }
                if defaultTableView.selectedRow >= 0 { defaultTableView.deselectAll(nil) }
                return
            }
        }
        if outlineView.selectedRow >= 0 { outlineView.deselectAll(nil) }

        if !archiveCardController.isCollapsed,
           let selectedSessionId,
           let node = archiveAdapter.nodeForSession(id: selectedSessionId) {
            let row = archiveOutlineView.row(forItem: node)
            if row >= 0 {
                if archiveOutlineView.selectedRow != row {
                    archiveOutlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
                if scrollToVisible { archiveOutlineView.scrollRowToVisible(row) }
                if defaultTableView.selectedRow >= 0 { defaultTableView.deselectAll(nil) }
                return
            }
        }
        if archiveOutlineView.selectedRow >= 0 { archiveOutlineView.deselectAll(nil) }

        if !defaultCardController.isCollapsed,
           let selectedSessionId,
           let row = defaultAdapter.displayedSessions.firstIndex(where: { $0.id == selectedSessionId }),
           row < defaultTableView.numberOfRows {
            if defaultTableView.selectedRow != row {
                defaultTableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            if scrollToVisible { defaultTableView.scrollRowToVisible(row) }
        } else if defaultTableView.selectedRow >= 0 {
            defaultTableView.deselectAll(nil)
        }
    }

    private func reloadOutlinePreservingExpansion() {
        workspaceAdapter.isRestoringExpansion = true
        defer { workspaceAdapter.isRestoringExpansion = false }
        outlineView.reloadData()
        if !isFlatMode {
            for node in workspaceAdapter.workspaceNodes where !collapsedWorkspacePaths.contains(node.group.path) {
                outlineView.expandItem(node)
            }
        }
        updateWorkspacesCollapseButton()
    }

    private func reloadArchiveOutlinePreservingExpansion() {
        archiveAdapter.isRestoringExpansion = true
        defer { archiveAdapter.isRestoringExpansion = false }
        archiveOutlineView.reloadData()
        for item in archiveAdapter.rootNodes {
            if let folderNode = item as? ArchiveFolderOutlineItem,
               !collapsedArchiveFolderIds.contains(folderNode.group.folder.id) {
                archiveOutlineView.expandItem(folderNode)
            }
        }
    }

    // MARK: - Collapse Helpers

    private func setDefaultCollapsed(_ collapsed: Bool, notify: Bool = true) {
        defaultCardController.setCollapsed(
            collapsed,
            onNotify: notify ? { [weak self] in
                self?.delegate?.sidebarDidChangeDefaultCardCollapsed(collapsed)
            } : nil,
            onBeforeShowExpanded: { [weak self] in
                guard let self else { return }
                let needsReload = self.defaultCardController.needsReloadOnExpand
                    || self.defaultAdapter.displayedSessions != self.defaultSessions
                self.defaultCardController.needsReloadOnExpand = false
                self.defaultAdapter.updateDisplayedSessions(self.defaultSessions)
                if needsReload {
                    self.defaultTableView.reloadData()
                } else {
                    self.defaultAdapter.refreshVisibleCells(in: self.defaultTableView, now: Date())
                }
            },
            onAfterStateApplied: { [weak self] in
                guard let self else { return }
                self.updateDefaultEmptyState()
                if !collapsed {
                    self.syncSelection(scrollToVisible: false)
                }
            }
        )
    }

    private func setArchiveCollapsed(_ collapsed: Bool, notify: Bool = true) {
        archiveCardController.setCollapsed(
            collapsed,
            onNotify: notify ? { [weak self] in
                self?.delegate?.sidebarDidChangeArchiveCardCollapsed(collapsed)
            } : nil,
            onBeforeShowExpanded: { [weak self] in
                guard let self else { return }
                let needsReload = self.archiveCardController.needsReloadOnExpand
                self.archiveCardController.needsReloadOnExpand = false
                self.archiveAdapter.rebuildNodes(
                    folders: self.archiveFolderGroups,
                    unfiled: self.unfiledArchivedSessions
                )
                if needsReload {
                    self.reloadArchiveOutlinePreservingExpansion()
                } else {
                    self.archiveAdapter.refreshVisibleCells(in: self.archiveOutlineView, now: Date())
                }
            },
            onAfterStateApplied: { [weak self] in
                guard let self else { return }
                self.updateArchiveEmptyState()
                if !collapsed {
                    self.syncSelection(scrollToVisible: false)
                }
            }
        )
    }

    private func updateDefaultEmptyState() {
        defaultEmptyLabel.isHidden = defaultCardController.isCollapsed || !defaultSessions.isEmpty
    }

    private func updateArchiveEmptyState() {
        let isEmpty = archiveFolderGroups.isEmpty && unfiledArchivedSessions.isEmpty
        archiveEmptyLabel.isHidden = archiveCardController.isCollapsed || !isEmpty
    }

    private func updateWorkspacesCollapseButton() {
        if isFlatMode {
            workspacesCollapseButton.isEnabled = false
            workspacesCollapseButton.image = makeHeaderSymbol("chevron.down", accessibilityDescription: "扁平列表下不可折叠")
            workspacesCollapseButton.toolTip = "扁平筛选或搜索状态下不可折叠"
            return
        }
        workspacesCollapseButton.isEnabled = true
        let nodes = workspaceAdapter.workspaceNodes
        let allCollapsed = !nodes.isEmpty && nodes.allSatisfy { collapsedWorkspacePaths.contains($0.group.path) }
        let symbolName = allCollapsed ? "chevron.right" : "chevron.down"
        let tip = allCollapsed ? "展开全部工作区" : "折叠全部工作区"
        workspacesCollapseButton.image = makeHeaderSymbol(symbolName, accessibilityDescription: tip)
        workspacesCollapseButton.toolTip = tip
    }

    private func updateRowViewsTheme(_ tableView: NSTableView, theme: AppTheme) {
        tableView.enumerateAvailableRowViews { rowView, _ in
            (rowView as? ThemedSidebarRowView)?.applyTheme(theme)
        }
    }

    // MARK: - Fonts & Account Row

    private func applyFonts() {
        accountNameLabel.font = AppFonts.ui(13, weight: .semibold)
        accountPrivacyButton.applyFont()
        workspacesHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        searchTextField.font = AppFonts.ui(11.5, weight: .regular)
        filterStatusLabel.font = AppFonts.ui(11, weight: .medium)
        outlineEmptyLabel.font = AppFonts.ui(11.5, weight: .regular)
        defaultHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        defaultHintLabel.font = AppFonts.ui(10.5, weight: .regular)
        defaultEmptyLabel.font = AppFonts.ui(11.5, weight: .regular)
        archiveHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        archiveCountLabel.font = AppFonts.uiMonoDigit(10.5, weight: .regular)
        archiveEmptyLabel.font = AppFonts.ui(11.5, weight: .regular)
    }

    private func refreshAccountRow() {
        let isPrivate = privacyState.isAccountPrivate()
        lastAccountSignature = "\(rawAccountName)|\(isPrivate)"

        let initial = rawAccountName.first.map { String($0).uppercased() } ?? "?"
        accountAvatarView.configure(initialLetter: initial, isPrivacyMode: isPrivate, theme: currentTheme)
        accountPrivacyButton.configure(isPrivacyMode: isPrivate, theme: currentTheme)

        let display: String
        if isPrivate {
            display = SessionStore.privacyMask
        } else if rawAccountName.isEmpty {
            display = "未检测到账户"
        } else {
            display = rawAccountName
        }
        accountNameLabel.stringValue = display
        accountNameLabel.toolTip = display
        accountRowView.toolTip = display
    }

    // MARK: - NSMenuDelegate & Unified Action Dispatch

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let actionSel = #selector(handleContextMenuAction(_:))

        if menu === outlineContextMenu {
            let row = outlineView.clickedRow
            guard row >= 0, let item = outlineView.item(atRow: row) else { return }
            if let groupNode = item as? WorkspaceOutlineItem {
                SidebarContextMenuBuilder.buildWorkspaceMenu(
                    menu, group: groupNode.group, privacyState: privacyState, target: self, selector: actionSel
                )
            } else if let sessionNode = item as? SessionOutlineItem {
                SidebarContextMenuBuilder.buildSessionMenu(
                    menu,
                    session: sessionNode.session,
                    activity: activityProvider(sessionNode.session.id),
                    archiveFolderGroups: archiveFolderGroups,
                    privacyState: privacyState,
                    target: self,
                    selector: actionSel
                )
            }
        } else if menu === defaultContextMenu {
            let row = defaultTableView.clickedRow
            guard row >= 0, row < defaultAdapter.displayedSessions.count else { return }
            let session = defaultAdapter.displayedSessions[row]
            SidebarContextMenuBuilder.buildSessionMenu(
                menu,
                session: session,
                activity: activityProvider(session.id),
                archiveFolderGroups: archiveFolderGroups,
                privacyState: privacyState,
                target: self,
                selector: actionSel
            )
        } else if menu === archiveContextMenu {
            let row = archiveOutlineView.clickedRow
            if row < 0 {
                SidebarContextMenuBuilder.buildArchiveBackgroundMenu(menu, target: self, selector: actionSel)
                return
            }
            guard let item = archiveOutlineView.item(atRow: row) else { return }
            if let folderNode = item as? ArchiveFolderOutlineItem {
                SidebarContextMenuBuilder.buildArchiveFolderMenu(
                    menu, group: folderNode.group, privacyState: privacyState, target: self, selector: actionSel
                )
            } else if let sessionNode = item as? SessionOutlineItem {
                SidebarContextMenuBuilder.buildSessionMenu(
                    menu,
                    session: sessionNode.session,
                    activity: activityProvider(sessionNode.session.id),
                    archiveFolderGroups: archiveFolderGroups,
                    privacyState: privacyState,
                    target: self,
                    selector: actionSel
                )
            }
        }
    }

    @objc private func handleContextMenuAction(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? SidebarMenuActionBox else { return }
        switch box.action {
        case .newSessionInWorkspace(let path):
            delegate?.sidebarDidRequestNewSession(workspacePath: path)
        case .openWorkspaceInFinder(let path):
            delegate?.sidebarDidRequestOpenWorkspaceInFinder(path)
        case .toggleWorkspacePrivacy(let path):
            delegate?.sidebarDidToggleWorkspacePrivacy(path)
        case .renameWorkspace(let path):
            delegate?.sidebarDidRequestRenameWorkspace(path)
        case .archiveWorkspace(let path):
            delegate?.sidebarDidRequestArchiveWorkspace(path)
        case .removeWorkspace(let path):
            delegate?.sidebarDidRequestRemoveWorkspace(path)
        case .deleteWorkspace(let path):
            delegate?.sidebarDidRequestDeleteWorkspace(path)
        case .toggleArchiveFolderPrivacy(let folderId):
            delegate?.sidebarDidToggleArchiveFolderPrivacy(folderId)
        case .unarchiveFolder(let folderId):
            delegate?.sidebarDidRequestUnarchiveFolder(folderId)
        case .renameArchiveFolder(let folderId):
            delegate?.sidebarDidRequestRenameArchiveFolder(folderId)
        case .deleteArchiveFolder(let folderId):
            delegate?.sidebarDidRequestDeleteArchiveFolder(folderId)
        case .newArchiveFolder(let sessionId):
            delegate?.sidebarDidRequestCreateArchiveFolder(assigningSessionId: sessionId)
        case .renameSession(let id):
            delegate?.sidebarDidRequestRenameSession(id)
        case .togglePin(let id):
            delegate?.sidebarDidRequestTogglePin(id)
        case .toggleSessionPrivacy(let id):
            delegate?.sidebarDidToggleSessionPrivacy(id)
        case .hibernateSession(let id):
            delegate?.sidebarDidRequestHibernateSession(id)
        case .restartSession(let id):
            delegate?.sidebarDidRequestRestartSession(id)
        case .archiveSession(let id, let folderId):
            delegate?.sidebarDidRequestArchiveSession(id, folderId: folderId)
        case .unarchiveSession(let id):
            delegate?.sidebarDidRequestUnarchiveSession(id)
        case .deleteSession(let id):
            delegate?.sidebarDidRequestDeleteSession(id)
        }
    }

    // MARK: - Search & Filter Actions

    @objc private func handleToggleSearchBar() {
        if isSearchExpanded {
            collapseAndClearSearch(restoreFocus: true)
        } else {
            isSearchExpanded = true
            updateFilterAndSearchChrome()
            view.window?.makeFirstResponder(searchTextField)
        }
    }

    @objc private func handleClearSearchText() {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        guard !searchQuery.isEmpty else { return }
        searchQuery = ""
        searchTextField.stringValue = ""
        applyWorkspaceListUpdate(preserveSelection: true)
        view.window?.makeFirstResponder(searchTextField)
    }

    private func collapseAndClearSearch(restoreFocus: Bool) {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        let hadQuery = !searchQuery.isEmpty
        isSearchExpanded = false
        searchQuery = ""
        searchTextField.stringValue = ""
        if hadQuery {
            applyWorkspaceListUpdate(preserveSelection: true)
        } else {
            updateFilterAndSearchChrome()
        }
        if restoreFocus {
            delegate?.sidebarDidDismissSearch()
        }
    }

    private func flushPendingSearchIfNeeded() {
        guard let pending = searchDebounceWorkItem else { return }
        pending.cancel()
        searchDebounceWorkItem = nil
        applyWorkspaceListUpdate(preserveSelection: true)
    }

    @objc private func handleShowFilterMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for option in SidebarSessionFilter.allCases {
            let item = menu.addItem(withTitle: option.menuTitle, action: #selector(handleSelectFilter(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = (option == activeFilter) ? .on : .off
            item.isEnabled = true
        }
        let anchor = NSPoint(x: 0, y: filterWorkspacesButton.bounds.height + 2)
        menu.popUp(positioning: nil, at: anchor, in: filterWorkspacesButton)
    }

    @objc private func handleSelectFilter(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let nextFilter = SidebarSessionFilter(rawValue: raw),
              activeFilter != nextFilter else { return }
        activeFilter = nextFilter
        applyWorkspaceListUpdate(preserveSelection: true)
    }

    @objc private func handleResetFilterAndSearch() {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
        activeFilter = .all
        isSearchExpanded = false
        searchQuery = ""
        searchTextField.stringValue = ""
        applyWorkspaceListUpdate(preserveSelection: true)
        delegate?.sidebarDidDismissSearch()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === searchTextField else { return }
        searchQuery = field.stringValue
        searchClearButton.isHidden = searchQuery.isEmpty
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil

        if trimmedSearchQuery.isEmpty {
            applyWorkspaceListUpdate(preserveSelection: true)
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.searchDebounceWorkItem = nil
            self.applyWorkspaceListUpdate(preserveSelection: true)
        }
        searchDebounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.searchDebounceDelay, execute: workItem)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchTextField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            collapseAndClearSearch(restoreFocus: true)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            flushPendingSearchIfNeeded()
            if isFlatMode, let first = workspaceAdapter.flatSessionNodes.first {
                commitUserSessionSelection(first.session.id)
                return true
            }
        }
        return false
    }

    // MARK: - Toolbar Button Actions

    @objc private func handleRefreshSessions() { delegate?.sidebarDidRequestRefreshSessions() }
    @objc private func handleAddWorkspace() { delegate?.sidebarDidRequestAddWorkspace() }
    @objc private func handleNewDefaultSession() { delegate?.sidebarDidRequestNewSession(workspacePath: nil) }
    @objc private func handleToggleDefaultCollapse() { setDefaultCollapsed(!defaultCardController.isCollapsed) }
    @objc private func handleToggleArchiveCollapse() { setArchiveCollapsed(!archiveCardController.isCollapsed) }
    @objc private func handleNewArchiveFolder() { delegate?.sidebarDidRequestCreateArchiveFolder(assigningSessionId: nil) }

    @objc private func handleToggleAllWorkspaceGroups() {
        guard !isFlatMode else { return }
        let nodes = workspaceAdapter.workspaceNodes
        let anyExpanded = nodes.contains { !collapsedWorkspacePaths.contains($0.group.path) }
        workspaceAdapter.isRestoringExpansion = true
        if anyExpanded {
            for node in nodes {
                collapsedWorkspacePaths.insert(node.group.path)
                outlineView.collapseItem(node)
            }
        } else {
            collapsedWorkspacePaths.removeAll()
            for node in nodes {
                outlineView.expandItem(node)
            }
        }
        workspaceAdapter.isRestoringExpansion = false
        updateWorkspacesCollapseButton()
        delegate?.sidebarDidChangeCollapsedWorkspaces(collapsedWorkspacePaths)
        syncSelection(scrollToVisible: false)
    }

    // MARK: - Layout Setup

    private func makeHeaderSymbol(_ name: String, accessibilityDescription: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(Self.headerIconConfig)
    }

    private func configureHeaderIconButton(
        _ button: NSButton,
        symbol: String,
        tooltip: String,
        action: Selector
    ) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.image = makeHeaderSymbol(symbol, accessibilityDescription: tooltip)
        button.target = self
        button.action = action
        button.toolTip = tooltip
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 18),
            button.heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    private func configureScrollView(_ scrollView: NSScrollView, documentView: NSView) {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = documentView
    }

    private func setupLayout() {
        setupActionsCard()
        setupWorkspacesCard()
        setupDefaultWorkspaceCard()
        setupArchiveCard()

        view.addSubview(actionsCard)
        view.addSubview(workspacesCard)
        view.addSubview(defaultWorkspaceCard)
        view.addSubview(archiveCard)

        let defaultCollapsedC = defaultWorkspaceCard.heightAnchor.constraint(equalToConstant: 31)
        let defaultMinH = defaultWorkspaceCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
        defaultMinH.priority = NSLayoutConstraint.Priority(999)
        let defaultRatio = defaultWorkspaceCard.heightAnchor.constraint(equalTo: workspacesCard.heightAnchor, multiplier: 1.0 / 1.38)
        defaultRatio.priority = .defaultHigh
        let defaultScrollBottom = defaultScrollView.bottomAnchor.constraint(equalTo: defaultWorkspaceCard.bottomAnchor, constant: -4)
        defaultCardController.attach(
            collapsedConstraint: defaultCollapsedC,
            expandedConstraints: [defaultMinH, defaultRatio, defaultScrollBottom],
            dividerView: defaultDivider,
            scrollView: defaultScrollView,
            collapseButton: defaultCollapseButton,
            expandTooltip: "展开默认工作区",
            collapseTooltip: "收起默认工作区",
            symbolProvider: { [weak self] sym, desc in self?.makeHeaderSymbol(sym, accessibilityDescription: desc) }
        )

        let archiveCollapsedC = archiveCard.heightAnchor.constraint(equalToConstant: 31)
        let archiveMinH = archiveCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
        archiveMinH.priority = NSLayoutConstraint.Priority(999)
        let archiveRatio = archiveCard.heightAnchor.constraint(equalTo: workspacesCard.heightAnchor, multiplier: 1.0 / 1.38)
        archiveRatio.priority = .defaultHigh
        let archiveScrollBottom = archiveScrollView.bottomAnchor.constraint(equalTo: archiveCard.bottomAnchor, constant: -4)
        archiveCardController.attach(
            collapsedConstraint: archiveCollapsedC,
            expandedConstraints: [archiveMinH, archiveRatio, archiveScrollBottom],
            dividerView: archiveDivider,
            scrollView: archiveScrollView,
            collapseButton: archiveCollapseButton,
            expandTooltip: "展开归档区域",
            collapseTooltip: "收起归档区域",
            symbolProvider: { [weak self] sym, desc in self?.makeHeaderSymbol(sym, accessibilityDescription: desc) }
        )

        NSLayoutConstraint.activate([
            actionsCard.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            actionsCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            actionsCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),

            workspacesCard.topAnchor.constraint(equalTo: actionsCard.bottomAnchor, constant: 10),
            workspacesCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            workspacesCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            workspacesCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 110),

            defaultWorkspaceCard.topAnchor.constraint(equalTo: workspacesCard.bottomAnchor, constant: 10),
            defaultWorkspaceCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            defaultWorkspaceCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),

            archiveCard.topAnchor.constraint(equalTo: defaultWorkspaceCard.bottomAnchor, constant: 10),
            archiveCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            archiveCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            archiveCard.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
        ])

        setDefaultCollapsed(defaultCardController.isCollapsed, notify: false)
        setArchiveCollapsed(archiveCardController.isCollapsed, notify: false)
    }

    private func setupActionsCard() {
        accountRowView.translatesAutoresizingMaskIntoConstraints = false
        accountAvatarView.translatesAutoresizingMaskIntoConstraints = false
        accountAvatarView.onTap = { [weak self] in self?.delegate?.sidebarDidToggleGlobalPrivacy() }

        accountNameLabel.translatesAutoresizingMaskIntoConstraints = false
        accountNameLabel.font = AppFonts.ui(13, weight: .semibold)
        accountNameLabel.lineBreakMode = .byTruncatingTail
        accountNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        accountPrivacyButton.translatesAutoresizingMaskIntoConstraints = false
        accountPrivacyButton.onTap = { [weak self] in self?.delegate?.sidebarDidToggleGlobalPrivacy() }

        accountRowView.addSubview(accountAvatarView)
        accountRowView.addSubview(accountNameLabel)
        accountRowView.addSubview(accountPrivacyButton)

        for div in [accountDivider, actionsDivider, toolboxDivider] {
            div.translatesAutoresizingMaskIntoConstraints = false
            div.wantsLayer = true
        }

        tokenNavButton.translatesAutoresizingMaskIntoConstraints = false
        tokenNavButton.onTap = { [weak self] in self?.delegate?.sidebarDidRequestToggleInspector(.tokens) }
        themeNavButton.translatesAutoresizingMaskIntoConstraints = false
        themeNavButton.onTap = { [weak self] in self?.delegate?.sidebarDidRequestToggleInspector(.appearance) }
        toolboxNavButton.translatesAutoresizingMaskIntoConstraints = false
        toolboxNavButton.onTap = { [weak self] in self?.delegate?.sidebarDidRequestToggleInspector(.toolbox) }

        actionsCard.addSubview(accountRowView)
        actionsCard.addSubview(accountDivider)
        actionsCard.addSubview(tokenNavButton)
        actionsCard.addSubview(actionsDivider)
        actionsCard.addSubview(themeNavButton)
        actionsCard.addSubview(toolboxDivider)
        actionsCard.addSubview(toolboxNavButton)

        NSLayoutConstraint.activate([
            accountRowView.topAnchor.constraint(equalTo: actionsCard.topAnchor),
            accountRowView.leadingAnchor.constraint(equalTo: actionsCard.leadingAnchor),
            accountRowView.trailingAnchor.constraint(equalTo: actionsCard.trailingAnchor),
            accountRowView.heightAnchor.constraint(equalToConstant: 42),

            accountAvatarView.leadingAnchor.constraint(equalTo: accountRowView.leadingAnchor, constant: 10),
            accountAvatarView.centerYAnchor.constraint(equalTo: accountRowView.centerYAnchor),
            accountAvatarView.widthAnchor.constraint(equalToConstant: 26),
            accountAvatarView.heightAnchor.constraint(equalToConstant: 26),

            accountNameLabel.leadingAnchor.constraint(equalTo: accountAvatarView.trailingAnchor, constant: 9),
            accountNameLabel.trailingAnchor.constraint(lessThanOrEqualTo: accountPrivacyButton.leadingAnchor, constant: -8),
            accountNameLabel.centerYAnchor.constraint(equalTo: accountRowView.centerYAnchor),

            accountPrivacyButton.trailingAnchor.constraint(equalTo: accountRowView.trailingAnchor, constant: -10),
            accountPrivacyButton.centerYAnchor.constraint(equalTo: accountRowView.centerYAnchor),

            accountDivider.topAnchor.constraint(equalTo: accountRowView.bottomAnchor),
            accountDivider.leadingAnchor.constraint(equalTo: actionsCard.leadingAnchor, constant: 10),
            accountDivider.trailingAnchor.constraint(equalTo: actionsCard.trailingAnchor),
            accountDivider.heightAnchor.constraint(equalToConstant: 1),

            tokenNavButton.topAnchor.constraint(equalTo: accountDivider.bottomAnchor),
            tokenNavButton.leadingAnchor.constraint(equalTo: actionsCard.leadingAnchor),
            tokenNavButton.trailingAnchor.constraint(equalTo: actionsCard.trailingAnchor),
            tokenNavButton.heightAnchor.constraint(equalToConstant: 38),

            actionsDivider.topAnchor.constraint(equalTo: tokenNavButton.bottomAnchor),
            actionsDivider.leadingAnchor.constraint(equalTo: actionsCard.leadingAnchor, constant: 10),
            actionsDivider.trailingAnchor.constraint(equalTo: actionsCard.trailingAnchor),
            actionsDivider.heightAnchor.constraint(equalToConstant: 1),

            themeNavButton.topAnchor.constraint(equalTo: actionsDivider.bottomAnchor),
            themeNavButton.leadingAnchor.constraint(equalTo: actionsCard.leadingAnchor),
            themeNavButton.trailingAnchor.constraint(equalTo: actionsCard.trailingAnchor),
            themeNavButton.heightAnchor.constraint(equalToConstant: 38),

            toolboxDivider.topAnchor.constraint(equalTo: themeNavButton.bottomAnchor),
            toolboxDivider.leadingAnchor.constraint(equalTo: actionsCard.leadingAnchor, constant: 10),
            toolboxDivider.trailingAnchor.constraint(equalTo: actionsCard.trailingAnchor),
            toolboxDivider.heightAnchor.constraint(equalToConstant: 1),

            toolboxNavButton.topAnchor.constraint(equalTo: toolboxDivider.bottomAnchor),
            toolboxNavButton.leadingAnchor.constraint(equalTo: actionsCard.leadingAnchor),
            toolboxNavButton.trailingAnchor.constraint(equalTo: actionsCard.trailingAnchor),
            toolboxNavButton.heightAnchor.constraint(equalToConstant: 38),
            toolboxNavButton.bottomAnchor.constraint(equalTo: actionsCard.bottomAnchor),
        ])
    }

    private func setupWorkspacesCard() {
        workspacesHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        workspacesHeaderLabel.font = AppFonts.ui(12, weight: .semibold)

        configureHeaderIconButton(searchWorkspacesButton, symbol: "magnifyingglass", tooltip: "搜索会话（含归档，不含隐私）", action: #selector(handleToggleSearchBar))
        configureHeaderIconButton(refreshWorkspacesButton, symbol: "arrow.clockwise", tooltip: "重新扫描工作区与会话 (⌘R)", action: #selector(handleRefreshSessions))
        configureHeaderIconButton(addWorkspaceButton, symbol: "folder.badge.plus", tooltip: "添加工作区目录 (⇧⌘O)", action: #selector(handleAddWorkspace))
        configureHeaderIconButton(filterWorkspacesButton, symbol: "line.3.horizontal.decrease.circle", tooltip: "筛选会话", action: #selector(handleShowFilterMenu))
        configureHeaderIconButton(workspacesCollapseButton, symbol: "chevron.down", tooltip: "折叠全部工作区", action: #selector(handleToggleAllWorkspaceGroups))

        workspacesDivider.translatesAutoresizingMaskIntoConstraints = false
        workspacesDivider.wantsLayer = true

        setupSearchAndFilterBars()

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("WorkspaceOutlineCol"))
        col.resizingMask = .autoresizingMask
        outlineView.addTableColumn(col)
        outlineView.outlineTableColumn = col
        outlineView.headerView = nil
        outlineView.style = .plain
        outlineView.backgroundColor = .clear
        outlineView.indentationPerLevel = 10
        outlineView.intercellSpacing = NSSize(width: 0, height: 2)
        outlineView.selectionHighlightStyle = .none
        outlineView.dataSource = workspaceAdapter
        outlineView.delegate = workspaceAdapter
        outlineView.target = workspaceAdapter
        outlineView.action = #selector(WorkspaceOutlineAdapter.handleRowClick(_:))
        outlineView.doubleAction = #selector(WorkspaceOutlineAdapter.handleRowDoubleClick(_:))

        outlineContextMenu.delegate = self
        outlineView.menu = outlineContextMenu

        configureScrollView(outlineScrollView, documentView: outlineView)

        outlineEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        outlineEmptyLabel.font = AppFonts.ui(11.5, weight: .regular)
        outlineEmptyLabel.alignment = .center
        outlineEmptyLabel.lineBreakMode = .byWordWrapping
        outlineEmptyLabel.maximumNumberOfLines = 2

        for sub in [workspacesHeaderLabel, searchWorkspacesButton, refreshWorkspacesButton, addWorkspaceButton,
                    filterWorkspacesButton, workspacesCollapseButton, workspacesDivider, searchBarContainer,
                    filterStatusBar, outlineScrollView, outlineEmptyLabel] {
            workspacesCard.addSubview(sub)
        }

        let sbH = searchBarContainer.heightAnchor.constraint(equalToConstant: 0)
        let fsH = filterStatusBar.heightAnchor.constraint(equalToConstant: 0)
        searchBarHeightConstraint = sbH
        filterStatusBarHeightConstraint = fsH

        NSLayoutConstraint.activate([
            workspacesHeaderLabel.topAnchor.constraint(equalTo: workspacesCard.topAnchor, constant: 7),
            workspacesHeaderLabel.leadingAnchor.constraint(equalTo: workspacesCard.leadingAnchor, constant: 11),

            workspacesCollapseButton.centerYAnchor.constraint(equalTo: workspacesHeaderLabel.centerYAnchor),
            workspacesCollapseButton.trailingAnchor.constraint(equalTo: workspacesCard.trailingAnchor, constant: -8),

            filterWorkspacesButton.centerYAnchor.constraint(equalTo: workspacesHeaderLabel.centerYAnchor),
            filterWorkspacesButton.trailingAnchor.constraint(equalTo: workspacesCollapseButton.leadingAnchor, constant: -2),

            addWorkspaceButton.centerYAnchor.constraint(equalTo: workspacesHeaderLabel.centerYAnchor),
            addWorkspaceButton.trailingAnchor.constraint(equalTo: filterWorkspacesButton.leadingAnchor, constant: -2),

            refreshWorkspacesButton.centerYAnchor.constraint(equalTo: workspacesHeaderLabel.centerYAnchor),
            refreshWorkspacesButton.trailingAnchor.constraint(equalTo: addWorkspaceButton.leadingAnchor, constant: -2),

            searchWorkspacesButton.centerYAnchor.constraint(equalTo: workspacesHeaderLabel.centerYAnchor),
            searchWorkspacesButton.trailingAnchor.constraint(equalTo: refreshWorkspacesButton.leadingAnchor, constant: -2),

            workspacesDivider.topAnchor.constraint(equalTo: workspacesHeaderLabel.bottomAnchor, constant: 7),
            workspacesDivider.leadingAnchor.constraint(equalTo: workspacesCard.leadingAnchor),
            workspacesDivider.trailingAnchor.constraint(equalTo: workspacesCard.trailingAnchor),
            workspacesDivider.heightAnchor.constraint(equalToConstant: 1),

            searchBarContainer.topAnchor.constraint(equalTo: workspacesDivider.bottomAnchor),
            searchBarContainer.leadingAnchor.constraint(equalTo: workspacesCard.leadingAnchor),
            searchBarContainer.trailingAnchor.constraint(equalTo: workspacesCard.trailingAnchor),
            sbH,

            filterStatusBar.topAnchor.constraint(equalTo: searchBarContainer.bottomAnchor),
            filterStatusBar.leadingAnchor.constraint(equalTo: workspacesCard.leadingAnchor),
            filterStatusBar.trailingAnchor.constraint(equalTo: workspacesCard.trailingAnchor),
            fsH,

            outlineScrollView.topAnchor.constraint(equalTo: filterStatusBar.bottomAnchor, constant: 3),
            outlineScrollView.leadingAnchor.constraint(equalTo: workspacesCard.leadingAnchor, constant: 3),
            outlineScrollView.trailingAnchor.constraint(equalTo: workspacesCard.trailingAnchor, constant: -3),
            outlineScrollView.bottomAnchor.constraint(equalTo: workspacesCard.bottomAnchor, constant: -4),

            outlineEmptyLabel.centerXAnchor.constraint(equalTo: outlineScrollView.centerXAnchor),
            outlineEmptyLabel.centerYAnchor.constraint(equalTo: outlineScrollView.centerYAnchor),
            outlineEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: workspacesCard.leadingAnchor, constant: 14),
            outlineEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: workspacesCard.trailingAnchor, constant: -14),
        ])

        updateFilterAndSearchChrome()
        updateWorkspacesCollapseButton()
    }

    private func setupSearchAndFilterBars() {
        searchBarContainer.translatesAutoresizingMaskIntoConstraints = false
        searchBarContainer.wantsLayer = true
        searchBarContainer.isHidden = true

        searchInputBox.translatesAutoresizingMaskIntoConstraints = false
        searchInputBox.wantsLayer = true
        searchInputBox.layer?.cornerRadius = 6
        searchInputBox.layer?.borderWidth = 0.8

        searchInputIcon.translatesAutoresizingMaskIntoConstraints = false
        let iconCfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
        searchInputIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "搜索")?.withSymbolConfiguration(iconCfg)
        searchInputIcon.imageScaling = .scaleProportionallyDown

        searchTextField.translatesAutoresizingMaskIntoConstraints = false
        searchTextField.isBordered = false
        searchTextField.drawsBackground = false
        searchTextField.focusRingType = .none
        searchTextField.font = AppFonts.ui(11.5, weight: .regular)
        searchTextField.placeholderString = "搜索会话（不含隐私）…"
        searchTextField.lineBreakMode = .byTruncatingTail
        searchTextField.usesSingleLineMode = true
        searchTextField.delegate = self

        searchClearButton.translatesAutoresizingMaskIntoConstraints = false
        let clearCfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        searchClearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "清空搜索")?.withSymbolConfiguration(clearCfg)
        searchClearButton.target = self
        searchClearButton.action = #selector(handleClearSearchText)
        searchClearButton.toolTip = "清空关键词"
        searchClearButton.isHidden = true

        searchInputBox.addSubview(searchInputIcon)
        searchInputBox.addSubview(searchTextField)
        searchInputBox.addSubview(searchClearButton)
        searchBarContainer.addSubview(searchInputBox)

        NSLayoutConstraint.activate([
            searchInputBox.topAnchor.constraint(equalTo: searchBarContainer.topAnchor, constant: 5),
            searchInputBox.bottomAnchor.constraint(equalTo: searchBarContainer.bottomAnchor, constant: -2),
            searchInputBox.leadingAnchor.constraint(equalTo: searchBarContainer.leadingAnchor, constant: 7),
            searchInputBox.trailingAnchor.constraint(equalTo: searchBarContainer.trailingAnchor, constant: -7),

            searchInputIcon.leadingAnchor.constraint(equalTo: searchInputBox.leadingAnchor, constant: 6),
            searchInputIcon.centerYAnchor.constraint(equalTo: searchInputBox.centerYAnchor),
            searchInputIcon.widthAnchor.constraint(equalToConstant: 12),
            searchInputIcon.heightAnchor.constraint(equalToConstant: 12),

            searchTextField.leadingAnchor.constraint(equalTo: searchInputIcon.trailingAnchor, constant: 5),
            searchTextField.trailingAnchor.constraint(equalTo: searchClearButton.leadingAnchor, constant: -3),
            searchTextField.centerYAnchor.constraint(equalTo: searchInputBox.centerYAnchor),

            searchClearButton.trailingAnchor.constraint(equalTo: searchInputBox.trailingAnchor, constant: -4),
            searchClearButton.centerYAnchor.constraint(equalTo: searchInputBox.centerYAnchor),
            searchClearButton.widthAnchor.constraint(equalToConstant: 16),
            searchClearButton.heightAnchor.constraint(equalToConstant: 16),
        ])

        filterStatusBar.translatesAutoresizingMaskIntoConstraints = false
        filterStatusBar.wantsLayer = true
        filterStatusBar.isHidden = true

        filterStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        filterStatusLabel.font = AppFonts.ui(11, weight: .medium)
        filterStatusLabel.lineBreakMode = .byTruncatingTail
        filterStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        filterResetButton.translatesAutoresizingMaskIntoConstraints = false
        let resetCfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        filterResetButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "清除筛选")?.withSymbolConfiguration(resetCfg)
        filterResetButton.target = self
        filterResetButton.action = #selector(handleResetFilterAndSearch)
        filterResetButton.toolTip = "恢复默认分组"

        filterStatusBar.addSubview(filterStatusLabel)
        filterStatusBar.addSubview(filterResetButton)

        NSLayoutConstraint.activate([
            filterStatusLabel.leadingAnchor.constraint(equalTo: filterStatusBar.leadingAnchor, constant: 10),
            filterStatusLabel.trailingAnchor.constraint(lessThanOrEqualTo: filterResetButton.leadingAnchor, constant: -4),
            filterStatusLabel.centerYAnchor.constraint(equalTo: filterStatusBar.centerYAnchor),

            filterResetButton.trailingAnchor.constraint(equalTo: filterStatusBar.trailingAnchor, constant: -7),
            filterResetButton.centerYAnchor.constraint(equalTo: filterStatusBar.centerYAnchor),
            filterResetButton.widthAnchor.constraint(equalToConstant: 16),
            filterResetButton.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    private func applySearchAndFilterTheme(_ theme: AppTheme) {
        searchInputBox.layer?.backgroundColor = theme.sidebarBackground.cgColor
        searchInputBox.layer?.borderColor = theme.borderColor.cgColor
        searchInputIcon.contentTintColor = theme.secondaryText
        searchTextField.textColor = theme.primaryText
        searchTextField.placeholderAttributedString = NSAttributedString(
            string: "搜索会话（不含隐私）…",
            attributes: [
                .font: AppFonts.ui(11.5, weight: .regular),
                .foregroundColor: theme.secondaryText.withAlphaComponent(0.70),
            ]
        )
        searchClearButton.applyTheme(theme)
        filterStatusBar.layer?.backgroundColor = theme.accentColor.withAlphaComponent(theme.isDark ? 0.10 : 0.08).cgColor
        filterStatusLabel.textColor = theme.accentColor
        filterResetButton.applyTheme(theme)
    }

    private func updateFilterAndSearchChrome() {
        searchWorkspacesButton.isHighlightedAccent = isSearchExpanded || !trimmedSearchQuery.isEmpty
        filterWorkspacesButton.isHighlightedAccent = (activeFilter != .all)
        searchClearButton.isHidden = searchQuery.isEmpty

        searchBarContainer.isHidden = !isSearchExpanded
        searchBarHeightConstraint?.constant = isSearchExpanded ? 30 : 0

        let showStatus = isFlatMode
        filterStatusBar.isHidden = !showStatus
        filterStatusBarHeightConstraint?.constant = showStatus ? 24 : 0

        if showStatus {
            let count = workspaceAdapter.flatSessionNodes.count
            if activeFilter != .all && !trimmedSearchQuery.isEmpty {
                filterStatusLabel.stringValue = "\(activeFilter.shortLabel) · 搜索 (\(count))"
                filterResetButton.toolTip = "清除筛选与搜索"
            } else if activeFilter != .all {
                filterStatusLabel.stringValue = "\(activeFilter.shortLabel) (\(count))"
                filterResetButton.toolTip = "恢复默认分组"
            } else {
                filterStatusLabel.stringValue = "搜索结果 (\(count))"
                filterResetButton.toolTip = "清除搜索"
            }
        }
        updateWorkspacesCollapseButton()
    }

    private func updateOutlineEmptyLabel() {
        let isEmpty = workspaceAdapter.rootNodes.isEmpty
        outlineEmptyLabel.isHidden = !isEmpty
        guard isEmpty else { return }

        if !trimmedSearchQuery.isEmpty {
            outlineEmptyLabel.stringValue = privacyState.isGlobalPrivacyEnabled
                ? "隐私模式下已隐藏私密会话"
                : "未找到匹配的会话"
        } else if activeFilter != .all {
            switch activeFilter {
            case .generating: outlineEmptyLabel.stringValue = "当前没有生成中的会话"
            case .active: outlineEmptyLabel.stringValue = "当前没有活跃中的会话"
            case .pinned: outlineEmptyLabel.stringValue = "暂无已置顶的会话"
            case .recent: outlineEmptyLabel.stringValue = "暂无会话"
            case .all: outlineEmptyLabel.stringValue = "暂无工作区，点击右上角文件夹图标添加"
            }
        } else {
            outlineEmptyLabel.stringValue = "暂无工作区，点击右上角文件夹图标添加"
        }
    }

    private func setupDefaultWorkspaceCard() {
        defaultHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        defaultHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        defaultHeaderLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleToggleDefaultCollapse)))

        defaultHintLabel.translatesAutoresizingMaskIntoConstraints = false
        defaultHintLabel.font = AppFonts.ui(10.5, weight: .regular)

        configureHeaderIconButton(newDefaultSessionButton, symbol: "plus", tooltip: "在默认工作区新建会话", action: #selector(handleNewDefaultSession))
        configureHeaderIconButton(defaultCollapseButton, symbol: "chevron.down", tooltip: "收起默认工作区", action: #selector(handleToggleDefaultCollapse))

        defaultDivider.translatesAutoresizingMaskIntoConstraints = false
        defaultDivider.wantsLayer = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("DefaultSessionCol"))
        col.resizingMask = .autoresizingMask
        defaultTableView.addTableColumn(col)
        defaultTableView.headerView = nil
        defaultTableView.style = .plain
        defaultTableView.backgroundColor = .clear
        defaultTableView.rowHeight = 30
        defaultTableView.intercellSpacing = NSSize(width: 0, height: 2)
        defaultTableView.selectionHighlightStyle = .none
        defaultTableView.dataSource = defaultAdapter
        defaultTableView.delegate = defaultAdapter
        defaultTableView.target = defaultAdapter
        defaultTableView.action = #selector(DefaultSessionsTableAdapter.handleRowClick(_:))
        defaultTableView.doubleAction = #selector(DefaultSessionsTableAdapter.handleRowDoubleClick(_:))

        defaultContextMenu.delegate = self
        defaultTableView.menu = defaultContextMenu

        configureScrollView(defaultScrollView, documentView: defaultTableView)

        defaultEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        defaultEmptyLabel.font = AppFonts.ui(11.5, weight: .regular)
        defaultEmptyLabel.alignment = .center

        for sub in [defaultHeaderLabel, defaultHintLabel, newDefaultSessionButton, defaultCollapseButton,
                    defaultDivider, defaultScrollView, defaultEmptyLabel] {
            defaultWorkspaceCard.addSubview(sub)
        }

        NSLayoutConstraint.activate([
            defaultHeaderLabel.topAnchor.constraint(equalTo: defaultWorkspaceCard.topAnchor, constant: 7),
            defaultHeaderLabel.leadingAnchor.constraint(equalTo: defaultWorkspaceCard.leadingAnchor, constant: 11),

            defaultHintLabel.centerYAnchor.constraint(equalTo: defaultHeaderLabel.centerYAnchor),
            defaultHintLabel.leadingAnchor.constraint(equalTo: defaultHeaderLabel.trailingAnchor, constant: 6),

            defaultCollapseButton.centerYAnchor.constraint(equalTo: defaultHeaderLabel.centerYAnchor),
            defaultCollapseButton.trailingAnchor.constraint(equalTo: defaultWorkspaceCard.trailingAnchor, constant: -8),

            newDefaultSessionButton.centerYAnchor.constraint(equalTo: defaultHeaderLabel.centerYAnchor),
            newDefaultSessionButton.trailingAnchor.constraint(equalTo: defaultCollapseButton.leadingAnchor, constant: -4),

            defaultDivider.topAnchor.constraint(equalTo: defaultHeaderLabel.bottomAnchor, constant: 7),
            defaultDivider.leadingAnchor.constraint(equalTo: defaultWorkspaceCard.leadingAnchor),
            defaultDivider.trailingAnchor.constraint(equalTo: defaultWorkspaceCard.trailingAnchor),
            defaultDivider.heightAnchor.constraint(equalToConstant: 1),

            defaultScrollView.topAnchor.constraint(equalTo: defaultDivider.bottomAnchor, constant: 3),
            defaultScrollView.leadingAnchor.constraint(equalTo: defaultWorkspaceCard.leadingAnchor, constant: 3),
            defaultScrollView.trailingAnchor.constraint(equalTo: defaultWorkspaceCard.trailingAnchor, constant: -3),

            defaultEmptyLabel.centerXAnchor.constraint(equalTo: defaultScrollView.centerXAnchor),
            defaultEmptyLabel.centerYAnchor.constraint(equalTo: defaultScrollView.centerYAnchor),
        ])
    }

    private func setupArchiveCard() {
        archiveHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        archiveHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        archiveHeaderLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleToggleArchiveCollapse)))

        archiveCountLabel.translatesAutoresizingMaskIntoConstraints = false
        archiveCountLabel.font = AppFonts.uiMonoDigit(10.5, weight: .regular)

        configureHeaderIconButton(newArchiveFolderButton, symbol: "folder.badge.plus", tooltip: "新建归档文件夹", action: #selector(handleNewArchiveFolder))
        configureHeaderIconButton(archiveCollapseButton, symbol: "chevron.right", tooltip: "展开归档区域", action: #selector(handleToggleArchiveCollapse))

        archiveDivider.translatesAutoresizingMaskIntoConstraints = false
        archiveDivider.wantsLayer = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ArchiveOutlineCol"))
        col.resizingMask = .autoresizingMask
        archiveOutlineView.addTableColumn(col)
        archiveOutlineView.outlineTableColumn = col
        archiveOutlineView.headerView = nil
        archiveOutlineView.style = .plain
        archiveOutlineView.backgroundColor = .clear
        archiveOutlineView.indentationPerLevel = 10
        archiveOutlineView.intercellSpacing = NSSize(width: 0, height: 2)
        archiveOutlineView.selectionHighlightStyle = .none
        archiveOutlineView.dataSource = archiveAdapter
        archiveOutlineView.delegate = archiveAdapter
        archiveOutlineView.target = archiveAdapter
        archiveOutlineView.action = #selector(ArchiveOutlineAdapter.handleRowClick(_:))
        archiveOutlineView.doubleAction = #selector(ArchiveOutlineAdapter.handleRowDoubleClick(_:))
        archiveOutlineView.registerForDraggedTypes([ArchiveOutlineAdapter.archiveDragType])
        archiveOutlineView.setDraggingSourceOperationMask(.move, forLocal: true)

        archiveContextMenu.delegate = self
        archiveOutlineView.menu = archiveContextMenu

        configureScrollView(archiveScrollView, documentView: archiveOutlineView)

        archiveEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        archiveEmptyLabel.font = AppFonts.ui(11.5, weight: .regular)
        archiveEmptyLabel.alignment = .center
        archiveEmptyLabel.lineBreakMode = .byWordWrapping
        archiveEmptyLabel.maximumNumberOfLines = 2

        for sub in [archiveHeaderLabel, archiveCountLabel, newArchiveFolderButton, archiveCollapseButton,
                    archiveDivider, archiveScrollView, archiveEmptyLabel] {
            archiveCard.addSubview(sub)
        }

        NSLayoutConstraint.activate([
            archiveHeaderLabel.topAnchor.constraint(equalTo: archiveCard.topAnchor, constant: 7),
            archiveHeaderLabel.leadingAnchor.constraint(equalTo: archiveCard.leadingAnchor, constant: 11),

            archiveCountLabel.centerYAnchor.constraint(equalTo: archiveHeaderLabel.centerYAnchor),
            archiveCountLabel.leadingAnchor.constraint(equalTo: archiveHeaderLabel.trailingAnchor, constant: 5),

            archiveCollapseButton.centerYAnchor.constraint(equalTo: archiveHeaderLabel.centerYAnchor),
            archiveCollapseButton.trailingAnchor.constraint(equalTo: archiveCard.trailingAnchor, constant: -8),

            newArchiveFolderButton.centerYAnchor.constraint(equalTo: archiveHeaderLabel.centerYAnchor),
            newArchiveFolderButton.trailingAnchor.constraint(equalTo: archiveCollapseButton.leadingAnchor, constant: -4),

            archiveDivider.topAnchor.constraint(equalTo: archiveHeaderLabel.bottomAnchor, constant: 7),
            archiveDivider.leadingAnchor.constraint(equalTo: archiveCard.leadingAnchor),
            archiveDivider.trailingAnchor.constraint(equalTo: archiveCard.trailingAnchor),
            archiveDivider.heightAnchor.constraint(equalToConstant: 1),

            archiveScrollView.topAnchor.constraint(equalTo: archiveDivider.bottomAnchor, constant: 3),
            archiveScrollView.leadingAnchor.constraint(equalTo: archiveCard.leadingAnchor, constant: 3),
            archiveScrollView.trailingAnchor.constraint(equalTo: archiveCard.trailingAnchor, constant: -3),

            archiveEmptyLabel.centerXAnchor.constraint(equalTo: archiveScrollView.centerXAnchor),
            archiveEmptyLabel.centerYAnchor.constraint(equalTo: archiveScrollView.centerYAnchor),
            archiveEmptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: archiveCard.leadingAnchor, constant: 14),
            archiveEmptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: archiveCard.trailingAnchor, constant: -14),
        ])
    }
}
