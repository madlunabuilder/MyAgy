import AppKit
import QuartzCore

protocol SidebarViewControllerDelegate: AnyObject {
    func sidebarDidSelectSession(_ id: String)
    func sidebarDidRequestNewSession(workspacePath: String?)
    func sidebarDidRequestAddWorkspace()
    func sidebarDidRequestRemoveWorkspace(_ path: String)
    func sidebarDidRequestRenameWorkspace(_ path: String)
    func sidebarDidRequestDeleteWorkspace(_ path: String)
    func sidebarDidRequestOpenWorkspaceInFinder(_ path: String)
    func sidebarDidRequestRenameSession(_ id: String)
    func sidebarDidRequestTogglePin(_ id: String)
    func sidebarDidRequestHibernateSession(_ id: String)
    func sidebarDidRequestDeleteSession(_ id: String)
    func sidebarDidRequestArchiveSession(_ id: String, folderId: String?)
    func sidebarDidRequestUnarchiveSession(_ id: String)
    func sidebarDidRequestCreateArchiveFolder(assigningSessionId: String?)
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

final class SidebarViewController: NSViewController,
    NSOutlineViewDataSource, NSOutlineViewDelegate,
    NSTableViewDataSource, NSTableViewDelegate,
    NSMenuDelegate, NSTextFieldDelegate
{
    weak var delegate: SidebarViewControllerDelegate?

    private static let archiveDragType = NSPasteboard.PasteboardType("com.myagy.archived-session")
    private static let headerIconConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)

    // Four framed sections
    private let actionsCard = FramedCardView()
    private let workspacesCard = FramedCardView()
    private let defaultWorkspaceCard = FramedCardView()
    private let archiveCard = FramedCardView()

    // Section 1: Account + Token & Theme buttons (open right inspector panel)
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

    // Section 2: Workspaces + Sessions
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
    private var searchBarHeightConstraint: NSLayoutConstraint!
    private var filterStatusBarHeightConstraint: NSLayoutConstraint!
    private let outlineScrollView = NSScrollView()
    private let outlineView = NSOutlineView()
    private let outlineEmptyLabel = NSTextField(labelWithString: "暂无工作区，点击右上角文件夹图标添加")

    // Section 3: Default Workspace (Unbound Sessions)
    private let defaultHeaderLabel = NSTextField(labelWithString: "默认工作区")
    private let defaultHintLabel = NSTextField(labelWithString: "未绑定")
    private let newDefaultSessionButton = SidebarHeaderIconButton(frame: .zero)
    private let defaultCollapseButton = SidebarHeaderIconButton(frame: .zero)
    private let defaultDivider = NSView()
    private let defaultScrollView = NSScrollView()
    private let defaultTableView = NSTableView()
    private let defaultEmptyLabel = NSTextField(labelWithString: "暂无未绑定目录的会话")

    // Section 4: Archive (Collapsible + Virtual Folders)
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

    // Collapse constraints
    private var isDefaultCollapsed: Bool = false
    private var defaultCollapsedConstraint: NSLayoutConstraint!
    private var defaultExpandedConstraints: [NSLayoutConstraint] = []
    private var isArchiveCollapsed: Bool = true
    private var archiveCollapsedConstraint: NSLayoutConstraint!
    private var archiveExpandedConstraints: [NSLayoutConstraint] = []

    // Data & Caches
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

    private var outlineRootNodes: [NSObject] = []
    private var workspaceNodes: [WorkspaceOutlineItem] = []
    private var workspaceNodeCache: [String: WorkspaceOutlineItem] = [:]
    private var sessionNodeCache: [String: SessionOutlineItem] = [:]
    private var flatSessionNodes: [SessionOutlineItem] = []
    private var flatNodeCache: [String: SessionOutlineItem] = [:]
    private var collapsedWorkspacePaths: Set<String> = []

    private var activeFilter: SidebarSessionFilter = .all
    private var isSearchExpanded: Bool = false
    private var searchQuery: String = ""

    private var trimmedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isFlatMode: Bool {
        activeFilter != .all || !trimmedSearchQuery.isEmpty
    }

    var filterAndSearchSignature: String {
        "\(activeFilter.rawValue)|\(trimmedSearchQuery)"
    }

    private var archiveRootNodes: [NSObject] = []
    private var archiveFolderNodeCache: [String: ArchiveFolderOutlineItem] = [:]
    private var archiveSessionNodeCache: [String: SessionOutlineItem] = [:]
    private var collapsedArchiveFolderIds: Set<String> = []
    private var isProgrammaticSelection = false
    private var isRestoringExpansion = false

    private var lastWorkspaceStructureKey: [String] = []
    private var lastDefaultStructureKey: [String] = []
    private var lastArchiveStructureKey: [String] = []
    private var lastSyncedSelectedId: String?
    private var defaultTableNeedsReload = false
    private var archiveOutlineNeedsReload = false
    private var lastBadgeSignature: String = ""
    private var lastAccountSignature: String = ""

