import AppKit

protocol SidebarViewControllerDelegate: AnyObject {
    func sidebarDidSelectSession(_ id: String)
    func sidebarDidRequestNewSession(workspacePath: String?)
    func sidebarDidRequestAddWorkspace()
    func sidebarDidRequestRemoveWorkspace(_ path: String)
    func sidebarDidRequestRenameWorkspace(_ path: String)
    func sidebarDidRequestHibernateWorkspace(_ path: String)
    func sidebarDidRequestArchiveWorkspace(_ path: String)
    func sidebarDidRequestDeleteWorkspace(_ path: String)
    func sidebarDidRequestOpenWorkspaceInFinder(_ path: String)
    func sidebarDidRequestRenameSession(_ id: String)
    func sidebarDidRequestTogglePin(_ id: String)
    func sidebarDidRequestToggleWorkspacePin(_ path: String)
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
    func sidebarDidChangePinnedCardCollapsed(_ collapsed: Bool)
    func sidebarDidChangeArchiveCardCollapsed(_ collapsed: Bool)
    func sidebarDidRequestToggleInspector(_ tab: RightInspectorTab)
    func sidebarDidRequestOpenSettings()
    func sidebarDidRequestRefreshSessions()
    func sidebarDidToggleGlobalPrivacy()
    func sidebarDidCommitCustomDisplayName(_ rawName: String)
    func sidebarDidCancelEditingDisplayName()
    func sidebarDidToggleWorkspacePrivacy(_ path: String)
    func sidebarDidToggleArchiveFolderPrivacy(_ folderId: String)
    func sidebarDidToggleSessionPrivacy(_ id: String)
    func sidebarDidDismissSearch()

    func sidebarDidRequestNewCloudSession(projectName: String?, newProject: Bool)
    func sidebarDidRequestOpenCloudAgentView()
    func sidebarDidRequestAddCloudProject()
    func sidebarDidRequestRenameCloudProject(_ projectName: String)
    func sidebarDidRequestRemoveCloudProject(_ projectKey: String)
    func sidebarDidRequestHibernateCloudProject(_ projectKey: String)
    func sidebarDidToggleCloudProjectPrivacy(_ projectKey: String)
    func sidebarDidRequestCopyCloudConversationId(_ sessionId: String)
    func sidebarDidRequestBindCloudConversationId(_ sessionId: String)
    func sidebarDidRequestRemoveCloudSession(_ sessionId: String)
    func sidebarDidChangeCollapsedCloudProjects(_ keys: Set<String>)
    func sidebarDidChangeCloudCardCollapsed(_ collapsed: Bool)
}

final class SidebarViewController: NSViewController, NSMenuDelegate, NSTextFieldDelegate {
    weak var delegate: SidebarViewControllerDelegate?

    private static let headerIconConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
    private static let searchDebounceDelay: TimeInterval = 0.06

    // Five framed sections
    private let actionsCard = FramedCardView()
    private let pinnedCard = FramedCardView()
    private let cloudCard = FramedCardView()
    private let workspacesCard = FramedCardView()
    private let archiveCard = FramedCardView()

    // Section 1.5: Pinned (Pinned Sessions + Pinned Workspaces)
    private let pinnedHeaderLabel = NSTextField(labelWithString: "置顶")
    private let pinnedCountLabel = NSTextField(labelWithString: "")
    private let pinnedEmptyHintLabel = NSTextField(labelWithString: "右键置顶")
    private let pinnedCollapseButton = SidebarHeaderIconButton(frame: .zero)
    private let pinnedDivider = NSView()
    private let pinnedScrollView = NSScrollView()
    private let pinnedOutlineView = NSOutlineView()
    private let pinnedContextMenu = NSMenu()
    private var pinnedCardHeightConstraint: NSLayoutConstraint?
    private var pinnedScrollBottomConstraint: NSLayoutConstraint?
    private var isPinnedCardCollapsed: Bool = false

    // Section 1.75: Cloud Sessions (Remote Agents grouped by Cloud Project)
    private let cloudHeaderLabel = NSTextField(labelWithString: "云端会话")
    private let cloudCountLabel = NSTextField(labelWithString: "")
    private let cloudAgentViewButton = SidebarHeaderIconButton(frame: .zero)
    private let addCloudProjectButton = SidebarHeaderIconButton(frame: .zero)
    private let newCloudSessionButton = SidebarHeaderIconButton(frame: .zero)
    private let cloudCollapseButton = SidebarHeaderIconButton(frame: .zero)
    private let cloudDivider = NSView()
    private let cloudScrollView = NSScrollView()
    private let cloudOutlineView = NSOutlineView()
    private let cloudEmptyLabel = NSTextField(labelWithString: "点 + 新建云端会话，或点 🌐 打开云端总览")
    private let cloudContextMenu = NSMenu()
    private var cloudCardHeightConstraint: NSLayoutConstraint?
    private var cloudScrollBottomConstraint: NSLayoutConstraint?
    private var isCloudCardCollapsed: Bool = false

    // Section 1: Account + Inspector nav buttons
    private let accountRowView = NSView()
    private let accountAvatarView = AccountAvatarView()
    private let accountNameLabel = NSTextField(labelWithString: "未检测到账户")
    private let accountNameEditBox = NSView()
    private let accountNameEditField = NSTextField()
    private let accountNameConfirmButton = SidebarHeaderIconButton(frame: .zero)
    private let accountNameCancelButton = SidebarHeaderIconButton(frame: .zero)
    private let accountPrivacyButton = AccountPrivacyToggleButton()
    private let accountDivider = NSView()
    private let tokenNavButton = SidebarNavButtonView(
        symbolName: "gauge.with.dots.needle.67percent",
        fallbackSymbol: "chart.bar",
        title: "统计",
        badge: "查看"
    )
    private let actionsDivider = NSView()
    private let settingsNavButton = SidebarNavButtonView(
        symbolName: "gearshape",
        fallbackSymbol: "slider.horizontal.3",
        title: "设置",
        badge: "Claude Code"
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

    // Section 3: Archive
    private let archiveHeaderLabel = NSTextField(labelWithString: "归档")
    private let archiveCountLabel = NSTextField(labelWithString: "(0)")
    private let newArchiveFolderButton = SidebarHeaderIconButton(frame: .zero)
    private let archiveCollapseButton = SidebarHeaderIconButton(frame: .zero)
    private let archiveDivider = NSView()
    private let archiveScrollView = NSScrollView()
    private let archiveOutlineView = NSOutlineView()
    private let archiveEmptyLabel = NSTextField(labelWithString: "暂无归档会话\n右键会话选择「归档」")

    private let outlineContextMenu = NSMenu()
    private let archiveContextMenu = NSMenu()

    // Dedicated adapters & collapsible card controllers
    private let pinnedAdapter = PinnedOutlineAdapter()
    private let cloudAdapter = CloudOutlineAdapter()
    private let workspaceAdapter = WorkspaceOutlineAdapter()
    private let archiveAdapter = ArchiveOutlineAdapter()
    private let archiveCardController = SidebarCollapsibleCardController(initialCollapsed: true)

    // State
    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var activeInspectorTab: RightInspectorTab? = nil
    private var isSettingsWindowOpen: Bool = false
    private var workspaceGroups: [WorkspaceGroup] = []
    private var defaultSessions: [SessionItem] = []
    private var cloudProjectGroups: [CloudProjectGroup] = []
    private var cloudAgentViewSession: SessionItem? = nil
    private var archiveFolderGroups: [ArchiveFolderGroup] = []
    private var unfiledArchivedSessions: [SessionItem] = []
    private var selectedSessionId: String?
    private var privacyState: PrivacyState = PrivacyState()
    private var rawAccountName: String = ""
    private var customAccountName: String? = nil
    private var isEditingAccountName: Bool = false
    private var activityProvider: (String) -> SessionActivity = { _ in .hibernated }
    private var animationsSuspended: Bool = false

    private var collapsedWorkspacePaths: Set<String> = []
    private var collapsedArchiveFolderIds: Set<String> = []
    private var collapsedCloudProjectKeys: Set<String> = []

    private var activeFilter: SidebarSessionFilter = .all
    private var isSearchExpanded: Bool = false
    private var searchQuery: String = ""
    private var searchDebounceWorkItem: DispatchWorkItem?

    private var lastPinnedStructureKey: [String] = []
    private var lastCloudStructureKey: [String] = []
    private var lastWorkspaceStructureKey: [String] = []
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

    /// True while the user is actively editing an inline text input in the sidebar
    /// (account display name or workspace search), so background terminal refreshes do not steal focus.
    var isTextInputFocused: Bool {
        if isEditingAccountName { return true }
        guard let responder = view.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: view) && (responder is NSTextView || responder is NSTextField)
    }

    // Internal testing hooks
    var selectedSessionIdForTesting: String? { selectedSessionId }
    var collapsedWorkspacePathsForTesting: Set<String> { collapsedWorkspacePaths }
    var collapsedArchiveFolderIdsForTesting: Set<String> { collapsedArchiveFolderIds }
    var pinnedOutlineViewForTesting: NSOutlineView { pinnedOutlineView }
    var pinnedCardHeightForTesting: CGFloat { pinnedCardHeightConstraint?.constant ?? 0 }
    var isPinnedCardCollapsedForTesting: Bool { isPinnedCardCollapsed }
    var cloudOutlineViewForTesting: NSOutlineView { cloudOutlineView }
    var cloudCardHeightForTesting: CGFloat { cloudCardHeightConstraint?.constant ?? 0 }
    var isCloudCardCollapsedForTesting: Bool { isCloudCardCollapsed }
    var collapsedCloudProjectKeysForTesting: Set<String> { collapsedCloudProjectKeys }
    var cloudCardFrameForTesting: NSRect { cloudCard.frame }
    var pinnedCardFrameForTesting: NSRect { pinnedCard.frame }
    var workspacesCardFrameForTesting: NSRect { workspacesCard.frame }
    var isEditingAccountNameForTesting: Bool { isEditingAccountName }
    var displayedAccountNameForTesting: String { accountNameLabel.stringValue }
    var accountAvatarTooltipForTesting: String? { accountAvatarView.toolTip }
    var accountAvatarHasZeroSubviewsForTesting: Bool { accountAvatarView.subviews.isEmpty }
    var accountNameConfirmButtonVisibleForTesting: Bool { !accountNameConfirmButton.isHidden }
    var accountNameCancelButtonVisibleForTesting: Bool { !accountNameCancelButton.isHidden }
    var accountPrivacyButtonVisibleForTesting: Bool { !accountPrivacyButton.isHidden }
    var isAccountNameEditFieldFocusedForTesting: Bool { isAccountNameEditFieldFocused }
    var accountAvatarHitTestReturnsSelfForTesting: Bool {
        let centerInSuperview = NSPoint(x: accountAvatarView.frame.midX, y: accountAvatarView.frame.midY)
        return accountAvatarView.hitTest(centerInSuperview) === accountAvatarView
    }
    var workspaceOutlineViewForTesting: NSOutlineView { outlineView }
    var archiveOutlineViewForTesting: NSOutlineView { archiveOutlineView }
    var framedCardCountForTesting: Int {
        view.subviews.filter { $0 is FramedCardView }.count
    }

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

    override func viewDidLayout() {
        super.viewDidLayout()
        updatePinnedCardHeight()
        updateCloudCardHeight()
    }

    // MARK: - Public Updates

    func setWindowVisible(_ visible: Bool) {
        let suspended = !visible
        guard animationsSuspended != suspended else { return }
        animationsSuspended = suspended
        pinnedAdapter.animationsSuspended = suspended
        cloudAdapter.animationsSuspended = suspended
        workspaceAdapter.animationsSuspended = suspended
        archiveAdapter.animationsSuspended = suspended

        let applyToTable: (NSTableView) -> Void = { table in
            table.enumerateAvailableRowViews { rowView, _ in
                (rowView.view(atColumn: 0) as? SessionItemCellView)?.setAnimationsSuspended(suspended)
            }
        }
        if !isPinnedCardCollapsed && !pinnedAdapter.isEmpty { applyToTable(pinnedOutlineView) }
        if !isCloudCardCollapsed && !cloudAdapter.isEmpty { applyToTable(cloudOutlineView) }
        applyToTable(outlineView)
        if !archiveCardController.isCollapsed { applyToTable(archiveOutlineView) }
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        pinnedAdapter.currentTheme = theme
        cloudAdapter.currentTheme = theme
        workspaceAdapter.currentTheme = theme
        archiveAdapter.currentTheme = theme

        view.layer?.backgroundColor = theme.sidebarBackground.cgColor
        applyFonts()

        actionsCard.applyTheme(theme)
        pinnedCard.applyTheme(theme)
        cloudCard.applyTheme(theme)
        workspacesCard.applyTheme(theme)
        archiveCard.applyTheme(theme)

        accountAvatarView.applyTheme(theme)
        accountNameLabel.textColor = theme.primaryText
        accountNameEditBox.layer?.backgroundColor = theme.sidebarBackground.cgColor
        accountNameEditBox.layer?.borderColor = theme.accentColor.withAlphaComponent(0.65).cgColor
        accountNameEditField.textColor = theme.primaryText
        accountNameConfirmButton.isHighlightedAccent = true
        accountNameConfirmButton.applyTheme(theme)
        accountNameCancelButton.applyTheme(theme)
        accountPrivacyButton.configure(isPrivacyMode: privacyState.isAccountPrivate(), theme: theme)
        accountDivider.layer?.backgroundColor = theme.borderColor.cgColor

        actionsDivider.layer?.backgroundColor = theme.borderColor.cgColor
        tokenNavButton.applyTheme(theme, isActive: activeInspectorTab == .tokens)
        settingsNavButton.applyTheme(theme, isActive: isSettingsWindowOpen)

        pinnedHeaderLabel.textColor = theme.primaryText
        pinnedCountLabel.textColor = theme.secondaryText
        pinnedEmptyHintLabel.textColor = theme.secondaryText.withAlphaComponent(0.70)
        pinnedCollapseButton.applyTheme(theme)
        pinnedDivider.layer?.backgroundColor = theme.borderColor.cgColor

        cloudHeaderLabel.textColor = theme.primaryText
        cloudCountLabel.textColor = theme.secondaryText
        cloudAgentViewButton.isHighlightedAccent = (selectedSessionId == CloudSessionRecord.agentViewSessionId)
        cloudAgentViewButton.applyTheme(theme)
        addCloudProjectButton.applyTheme(theme)
        newCloudSessionButton.applyTheme(theme)
        cloudCollapseButton.applyTheme(theme)
        cloudDivider.layer?.backgroundColor = theme.borderColor.cgColor
        cloudEmptyLabel.textColor = theme.secondaryText.withAlphaComponent(0.78)

        workspacesHeaderLabel.textColor = theme.primaryText
        searchWorkspacesButton.applyTheme(theme)
        refreshWorkspacesButton.applyTheme(theme)
        addWorkspaceButton.applyTheme(theme)
        filterWorkspacesButton.applyTheme(theme)
        workspacesCollapseButton.applyTheme(theme)
        workspacesDivider.layer?.backgroundColor = theme.borderColor.cgColor
        applySearchAndFilterTheme(theme)
        outlineEmptyLabel.textColor = theme.secondaryText

        archiveHeaderLabel.textColor = theme.primaryText
        archiveCountLabel.textColor = theme.secondaryText
        newArchiveFolderButton.applyTheme(theme)
        archiveCollapseButton.applyTheme(theme)
        archiveDivider.layer?.backgroundColor = theme.borderColor.cgColor
        archiveEmptyLabel.textColor = theme.secondaryText

        reloadPinnedOutlinePreservingExpansion()
        reloadCloudOutlinePreservingExpansion()
        reloadOutlinePreservingExpansion()

        if archiveCardController.isCollapsed {
            archiveCardController.needsReloadOnExpand = true
        } else {
            archiveAdapter.rebuildNodes(folders: archiveFolderGroups, unfiled: unfiledArchivedSessions)
            reloadArchiveOutlinePreservingExpansion()
            archiveCardController.needsReloadOnExpand = false
        }

        updateRowViewsTheme(pinnedOutlineView, theme: theme)
        updateRowViewsTheme(cloudOutlineView, theme: theme)
        updateRowViewsTheme(outlineView, theme: theme)
        updateRowViewsTheme(archiveOutlineView, theme: theme)
        lastBadgeSignature = ""
        syncSelection(scrollToVisible: false)
    }