    private enum ContextTarget {
        case workspace(WorkspaceGroup)
        case session(SessionItem)
        case archiveFolder(ArchiveFolderGroup)
        case archiveBackground
    }
    private var contextTarget: ContextTarget?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 270, height: 700))
        root.wantsLayer = true
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupLayout()
        applyTheme(currentTheme)
    }

    // MARK: - Public Updates

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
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

        defaultTableView.rowHeight = (30 * AppFonts.scale).rounded()
        reloadOutlinePreservingExpansion()
        if isArchiveCollapsed {
            archiveOutlineNeedsReload = true
        } else {
            reloadArchiveOutlinePreservingExpansion()
            archiveOutlineNeedsReload = false
        }
        if isDefaultCollapsed {
            defaultTableNeedsReload = true
        } else {
            defaultTableView.reloadData()
            defaultTableNeedsReload = false
        }
        updateRowViewsTheme(outlineView, theme: theme)
        updateRowViewsTheme(archiveOutlineView, theme: theme)
        updateRowViewsTheme(defaultTableView, theme: theme)
        lastBadgeSignature = ""
        syncSelection(scrollToVisible: false)
    }

    private func applyFonts() {
        accountAvatarView.applyTheme(currentTheme)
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

    func updateAccount(name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isPrivate = privacyState.isAccountPrivate()
        let sig = "\(trimmed)|\(isPrivate)"
        guard sig != lastAccountSignature else { return }
        rawAccountName = trimmed
        refreshAccountRow()
    }

    private func refreshAccountRow() {
        let isPrivate = privacyState.isAccountPrivate()
        let sig = "\(rawAccountName)|\(isPrivate)"
        lastAccountSignature = sig

        let initial = rawAccountName.first.map { String($0).uppercased() } ?? "?"
        accountAvatarView.configure(initialLetter: initial, isPrivacyMode: isPrivate, theme: currentTheme)
        accountPrivacyButton.configure(isPrivacyMode: isPrivate, theme: currentTheme)

        if isPrivate {
            accountNameLabel.stringValue = SessionStore.privacyMask
            accountNameLabel.toolTip = SessionStore.privacyMask
            accountRowView.toolTip = SessionStore.privacyMask
        } else if rawAccountName.isEmpty {
            accountNameLabel.stringValue = "未检测到账户"
            accountNameLabel.toolTip = "未检测到账户"
            accountRowView.toolTip = "未检测到账户"
        } else {
            accountNameLabel.stringValue = rawAccountName
            accountNameLabel.toolTip = rawAccountName
            accountRowView.toolTip = rawAccountName
        }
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

        if privacyChanged {
            refreshAccountRow()
        }

        let nextDefaultKey = defaultSessions.map(\.id)
        let nextArchiveKey = archiveStructureKey(archiveFolders, unfiled: unfiledArchivedSessions)

        applyWorkspaceListUpdate(preserveSelection: false)

        if isDefaultCollapsed {
            if nextDefaultKey != lastDefaultStructureKey || privacyChanged {
                lastDefaultStructureKey = nextDefaultKey
                defaultTableNeedsReload = true
            }
        } else if nextDefaultKey != lastDefaultStructureKey || defaultTableNeedsReload {
            lastDefaultStructureKey = nextDefaultKey
            defaultTableNeedsReload = false
            defaultTableView.reloadData()
        } else {
            refreshVisibleDefaultCells(now: Date())
        }
        updateDefaultEmptyState()

        rebuildArchiveOutlineNodes()
        if isArchiveCollapsed {
            if nextArchiveKey != lastArchiveStructureKey || privacyChanged {
                lastArchiveStructureKey = nextArchiveKey
                archiveOutlineNeedsReload = true
            }
        } else if nextArchiveKey != lastArchiveStructureKey || archiveOutlineNeedsReload {
            lastArchiveStructureKey = nextArchiveKey
            archiveOutlineNeedsReload = false
            reloadArchiveOutlinePreservingExpansion()
        } else {
            refreshVisibleArchiveCells(now: Date())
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
            refreshVisibleWorkspaceCells(now: now)
        }
        if !isDefaultCollapsed {
            refreshVisibleDefaultCells(now: now)
        }
        if !isArchiveCollapsed {
            refreshVisibleArchiveCells(now: now)
        }
    }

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
            rebuildFlatOutlineNodes(entries: entries)
            nextWorkspaceKey = flatStructureKey(entries)
        } else {
            rebuildGroupedOutlineNodes()
            nextWorkspaceKey = workspaceStructureKey(workspaceGroups)
        }

        if nextWorkspaceKey != lastWorkspaceStructureKey {
            lastWorkspaceStructureKey = nextWorkspaceKey
            reloadOutlinePreservingExpansion()
        } else {
            refreshVisibleWorkspaceCells(now: Date())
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
            keys.append("G:\(g.path)")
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
            keys.append("F:\(fg.folder.id)")
            for s in fg.sessions {
                keys.append("S:\(s.id)")
            }
        }
        for s in unfiled {
            keys.append("U:\(s.id)")
        }
        return keys
    }

    private func refreshVisibleWorkspaceCells(now: Date) {
        outlineView.enumerateAvailableRowViews { [weak self] rowView, row in
            guard let self, let item = self.outlineView.item(atRow: row),
                  let cellView = rowView.view(atColumn: 0) else { return }
            if let groupNode = item as? WorkspaceOutlineItem,
               let groupCell = cellView as? WorkspaceGroupCellView {
                let isPrivate = self.privacyState.isWorkspacePrivate(groupNode.group.path)
                groupCell.configure(group: groupNode.group, theme: self.currentTheme, isPrivate: isPrivate) { [weak self] path in
                    self?.delegate?.sidebarDidRequestNewSession(workspacePath: path)
                }
            } else if let sessionNode = item as? SessionOutlineItem,
                      let sessionCell = cellView as? SessionItemCellView {
                let activity = self.activityProvider(sessionNode.session.id)
                let isPrivate = self.privacyState.isSessionPrivate(sessionNode.session)
                let sourceTag: String? = self.isFlatMode
                    ? (isPrivate || sessionNode.isSourcePrivate ? SessionStore.privacyMask : sessionNode.sourceTag)
                    : nil
                sessionCell.configure(
                    session: sessionNode.session,
                    activity: activity,
                    theme: self.currentTheme,
                    isPrivate: isPrivate,
                    sourceTag: sourceTag,
                    now: now
                )
            }
        }
    }

    private func refreshVisibleDefaultCells(now: Date) {
        defaultTableView.enumerateAvailableRowViews { [weak self] rowView, row in
            guard let self, row >= 0, row < self.defaultSessions.count,
                  let sessionCell = rowView.view(atColumn: 0) as? SessionItemCellView else { return }
            let session = self.defaultSessions[row]
            let activity = self.activityProvider(session.id)
            let isPrivate = self.privacyState.isSessionPrivate(session)
            sessionCell.configure(session: session, activity: activity, theme: self.currentTheme, isPrivate: isPrivate, now: now)
        }
    }

    private func refreshVisibleArchiveCells(now: Date) {
        archiveOutlineView.enumerateAvailableRowViews { [weak self] rowView, row in
            guard let self, let item = self.archiveOutlineView.item(atRow: row),
                  let cellView = rowView.view(atColumn: 0) else { return }
            if let folderNode = item as? ArchiveFolderOutlineItem,
               let folderCell = cellView as? ArchiveFolderCellView {
                let isPrivate = self.privacyState.isArchiveFolderPrivate(folderNode.group.folder.id)
                folderCell.configure(group: folderNode.group, theme: self.currentTheme, isPrivate: isPrivate)
            } else if let sessionNode = item as? SessionOutlineItem,
                      let sessionCell = cellView as? SessionItemCellView {
                let session = sessionNode.session
                let activity = self.activityProvider(session.id)
                let isPrivate = self.privacyState.isSessionPrivate(session)
                sessionCell.configure(
                    session: session,
                    activity: activity,
                    theme: self.currentTheme,
                    isPrivate: isPrivate,
                    origin: session.displayPath,
                    now: now
                )
            }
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
            if let node = workspaceNodeCache[path] {
                isRestoringExpansion = true
                outlineView.expandItem(node)
                isRestoringExpansion = false
            }
            updateWorkspacesCollapseButton()
            delegate?.sidebarDidChangeCollapsedWorkspaces(collapsedWorkspacePaths)
        }
    }

    func revealArchiveFolder(_ folderId: String?) {
        guard let folderId else { return }
        if collapsedArchiveFolderIds.remove(folderId) != nil {
            if let node = archiveFolderNodeCache[folderId] {
                isRestoringExpansion = true
                archiveOutlineView.expandItem(node)
                isRestoringExpansion = false
            }
            delegate?.sidebarDidChangeCollapsedArchiveFolders(collapsedArchiveFolderIds)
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
        if isDefaultCollapsed {
            setDefaultCollapsed(false, notify: true)
        }
    }

    func revealArchive() {
        if isArchiveCollapsed {
            setArchiveCollapsed(false, notify: true)
        }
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

    private func setupLayout() {
        setupActionsCard()
        setupWorkspacesCard()
        setupDefaultWorkspaceCard()
        setupArchiveCard()

        view.addSubview(actionsCard)
        view.addSubview(workspacesCard)
        view.addSubview(defaultWorkspaceCard)
        view.addSubview(archiveCard)

        defaultCollapsedConstraint = defaultWorkspaceCard.heightAnchor.constraint(equalToConstant: 31)
        let defaultMinH = defaultWorkspaceCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
        defaultMinH.priority = NSLayoutConstraint.Priority(999)
        let defaultHeightRatio = defaultWorkspaceCard.heightAnchor.constraint(
            equalTo: workspacesCard.heightAnchor,
            multiplier: 1.0 / 1.38
        )
        defaultHeightRatio.priority = .defaultHigh
        let defaultScrollBottom = defaultScrollView.bottomAnchor.constraint(equalTo: defaultWorkspaceCard.bottomAnchor, constant: -4)
        defaultExpandedConstraints = [defaultMinH, defaultHeightRatio, defaultScrollBottom]

        archiveCollapsedConstraint = archiveCard.heightAnchor.constraint(equalToConstant: 31)
        let archiveMinH = archiveCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
        archiveMinH.priority = NSLayoutConstraint.Priority(999)
        let archiveHeightRatio = archiveCard.heightAnchor.constraint(
            equalTo: workspacesCard.heightAnchor,
            multiplier: 1.0 / 1.38
        )
        archiveHeightRatio.priority = .defaultHigh
        let archiveScrollBottom = archiveScrollView.bottomAnchor.constraint(equalTo: archiveCard.bottomAnchor, constant: -4)
        archiveExpandedConstraints = [archiveMinH, archiveHeightRatio, archiveScrollBottom]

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

        setDefaultCollapsed(isDefaultCollapsed, notify: false)
        setArchiveCollapsed(isArchiveCollapsed, notify: false)
    }

    private func setupActionsCard() {
        accountRowView.translatesAutoresizingMaskIntoConstraints = false

        accountAvatarView.translatesAutoresizingMaskIntoConstraints = false
        accountAvatarView.onTap = { [weak self] in
            self?.delegate?.sidebarDidToggleGlobalPrivacy()
        }

        accountNameLabel.translatesAutoresizingMaskIntoConstraints = false
        accountNameLabel.font = AppFonts.ui(13, weight: .semibold)
        accountNameLabel.lineBreakMode = .byTruncatingTail
        accountNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        accountPrivacyButton.translatesAutoresizingMaskIntoConstraints = false
        accountPrivacyButton.onTap = { [weak self] in
            self?.delegate?.sidebarDidToggleGlobalPrivacy()
        }

        accountRowView.addSubview(accountAvatarView)
        accountRowView.addSubview(accountNameLabel)
        accountRowView.addSubview(accountPrivacyButton)

        accountDivider.translatesAutoresizingMaskIntoConstraints = false
        accountDivider.wantsLayer = true

        tokenNavButton.translatesAutoresizingMaskIntoConstraints = false
        tokenNavButton.onTap = { [weak self] in
            self?.delegate?.sidebarDidRequestToggleInspector(.tokens)
        }

        actionsDivider.translatesAutoresizingMaskIntoConstraints = false
        actionsDivider.wantsLayer = true

        themeNavButton.translatesAutoresizingMaskIntoConstraints = false
        themeNavButton.onTap = { [weak self] in
            self?.delegate?.sidebarDidRequestToggleInspector(.appearance)
        }

        toolboxDivider.translatesAutoresizingMaskIntoConstraints = false
        toolboxDivider.wantsLayer = true

        toolboxNavButton.translatesAutoresizingMaskIntoConstraints = false
        toolboxNavButton.onTap = { [weak self] in
            self?.delegate?.sidebarDidRequestToggleInspector(.toolbox)
        }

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

        configureHeaderIconButton(
            searchWorkspacesButton,
            symbol: "magnifyingglass",
            tooltip: "搜索会话（含归档，不含隐私）",
            action: #selector(handleToggleSearchBar)
        )
        configureHeaderIconButton(
            refreshWorkspacesButton,
            symbol: "arrow.clockwise",
            tooltip: "重新扫描工作区与会话 (⌘R)",
            action: #selector(handleRefreshSessions)
        )
        configureHeaderIconButton(
            addWorkspaceButton,
            symbol: "folder.badge.plus",
            tooltip: "添加工作区目录 (⇧⌘O)",
            action: #selector(handleAddWorkspace)
        )
        configureHeaderIconButton(
            filterWorkspacesButton,
            symbol: "line.3.horizontal.decrease.circle",
            tooltip: "筛选会话",
            action: #selector(handleShowFilterMenu)
        )
        configureHeaderIconButton(
            workspacesCollapseButton,
            symbol: "chevron.down",
            tooltip: "折叠全部工作区",
            action: #selector(handleToggleAllWorkspaceGroups)
        )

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
        outlineView.dataSource = self
        outlineView.delegate = self

        outlineContextMenu.delegate = self
        outlineView.menu = outlineContextMenu

        outlineScrollView.translatesAutoresizingMaskIntoConstraints = false
        outlineScrollView.drawsBackground = false
        outlineScrollView.hasVerticalScroller = true
        outlineScrollView.autohidesScrollers = true
        outlineScrollView.documentView = outlineView

        outlineEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        outlineEmptyLabel.font = AppFonts.ui(11.5, weight: .regular)
        outlineEmptyLabel.alignment = .center
        outlineEmptyLabel.lineBreakMode = .byWordWrapping
        outlineEmptyLabel.maximumNumberOfLines = 2

        workspacesCard.addSubview(workspacesHeaderLabel)
        workspacesCard.addSubview(searchWorkspacesButton)
        workspacesCard.addSubview(refreshWorkspacesButton)
        workspacesCard.addSubview(addWorkspaceButton)
        workspacesCard.addSubview(filterWorkspacesButton)
        workspacesCard.addSubview(workspacesCollapseButton)
        workspacesCard.addSubview(workspacesDivider)
        workspacesCard.addSubview(searchBarContainer)
        workspacesCard.addSubview(filterStatusBar)
        workspacesCard.addSubview(outlineScrollView)
        workspacesCard.addSubview(outlineEmptyLabel)

        searchBarHeightConstraint = searchBarContainer.heightAnchor.constraint(equalToConstant: 0)
        filterStatusBarHeightConstraint = filterStatusBar.heightAnchor.constraint(equalToConstant: 0)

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
            searchBarHeightConstraint,

            filterStatusBar.topAnchor.constraint(equalTo: searchBarContainer.bottomAnchor),
            filterStatusBar.leadingAnchor.constraint(equalTo: workspacesCard.leadingAnchor),
            filterStatusBar.trailingAnchor.constraint(equalTo: workspacesCard.trailingAnchor),
            filterStatusBarHeightConstraint,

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
        searchInputIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "搜索")?
            .withSymbolConfiguration(iconCfg)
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
        searchClearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "清空搜索")?
            .withSymbolConfiguration(clearCfg)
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
        filterResetButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "清除筛选")?
            .withSymbolConfiguration(resetCfg)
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
        let searchHighlighted = isSearchExpanded || !trimmedSearchQuery.isEmpty
        searchWorkspacesButton.isHighlightedAccent = searchHighlighted
        filterWorkspacesButton.isHighlightedAccent = (activeFilter != .all)
        searchClearButton.isHidden = searchQuery.isEmpty

        searchBarContainer.isHidden = !isSearchExpanded
        searchBarHeightConstraint?.constant = isSearchExpanded ? 30 : 0

        let showStatus = isFlatMode
        filterStatusBar.isHidden = !showStatus
        filterStatusBarHeightConstraint?.constant = showStatus ? 24 : 0

        if showStatus {
            let count = flatSessionNodes.count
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
        outlineEmptyLabel.isHidden = !outlineRootNodes.isEmpty
        guard outlineRootNodes.isEmpty else { return }

        if !trimmedSearchQuery.isEmpty {
            outlineEmptyLabel.stringValue = privacyState.isGlobalPrivacyEnabled
                ? "隐私模式下已隐藏私密会话"
                : "未找到匹配的会话"
        } else if activeFilter != .all {
            switch activeFilter {
            case .generating:
                outlineEmptyLabel.stringValue = "当前没有生成中的会话"
            case .active:
                outlineEmptyLabel.stringValue = "当前没有活跃中的会话"
            case .pinned:
                outlineEmptyLabel.stringValue = "暂无已置顶的会话"
            case .recent:
                outlineEmptyLabel.stringValue = "暂无会话"
            case .all:
                outlineEmptyLabel.stringValue = "暂无工作区，点击右上角文件夹图标添加"
            }
        } else {
            outlineEmptyLabel.stringValue = "暂无工作区，点击右上角文件夹图标添加"
        }
    }

    private func setupDefaultWorkspaceCard() {
        defaultHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        defaultHeaderLabel.font = AppFonts.ui(12, weight: .semibold)
        let defaultHeaderClick = NSClickGestureRecognizer(target: self, action: #selector(handleToggleDefaultCollapse))
        defaultHeaderLabel.addGestureRecognizer(defaultHeaderClick)

        defaultHintLabel.translatesAutoresizingMaskIntoConstraints = false
        defaultHintLabel.font = AppFonts.ui(10.5, weight: .regular)

        configureHeaderIconButton(
            newDefaultSessionButton,
            symbol: "plus",
            tooltip: "在默认工作区新建会话",
            action: #selector(handleNewDefaultSession)
        )
        configureHeaderIconButton(
            defaultCollapseButton,
            symbol: "chevron.down",
            tooltip: "收起默认工作区",
            action: #selector(handleToggleDefaultCollapse)
        )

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
        defaultTableView.dataSource = self
        defaultTableView.delegate = self

        defaultContextMenu.delegate = self
        defaultTableView.menu = defaultContextMenu

        defaultScrollView.translatesAutoresizingMaskIntoConstraints = false
        defaultScrollView.drawsBackground = false
        defaultScrollView.hasVerticalScroller = true
        defaultScrollView.autohidesScrollers = true
        defaultScrollView.documentView = defaultTableView

        defaultEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        defaultEmptyLabel.font = AppFonts.ui(11.5, weight: .regular)
        defaultEmptyLabel.alignment = .center

        defaultWorkspaceCard.addSubview(defaultHeaderLabel)
        defaultWorkspaceCard.addSubview(defaultHintLabel)
        defaultWorkspaceCard.addSubview(newDefaultSessionButton)
        defaultWorkspaceCard.addSubview(defaultCollapseButton)
        defaultWorkspaceCard.addSubview(defaultDivider)
        defaultWorkspaceCard.addSubview(defaultScrollView)
        defaultWorkspaceCard.addSubview(defaultEmptyLabel)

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
        let headerClick = NSClickGestureRecognizer(target: self, action: #selector(handleToggleArchiveCollapse))
        archiveHeaderLabel.addGestureRecognizer(headerClick)

        archiveCountLabel.translatesAutoresizingMaskIntoConstraints = false
        archiveCountLabel.font = AppFonts.uiMonoDigit(10.5, weight: .regular)

        configureHeaderIconButton(
            newArchiveFolderButton,
            symbol: "folder.badge.plus",
            tooltip: "新建归档文件夹",
            action: #selector(handleNewArchiveFolder)
        )
        configureHeaderIconButton(
            archiveCollapseButton,
            symbol: "chevron.right",
            tooltip: "展开归档区域",
            action: #selector(handleToggleArchiveCollapse)
        )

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
        archiveOutlineView.dataSource = self
        archiveOutlineView.delegate = self
        archiveOutlineView.registerForDraggedTypes([Self.archiveDragType])
        archiveOutlineView.setDraggingSourceOperationMask(.move, forLocal: true)

        archiveContextMenu.delegate = self
        archiveOutlineView.menu = archiveContextMenu

        archiveScrollView.translatesAutoresizingMaskIntoConstraints = false
        archiveScrollView.drawsBackground = false
        archiveScrollView.hasVerticalScroller = true
        archiveScrollView.autohidesScrollers = true
        archiveScrollView.documentView = archiveOutlineView

        archiveEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        archiveEmptyLabel.font = AppFonts.ui(11.5, weight: .regular)
        archiveEmptyLabel.alignment = .center
        archiveEmptyLabel.lineBreakMode = .byWordWrapping
        archiveEmptyLabel.maximumNumberOfLines = 2

        archiveCard.addSubview(archiveHeaderLabel)
        archiveCard.addSubview(archiveCountLabel)
        archiveCard.addSubview(newArchiveFolderButton)
        archiveCard.addSubview(archiveCollapseButton)
        archiveCard.addSubview(archiveDivider)
        archiveCard.addSubview(archiveScrollView)
        archiveCard.addSubview(archiveEmptyLabel)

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

    private func setDefaultCollapsed(_ collapsed: Bool, notify: Bool = true) {
        isDefaultCollapsed = collapsed
        if notify {
            delegate?.sidebarDidChangeDefaultCardCollapsed(collapsed)
        }

        if collapsed {
            NSLayoutConstraint.deactivate(defaultExpandedConstraints)
            defaultCollapsedConstraint.isActive = true
        } else {
            defaultCollapsedConstraint.isActive = false
            NSLayoutConstraint.activate(defaultExpandedConstraints)
        }

        defaultDivider.isHidden = collapsed
        defaultScrollView.isHidden = collapsed
        if !collapsed && defaultTableNeedsReload {
            defaultTableNeedsReload = false
            defaultTableView.reloadData()
            syncSelection(scrollToVisible: false)
        }
        updateDefaultEmptyState()

        let symbolName = collapsed ? "chevron.right" : "chevron.down"
        let tip = collapsed ? "展开默认工作区" : "收起默认工作区"
        defaultCollapseButton.image = makeHeaderSymbol(symbolName, accessibilityDescription: tip)
        defaultCollapseButton.toolTip = tip
    }

    private func updateDefaultEmptyState() {
        defaultEmptyLabel.isHidden = isDefaultCollapsed || !defaultSessions.isEmpty
    }

    private func setArchiveCollapsed(_ collapsed: Bool, notify: Bool = true) {
        isArchiveCollapsed = collapsed
        if notify {
            delegate?.sidebarDidChangeArchiveCardCollapsed(collapsed)
        }

        if collapsed {
            NSLayoutConstraint.deactivate(archiveExpandedConstraints)
            archiveCollapsedConstraint.isActive = true
        } else {
            archiveCollapsedConstraint.isActive = false
            NSLayoutConstraint.activate(archiveExpandedConstraints)
        }

        archiveDivider.isHidden = collapsed
        archiveScrollView.isHidden = collapsed
        if !collapsed && archiveOutlineNeedsReload {
            archiveOutlineNeedsReload = false
            reloadArchiveOutlinePreservingExpansion()
            syncSelection(scrollToVisible: false)
        }
        updateArchiveEmptyState()

        let symbolName = collapsed ? "chevron.right" : "chevron.down"
        let tip = collapsed ? "展开归档区域" : "收起归档区域"
        archiveCollapseButton.image = makeHeaderSymbol(symbolName, accessibilityDescription: tip)
        archiveCollapseButton.toolTip = tip
    }

    private func updateArchiveEmptyState() {
        archiveEmptyLabel.isHidden = isArchiveCollapsed || !archiveRootNodes.isEmpty
    }

    private func updateWorkspacesCollapseButton() {
        if isFlatMode {
            workspacesCollapseButton.isEnabled = false
            workspacesCollapseButton.image = makeHeaderSymbol("chevron.down", accessibilityDescription: "扁平列表下不可折叠")
            workspacesCollapseButton.toolTip = "扁平筛选或搜索状态下不可折叠"
            return
        }
        workspacesCollapseButton.isEnabled = true
        let allCollapsed = !workspaceNodes.isEmpty
            && workspaceNodes.allSatisfy { collapsedWorkspacePaths.contains($0.group.path) }
        let symbolName = allCollapsed ? "chevron.right" : "chevron.down"
        let tip = allCollapsed ? "展开全部工作区" : "折叠全部工作区"
        workspacesCollapseButton.image = makeHeaderSymbol(symbolName, accessibilityDescription: tip)
        workspacesCollapseButton.toolTip = tip
    }

    // MARK: - Helpers

    private func updateRowViewsTheme(_ tableView: NSTableView, theme: AppTheme) {
        tableView.enumerateAvailableRowViews { rowView, _ in
            (rowView as? ThemedSidebarRowView)?.applyTheme(theme)
        }
    }

    private func reloadOutlinePreservingExpansion() {
        isRestoringExpansion = true
        defer { isRestoringExpansion = false }
        outlineView.reloadData()
        if !isFlatMode {
            for node in workspaceNodes {
                if !collapsedWorkspacePaths.contains(node.group.path) {
                    outlineView.expandItem(node)
                }
            }
        }
        updateWorkspacesCollapseButton()
    }

    private func reloadArchiveOutlinePreservingExpansion() {
        isRestoringExpansion = true
        defer { isRestoringExpansion = false }
        archiveOutlineView.reloadData()
        for item in archiveRootNodes {
            if let folderNode = item as? ArchiveFolderOutlineItem,
               !collapsedArchiveFolderIds.contains(folderNode.group.folder.id) {
                archiveOutlineView.expandItem(folderNode)
            }
        }
    }

    private func rebuildGroupedOutlineNodes() {
        var nextNodes: [WorkspaceOutlineItem] = []
        var activeGroupPaths: Set<String> = []
        var activeSessionIds: Set<String> = []

        for group in workspaceGroups {
            activeGroupPaths.insert(group.path)
            let node = workspaceNodeCache[group.path] ?? WorkspaceOutlineItem(group: group)
            node.group = group
            node.childNodes = group.sessions.map { session in
                activeSessionIds.insert(session.id)
                let child = sessionNodeCache[session.id] ?? SessionOutlineItem(session: session)
                child.session = session
                child.sourceTag = nil
                child.isSourcePrivate = false
                sessionNodeCache[session.id] = child
                return child
            }
            workspaceNodeCache[group.path] = node
            nextNodes.append(node)
        }

        for key in workspaceNodeCache.keys where !activeGroupPaths.contains(key) {
            workspaceNodeCache.removeValue(forKey: key)
        }
        for key in sessionNodeCache.keys where !activeSessionIds.contains(key) {
            sessionNodeCache.removeValue(forKey: key)
        }
        flatSessionNodes = []
        flatNodeCache.removeAll(keepingCapacity: true)
        workspaceNodes = nextNodes
        outlineRootNodes = nextNodes
    }

    private func rebuildFlatOutlineNodes(entries: [SidebarFlatSessionEntry]) {
        var nextFlat: [SessionOutlineItem] = []
        nextFlat.reserveCapacity(entries.count)
        var activeIds: Set<String> = []

        for entry in entries {
            activeIds.insert(entry.session.id)
            let node = flatNodeCache[entry.session.id] ?? SessionOutlineItem(session: entry.session)
            node.session = entry.session
            node.sourceTag = entry.rawSourceLabel
            node.isSourcePrivate = entry.isSourcePrivate
            flatNodeCache[entry.session.id] = node
            nextFlat.append(node)
        }

        for key in flatNodeCache.keys where !activeIds.contains(key) {
            flatNodeCache.removeValue(forKey: key)
        }
        workspaceNodes = []
        workspaceNodeCache.removeAll(keepingCapacity: true)
        sessionNodeCache.removeAll(keepingCapacity: true)
        flatSessionNodes = nextFlat
        outlineRootNodes = nextFlat
    }

    private func rebuildArchiveOutlineNodes() {
        var nextRoots: [NSObject] = []
        var activeFolderIds: Set<String> = []
        var activeSessionIds: Set<String> = []

        for group in archiveFolderGroups {
            activeFolderIds.insert(group.folder.id)
            let node = archiveFolderNodeCache[group.folder.id] ?? ArchiveFolderOutlineItem(group: group)
            node.group = group
            node.childNodes = group.sessions.map { session in
                activeSessionIds.insert(session.id)
                let child = archiveSessionNodeCache[session.id] ?? SessionOutlineItem(session: session)
                child.session = session
                archiveSessionNodeCache[session.id] = child
                return child
            }
            archiveFolderNodeCache[group.folder.id] = node
            nextRoots.append(node)
        }

        for session in unfiledArchivedSessions {
            activeSessionIds.insert(session.id)
            let node = archiveSessionNodeCache[session.id] ?? SessionOutlineItem(session: session)
            node.session = session
            archiveSessionNodeCache[session.id] = node
            nextRoots.append(node)
        }

        for key in archiveFolderNodeCache.keys where !activeFolderIds.contains(key) {
            archiveFolderNodeCache.removeValue(forKey: key)
        }
        for key in archiveSessionNodeCache.keys where !activeSessionIds.contains(key) {
            archiveSessionNodeCache.removeValue(forKey: key)
        }
        archiveRootNodes = nextRoots
    }

    private func syncSelection(scrollToVisible: Bool = false) {
        isProgrammaticSelection = true
        defer {
            isProgrammaticSelection = false
            lastSyncedSelectedId = selectedSessionId
        }

        if let selectedSessionId,
           let node = isFlatMode ? flatNodeCache[selectedSessionId] : sessionNodeCache[selectedSessionId] {
            let row = outlineView.row(forItem: node)
            if row >= 0 {
                if outlineView.selectedRow != row {
                    outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
                if scrollToVisible {
                    outlineView.scrollRowToVisible(row)
                }
                if archiveOutlineView.selectedRow >= 0 { archiveOutlineView.deselectAll(nil) }
                if defaultTableView.selectedRow >= 0 { defaultTableView.deselectAll(nil) }
                return
            }
        }
        if outlineView.selectedRow >= 0 { outlineView.deselectAll(nil) }

        if let selectedSessionId,
           let node = archiveSessionNodeCache[selectedSessionId] {
            let row = archiveOutlineView.row(forItem: node)
            if row >= 0 {
                if archiveOutlineView.selectedRow != row {
                    archiveOutlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                }
                if scrollToVisible {
                    archiveOutlineView.scrollRowToVisible(row)
                }
                if defaultTableView.selectedRow >= 0 { defaultTableView.deselectAll(nil) }
                return
            }
        }
        if archiveOutlineView.selectedRow >= 0 { archiveOutlineView.deselectAll(nil) }

        if let selectedSessionId,
           let row = defaultSessions.firstIndex(where: { $0.id == selectedSessionId }) {
            if defaultTableView.selectedRow != row {
                defaultTableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            if scrollToVisible {
                defaultTableView.scrollRowToVisible(row)
            }
        } else if defaultTableView.selectedRow >= 0 {
            defaultTableView.deselectAll(nil)
        }
    }

    // MARK: - NSOutlineViewDataSource & Delegate (Section 2 & Section 4)

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if outlineView === archiveOutlineView {
            if item == nil {
                return archiveRootNodes.count
            }
            if let folderNode = item as? ArchiveFolderOutlineItem {
                return folderNode.childNodes.count
            }
            return 0
        }

        if item == nil {
            return outlineRootNodes.count
        }
        if let groupNode = item as? WorkspaceOutlineItem {
            return groupNode.childNodes.count
        }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if outlineView === archiveOutlineView {
            if item == nil {
                return archiveRootNodes[index]
            }
            if let folderNode = item as? ArchiveFolderOutlineItem {
                return folderNode.childNodes[index]
            }
            fatalError("Unexpected archive outline parent")
        }

        if item == nil {
            return outlineRootNodes[index]
        }
        if let groupNode = item as? WorkspaceOutlineItem {
            return groupNode.childNodes[index]
        }
        fatalError("Unexpected outline parent")
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if outlineView === archiveOutlineView {
            return item is ArchiveFolderOutlineItem
        }
        return item is WorkspaceOutlineItem
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if outlineView === archiveOutlineView {
            let base: CGFloat = (item is ArchiveFolderOutlineItem) ? 28 : 30
            return (base * AppFonts.scale).rounded()
        }
        let base: CGFloat = (item is WorkspaceOutlineItem) ? 28 : 30
        return (base * AppFonts.scale).rounded()
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        if outlineView === archiveOutlineView {
            if let folderNode = item as? ArchiveFolderOutlineItem {
                if outlineView.isItemExpanded(folderNode) {
                    collapsedArchiveFolderIds.insert(folderNode.group.folder.id)
                    isRestoringExpansion = true
                    outlineView.collapseItem(folderNode)
                    isRestoringExpansion = false
                } else {
                    collapsedArchiveFolderIds.remove(folderNode.group.folder.id)
                    isRestoringExpansion = true
                    outlineView.expandItem(folderNode)
                    isRestoringExpansion = false
                }
                delegate?.sidebarDidChangeCollapsedArchiveFolders(collapsedArchiveFolderIds)
                return false
            }
            return item is SessionOutlineItem
        }

        if let groupNode = item as? WorkspaceOutlineItem {
            if outlineView.isItemExpanded(groupNode) {
                collapsedWorkspacePaths.insert(groupNode.group.path)
                isRestoringExpansion = true
                outlineView.collapseItem(groupNode)
                isRestoringExpansion = false
            } else {
                collapsedWorkspacePaths.remove(groupNode.group.path)
                isRestoringExpansion = true
                outlineView.expandItem(groupNode)
                isRestoringExpansion = false
            }
            updateWorkspacesCollapseButton()
            delegate?.sidebarDidChangeCollapsedWorkspaces(collapsedWorkspacePaths)
            return false
        }
        return item is SessionOutlineItem
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isRestoringExpansion else { return }
        if let groupNode = notification.userInfo?["NSObject"] as? WorkspaceOutlineItem {
            if collapsedWorkspacePaths.remove(groupNode.group.path) != nil {
                updateWorkspacesCollapseButton()
                delegate?.sidebarDidChangeCollapsedWorkspaces(collapsedWorkspacePaths)
            }
        } else if let folderNode = notification.userInfo?["NSObject"] as? ArchiveFolderOutlineItem {
            if collapsedArchiveFolderIds.remove(folderNode.group.folder.id) != nil {
                delegate?.sidebarDidChangeCollapsedArchiveFolders(collapsedArchiveFolderIds)
            }
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isRestoringExpansion else { return }
        if let groupNode = notification.userInfo?["NSObject"] as? WorkspaceOutlineItem {
            if collapsedWorkspacePaths.insert(groupNode.group.path).inserted {
                updateWorkspacesCollapseButton()
                delegate?.sidebarDidChangeCollapsedWorkspaces(collapsedWorkspacePaths)
            }
        } else if let folderNode = notification.userInfo?["NSObject"] as? ArchiveFolderOutlineItem {
            if collapsedArchiveFolderIds.insert(folderNode.group.folder.id).inserted {
                delegate?.sidebarDidChangeCollapsedArchiveFolders(collapsedArchiveFolderIds)
            }
        }
    }

    private static let rowViewIdentifier = NSUserInterfaceItemIdentifier("ThemedSidebarRowView")

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = (outlineView.makeView(withIdentifier: Self.rowViewIdentifier, owner: self) as? ThemedSidebarRowView) ?? {
            let v = ThemedSidebarRowView()
            v.identifier = Self.rowViewIdentifier
            return v
        }()
        rowView.applyTheme(currentTheme)
        return rowView
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if outlineView === archiveOutlineView {
            if let folderNode = item as? ArchiveFolderOutlineItem {
                let identifier = NSUserInterfaceItemIdentifier("ArchiveFolderCell")
                let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? ArchiveFolderCellView) ?? {
                    let v = ArchiveFolderCellView()
                    v.identifier = identifier
                    return v
                }()
                cell.configure(
                    group: folderNode.group,
                    theme: currentTheme,
                    isPrivate: privacyState.isArchiveFolderPrivate(folderNode.group.folder.id)
                )
                return cell
            }

            if let sessionNode = item as? SessionOutlineItem {
                let session = sessionNode.session
                let identifier = NSUserInterfaceItemIdentifier("ArchiveSessionCell")
                let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? SessionItemCellView) ?? {
                    let v = SessionItemCellView()
                    v.identifier = identifier
                    return v
                }()
                let activity = activityProvider(session.id)
                let isPrivate = privacyState.isSessionPrivate(session)
                cell.configure(
                    session: session,
                    activity: activity,
                    theme: currentTheme,
                    isPrivate: isPrivate,
                    origin: session.displayPath
                )
                return cell
            }

            return nil
        }

        if let groupNode = item as? WorkspaceOutlineItem {
            let identifier = NSUserInterfaceItemIdentifier("WorkspaceGroupCell")
            let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? WorkspaceGroupCellView) ?? {
                let v = WorkspaceGroupCellView()
                v.identifier = identifier
                return v
            }()
            let isPrivate = privacyState.isWorkspacePrivate(groupNode.group.path)
            cell.configure(group: groupNode.group, theme: currentTheme, isPrivate: isPrivate) { [weak self] path in
                self?.delegate?.sidebarDidRequestNewSession(workspacePath: path)
            }
            return cell
        }

        if let sessionNode = item as? SessionOutlineItem {
            let session = sessionNode.session
            let identifier = NSUserInterfaceItemIdentifier("WorkspaceSessionCell")
            let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? SessionItemCellView) ?? {
                let v = SessionItemCellView()
                v.identifier = identifier
                return v
            }()
            let activity = activityProvider(session.id)
            let isPrivate = privacyState.isSessionPrivate(session)
            let sourceTag: String? = isFlatMode
                ? (isPrivate || sessionNode.isSourcePrivate ? SessionStore.privacyMask : sessionNode.sourceTag)
                : nil
            cell.configure(session: session, activity: activity, theme: currentTheme, isPrivate: isPrivate, sourceTag: sourceTag)
            return cell
        }

        return nil
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard outlineView === archiveOutlineView,
              let sessionNode = item as? SessionOutlineItem else {
            return nil
        }
        let pbItem = NSPasteboardItem()
        pbItem.setString(sessionNode.session.id, forType: Self.archiveDragType)
        return pbItem
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        validateDrop info: NSDraggingInfo,
        proposedItem item: Any?,
        proposedChildIndex index: Int
    ) -> NSDragOperation {
        guard outlineView === archiveOutlineView,
              let sid = info.draggingPasteboard.string(forType: Self.archiveDragType),
              !sid.isEmpty else {
            return []
        }

        if let folderNode = item as? ArchiveFolderOutlineItem {
            outlineView.setDropItem(folderNode, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .move
        }
        if let sessionNode = item as? SessionOutlineItem {
            let parent = outlineView.parent(forItem: sessionNode)
            outlineView.setDropItem(parent, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .move
        }
        if item == nil {
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .move
        }
        return []
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        acceptDrop info: NSDraggingInfo,
        item: Any?,
        childIndex index: Int
    ) -> Bool {
        guard outlineView === archiveOutlineView,
              let sid = info.draggingPasteboard.string(forType: Self.archiveDragType),
              !sid.isEmpty else {
            return false
        }
        let folderId = (item as? ArchiveFolderOutlineItem)?.group.folder.id
        delegate?.sidebarDidRequestArchiveSession(sid, folderId: folderId)
        return true
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isProgrammaticSelection else { return }
        guard let sourceOutline = notification.object as? NSOutlineView else { return }
        let row = sourceOutline.selectedRow
        guard row >= 0, let sessionNode = sourceOutline.item(atRow: row) as? SessionOutlineItem else { return }

        isProgrammaticSelection = true
        if sourceOutline === outlineView {
            archiveOutlineView.deselectAll(nil)
            defaultTableView.deselectAll(nil)
        } else if sourceOutline === archiveOutlineView {
            outlineView.deselectAll(nil)
            defaultTableView.deselectAll(nil)
        }
        isProgrammaticSelection = false

        delegate?.sidebarDidSelectSession(sessionNode.session.id)
    }

    // MARK: - NSTableViewDataSource & Delegate (Section 3)

    func numberOfRows(in tableView: NSTableView) -> Int {
        defaultSessions.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = (tableView.makeView(withIdentifier: Self.rowViewIdentifier, owner: self) as? ThemedSidebarRowView) ?? {
            let v = ThemedSidebarRowView()
            v.identifier = Self.rowViewIdentifier
            return v
        }()
        rowView.applyTheme(currentTheme)
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < defaultSessions.count else { return nil }
        let session = defaultSessions[row]
        let identifier = NSUserInterfaceItemIdentifier("DefaultSessionCell")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? SessionItemCellView) ?? {
            let v = SessionItemCellView()
            v.identifier = identifier
            return v
        }()
        let activity = activityProvider(session.id)
        let isPrivate = privacyState.isSessionPrivate(session)
        cell.configure(session: session, activity: activity, theme: currentTheme, isPrivate: isPrivate)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isProgrammaticSelection else { return }
        let row = defaultTableView.selectedRow
        guard row >= 0, row < defaultSessions.count else { return }

        isProgrammaticSelection = true
        outlineView.deselectAll(nil)
        archiveOutlineView.deselectAll(nil)
        isProgrammaticSelection = false

        delegate?.sidebarDidSelectSession(defaultSessions[row].id)
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        contextTarget = nil

        if menu === outlineContextMenu {
            let row = outlineView.clickedRow
            guard row >= 0, let item = outlineView.item(atRow: row) else { return }
            if let groupNode = item as? WorkspaceOutlineItem {
                contextTarget = .workspace(groupNode.group)
                buildWorkspaceMenu(menu, group: groupNode.group)
            } else if let sessionNode = item as? SessionOutlineItem {
                contextTarget = .session(sessionNode.session)
                buildSessionMenu(menu, session: sessionNode.session)
            }
        } else if menu === defaultContextMenu {
            let row = defaultTableView.clickedRow
            guard row >= 0, row < defaultSessions.count else { return }
            let session = defaultSessions[row]
            contextTarget = .session(session)
            buildSessionMenu(menu, session: session)
        } else if menu === archiveContextMenu {
            let row = archiveOutlineView.clickedRow
            if row < 0 {
                contextTarget = .archiveBackground
                menu.autoenablesItems = true
                let newItem = menu.addItem(withTitle: "新建文件夹…", action: #selector(handleCtxNewArchiveFolder), keyEquivalent: "")
                newItem.target = self
                return
            }
            guard let item = archiveOutlineView.item(atRow: row) else { return }
            if let folderNode = item as? ArchiveFolderOutlineItem {
                contextTarget = .archiveFolder(folderNode.group)
                buildArchiveFolderMenu(menu, group: folderNode.group)
            } else if let sessionNode = item as? SessionOutlineItem {
                contextTarget = .session(sessionNode.session)
                buildSessionMenu(menu, session: sessionNode.session)
            }
        }
    }

    private func buildWorkspaceMenu(_ menu: NSMenu, group: WorkspaceGroup) {
        menu.autoenablesItems = false
        let exists = WorkspaceFileService.directoryExists(at: group.path)
        let isProtected = WorkspaceFileService.isProtectedPath(group.path)

        let newSessionItem = menu.addItem(withTitle: "在此工作区新建会话", action: #selector(handleCtxNewInWorkspace), keyEquivalent: "")
        newSessionItem.target = self
        newSessionItem.isEnabled = exists

        let finderItem = menu.addItem(withTitle: "在访达中打开目录", action: #selector(handleCtxOpenFinder), keyEquivalent: "")
        finderItem.target = self
        finderItem.isEnabled = exists

        menu.addItem(NSMenuItem.separator())

        let isWorkspacePrivate = privacyState.isWorkspaceExplicitlyPrivate(group.path)
        let privacyItem = menu.addItem(
            withTitle: isWorkspacePrivate ? "取消隐私模式" : "隐私模式",
            action: #selector(handleCtxToggleWorkspacePrivacy),
            keyEquivalent: ""
        )
        privacyItem.target = self
        privacyItem.isEnabled = true

        let renameItem = menu.addItem(withTitle: "更改名称…", action: #selector(handleCtxRenameWorkspace), keyEquivalent: "")
        renameItem.target = self
        renameItem.isEnabled = exists && !isProtected

        if group.sessions.isEmpty {
            let removeItem = menu.addItem(withTitle: "从列表移除", action: #selector(handleCtxRemoveWorkspace), keyEquivalent: "")
            removeItem.target = self
            removeItem.isEnabled = true
        }

        menu.addItem(NSMenuItem.separator())

        let deleteItem = menu.addItem(withTitle: "删除本地文件夹…", action: #selector(handleCtxDeleteWorkspace), keyEquivalent: "")
        deleteItem.target = self
        deleteItem.isEnabled = !isProtected
    }

    private func buildArchiveFolderMenu(_ menu: NSMenu, group: ArchiveFolderGroup) {
        menu.autoenablesItems = true
        let isFolderPrivate = privacyState.isArchiveFolderExplicitlyPrivate(group.folder.id)
        menu.addItem(
            withTitle: isFolderPrivate ? "取消隐私模式" : "隐私模式",
            action: #selector(handleCtxToggleArchiveFolderPrivacy),
            keyEquivalent: ""
        ).target = self
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "重命名文件夹…", action: #selector(handleCtxRenameArchiveFolder), keyEquivalent: "").target = self
        menu.addItem(withTitle: "删除文件夹…", action: #selector(handleCtxDeleteArchiveFolder), keyEquivalent: "").target = self
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "新建文件夹…", action: #selector(handleCtxNewArchiveFolder), keyEquivalent: "").target = self
    }

    private func buildSessionMenu(_ menu: NSMenu, session: SessionItem) {
        menu.autoenablesItems = false
        let activity = activityProvider(session.id)

        let renameItem = menu.addItem(withTitle: "重命名…", action: #selector(handleCtxRenameSession), keyEquivalent: "")
        renameItem.target = self

        let pinItem = menu.addItem(withTitle: session.isPinned ? "取消置顶" : "置顶", action: #selector(handleCtxTogglePin), keyEquivalent: "")
        pinItem.target = self

        if let inheritedReason = privacyState.sessionInheritedPrivacyReason(session) {
            let reasonTitle: String = (inheritedReason == .workspace)
                ? "所属工作区已启用隐私模式"
                : "所属文件夹已启用隐私模式"
            let privacyItem = menu.addItem(withTitle: reasonTitle, action: nil, keyEquivalent: "")
            privacyItem.isEnabled = false
        } else {
            let isSessionPrivate = privacyState.isSessionExplicitlyPrivate(session.id)
            let privacyItem = menu.addItem(
                withTitle: isSessionPrivate ? "取消隐私模式" : "隐私模式",
                action: #selector(handleCtxToggleSessionPrivacy),
                keyEquivalent: ""
            )
            privacyItem.target = self
            privacyItem.isEnabled = true
        }

        let hibernateItem = menu.addItem(withTitle: "休眠", action: #selector(handleCtxHibernate), keyEquivalent: "")
        hibernateItem.target = self
        switch activity {
        case .generating, .ready:
            hibernateItem.isEnabled = true
        case .hibernated, .exited:
            hibernateItem.isEnabled = false
        }

        if !session.isArchived {
            if archiveFolderGroups.isEmpty {
                let archiveItem = menu.addItem(withTitle: "归档", action: #selector(handleCtxArchiveToFolder(_:)), keyEquivalent: "")
                archiveItem.target = self
                archiveItem.representedObject = ""
            } else {
                let archiveItem = menu.addItem(withTitle: "归档", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                sub.autoenablesItems = false

                let unfiledItem = sub.addItem(withTitle: "未分类", action: #selector(handleCtxArchiveToFolder(_:)), keyEquivalent: "")
                unfiledItem.target = self
                unfiledItem.representedObject = ""

                sub.addItem(NSMenuItem.separator())

                for group in archiveFolderGroups {
                    let folderTitle = privacyState.isArchiveFolderPrivate(group.folder.id)
                        ? SessionStore.privacyMask
                        : group.folder.name
                    let fItem = sub.addItem(withTitle: folderTitle, action: #selector(handleCtxArchiveToFolder(_:)), keyEquivalent: "")
                    fItem.target = self
                    fItem.representedObject = group.folder.id
                }

                sub.addItem(NSMenuItem.separator())

                let newFolderItem = sub.addItem(withTitle: "新建文件夹…", action: #selector(handleCtxNewArchiveFolderForSession), keyEquivalent: "")
                newFolderItem.target = self

                archiveItem.submenu = sub
            }
        } else {
            let currentFolderId = archiveFolderGroups.first(where: { group in
                group.sessions.contains(where: { $0.id == session.id })
            })?.folder.id

            let moveItem = menu.addItem(withTitle: "移动到", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.autoenablesItems = false

            let unfiledItem = sub.addItem(withTitle: "未分类", action: #selector(handleCtxArchiveToFolder(_:)), keyEquivalent: "")
            unfiledItem.target = self
            unfiledItem.representedObject = ""
            unfiledItem.state = (currentFolderId == nil) ? .on : .off
            unfiledItem.isEnabled = (currentFolderId != nil)

            for group in archiveFolderGroups {
                let isCurrent = (currentFolderId == group.folder.id)
                let folderTitle = privacyState.isArchiveFolderPrivate(group.folder.id)
                    ? SessionStore.privacyMask
                    : group.folder.name
                let fItem = sub.addItem(withTitle: folderTitle, action: #selector(handleCtxArchiveToFolder(_:)), keyEquivalent: "")
                fItem.target = self
                fItem.representedObject = group.folder.id
                fItem.state = isCurrent ? .on : .off
                fItem.isEnabled = !isCurrent
            }

            sub.addItem(NSMenuItem.separator())

            let newFolderItem = sub.addItem(withTitle: "新建文件夹…", action: #selector(handleCtxNewArchiveFolderForSession), keyEquivalent: "")
            newFolderItem.target = self

            moveItem.submenu = sub

            let unarchiveItem = menu.addItem(withTitle: "取消归档", action: #selector(handleCtxUnarchiveSession), keyEquivalent: "")
            unarchiveItem.target = self
        }

        menu.addItem(NSMenuItem.separator())

        let deleteItem = menu.addItem(withTitle: "删除…", action: #selector(handleCtxDeleteSession), keyEquivalent: "")
        deleteItem.target = self
    }

    // MARK: - Actions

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
        guard !searchQuery.isEmpty else { return }
        searchQuery = ""
        searchTextField.stringValue = ""
        applyWorkspaceListUpdate(preserveSelection: true)
        view.window?.makeFirstResponder(searchTextField)
    }

    private func collapseAndClearSearch(restoreFocus: Bool) {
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

    @objc private func handleShowFilterMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for option in SidebarSessionFilter.allCases {
            let item = menu.addItem(
                withTitle: option.menuTitle,
                action: #selector(handleSelectFilter(_:)),
                keyEquivalent: ""
            )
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
              let nextFilter = SidebarSessionFilter(rawValue: raw) else {
            return
        }
        guard activeFilter != nextFilter else { return }
        activeFilter = nextFilter
        applyWorkspaceListUpdate(preserveSelection: true)
    }

    @objc private func handleResetFilterAndSearch() {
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
        applyWorkspaceListUpdate(preserveSelection: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchTextField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            collapseAndClearSearch(restoreFocus: true)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if isFlatMode, let first = flatSessionNodes.first {
                delegate?.sidebarDidSelectSession(first.session.id)
                return true
            }
        }
        return false
    }

    @objc private func handleRefreshSessions() {
        delegate?.sidebarDidRequestRefreshSessions()
    }

    @objc private func handleAddWorkspace() {
        delegate?.sidebarDidRequestAddWorkspace()
    }

    @objc private func handleNewDefaultSession() {
        delegate?.sidebarDidRequestNewSession(workspacePath: nil)
    }

    @objc private func handleToggleAllWorkspaceGroups() {
        guard !isFlatMode else { return }
        let anyExpanded = workspaceNodes.contains { !collapsedWorkspacePaths.contains($0.group.path) }
        isRestoringExpansion = true
        if anyExpanded {
            for node in workspaceNodes {
                collapsedWorkspacePaths.insert(node.group.path)
                outlineView.collapseItem(node)
            }
        } else {
            collapsedWorkspacePaths.removeAll()
            for node in workspaceNodes {
                outlineView.expandItem(node)
            }
        }
        isRestoringExpansion = false
        updateWorkspacesCollapseButton()
        delegate?.sidebarDidChangeCollapsedWorkspaces(collapsedWorkspacePaths)
        syncSelection()
    }

    @objc private func handleToggleDefaultCollapse() {
        setDefaultCollapsed(!isDefaultCollapsed)
    }

    @objc private func handleToggleArchiveCollapse() {
        setArchiveCollapsed(!isArchiveCollapsed)
    }

    @objc private func handleNewArchiveFolder() {
        delegate?.sidebarDidRequestCreateArchiveFolder(assigningSessionId: nil)
    }

    @objc private func handleCtxNewInWorkspace() {
        if case .workspace(let group) = contextTarget {
            delegate?.sidebarDidRequestNewSession(workspacePath: group.path)
        }
    }

    @objc private func handleCtxOpenFinder() {
        if case .workspace(let group) = contextTarget {
            delegate?.sidebarDidRequestOpenWorkspaceInFinder(group.path)
        }
    }

    @objc private func handleCtxRemoveWorkspace() {
        if case .workspace(let group) = contextTarget {
            delegate?.sidebarDidRequestRemoveWorkspace(group.path)
        }
    }

    @objc private func handleCtxRenameWorkspace() {
        if case .workspace(let group) = contextTarget {
            delegate?.sidebarDidRequestRenameWorkspace(group.path)
        }
    }

    @objc private func handleCtxDeleteWorkspace() {
        if case .workspace(let group) = contextTarget {
            delegate?.sidebarDidRequestDeleteWorkspace(group.path)
        }
    }

    @objc private func handleCtxRenameSession() {
        if case .session(let session) = contextTarget {
            delegate?.sidebarDidRequestRenameSession(session.id)
        }
    }

    @objc private func handleCtxTogglePin() {
        if case .session(let session) = contextTarget {
            delegate?.sidebarDidRequestTogglePin(session.id)
        }
    }

    @objc private func handleCtxHibernate() {
        if case .session(let session) = contextTarget {
            delegate?.sidebarDidRequestHibernateSession(session.id)
        }
    }

    @objc private func handleCtxDeleteSession() {
        if case .session(let session) = contextTarget {
            delegate?.sidebarDidRequestDeleteSession(session.id)
        }
    }

    @objc private func handleCtxArchiveToFolder(_ sender: NSMenuItem) {
        if case .session(let session) = contextTarget {
            let raw = (sender.representedObject as? String) ?? ""
            let folderId: String? = raw.isEmpty ? nil : raw
            delegate?.sidebarDidRequestArchiveSession(session.id, folderId: folderId)
        }
    }

    @objc private func handleCtxUnarchiveSession() {
        if case .session(let session) = contextTarget {
            delegate?.sidebarDidRequestUnarchiveSession(session.id)
        }
    }

    @objc private func handleCtxNewArchiveFolder() {
        delegate?.sidebarDidRequestCreateArchiveFolder(assigningSessionId: nil)
    }

    @objc private func handleCtxNewArchiveFolderForSession() {
        if case .session(let session) = contextTarget {
            delegate?.sidebarDidRequestCreateArchiveFolder(assigningSessionId: session.id)
        }
    }

    @objc private func handleCtxRenameArchiveFolder() {
        if case .archiveFolder(let group) = contextTarget {
            delegate?.sidebarDidRequestRenameArchiveFolder(group.folder.id)
        }
    }

    @objc private func handleCtxDeleteArchiveFolder() {
        if case .archiveFolder(let group) = contextTarget {
            delegate?.sidebarDidRequestDeleteArchiveFolder(group.folder.id)
        }
    }

    @objc private func handleCtxToggleWorkspacePrivacy() {
        if case .workspace(let group) = contextTarget {
            delegate?.sidebarDidToggleWorkspacePrivacy(group.path)
        }
    }

    @objc private func handleCtxToggleArchiveFolderPrivacy() {
        if case .archiveFolder(let group) = contextTarget {
            delegate?.sidebarDidToggleArchiveFolderPrivacy(group.folder.id)
        }
    }

    @objc private func handleCtxToggleSessionPrivacy() {
        if case .session(let session) = contextTarget {
            delegate?.sidebarDidToggleSessionPrivacy(session.id)
        }
    }
}

// MARK: - Helper Views & Outline Items

private final class AccountAvatarView: NSView {
    private let initialLabel = NSTextField(labelWithString: "?")
    private var theme: AppTheme = ThemeID.claudeCode.theme
    private var isPrivacyMode: Bool = false
    private var isHovered: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    var onTap: (() -> Void)?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.masksToBounds = true

        initialLabel.translatesAutoresizingMaskIntoConstraints = false
        initialLabel.font = AppFonts.ui(12, weight: .bold)
        initialLabel.alignment = .center
        initialLabel.textColor = .white
        addSubview(initialLabel)

        NSLayoutConstraint.activate([
            initialLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            initialLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        toolTip = "点击开启隐私模式"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTap?()
        }
    }

    func applyTheme(_ theme: AppTheme) {
        self.theme = theme
        initialLabel.font = AppFonts.ui(12, weight: .bold)
        initialLabel.textColor = .white
        needsDisplay = true
    }

    func configure(initialLetter: String, isPrivacyMode: Bool, theme: AppTheme) {
        self.theme = theme
        self.isPrivacyMode = isPrivacyMode
        initialLabel.stringValue = initialLetter
        initialLabel.isHidden = isPrivacyMode
        toolTip = isPrivacyMode ? "隐私模式已开启，点击关闭" : "点击开启隐私模式"
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds
        guard rect.width > 0, rect.height > 0 else { return }

        let circlePath = NSBezierPath(ovalIn: rect)
        if isPrivacyMode {
            let bgColor = theme.isDark
                ? NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
                : NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.17, alpha: 1.0)
            bgColor.setFill()
            circlePath.fill()

            let borderRect = rect.insetBy(dx: 0.6, dy: 0.6)
            let borderPath = NSBezierPath(ovalIn: borderRect)
            borderPath.lineWidth = isHovered ? 1.3 : 1.0
            let borderAlpha: CGFloat = isHovered ? 0.55 : (theme.isDark ? 0.30 : 0.20)
            NSColor.white.withAlphaComponent(borderAlpha).setStroke()
            borderPath.stroke()

            drawIncognitoSilhouette(in: rect)
        } else {
            theme.accentColor.setFill()
            circlePath.fill()

            let ringRect = rect.insetBy(dx: 0.5, dy: 0.5)
            let ringPath = NSBezierPath(ovalIn: ringRect)
            ringPath.lineWidth = 1.0
            NSColor.white.withAlphaComponent(theme.isDark ? 0.16 : 0.26).setStroke()
            ringPath.stroke()

            if isHovered {
                NSColor.white.withAlphaComponent(0.16).setFill()
                circlePath.fill()
            }
        }
    }

    private func drawIncognitoSilhouette(in rect: NSRect) {
        // Pure vector Chrome-Incognito-inspired silhouette (wide-brimmed fedora + dual circular glasses)
        // Normalized to a 22x22 coordinate grid so it scales crisply on any backing scale.
        let sx: CGFloat = rect.width / 22.0
        let sy: CGFloat = rect.height / 22.0
        let ox: CGFloat = rect.minX
        let oy: CGFloat = rect.minY
        func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: ox + x * sx, y: oy + y * sy)
        }

        let ink = NSColor(calibratedRed: 0.95, green: 0.96, blue: 0.98, alpha: 1.0)
        ink.setFill()
        ink.setStroke()

        // 1. Fedora crown with subtle center crease
        let crown = NSBezierPath()
        crown.move(to: pt(6.8, 9.4))
        crown.line(to: pt(8.1, 4.7))
        crown.curve(to: pt(11.0, 5.35), controlPoint1: pt(9.0, 4.55), controlPoint2: pt(10.1, 5.35))
        crown.curve(to: pt(13.9, 4.7), controlPoint1: pt(11.9, 5.35), controlPoint2: pt(13.0, 4.55))
        crown.line(to: pt(15.2, 9.4))
        crown.close()
        crown.fill()

        // 2. Wide hat brim
        let brim = NSBezierPath()
        brim.move(to: pt(4.3, 10.45))
        brim.line(to: pt(17.7, 10.45))
        brim.lineWidth = 1.5 * sx
        brim.lineCapStyle = .round
        brim.stroke()

        // 3. Dual circular glasses + bridge
        let r: CGFloat = 2.25
        let lensLineW: CGFloat = 1.35 * sx
        let leftRect = NSRect(
            x: ox + (7.8 - r) * sx,
            y: oy + (15.0 - r) * sy,
            width: (r * 2.0) * sx,
            height: (r * 2.0) * sy
        )
        let rightRect = NSRect(
            x: ox + (14.2 - r) * sx,
            y: oy + (15.0 - r) * sy,
            width: (r * 2.0) * sx,
            height: (r * 2.0) * sy
        )
        let leftLens = NSBezierPath(ovalIn: leftRect)
        leftLens.lineWidth = lensLineW
        leftLens.stroke()

        let rightLens = NSBezierPath(ovalIn: rightRect)
        rightLens.lineWidth = lensLineW
        rightLens.stroke()

        let bridge = NSBezierPath()
        bridge.move(to: pt(10.0, 14.7))
        bridge.curve(to: pt(12.0, 14.7), controlPoint1: pt(10.6, 13.85), controlPoint2: pt(11.4, 13.85))
        bridge.lineWidth = 1.25 * sx
        bridge.lineCapStyle = .round
        bridge.stroke()
    }
}

private final class AccountPrivacyToggleButton: NSView {
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
    private let stack = NSStackView()
    private let iconView = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "隐私中")

    private var theme: AppTheme = ThemeID.claudeCode.theme
    private var isPrivacyMode: Bool = false
    private var isHovered: Bool = false
    private var trackingAreaRef: NSTrackingArea?
    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!

    var onTap: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = AppFonts.ui(10.5, weight: .medium)
        statusLabel.lineBreakMode = .byClipping
        statusLabel.isHidden = true

        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(statusLabel)
        addSubview(stack)

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        leadingConstraint = stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5)
        trailingConstraint = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 22),
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalToConstant: 12),
            leadingConstraint,
            trailingConstraint,
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTap?()
        }
    }

    func applyFont() {
        statusLabel.font = AppFonts.ui(10.5, weight: .medium)
    }

    func configure(isPrivacyMode: Bool, theme: AppTheme) {
        self.isPrivacyMode = isPrivacyMode
        self.theme = theme
        statusLabel.isHidden = !isPrivacyMode
        leadingConstraint.constant = isPrivacyMode ? 7 : 5
        trailingConstraint.constant = isPrivacyMode ? -8 : -5
        toolTip = isPrivacyMode ? "全局隐私模式已开启，点击关闭" : "开启全局隐私模式"
        refreshAppearance()
    }

    private func refreshAppearance() {
        let symbolName = isPrivacyMode ? "eye.slash.fill" : "eye"
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(Self.symbolConfig)

        if isPrivacyMode {
            let accent = theme.accentColor
            iconView.contentTintColor = accent
            statusLabel.textColor = accent
            layer?.backgroundColor = accent.withAlphaComponent(isHovered ? 0.24 : 0.15).cgColor
            layer?.borderColor = accent.withAlphaComponent(isHovered ? 0.52 : 0.36).cgColor
        } else {
            iconView.contentTintColor = isHovered
                ? theme.primaryText
                : theme.secondaryText.withAlphaComponent(0.68)
            layer?.backgroundColor = isHovered
                ? theme.primaryText.withAlphaComponent(0.08).cgColor
                : NSColor.clear.cgColor
            layer?.borderColor = isHovered
                ? theme.borderColor.cgColor
                : NSColor.clear.cgColor
        }
    }
}

private final class SidebarNavButtonView: NSView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private var isHovered = false
    private var isActive = false
    private var badgeHighlighted = false
    private var theme: AppTheme = ThemeID.claudeCode.theme
    private var trackingAreaRef: NSTrackingArea?

    var onTap: (() -> Void)?

    init(symbolName: String, fallbackSymbol: String, title: String, badge: String) {
        super.init(frame: .zero)
        wantsLayer = true

        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)
            ?? NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: title) {
            iconView.image = img
        }
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = title
        titleLabel.font = AppFonts.ui(12.5, weight: .medium)

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.stringValue = badge
        badgeLabel.font = AppFonts.uiMonoDigit(11, weight: .medium)
        badgeLabel.alignment = .right
        badgeLabel.lineBreakMode = .byTruncatingTail

        if let chev = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) {
            chevronView.image = chev
        }
        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.imageScaling = .scaleProportionallyDown

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(badgeLabel)
        addSubview(chevronView)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            badgeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 6),
            badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            chevronView.leadingAnchor.constraint(equalTo: badgeLabel.trailingAnchor, constant: 4),
            chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 9),
            chevronView.heightAnchor.constraint(equalToConstant: 11),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshColors()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTap?()
        }
    }

    func setBadge(_ text: String, highlighted: Bool) {
        badgeLabel.stringValue = text
        badgeHighlighted = highlighted
        refreshColors()
    }

    func applyTheme(_ theme: AppTheme, isActive: Bool) {
        self.theme = theme
        self.isActive = isActive
        titleLabel.font = AppFonts.ui(12.5, weight: .medium)
        badgeLabel.font = AppFonts.uiMonoDigit(11, weight: .medium)
        refreshColors()
    }

    private func refreshColors() {
        if isActive {
            layer?.backgroundColor = theme.accentColor.withAlphaComponent(0.16).cgColor
            iconView.contentTintColor = theme.accentColor
            titleLabel.textColor = theme.accentColor
            chevronView.contentTintColor = theme.accentColor
        } else if isHovered {
            layer?.backgroundColor = theme.primaryText.withAlphaComponent(0.05).cgColor
            iconView.contentTintColor = theme.primaryText
            titleLabel.textColor = theme.primaryText
            chevronView.contentTintColor = theme.secondaryText
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            iconView.contentTintColor = theme.secondaryText
            titleLabel.textColor = theme.primaryText
            chevronView.contentTintColor = theme.secondaryText
        }
        badgeLabel.textColor = (badgeHighlighted || isActive) ? theme.accentColor : theme.secondaryText
    }
}

private final class WorkspaceOutlineItem: NSObject {
    var group: WorkspaceGroup
    var childNodes: [SessionOutlineItem] = []

    init(group: WorkspaceGroup) {
        self.group = group
    }
}

private final class ArchiveFolderOutlineItem: NSObject {
    var group: ArchiveFolderGroup
    var childNodes: [SessionOutlineItem] = []

    init(group: ArchiveFolderGroup) {
        self.group = group
    }
}

private final class SessionOutlineItem: NSObject {
    var session: SessionItem
    var sourceTag: String?
    var isSourcePrivate: Bool = false

    init(session: SessionItem, sourceTag: String? = nil, isSourcePrivate: Bool = false) {
        self.session = session
        self.sourceTag = sourceTag
        self.isSourcePrivate = isSourcePrivate
    }
}

private final class FramedCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: AppTheme) {
        layer?.backgroundColor = theme.cardBackground.cgColor
        layer?.borderColor = theme.borderColor.cgColor
    }
}

private final class SidebarHeaderIconButton: NSButton {
    private var theme: AppTheme = ThemeID.claudeCode.theme
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    var isHighlightedAccent: Bool = false {
        didSet {
            if oldValue != isHighlightedAccent {
                refreshColors()
            }
        }
    }

    override var isEnabled: Bool {
        didSet {
            if oldValue != isEnabled {
                if !isEnabled { isHovered = false }
                refreshColors()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshColors()
    }

    func applyTheme(_ theme: AppTheme) {
        self.theme = theme
        refreshColors()
    }

    private func refreshColors() {
        if !isEnabled {
            contentTintColor = theme.secondaryText.withAlphaComponent(0.32)
            layer?.backgroundColor = NSColor.clear.cgColor
        } else if isHighlightedAccent {
            contentTintColor = theme.accentColor
            layer?.backgroundColor = theme.accentColor.withAlphaComponent(isHovered ? 0.22 : 0.14).cgColor
        } else if isHovered {
            contentTintColor = theme.primaryText
            layer?.backgroundColor = theme.primaryText.withAlphaComponent(0.08).cgColor
        } else {
            contentTintColor = theme.secondaryText
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

private final class WorkspaceGroupCellView: NSTableCellView {
    private let folderLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let addButton = SidebarHeaderIconButton(frame: .zero)
    private var workspacePath: String = ""
    private var onAddSession: ((String) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        folderLabel.translatesAutoresizingMaskIntoConstraints = false
        folderLabel.font = AppFonts.ui(12, weight: .semibold)
        folderLabel.lineBreakMode = .byTruncatingTail

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = AppFonts.uiMonoDigit(10.5, weight: .regular)

        addButton.translatesAutoresizingMaskIntoConstraints = false
        let plusCfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "在此工作区新建 AI 会话")?
            .withSymbolConfiguration(plusCfg)
        addButton.target = self
        addButton.action = #selector(handleAdd)
        addButton.toolTip = "在此工作区新建 AI 会话"

        addSubview(folderLabel)
        addSubview(countLabel)
        addSubview(addButton)

        NSLayoutConstraint.activate([
            folderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            folderLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            countLabel.leadingAnchor.constraint(equalTo: folderLabel.trailingAnchor, constant: 5),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            addButton.leadingAnchor.constraint(greaterThanOrEqualTo: countLabel.trailingAnchor, constant: 4),
            addButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 18),
            addButton.heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    func configure(group: WorkspaceGroup, theme: AppTheme, isPrivate: Bool, onAdd: @escaping (String) -> Void) {
        self.workspacePath = group.path
        self.onAddSession = onAdd
        folderLabel.font = AppFonts.ui(12, weight: .semibold)
        countLabel.font = AppFonts.uiMonoDigit(10.5, weight: .regular)
        folderLabel.stringValue = isPrivate ? "📁 \(SessionStore.privacyMask)" : "📁 \(group.name)"
        folderLabel.textColor = theme.primaryText
        folderLabel.toolTip = isPrivate ? SessionStore.privacyMask : group.displayPath
        countLabel.stringValue = "(\(group.sessions.count))"
        countLabel.textColor = theme.secondaryText
        addButton.applyTheme(theme)
    }

    @objc private func handleAdd() {
        onAddSession?(workspacePath)
    }
}

private final class ArchiveFolderCellView: NSTableCellView {
    private let folderLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        folderLabel.translatesAutoresizingMaskIntoConstraints = false
        folderLabel.font = AppFonts.ui(12, weight: .semibold)
        folderLabel.lineBreakMode = .byTruncatingTail
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = AppFonts.uiMonoDigit(10.5, weight: .regular)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(folderLabel)
        addSubview(countLabel)

        NSLayoutConstraint.activate([
            folderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            folderLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            countLabel.leadingAnchor.constraint(equalTo: folderLabel.trailingAnchor, constant: 5),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func configure(group: ArchiveFolderGroup, theme: AppTheme, isPrivate: Bool) {
        folderLabel.font = AppFonts.ui(12, weight: .semibold)
        countLabel.font = AppFonts.uiMonoDigit(10.5, weight: .regular)
        folderLabel.stringValue = isPrivate ? "🗂 \(SessionStore.privacyMask)" : "🗂 \(group.folder.name)"
        folderLabel.textColor = theme.primaryText
        folderLabel.toolTip = isPrivate ? SessionStore.privacyMask : group.folder.name
        countLabel.stringValue = "(\(group.sessions.count))"
        countLabel.textColor = theme.secondaryText
    }
}

private final class SessionStatusIconView: NSView {
    private static let readyImage = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "就绪")
    private static let hibernatedImage = NSImage(systemSymbolName: "moon.zzz.fill", accessibilityDescription: "已休眠")
        ?? NSImage(systemSymbolName: "moon.fill", accessibilityDescription: "已休眠")
    private static let exitedImage = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: "已退出")

    private let imageView = NSImageView()
    private let spinnerLayer = CAShapeLayer()
    private var currentActivity: SessionActivity?
    private var currentThemeId: ThemeID?
    private var lastGeometrySize: CGSize = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        spinnerLayer.fillColor = nil
        spinnerLayer.lineWidth = 2.0
        spinnerLayer.lineCap = .round
        spinnerLayer.strokeStart = 0.0
        spinnerLayer.strokeEnd = 0.72
        spinnerLayer.isHidden = true
        layer?.addSublayer(spinnerLayer)
        updateSpinnerGeometry()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            spinnerLayer.removeAnimation(forKey: "spin")
        } else if case .generating = currentActivity {
            ensureSpinAnimation()
        }
    }

    override func layout() {
        super.layout()
        updateSpinnerGeometry()
    }

    private func updateSpinnerGeometry() {
        let rect = bounds.isEmpty ? CGRect(x: 0, y: 0, width: 12, height: 12) : bounds
        guard rect.size != lastGeometrySize else { return }
        lastGeometrySize = rect.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spinnerLayer.frame = rect
        let r: CGFloat = 4.5
        let circleRect = CGRect(
            x: rect.midX - r,
            y: rect.midY - r,
            width: r * 2.0,
            height: r * 2.0
        )
        spinnerLayer.path = CGPath(ellipseIn: circleRect, transform: nil)
        CATransaction.commit()
    }

    private func ensureSpinAnimation() {
        guard spinnerLayer.animation(forKey: "spin") == nil else { return }
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.fromValue = 0.0
        anim.toValue = -Double.pi * 2.0
        anim.duration = 0.9
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.isRemovedOnCompletion = false
        spinnerLayer.add(anim, forKey: "spin")
    }

    func configure(activity: SessionActivity, theme: AppTheme) {
        if currentActivity == activity && currentThemeId == theme.id {
            if case .generating = activity, window != nil {
                ensureSpinAnimation()
            }
            return
        }
        currentActivity = activity
        currentThemeId = theme.id
        toolTip = activity.label
        switch activity {
        case .generating:
            imageView.isHidden = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            spinnerLayer.isHidden = false
            spinnerLayer.strokeColor = theme.accentColor.cgColor
            CATransaction.commit()
            updateSpinnerGeometry()
            if window != nil {
                ensureSpinAnimation()
            }
        case .ready:
            spinnerLayer.removeAnimation(forKey: "spin")
            spinnerLayer.isHidden = true
            imageView.isHidden = false
            imageView.image = Self.readyImage
            imageView.contentTintColor = theme.runningColor
        case .hibernated:
            spinnerLayer.removeAnimation(forKey: "spin")
            spinnerLayer.isHidden = true
            imageView.isHidden = false
            imageView.image = Self.hibernatedImage
            imageView.contentTintColor = theme.idleColor
        case .exited:
            spinnerLayer.removeAnimation(forKey: "spin")
            spinnerLayer.isHidden = true
            imageView.isHidden = false
            imageView.image = Self.exitedImage
            imageView.contentTintColor = theme.exitedColor
        }
    }
}

private final class ThemedSidebarRowView: NSTableRowView {
    private var theme: AppTheme = ThemeID.claudeCode.theme
    private var appliedThemeId: ThemeID?

    override var selectionHighlightStyle: NSTableView.SelectionHighlightStyle {
        get { .none }
        set { }
    }

    override var isSelected: Bool {
        didSet {
            if oldValue != isSelected {
                needsDisplay = true
            }
        }
    }

    override var isEmphasized: Bool {
        get { false }
        set { }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        .normal
    }

    func applyTheme(_ theme: AppTheme) {
        guard appliedThemeId != theme.id else { return }
        appliedThemeId = theme.id
        self.theme = theme
        if isSelected {
            needsDisplay = true
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // Handled by drawBackground(in:) so macOS never paints a system white/gray highlight.
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isSelected else { return }
        let pillRect = bounds.insetBy(dx: 3, dy: 1)
        guard pillRect.width > 2, pillRect.height > 2 else { return }

        let fillPath = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
        theme.sidebarSelectionBackground.setFill()
        fillPath.fill()

        let strokeRect = pillRect.insetBy(dx: 0.4, dy: 0.4)
        let strokePath = NSBezierPath(roundedRect: strokeRect, xRadius: 5.6, yRadius: 5.6)
        strokePath.lineWidth = 0.8
        theme.sidebarSelectionBorder.setStroke()
        strokePath.stroke()
    }
}

private final class SessionItemCellView: NSTableCellView {
    private let iconView = SessionStatusIconView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let sourceTagLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")

    private var titleToTimeConstraint: NSLayoutConstraint!
    private var titleToSourceConstraint: NSLayoutConstraint!
    private var sourceToTimeConstraint: NSLayoutConstraint!

    private var lastThemeId: ThemeID?
    private var lastFontKey: String = ""
    private var lastTitleText: String = ""
    private var lastSourceTagText: String?
    private var lastTitleTooltip: String?
    private var lastTimeText: String = ""
    private var lastModifiedEpoch: TimeInterval = -1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = AppFonts.ui(12.5, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sourceTagLabel.translatesAutoresizingMaskIntoConstraints = false
        sourceTagLabel.font = AppFonts.ui(10, weight: .regular)
        sourceTagLabel.alignment = .right
        sourceTagLabel.lineBreakMode = .byTruncatingTail
        sourceTagLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        sourceTagLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        sourceTagLabel.isHidden = true

        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = AppFonts.uiMonoDigit(10.5, weight: .regular)
        timeLabel.alignment = .right
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(sourceTagLabel)
        addSubview(timeLabel)

        titleToTimeConstraint = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -6)
        titleToSourceConstraint = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: sourceTagLabel.leadingAnchor, constant: -5)
        sourceToTimeConstraint = sourceTagLabel.trailingAnchor.constraint(equalTo: timeLabel.leadingAnchor, constant: -6)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalToConstant: 12),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleToTimeConstraint,

            sourceTagLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            sourceTagLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 64),

            timeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            timeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func configure(
        session: SessionItem,
        activity: SessionActivity,
        theme: AppTheme,
        isPrivate: Bool,
        origin: String? = nil,
        sourceTag: String? = nil,
        now: Date = Date()
    ) {
        iconView.configure(activity: activity, theme: theme)

        let fontKey = "\(AppFonts.uiFamily)|\(AppFonts.uiSize)"
        if lastFontKey != fontKey {
            lastFontKey = fontKey
            titleLabel.font = AppFonts.ui(12.5, weight: .medium)
            sourceTagLabel.font = AppFonts.ui(10, weight: .regular)
            timeLabel.font = AppFonts.uiMonoDigit(10.5, weight: .regular)
        }

        if lastThemeId != theme.id {
            lastThemeId = theme.id
            titleLabel.textColor = theme.primaryText
            sourceTagLabel.textColor = theme.secondaryText.withAlphaComponent(0.70)
            timeLabel.textColor = theme.secondaryText
        }

        let effectiveTitle = isPrivate ? SessionStore.privacyMask : session.title
        let displayTitle = session.isPinned ? ("📌 " + effectiveTitle) : effectiveTitle
        if lastTitleText != displayTitle {
            lastTitleText = displayTitle
            titleLabel.stringValue = displayTitle
        }

        if lastSourceTagText != sourceTag {
            lastSourceTagText = sourceTag
            if let tag = sourceTag, !tag.isEmpty {
                sourceTagLabel.stringValue = tag
                sourceTagLabel.isHidden = false
                titleToTimeConstraint.isActive = false
                titleToSourceConstraint.isActive = true
                sourceToTimeConstraint.isActive = true
            } else {
                sourceTagLabel.stringValue = ""
                sourceTagLabel.isHidden = true
                titleToSourceConstraint.isActive = false
                sourceToTimeConstraint.isActive = false
                titleToTimeConstraint.isActive = true
            }
        }

        let nextTooltip: String
        if isPrivate {
            nextTooltip = SessionStore.privacyMask
        } else if let origin, !origin.isEmpty {
            nextTooltip = "\(session.title)\n来自：\(origin)"
        } else if let sourceTag, !sourceTag.isEmpty {
            nextTooltip = "\(session.title)\n来源：\(sourceTag)"
        } else {
            nextTooltip = session.title
        }
        if lastTitleTooltip != nextTooltip {
            lastTitleTooltip = nextTooltip
            titleLabel.toolTip = nextTooltip
        }

        let relText = SessionItem.relativeText(for: session.lastModifiedAt, now: now)
        if lastTimeText != relText {
            lastTimeText = relText
            timeLabel.stringValue = relText
        }

        let modEpoch = session.lastModifiedAt.timeIntervalSince1970
        if lastModifiedEpoch != modEpoch {
            lastModifiedEpoch = modEpoch
            let fullTime = SessionItem.fullDateTimeText(for: session.lastModifiedAt)
            timeLabel.toolTip = fullTime.isEmpty ? nil : fullTime
        }
    }
}