    func updateAccount(name: String?, customName: String? = nil) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedCustom = customName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCustom = (trimmedCustom?.isEmpty == false) ? trimmedCustom : nil
        let isPrivate = privacyState.isAccountPrivate()
        let sig = "\(trimmed)|\(normalizedCustom ?? "")|\(isPrivate)"
        guard sig != lastAccountSignature else { return }
        rawAccountName = trimmed
        customAccountName = normalizedCustom
        refreshAccountRow()
    }

    func updateInspectorButtons(
        activeTab: RightInspectorTab?,
        isSettingsOpen: Bool,
        tokenBadge: String,
        tokenBadgeAccent: Bool,
        settingsBadge: String,
        settingsBadgeAccent: Bool,
        settingsTooltip: String = "设置 (⌘,)"
    ) {
        let sig = "\(String(describing: activeTab))|\(isSettingsOpen)|\(tokenBadge)|\(tokenBadgeAccent)|\(settingsBadge)|\(settingsBadgeAccent)|\(settingsTooltip)|\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)"
        guard sig != lastBadgeSignature else { return }
        lastBadgeSignature = sig

        self.activeInspectorTab = activeTab
        self.isSettingsWindowOpen = isSettingsOpen
        tokenNavButton.setBadge(tokenBadge, highlighted: tokenBadgeAccent)
        settingsNavButton.setBadge(settingsBadge, highlighted: settingsBadgeAccent)
        settingsNavButton.toolTip = settingsTooltip
        tokenNavButton.applyTheme(currentTheme, isActive: activeTab == .tokens)
        settingsNavButton.applyTheme(currentTheme, isActive: isSettingsOpen)
    }

    func reloadSessions(
        workspaceGroups: [WorkspaceGroup],
        defaultSessions: [SessionItem],
        archiveFolders: [ArchiveFolderGroup],
        unfiledArchivedSessions: [SessionItem],
        cloudProjects: [CloudProjectGroup] = [],
        cloudAgentViewSession: SessionItem? = nil,
        selectedSessionId: String?,
        privacyState: PrivacyState,
        activityProvider: @escaping (String) -> SessionActivity
    ) {
        let selectionChanged = (self.selectedSessionId != selectedSessionId)
        let privacyChanged = (self.privacyState != privacyState)
        self.workspaceGroups = workspaceGroups
        self.defaultSessions = defaultSessions
        self.cloudProjectGroups = cloudProjects
        self.cloudAgentViewSession = cloudAgentViewSession
        self.archiveFolderGroups = archiveFolders
        self.unfiledArchivedSessions = unfiledArchivedSessions
        self.selectedSessionId = selectedSessionId
        self.privacyState = privacyState
        self.activityProvider = activityProvider

        syncAdapterContext()

        if privacyChanged {
            refreshAccountRow()
        }

        let nextArchiveKey = archiveStructureKey(archiveFolders, unfiled: unfiledArchivedSessions)

        applyPinnedListUpdate()
        applyCloudListUpdate()
        applyWorkspaceListUpdate(preserveSelection: false)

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
        if !isPinnedCardCollapsed && !pinnedAdapter.isEmpty {
            pinnedAdapter.refreshVisibleCells(in: pinnedOutlineView, now: now)
        }
        if !isCloudCardCollapsed && !cloudAdapter.isEmpty {
            cloudAdapter.refreshVisibleCells(in: cloudOutlineView, now: now)
        }
        if activeFilter == .generating || activeFilter == .active {
            applyWorkspaceListUpdate(preserveSelection: true)
        } else {
            workspaceAdapter.refreshVisibleCells(in: outlineView, now: now)
        }
        if !archiveCardController.isCollapsed {
            archiveAdapter.refreshVisibleCells(in: archiveOutlineView, now: now)
        }
    }

    func restoreExpansionState(
        collapsedWorkspaces: Set<String>,
        collapsedArchiveFolders: Set<String>,
        archiveCardCollapsed: Bool,
        pinnedCardCollapsed: Bool = false,
        collapsedCloudProjects: Set<String> = [],
        cloudCardCollapsed: Bool = false
    ) {
        self.collapsedWorkspacePaths = collapsedWorkspaces
        self.collapsedArchiveFolderIds = collapsedArchiveFolders
        self.collapsedCloudProjectKeys = collapsedCloudProjects
        setPinnedCollapsed(pinnedCardCollapsed, notify: false)
        setCloudCollapsed(cloudCardCollapsed, notify: false)
        setArchiveCollapsed(archiveCardCollapsed, notify: false)
    }

    func setCloudCollapsedForTesting(_ collapsed: Bool) {
        setCloudCollapsed(collapsed, notify: false)
    }

    func revealWorkspace(_ path: String) {
        var didChange = false
        if let pinnedNode = pinnedAdapter.nodeForWorkspace(path: path) {
            if isPinnedCardCollapsed {
                setPinnedCollapsed(false, notify: true)
            }
            if collapsedWorkspacePaths.remove(path) != nil {
                didChange = true
            }
            pinnedAdapter.isRestoringExpansion = true
            pinnedOutlineView.expandItem(pinnedNode)
            pinnedAdapter.isRestoringExpansion = false
            updatePinnedCardHeight()
        } else if collapsedWorkspacePaths.remove(path) != nil {
            didChange = true
            if let node = workspaceAdapter.nodeForWorkspace(path: path) {
                workspaceAdapter.isRestoringExpansion = true
                outlineView.expandItem(node)
                workspaceAdapter.isRestoringExpansion = false
            }
        }
        if didChange {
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

    func setPinnedCollapsedForTesting(_ collapsed: Bool) {
        setPinnedCollapsed(collapsed, notify: false)
    }

    func beginEditingAccountNameForTesting() {
        beginEditingAccountName()
    }

    func clickAccountAvatarForTesting() {
        accountAvatarView.performClick(nil)
    }

    func clickAccountNameConfirmForTesting() {
        accountNameConfirmButton.performClick(nil)
    }

    func clickAccountNameCancelForTesting() {
        accountNameCancelButton.performClick(nil)
    }

    func setAccountNameEditTextForTesting(_ text: String) {
        if let editor = accountNameEditField.currentEditor() as? NSTextView {
            editor.string = text
        } else {
            accountNameEditField.stringValue = text
        }
    }

    @discardableResult
    func sendReturnKeyToAccountNameEditForTesting() -> Bool {
        guard let editor = accountNameEditField.currentEditor() as? NSTextView else { return false }
        return control(accountNameEditField, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    }

    @discardableResult
    func sendEscapeKeyToAccountNameEditForTesting() -> Bool {
        guard let editor = accountNameEditField.currentEditor() as? NSTextView else { return false }
        return control(accountNameEditField, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
    }

    func commitEditingAccountNameForTesting(_ text: String) {
        setAccountNameEditTextForTesting(text)
        commitAccountNameEdit()
    }

    func setArchiveCollapsedForTesting(_ collapsed: Bool) {
        setArchiveCollapsed(collapsed, notify: false)
    }

    // MARK: - Adapter Wiring & Selection Single Source of Truth

    private func wireAdapters() {
        pinnedAdapter.onAddSessionInWorkspace = { [weak self] path in
            self?.delegate?.sidebarDidRequestNewSession(workspacePath: path)
        }
        pinnedAdapter.onUserSelectSession = { [weak self] id in
            self?.commitUserSessionSelection(id)
        }
        pinnedAdapter.onRowClickedSession = { [weak self] id in
            self?.handleSessionRowClick(id)
        }
        pinnedAdapter.onRowDoubleClickedSession = { [weak self] id in
            self?.handleSessionRowDoubleClick(id)
        }
        pinnedAdapter.onToggleWorkspaceHeader = { [weak self] groupNode in
            self?.togglePinnedWorkspaceGroupExpansion(groupNode)
        }
        pinnedAdapter.onWorkspaceExpansionChanged = { [weak self] path, expanded in
            guard let self else { return }
            let changed = expanded
                ? (self.collapsedWorkspacePaths.remove(path) != nil)
                : self.collapsedWorkspacePaths.insert(path).inserted
            if changed {
                self.delegate?.sidebarDidChangeCollapsedWorkspaces(self.collapsedWorkspacePaths)
            }
            self.updatePinnedCardHeight()
            if expanded {
                self.syncSelection(scrollToVisible: false)
            }
        }

        cloudAdapter.onAddSessionInCloudProject = { [weak self] projectName in
            self?.delegate?.sidebarDidRequestNewCloudSession(projectName: projectName, newProject: false)
        }
        cloudAdapter.onUserSelectSession = { [weak self] id in
            self?.commitUserSessionSelection(id)
        }
        cloudAdapter.onRowClickedSession = { [weak self] id in
            self?.handleSessionRowClick(id)
        }
        cloudAdapter.onRowDoubleClickedSession = { [weak self] id in
            self?.handleSessionRowDoubleClick(id)
        }
        cloudAdapter.onToggleProjectHeader = { [weak self] groupNode in
            self?.toggleCloudProjectGroupExpansion(groupNode)
        }
        cloudAdapter.onProjectExpansionChanged = { [weak self] key, expanded in
            guard let self else { return }
            let changed = expanded
                ? (self.collapsedCloudProjectKeys.remove(key) != nil)
                : self.collapsedCloudProjectKeys.insert(key).inserted
            if changed {
                self.delegate?.sidebarDidChangeCollapsedCloudProjects(self.collapsedCloudProjectKeys)
            }
            self.updateCloudCardHeight()
            if expanded {
                self.syncSelection(scrollToVisible: false)
            }
        }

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
    }

    private func syncAdapterContext() {
        pinnedAdapter.currentTheme = currentTheme
        pinnedAdapter.privacyState = privacyState
        pinnedAdapter.activityProvider = activityProvider
        pinnedAdapter.animationsSuspended = animationsSuspended

        cloudAdapter.currentTheme = currentTheme
        cloudAdapter.privacyState = privacyState
        cloudAdapter.activityProvider = activityProvider
        cloudAdapter.animationsSuspended = animationsSuspended

        workspaceAdapter.currentTheme = currentTheme
        workspaceAdapter.privacyState = privacyState
        workspaceAdapter.activityProvider = activityProvider
        workspaceAdapter.animationsSuspended = animationsSuspended

        archiveAdapter.currentTheme = currentTheme
        archiveAdapter.privacyState = privacyState
        archiveAdapter.activityProvider = activityProvider
        archiveAdapter.animationsSuspended = animationsSuspended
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

    private func togglePinnedWorkspaceGroupExpansion(_ groupNode: WorkspaceOutlineItem) {
        let expanding = !pinnedOutlineView.isItemExpanded(groupNode)
        pinnedAdapter.isRestoringExpansion = true
        if expanding {
            collapsedWorkspacePaths.remove(groupNode.group.path)
            pinnedOutlineView.expandItem(groupNode)
        } else {
            collapsedWorkspacePaths.insert(groupNode.group.path)
            pinnedOutlineView.collapseItem(groupNode)
        }
        pinnedAdapter.isRestoringExpansion = false
        delegate?.sidebarDidChangeCollapsedWorkspaces(collapsedWorkspacePaths)
        updatePinnedCardHeight()
        if expanding {
            syncSelection(scrollToVisible: false)
        }
    }

    private func toggleCloudProjectGroupExpansion(_ groupNode: CloudProjectOutlineItem) {
        let expanding = !cloudOutlineView.isItemExpanded(groupNode)
        cloudAdapter.isRestoringExpansion = true
        if expanding {
            collapsedCloudProjectKeys.remove(groupNode.group.key)
            cloudOutlineView.expandItem(groupNode)
        } else {
            collapsedCloudProjectKeys.insert(groupNode.group.key)
            cloudOutlineView.collapseItem(groupNode)
        }
        cloudAdapter.isRestoringExpansion = false
        delegate?.sidebarDidChangeCollapsedCloudProjects(collapsedCloudProjectKeys)
        updateCloudCardHeight()
        if expanding {
            syncSelection(scrollToVisible: false)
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

    private func buildPinnedSessionEntries() -> [PinnedSessionEntry] {
        var entries: [PinnedSessionEntry] = []
        for group in workspaceGroups {
            let isWsPrivate = privacyState.isWorkspacePrivate(group.path)
            for session in group.sessions where session.isPinned && !session.isArchived {
                entries.append(
                    PinnedSessionEntry(
                        session: session,
                        rawSourceLabel: group.name,
                        isSourcePrivate: isWsPrivate
                    )
                )
            }
        }
        for session in defaultSessions where session.isPinned && !session.isArchived {
            entries.append(
                PinnedSessionEntry(
                    session: session,
                    rawSourceLabel: "默认",
                    isSourcePrivate: false
                )
            )
        }
        for group in cloudProjectGroups {
            let isCloudProjPrivate = privacyState.isCloudProjectPrivate(group.key)
            for session in group.sessions where session.isPinned && !session.isArchived {
                entries.append(
                    PinnedSessionEntry(
                        session: session,
                        rawSourceLabel: "☁️ \(group.name)",
                        isSourcePrivate: isCloudProjPrivate
                    )
                )
            }
        }
        entries.sort { lhs, rhs in
            if lhs.session.lastModifiedAt != rhs.session.lastModifiedAt {
                return lhs.session.lastModifiedAt > rhs.session.lastModifiedAt
            }
            return lhs.session.id < rhs.session.id
        }
        return entries
    }

    private func pinnedStructureKey(sessions: [PinnedSessionEntry], workspaces: [WorkspaceGroup]) -> [String] {
        var keys: [String] = []
        keys.reserveCapacity(sessions.count + workspaces.count * 3)
        for entry in sessions {
            keys.append("PS:\(entry.session.id):\(entry.rawSourceLabel):\(entry.isSourcePrivate)")
        }
        for g in workspaces {
            keys.append("PG:\(g.path):\(g.name)")
            for s in g.sessions {
                keys.append("PGS:\(s.id)")
            }
        }
        return keys
    }

    private func applyPinnedListUpdate() {
        let pinnedSessions = buildPinnedSessionEntries()
        let pinnedWorkspaces = workspaceGroups.filter(\.isPinned)
        let nextKey = pinnedStructureKey(sessions: pinnedSessions, workspaces: pinnedWorkspaces)

        pinnedAdapter.rebuildNodes(sessions: pinnedSessions, workspaces: pinnedWorkspaces)
        if nextKey != lastPinnedStructureKey {
            lastPinnedStructureKey = nextKey
            reloadPinnedOutlinePreservingExpansion()
        } else if !isPinnedCardCollapsed && !pinnedAdapter.isEmpty {
            pinnedAdapter.refreshVisibleCells(in: pinnedOutlineView, now: Date())
        }
        updatePinnedCardChromeAndHeight()
    }

    private func cloudStructureKey(projects: [CloudProjectGroup], agentView: SessionItem?) -> [String] {
        var keys: [String] = []
        keys.reserveCapacity(projects.count * 3 + 2)
        if let av = agentView {
            keys.append("AV:\(av.id)")
        }
        for g in projects {
            keys.append("CP:\(g.key):\(g.name)")
            for s in g.sessions {
                keys.append("CS:\(s.id):\(s.agyConversationId ?? "")")
            }
        }
        return keys
    }

    private func applyCloudListUpdate() {
        let nextKey = cloudStructureKey(projects: cloudProjectGroups, agentView: cloudAgentViewSession)
        cloudAdapter.rebuildNodes(projects: cloudProjectGroups, agentViewSession: cloudAgentViewSession)
        if nextKey != lastCloudStructureKey {
            lastCloudStructureKey = nextKey
            reloadCloudOutlinePreservingExpansion()
        } else if !isCloudCardCollapsed && !cloudAdapter.isEmpty {
            cloudAdapter.refreshVisibleCells(in: cloudOutlineView, now: Date())
        }
        updateCloudCardChromeAndHeight()
    }

    private func applyWorkspaceListUpdate(preserveSelection: Bool) {
        let nextWorkspaceKey: [String]
        if isFlatMode {
            let entries = SidebarSessionQuery.filter(
                workspaceGroups: workspaceGroups,
                defaultSessions: defaultSessions,
                archiveFolders: archiveFolderGroups,
                unfiledArchivedSessions: unfiledArchivedSessions,
                cloudProjectGroups: cloudProjectGroups,
                filter: activeFilter,
                searchQuery: searchQuery,
                privacyState: privacyState,
                activityProvider: activityProvider
            )
            workspaceAdapter.rebuildFlatNodes(from: entries)
            nextWorkspaceKey = flatStructureKey(entries)
        } else {
            let unpinnedGroups = workspaceGroups.filter { !$0.isPinned }
            workspaceAdapter.rebuildGroupedNodes(from: unpinnedGroups)
            nextWorkspaceKey = workspaceStructureKey(unpinnedGroups)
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
        pinnedAdapter.isProgrammaticSelection = true
        cloudAdapter.isProgrammaticSelection = true
        workspaceAdapter.isProgrammaticSelection = true
        archiveAdapter.isProgrammaticSelection = true
        defer {
            pinnedAdapter.isProgrammaticSelection = false
            cloudAdapter.isProgrammaticSelection = false
            workspaceAdapter.isProgrammaticSelection = false
            archiveAdapter.isProgrammaticSelection = false
        }

        cloudAgentViewButton.isHighlightedAccent = (selectedSessionId == CloudSessionRecord.agentViewSessionId)

        if !isPinnedCardCollapsed,
           !pinnedAdapter.isEmpty,
           let selectedSessionId,
           let node = pinnedAdapter.nodeForSession(id: selectedSessionId) {
            let row = pinnedOutlineView.row(forItem: node)
            if row >= 0 {
                if pinnedOutlineView.selectedRow != row {
                    pinnedOutlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
                if scrollToVisible { pinnedOutlineView.scrollRowToVisible(row) }
                if cloudOutlineView.selectedRow >= 0 { cloudOutlineView.deselectAll(nil) }
                if outlineView.selectedRow >= 0 { outlineView.deselectAll(nil) }
                if archiveOutlineView.selectedRow >= 0 { archiveOutlineView.deselectAll(nil) }
                return
            }
        }
        if pinnedOutlineView.selectedRow >= 0 { pinnedOutlineView.deselectAll(nil) }

        if !isCloudCardCollapsed,
           !cloudAdapter.isEmpty,
           let selectedSessionId,
           let node = cloudAdapter.nodeForSession(id: selectedSessionId) {
            let row = cloudOutlineView.row(forItem: node)
            if row >= 0 {
                if cloudOutlineView.selectedRow != row {
                    cloudOutlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
                if scrollToVisible { cloudOutlineView.scrollRowToVisible(row) }
                if outlineView.selectedRow >= 0 { outlineView.deselectAll(nil) }
                if archiveOutlineView.selectedRow >= 0 { archiveOutlineView.deselectAll(nil) }
                return
            }
        }
        if cloudOutlineView.selectedRow >= 0 { cloudOutlineView.deselectAll(nil) }

        if let selectedSessionId, let node = workspaceAdapter.nodeForSession(id: selectedSessionId) {
            let row = outlineView.row(forItem: node)
            if row >= 0 {
                if outlineView.selectedRow != row {
                    outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
                if scrollToVisible { outlineView.scrollRowToVisible(row) }
                if archiveOutlineView.selectedRow >= 0 { archiveOutlineView.deselectAll(nil) }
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
                return
            }
        }
        if archiveOutlineView.selectedRow >= 0 { archiveOutlineView.deselectAll(nil) }
    }

    private func reloadPinnedOutlinePreservingExpansion() {
        pinnedAdapter.isRestoringExpansion = true
        defer { pinnedAdapter.isRestoringExpansion = false }
        pinnedOutlineView.reloadData()
        for node in pinnedAdapter.workspaceNodes where !collapsedWorkspacePaths.contains(node.group.path) {
            pinnedOutlineView.expandItem(node)
        }
        updatePinnedCardHeight()
    }

    private func reloadCloudOutlinePreservingExpansion() {
        cloudAdapter.isRestoringExpansion = true
        defer { cloudAdapter.isRestoringExpansion = false }
        cloudOutlineView.reloadData()
        for node in cloudAdapter.projectNodes where !collapsedCloudProjectKeys.contains(node.group.key) {
            cloudOutlineView.expandItem(node)
        }
        updateCloudCardHeight()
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

    private func setPinnedCollapsed(_ collapsed: Bool, notify: Bool = true) {
        isPinnedCardCollapsed = collapsed
        if notify {
            delegate?.sidebarDidChangePinnedCardCollapsed(collapsed)
        }
        updatePinnedCardChromeAndHeight()
        if !collapsed && !pinnedAdapter.isEmpty {
            pinnedAdapter.refreshVisibleCells(in: pinnedOutlineView, now: Date())
            syncSelection(scrollToVisible: false)
        }
    }

    private func updatePinnedCardChromeAndHeight() {
        let hasItems = !pinnedAdapter.isEmpty
        pinnedCountLabel.isHidden = !hasItems
        if hasItems {
            let text = "(\(pinnedAdapter.totalPinnedRootCount))"
            if pinnedCountLabel.stringValue != text {
                pinnedCountLabel.stringValue = text
            }
        }
        pinnedEmptyHintLabel.isHidden = hasItems
        pinnedCollapseButton.isHidden = !hasItems

        let showContent = hasItems && !isPinnedCardCollapsed
        pinnedDivider.isHidden = !showContent
        pinnedScrollView.isHidden = !showContent
        pinnedScrollBottomConstraint?.isActive = showContent

        let symbolName = isPinnedCardCollapsed ? "chevron.right" : "chevron.down"
        let tip = isPinnedCardCollapsed ? "展开置顶区域" : "收起置顶区域"
        pinnedCollapseButton.image = makeHeaderSymbol(symbolName, accessibilityDescription: tip)
        pinnedCollapseButton.toolTip = tip

        updatePinnedCardHeight()
    }

    private func updatePinnedCardHeight() {
        guard let heightConstraint = pinnedCardHeightConstraint else { return }
        let hasItems = !pinnedAdapter.isEmpty
        let showContent = hasItems && !isPinnedCardCollapsed
        let targetHeight: CGFloat
        if !showContent {
            targetHeight = 31
        } else {
            let rowCount = pinnedOutlineView.numberOfRows
            var rowsHeight: CGFloat = 0
            for row in 0..<rowCount {
                let item = pinnedOutlineView.item(atRow: row)
                let baseH: CGFloat = (item is WorkspaceOutlineItem) ? 28.0 : 30.0
                rowsHeight += (baseH * AppFonts.scale).rounded() + 2.0
            }
            let rawContent: CGFloat = 31.0 + 1.0 + 3.0 + rowsHeight + 4.0
            let sidebarH: CGFloat = view.bounds.height > 200 ? view.bounds.height : 700
            let maxExpanded: CGFloat = min(230.0, max(112.0, floor(sidebarH * 0.30)))
            targetHeight = max(64.0, min(maxExpanded, ceil(rawContent)))
        }
        if abs(heightConstraint.constant - targetHeight) > 0.5 {
            heightConstraint.constant = targetHeight
        }
    }

    private func setCloudCollapsed(_ collapsed: Bool, notify: Bool = true) {
        isCloudCardCollapsed = collapsed
        if notify {
            delegate?.sidebarDidChangeCloudCardCollapsed(collapsed)
        }
        updateCloudCardChromeAndHeight()
        if !collapsed && !cloudAdapter.isEmpty {
            cloudAdapter.refreshVisibleCells(in: cloudOutlineView, now: Date())
            syncSelection(scrollToVisible: false)
        }
    }

    private func updateCloudCardChromeAndHeight() {
        let count = cloudAdapter.totalCloudSessionCount
        cloudCountLabel.isHidden = (count == 0)
        if count > 0 {
            let text = "(\(count))"
            if cloudCountLabel.stringValue != text {
                cloudCountLabel.stringValue = text
            }
        }

        let showBody = !isCloudCardCollapsed
        let hasItems = !cloudAdapter.isEmpty
        cloudDivider.isHidden = !showBody
        cloudScrollView.isHidden = !showBody
        cloudScrollBottomConstraint?.isActive = showBody
        cloudEmptyLabel.isHidden = !showBody || hasItems

        let symbolName = isCloudCardCollapsed ? "chevron.right" : "chevron.down"
        let tip = isCloudCardCollapsed ? "展开云端会话区域" : "收起云端会话区域"
        cloudCollapseButton.image = makeHeaderSymbol(symbolName, accessibilityDescription: tip)
        cloudCollapseButton.toolTip = tip
        cloudAgentViewButton.isHighlightedAccent = (selectedSessionId == CloudSessionRecord.agentViewSessionId)

        updateCloudCardHeight()
    }

    private func updateCloudCardHeight() {
        guard let heightConstraint = cloudCardHeightConstraint else { return }
        let targetHeight: CGFloat
        if isCloudCardCollapsed {
            targetHeight = 31.0
        } else if cloudAdapter.isEmpty {
            targetHeight = 58.0
        } else {
            let rowCount = cloudOutlineView.numberOfRows
            var rowsHeight: CGFloat = 0
            for row in 0..<rowCount {
                let item = cloudOutlineView.item(atRow: row)
                let baseH: CGFloat = (item is CloudProjectOutlineItem) ? 28.0 : 30.0
                rowsHeight += (baseH * AppFonts.scale).rounded() + 2.0
            }
            let rawContent: CGFloat = 31.0 + 1.0 + 3.0 + rowsHeight + 4.0
            let sidebarH: CGFloat = view.bounds.height > 200 ? view.bounds.height : 700
            let maxExpanded: CGFloat = min(220.0, max(96.0, floor(sidebarH * 0.28)))
            targetHeight = max(64.0, min(maxExpanded, ceil(rawContent)))
        }
        if abs(heightConstraint.constant - targetHeight) > 0.5 {
            heightConstraint.constant = targetHeight
        }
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
        accountNameEditField.font = AppFonts.ui(12.5, weight: .medium)
        accountPrivacyButton.applyFont()
        pinnedHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        pinnedCountLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        pinnedEmptyHintLabel.font = AppFonts.ui(10.5, weight: .regular)
        cloudHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        cloudCountLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        cloudEmptyLabel.font = AppFonts.ui(10.5, weight: .regular)
        workspacesHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        searchTextField.font = AppFonts.ui(11, weight: .regular)
        filterStatusLabel.font = AppFonts.ui(11, weight: .regular)
        outlineEmptyLabel.font = AppFonts.ui(11, weight: .regular)
        archiveHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        archiveCountLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        archiveEmptyLabel.font = AppFonts.ui(11, weight: .regular)
    }

    private func refreshAccountRow() {
        let isPrivate = privacyState.isAccountPrivate()
        lastAccountSignature = "\(rawAccountName)|\(customAccountName ?? "")|\(isPrivate)"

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
        accountNameLabel.toolTip = isPrivate ? SessionStore.privacyMask : "\(display)（点击左侧头像编辑名称）"
        accountRowView.toolTip = accountNameLabel.toolTip
    }

    private var isAccountNameEditFieldFocused: Bool {
        guard let window = view.window else { return false }
        if window.firstResponder === accountNameEditField { return true }
        if let editor = accountNameEditField.currentEditor(), window.firstResponder === editor {
            return true
        }
        return false
    }

    private func focusAccountNameEditField(selectAll: Bool) {
        guard let window = view.window else { return }
        window.makeFirstResponder(accountNameEditField)
        if selectAll {
            accountNameEditField.currentEditor()?.selectAll(nil)
        }
    }

    private func endAccountNameFieldEditing() {
        guard let window = view.window else { return }
        let editor = accountNameEditField.currentEditor()
        if window.firstResponder === accountNameEditField
            || (editor != nil && window.firstResponder === editor) {
            window.makeFirstResponder(nil)
        }
    }

    private func setAccountNameEditingUI(_ editing: Bool) {
        accountNameLabel.isHidden = editing
        accountPrivacyButton.isHidden = editing
        accountNameEditBox.isHidden = !editing
        accountNameConfirmButton.isHidden = !editing
        accountNameCancelButton.isHidden = !editing
    }

    @objc private func handleAvatarTap() {
        beginEditingAccountName()
    }

    @objc private func handleConfirmAccountNameEdit() {
        commitAccountNameEdit()
    }

    @objc private func handleCancelAccountNameEdit() {
        cancelAccountNameEdit()
    }

    private func beginEditingAccountName() {
        if isEditingAccountName {
            focusAccountNameEditField(selectAll: false)
            return
        }
        isEditingAccountName = true
        accountNameEditField.stringValue = customAccountName ?? rawAccountName
        setAccountNameEditingUI(true)
        accountRowView.layoutSubtreeIfNeeded()
        focusAccountNameEditField(selectAll: true)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditingAccountName else { return }
            if !self.isAccountNameEditFieldFocused {
                self.focusAccountNameEditField(selectAll: true)
            }
        }
    }

    private func commitAccountNameEdit(explicitText: String? = nil) {
        guard isEditingAccountName else { return }
        let entered = explicitText
            ?? (accountNameEditField.currentEditor() as? NSTextView)?.string
            ?? accountNameEditField.stringValue
        accountNameEditField.stringValue = entered
        isEditingAccountName = false
        endAccountNameFieldEditing()
        setAccountNameEditingUI(false)
        delegate?.sidebarDidCommitCustomDisplayName(entered)
    }

    private func cancelAccountNameEdit() {
        guard isEditingAccountName else { return }
        isEditingAccountName = false
        endAccountNameFieldEditing()
        setAccountNameEditingUI(false)
        delegate?.sidebarDidCancelEditingDisplayName()
    }

    @objc private func handleAccountNameFieldSubmit() {
        commitAccountNameEdit()
    }

    // MARK: - NSMenuDelegate & Unified Action Dispatch

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let actionSel = #selector(handleContextMenuAction(_:))

        if menu === pinnedContextMenu {
            let row = pinnedOutlineView.clickedRow
            guard row >= 0, let item = pinnedOutlineView.item(atRow: row) else { return }
            if let groupNode = item as? WorkspaceOutlineItem {
                let canHibernate = SidebarContextMenuBuilder.canHibernateWorkspace(
                    groupNode.group, activityProvider: activityProvider
                )
                SidebarContextMenuBuilder.buildWorkspaceMenu(
                    menu, group: groupNode.group, privacyState: privacyState,
                    canHibernate: canHibernate, target: self, selector: actionSel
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
        } else if menu === cloudContextMenu {
            let row = cloudOutlineView.clickedRow
            if row < 0 {
                SidebarContextMenuBuilder.buildCloudBackgroundMenu(menu, target: self, selector: actionSel)
                return
            }
            guard let item = cloudOutlineView.item(atRow: row) else { return }
            if let groupNode = item as? CloudProjectOutlineItem {
                let canHibernate = SidebarContextMenuBuilder.canHibernateCloudProject(
                    groupNode.group, activityProvider: activityProvider
                )
                SidebarContextMenuBuilder.buildCloudProjectMenu(
                    menu, group: groupNode.group, privacyState: privacyState,
                    canHibernate: canHibernate, target: self, selector: actionSel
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
        } else if menu === outlineContextMenu {
            let row = outlineView.clickedRow
            guard row >= 0, let item = outlineView.item(atRow: row) else { return }
            if let groupNode = item as? WorkspaceOutlineItem {
                let canHibernate = SidebarContextMenuBuilder.canHibernateWorkspace(
                    groupNode.group, activityProvider: activityProvider
                )
                SidebarContextMenuBuilder.buildWorkspaceMenu(
                    menu, group: groupNode.group, privacyState: privacyState,
                    canHibernate: canHibernate, target: self, selector: actionSel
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
        case .toggleWorkspacePin(let path):
            delegate?.sidebarDidRequestToggleWorkspacePin(path)
        case .toggleWorkspacePrivacy(let path):
            delegate?.sidebarDidToggleWorkspacePrivacy(path)
        case .hibernateWorkspace(let path):
            delegate?.sidebarDidRequestHibernateWorkspace(path)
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
        case .newCloudSession(let projectName, let newProject):
            delegate?.sidebarDidRequestNewCloudSession(projectName: projectName, newProject: newProject)
        case .openCloudAgentView:
            delegate?.sidebarDidRequestOpenCloudAgentView()
        case .addCloudProject:
            delegate?.sidebarDidRequestAddCloudProject()
        case .toggleCloudProjectPrivacy(let key):
            delegate?.sidebarDidToggleCloudProjectPrivacy(key)
        case .hibernateCloudProject(let key):
            delegate?.sidebarDidRequestHibernateCloudProject(key)
        case .renameCloudProject(let name):
            delegate?.sidebarDidRequestRenameCloudProject(name)
        case .removeCloudProject(let key):
            delegate?.sidebarDidRequestRemoveCloudProject(key)
        case .copyCloudConversationId(let id):
            delegate?.sidebarDidRequestCopyCloudConversationId(id)
        case .bindCloudConversationId(let id):
            delegate?.sidebarDidRequestBindCloudConversationId(id)
        case .removeCloudSession(let id):
            delegate?.sidebarDidRequestRemoveCloudSession(id)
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
        if control === accountNameEditField {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                cancelAccountNameEdit()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:))
                || commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
                || commandSelector == #selector(NSResponder.insertLineBreak(_:)) {
                // Respect active CJK IME composition before committing.
                if textView.hasMarkedText() {
                    return false
                }
                commitAccountNameEdit(explicitText: textView.string)
                return true
            }
            return false
        }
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
    @objc private func handleTogglePinnedCollapse() {
        guard !pinnedAdapter.isEmpty else { return }
        setPinnedCollapsed(!isPinnedCardCollapsed)
    }
    @objc private func handleToggleCloudCollapse() {
        setCloudCollapsed(!isCloudCardCollapsed)
    }
    @objc private func handleOpenCloudAgentView() {
        delegate?.sidebarDidRequestOpenCloudAgentView()
    }
    @objc private func handleAddCloudProject() {
        delegate?.sidebarDidRequestAddCloudProject()
    }
    @objc private func handleNewCloudSession() {
        delegate?.sidebarDidRequestNewCloudSession(projectName: nil, newProject: false)
    }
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
        setupPinnedCard()
        setupCloudCard()
        setupWorkspacesCard()
        setupArchiveCard()

        view.addSubview(actionsCard)
        view.addSubview(pinnedCard)
        view.addSubview(cloudCard)
        view.addSubview(workspacesCard)
        view.addSubview(archiveCard)

        let pinnedHeightC = pinnedCard.heightAnchor.constraint(equalToConstant: 31)
        pinnedHeightC.priority = NSLayoutConstraint.Priority(999)
        pinnedCardHeightConstraint = pinnedHeightC

        let cloudHeightC = cloudCard.heightAnchor.constraint(equalToConstant: 58)
        cloudHeightC.priority = NSLayoutConstraint.Priority(999)
        cloudCardHeightConstraint = cloudHeightC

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

            pinnedCard.topAnchor.constraint(equalTo: actionsCard.bottomAnchor, constant: 10),
            pinnedCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            pinnedCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            pinnedHeightC,

            cloudCard.topAnchor.constraint(equalTo: pinnedCard.bottomAnchor, constant: 10),
            cloudCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            cloudCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            cloudHeightC,

            workspacesCard.topAnchor.constraint(equalTo: cloudCard.bottomAnchor, constant: 10),
            workspacesCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            workspacesCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            workspacesCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 110),

            archiveCard.topAnchor.constraint(equalTo: workspacesCard.bottomAnchor, constant: 10),
            archiveCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            archiveCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            archiveCard.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
        ])

        setArchiveCollapsed(archiveCardController.isCollapsed, notify: false)
        updatePinnedCardChromeAndHeight()
        updateCloudCardChromeAndHeight()
    }

    private func setupCloudCard() {
        cloudHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        cloudHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        cloudHeaderLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleToggleCloudCollapse)))

        cloudCountLabel.translatesAutoresizingMaskIntoConstraints = false
        cloudCountLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        cloudCountLabel.isHidden = true

        configureHeaderIconButton(
            cloudAgentViewButton,
            symbol: "globe",
            tooltip: "打开云端总览 (agy agentview --remote-agent)",
            action: #selector(handleOpenCloudAgentView)
        )
        configureHeaderIconButton(
            addCloudProjectButton,
            symbol: "folder.badge.plus",
            tooltip: "新建/添加云端项目 (--project)",
            action: #selector(handleAddCloudProject)
        )
        configureHeaderIconButton(
            newCloudSessionButton,
            symbol: "plus",
            tooltip: "新建云端会话 (agy --remote-agent)",
            action: #selector(handleNewCloudSession)
        )
        configureHeaderIconButton(
            cloudCollapseButton,
            symbol: "chevron.down",
            tooltip: "收起云端会话区域",
            action: #selector(handleToggleCloudCollapse)
        )

        cloudDivider.translatesAutoresizingMaskIntoConstraints = false
        cloudDivider.wantsLayer = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("CloudOutlineCol"))
        col.resizingMask = .autoresizingMask
        cloudOutlineView.addTableColumn(col)
        cloudOutlineView.outlineTableColumn = col
        cloudOutlineView.headerView = nil
        cloudOutlineView.style = .plain
        cloudOutlineView.backgroundColor = .clear
        cloudOutlineView.indentationPerLevel = 10
        cloudOutlineView.intercellSpacing = NSSize(width: 0, height: 2)
        cloudOutlineView.selectionHighlightStyle = .none
        cloudOutlineView.dataSource = cloudAdapter
        cloudOutlineView.delegate = cloudAdapter
        cloudOutlineView.target = cloudAdapter
        cloudOutlineView.action = #selector(CloudOutlineAdapter.handleRowClick(_:))
        cloudOutlineView.doubleAction = #selector(CloudOutlineAdapter.handleRowDoubleClick(_:))

        cloudContextMenu.delegate = self
        cloudOutlineView.menu = cloudContextMenu

        configureScrollView(cloudScrollView, documentView: cloudOutlineView)

        cloudEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        cloudEmptyLabel.font = AppFonts.ui(10.5, weight: .regular)
        cloudEmptyLabel.alignment = .center
        cloudEmptyLabel.lineBreakMode = .byTruncatingTail

        for sub in [cloudHeaderLabel, cloudCountLabel, cloudAgentViewButton, addCloudProjectButton,
                    newCloudSessionButton, cloudCollapseButton, cloudDivider, cloudScrollView, cloudEmptyLabel] {
            cloudCard.addSubview(sub)
        }

        let scrollBottomC = cloudScrollView.bottomAnchor.constraint(equalTo: cloudCard.bottomAnchor, constant: -4)
        scrollBottomC.priority = NSLayoutConstraint.Priority(998)
        cloudScrollBottomConstraint = scrollBottomC

        NSLayoutConstraint.activate([
            cloudHeaderLabel.topAnchor.constraint(equalTo: cloudCard.topAnchor, constant: 7),
            cloudHeaderLabel.leadingAnchor.constraint(equalTo: cloudCard.leadingAnchor, constant: 11),

            cloudCountLabel.leadingAnchor.constraint(equalTo: cloudHeaderLabel.trailingAnchor, constant: 4),
            cloudCountLabel.centerYAnchor.constraint(equalTo: cloudHeaderLabel.centerYAnchor),

            cloudCollapseButton.trailingAnchor.constraint(equalTo: cloudCard.trailingAnchor, constant: -8),
            cloudCollapseButton.centerYAnchor.constraint(equalTo: cloudHeaderLabel.centerYAnchor),

            newCloudSessionButton.trailingAnchor.constraint(equalTo: cloudCollapseButton.leadingAnchor, constant: -2),
            newCloudSessionButton.centerYAnchor.constraint(equalTo: cloudHeaderLabel.centerYAnchor),

            addCloudProjectButton.trailingAnchor.constraint(equalTo: newCloudSessionButton.leadingAnchor, constant: -2),
            addCloudProjectButton.centerYAnchor.constraint(equalTo: cloudHeaderLabel.centerYAnchor),

            cloudAgentViewButton.trailingAnchor.constraint(equalTo: addCloudProjectButton.leadingAnchor, constant: -2),
            cloudAgentViewButton.centerYAnchor.constraint(equalTo: cloudHeaderLabel.centerYAnchor),

            cloudDivider.topAnchor.constraint(equalTo: cloudHeaderLabel.bottomAnchor, constant: 7),
            cloudDivider.leadingAnchor.constraint(equalTo: cloudCard.leadingAnchor),
            cloudDivider.trailingAnchor.constraint(equalTo: cloudCard.trailingAnchor),
            cloudDivider.heightAnchor.constraint(equalToConstant: 1),

            cloudScrollView.topAnchor.constraint(equalTo: cloudDivider.bottomAnchor, constant: 3),
            cloudScrollView.leadingAnchor.constraint(equalTo: cloudCard.leadingAnchor, constant: 3),
            cloudScrollView.trailingAnchor.constraint(equalTo: cloudCard.trailingAnchor, constant: -3),

            cloudEmptyLabel.centerYAnchor.constraint(equalTo: cloudScrollView.centerYAnchor),
            cloudEmptyLabel.leadingAnchor.constraint(equalTo: cloudCard.leadingAnchor, constant: 10),
            cloudEmptyLabel.trailingAnchor.constraint(equalTo: cloudCard.trailingAnchor, constant: -10),
        ])
    }

    private func setupPinnedCard() {
        pinnedHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        pinnedHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        pinnedHeaderLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleTogglePinnedCollapse)))

        pinnedCountLabel.translatesAutoresizingMaskIntoConstraints = false
        pinnedCountLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        pinnedCountLabel.isHidden = true

        pinnedEmptyHintLabel.translatesAutoresizingMaskIntoConstraints = false
        pinnedEmptyHintLabel.font = AppFonts.ui(10.5, weight: .regular)
        pinnedEmptyHintLabel.alignment = .right

        configureHeaderIconButton(pinnedCollapseButton, symbol: "chevron.down", tooltip: "收起置顶区域", action: #selector(handleTogglePinnedCollapse))
        pinnedCollapseButton.isHidden = true

        pinnedDivider.translatesAutoresizingMaskIntoConstraints = false
        pinnedDivider.wantsLayer = true
        pinnedDivider.isHidden = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("PinnedOutlineCol"))
        col.resizingMask = .autoresizingMask
        pinnedOutlineView.addTableColumn(col)
        pinnedOutlineView.outlineTableColumn = col
        pinnedOutlineView.headerView = nil
        pinnedOutlineView.style = .plain
        pinnedOutlineView.backgroundColor = .clear
        pinnedOutlineView.indentationPerLevel = 10
        pinnedOutlineView.intercellSpacing = NSSize(width: 0, height: 2)
        pinnedOutlineView.selectionHighlightStyle = .none
        pinnedOutlineView.dataSource = pinnedAdapter
        pinnedOutlineView.delegate = pinnedAdapter
        pinnedOutlineView.target = pinnedAdapter
        pinnedOutlineView.action = #selector(PinnedOutlineAdapter.handleRowClick(_:))
        pinnedOutlineView.doubleAction = #selector(PinnedOutlineAdapter.handleRowDoubleClick(_:))

        pinnedContextMenu.delegate = self
        pinnedOutlineView.menu = pinnedContextMenu

        configureScrollView(pinnedScrollView, documentView: pinnedOutlineView)
        pinnedScrollView.isHidden = true

        for sub in [pinnedHeaderLabel, pinnedCountLabel, pinnedEmptyHintLabel,
                    pinnedCollapseButton, pinnedDivider, pinnedScrollView] {
            pinnedCard.addSubview(sub)
        }

        let scrollBottomC = pinnedScrollView.bottomAnchor.constraint(equalTo: pinnedCard.bottomAnchor, constant: -4)
        scrollBottomC.priority = NSLayoutConstraint.Priority(998)
        pinnedScrollBottomConstraint = scrollBottomC

        NSLayoutConstraint.activate([
            pinnedHeaderLabel.topAnchor.constraint(equalTo: pinnedCard.topAnchor, constant: 7),
            pinnedHeaderLabel.leadingAnchor.constraint(equalTo: pinnedCard.leadingAnchor, constant: 11),

            pinnedCountLabel.leadingAnchor.constraint(equalTo: pinnedHeaderLabel.trailingAnchor, constant: 4),
            pinnedCountLabel.centerYAnchor.constraint(equalTo: pinnedHeaderLabel.centerYAnchor),

            pinnedEmptyHintLabel.trailingAnchor.constraint(equalTo: pinnedCard.trailingAnchor, constant: -10),
            pinnedEmptyHintLabel.centerYAnchor.constraint(equalTo: pinnedHeaderLabel.centerYAnchor),

            pinnedCollapseButton.trailingAnchor.constraint(equalTo: pinnedCard.trailingAnchor, constant: -8),
            pinnedCollapseButton.centerYAnchor.constraint(equalTo: pinnedHeaderLabel.centerYAnchor),

            pinnedDivider.topAnchor.constraint(equalTo: pinnedHeaderLabel.bottomAnchor, constant: 7),
            pinnedDivider.leadingAnchor.constraint(equalTo: pinnedCard.leadingAnchor),
            pinnedDivider.trailingAnchor.constraint(equalTo: pinnedCard.trailingAnchor),
            pinnedDivider.heightAnchor.constraint(equalToConstant: 1),

            pinnedScrollView.topAnchor.constraint(equalTo: pinnedDivider.bottomAnchor, constant: 3),
            pinnedScrollView.leadingAnchor.constraint(equalTo: pinnedCard.leadingAnchor, constant: 3),
            pinnedScrollView.trailingAnchor.constraint(equalTo: pinnedCard.trailingAnchor, constant: -3),
        ])
    }

    private func setupActionsCard() {
        accountRowView.translatesAutoresizingMaskIntoConstraints = false
        accountAvatarView.translatesAutoresizingMaskIntoConstraints = false
        accountAvatarView.target = self
        accountAvatarView.action = #selector(handleAvatarTap)

        accountNameLabel.translatesAutoresizingMaskIntoConstraints = false
        accountNameLabel.font = AppFonts.ui(13, weight: .semibold)
        accountNameLabel.lineBreakMode = .byTruncatingTail
        accountNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        accountNameEditBox.translatesAutoresizingMaskIntoConstraints = false
        accountNameEditBox.wantsLayer = true
        accountNameEditBox.layer?.cornerRadius = 5
        accountNameEditBox.layer?.cornerCurve = .continuous
        accountNameEditBox.layer?.borderWidth = 1
        accountNameEditBox.isHidden = true

        accountNameEditField.translatesAutoresizingMaskIntoConstraints = false
        accountNameEditField.isEditable = true
        accountNameEditField.isSelectable = true
        accountNameEditField.isEnabled = true
        accountNameEditField.isBordered = false
        accountNameEditField.drawsBackground = false
        accountNameEditField.focusRingType = .none
        accountNameEditField.font = AppFonts.ui(12.5, weight: .medium)
        accountNameEditField.placeholderString = "输入名称（留空还原）"
        accountNameEditField.lineBreakMode = .byTruncatingTail
        accountNameEditField.usesSingleLineMode = true
        accountNameEditField.cell?.isScrollable = true
        (accountNameEditField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        accountNameEditField.target = self
        accountNameEditField.action = #selector(handleAccountNameFieldSubmit)
        accountNameEditField.delegate = self
        accountNameEditBox.addSubview(accountNameEditField)

        let confirmCfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        accountNameConfirmButton.translatesAutoresizingMaskIntoConstraints = false
        accountNameConfirmButton.layer?.cornerRadius = 5
        accountNameConfirmButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "确认保存")?
            .withSymbolConfiguration(confirmCfg)
        accountNameConfirmButton.isHighlightedAccent = true
        accountNameConfirmButton.toolTip = "确认保存 (回车)"
        accountNameConfirmButton.target = self
        accountNameConfirmButton.action = #selector(handleConfirmAccountNameEdit)
        accountNameConfirmButton.isHidden = true

        let cancelCfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        accountNameCancelButton.translatesAutoresizingMaskIntoConstraints = false
        accountNameCancelButton.layer?.cornerRadius = 5
        accountNameCancelButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "取消编辑")?
            .withSymbolConfiguration(cancelCfg)
        accountNameCancelButton.toolTip = "取消编辑 (Esc)"
        accountNameCancelButton.target = self
        accountNameCancelButton.action = #selector(handleCancelAccountNameEdit)
        accountNameCancelButton.isHidden = true

        accountPrivacyButton.translatesAutoresizingMaskIntoConstraints = false
        accountPrivacyButton.onTap = { [weak self] in self?.delegate?.sidebarDidToggleGlobalPrivacy() }

        accountRowView.addSubview(accountAvatarView)
        accountRowView.addSubview(accountNameLabel)
        accountRowView.addSubview(accountNameEditBox)
        accountRowView.addSubview(accountNameConfirmButton)
        accountRowView.addSubview(accountNameCancelButton)
        accountRowView.addSubview(accountPrivacyButton)

        for div in [accountDivider, actionsDivider] {
            div.translatesAutoresizingMaskIntoConstraints = false
            div.wantsLayer = true
        }

        tokenNavButton.translatesAutoresizingMaskIntoConstraints = false
        tokenNavButton.toolTip = "统计 (⌘K)"
        tokenNavButton.onTap = { [weak self] in self?.delegate?.sidebarDidRequestToggleInspector(.tokens) }
        settingsNavButton.translatesAutoresizingMaskIntoConstraints = false
        settingsNavButton.toolTip = "设置 (⌘,)"
        settingsNavButton.onTap = { [weak self] in self?.delegate?.sidebarDidRequestOpenSettings() }

        actionsCard.addSubview(accountRowView)
        actionsCard.addSubview(accountDivider)
        actionsCard.addSubview(tokenNavButton)
        actionsCard.addSubview(actionsDivider)
        actionsCard.addSubview(settingsNavButton)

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

            accountNameEditBox.leadingAnchor.constraint(equalTo: accountAvatarView.trailingAnchor, constant: 7),
            accountNameEditBox.trailingAnchor.constraint(equalTo: accountNameConfirmButton.leadingAnchor, constant: -4),
            accountNameEditBox.centerYAnchor.constraint(equalTo: accountRowView.centerYAnchor),
            accountNameEditBox.heightAnchor.constraint(equalToConstant: 24),

            accountNameEditField.leadingAnchor.constraint(equalTo: accountNameEditBox.leadingAnchor, constant: 6),
            accountNameEditField.trailingAnchor.constraint(equalTo: accountNameEditBox.trailingAnchor, constant: -6),
            accountNameEditField.centerYAnchor.constraint(equalTo: accountNameEditBox.centerYAnchor),

            accountNameConfirmButton.trailingAnchor.constraint(equalTo: accountNameCancelButton.leadingAnchor, constant: -2),
            accountNameConfirmButton.centerYAnchor.constraint(equalTo: accountRowView.centerYAnchor),
            accountNameConfirmButton.widthAnchor.constraint(equalToConstant: 22),
            accountNameConfirmButton.heightAnchor.constraint(equalToConstant: 22),

            accountNameCancelButton.trailingAnchor.constraint(equalTo: accountRowView.trailingAnchor, constant: -8),
            accountNameCancelButton.centerYAnchor.constraint(equalTo: accountRowView.centerYAnchor),
            accountNameCancelButton.widthAnchor.constraint(equalToConstant: 22),
            accountNameCancelButton.heightAnchor.constraint(equalToConstant: 22),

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

            settingsNavButton.topAnchor.constraint(equalTo: actionsDivider.bottomAnchor),
            settingsNavButton.leadingAnchor.constraint(equalTo: actionsCard.leadingAnchor),
            settingsNavButton.trailingAnchor.constraint(equalTo: actionsCard.trailingAnchor),
            settingsNavButton.heightAnchor.constraint(equalToConstant: 38),
            settingsNavButton.bottomAnchor.constraint(equalTo: actionsCard.bottomAnchor),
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
        outlineEmptyLabel.font = AppFonts.ui(11, weight: .regular)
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
        searchTextField.font = AppFonts.ui(11, weight: .regular)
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
        filterStatusLabel.font = AppFonts.ui(11, weight: .regular)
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
                .font: AppFonts.ui(11, weight: .regular),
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
            outlineEmptyLabel.stringValue = workspaceGroups.isEmpty
                ? "暂无工作区，点击右上角文件夹图标添加"
                : "所有工作区均已置顶"
        }
    }

    private func setupArchiveCard() {
        archiveHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        archiveHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        archiveHeaderLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleToggleArchiveCollapse)))

        archiveCountLabel.translatesAutoresizingMaskIntoConstraints = false
        archiveCountLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)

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
        archiveEmptyLabel.font = AppFonts.ui(11, weight: .regular)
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
