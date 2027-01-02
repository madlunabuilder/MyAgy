import AppKit

// MARK: - Workspace Outline Adapter (Grouped + Flat Search/Filter Modes)

final class WorkspaceOutlineAdapter: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private static let rowViewId = NSUserInterfaceItemIdentifier("ThemedSidebarRowView")
    private static let groupCellId = NSUserInterfaceItemIdentifier("WorkspaceGroupCell")
    private static let sessionCellId = NSUserInterfaceItemIdentifier("WorkspaceSessionCell")

    private(set) var rootNodes: [NSObject] = []
    private(set) var workspaceNodes: [WorkspaceOutlineItem] = []
    private(set) var flatSessionNodes: [SessionOutlineItem] = []
    private var workspaceNodeCache: [String: WorkspaceOutlineItem] = [:]
    private var sessionNodeCache: [String: SessionOutlineItem] = [:]
    private var flatNodeCache: [String: SessionOutlineItem] = [:]

    var isFlatMode: Bool = false
    var isProgrammaticSelection: Bool = false
    var isRestoringExpansion: Bool = false
    var currentTheme: AppTheme = ThemeID.claudeCode.theme
    var privacyState: PrivacyState = PrivacyState()
    var animationsSuspended: Bool = false
    var activityProvider: (String) -> SessionActivity = { _ in .hibernated }

    var onAddSessionInWorkspace: ((String) -> Void)?
    var onUserSelectSession: ((String) -> Void)?
    var onRowClickedSession: ((String) -> Void)?
    var onRowDoubleClickedSession: ((String) -> Void)?
    var onToggleWorkspaceHeader: ((WorkspaceOutlineItem) -> Void)?
    var onWorkspaceExpansionChanged: ((String, Bool) -> Void)?

    func nodeForWorkspace(path: String) -> WorkspaceOutlineItem? {
        workspaceNodeCache[path]
    }

    func nodeForSession(id: String) -> SessionOutlineItem? {
        isFlatMode ? flatNodeCache[id] : sessionNodeCache[id]
    }

    func rebuildGroupedNodes(from groups: [WorkspaceGroup]) {
        isFlatMode = false
        var nextNodes: [WorkspaceOutlineItem] = []
        var activeGroupPaths: Set<String> = []
        var activeSessionIds: Set<String> = []

        for group in groups {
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
        rootNodes = nextNodes
    }

    func rebuildFlatNodes(from entries: [SidebarFlatSessionEntry]) {
        isFlatMode = true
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
        rootNodes = nextFlat
    }

    func refreshVisibleCells(in outlineView: NSOutlineView, now: Date) {
        outlineView.enumerateAvailableRowViews { [weak self] rowView, row in
            guard let self, let item = outlineView.item(atRow: row),
                  let cellView = rowView.view(atColumn: 0) else { return }
            if let groupNode = item as? WorkspaceOutlineItem,
               let groupCell = cellView as? WorkspaceGroupCellView {
                let isPrivate = self.privacyState.isWorkspacePrivate(groupNode.group.path)
                groupCell.configure(group: groupNode.group, theme: self.currentTheme, isPrivate: isPrivate) { [weak self] path in
                    self?.onAddSessionInWorkspace?(path)
                }
            } else if let sessionNode = item as? SessionOutlineItem,
                      let sessionCell = cellView as? SessionItemCellView {
                self.configureSessionCell(sessionCell, node: sessionNode, now: now)
            }
        }
    }

    @objc func handleRowClick(_ sender: NSOutlineView) {
        let row = sender.clickedRow
        guard row >= 0, let item = sender.item(atRow: row) else { return }
        if let event = NSApp.currentEvent {
            let pt = sender.convert(event.locationInWindow, from: nil)
            if sender.frameOfOutlineCell(atRow: row).contains(pt) {
                return
            }
        }
        if let groupNode = item as? WorkspaceOutlineItem {
            onToggleWorkspaceHeader?(groupNode)
        } else if let sessionNode = item as? SessionOutlineItem {
            onRowClickedSession?(sessionNode.session.id)
        }
    }

    @objc func handleRowDoubleClick(_ sender: NSOutlineView) {
        let row = sender.clickedRow
        guard row >= 0, let sessionNode = sender.item(atRow: row) as? SessionOutlineItem else { return }
        if let event = NSApp.currentEvent {
            let pt = sender.convert(event.locationInWindow, from: nil)
            if sender.frameOfOutlineCell(atRow: row).contains(pt) {
                return
            }
        }
        onRowDoubleClickedSession?(sessionNode.session.id)
    }

    // MARK: - NSOutlineViewDataSource & Delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return rootNodes.count }
        if let groupNode = item as? WorkspaceOutlineItem { return groupNode.childNodes.count }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return rootNodes[index] }
        if let groupNode = item as? WorkspaceOutlineItem { return groupNode.childNodes[index] }
        fatalError("Unexpected workspace outline parent")
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is WorkspaceOutlineItem
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        let base: CGFloat = (item is WorkspaceOutlineItem) ? 28.0 : 30.0
        return (base * AppFonts.scale).rounded()
    }

    /// Pure side-effect-free predicate (prevents keyboard navigation / drag probing from mutating collapse state).
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is SessionOutlineItem
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isRestoringExpansion,
              let groupNode = notification.userInfo?["NSObject"] as? WorkspaceOutlineItem else { return }
        onWorkspaceExpansionChanged?(groupNode.group.path, true)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isRestoringExpansion,
              let groupNode = notification.userInfo?["NSObject"] as? WorkspaceOutlineItem else { return }
        onWorkspaceExpansionChanged?(groupNode.group.path, false)
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = outlineView.dequeueOrCreateCell(identifier: Self.rowViewId) { ThemedSidebarRowView() }
        rowView.applyTheme(currentTheme)
        return rowView
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let groupNode = item as? WorkspaceOutlineItem {
            let cell = outlineView.dequeueOrCreateCell(identifier: Self.groupCellId) { WorkspaceGroupCellView() }
            let isPrivate = privacyState.isWorkspacePrivate(groupNode.group.path)
            cell.configure(group: groupNode.group, theme: currentTheme, isPrivate: isPrivate) { [weak self] path in
                self?.onAddSessionInWorkspace?(path)
            }
            return cell
        }
        if let sessionNode = item as? SessionOutlineItem {
            let cell = outlineView.dequeueOrCreateCell(identifier: Self.sessionCellId) { SessionItemCellView() }
            configureSessionCell(cell, node: sessionNode, now: Date())
            return cell
        }
        return nil
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isProgrammaticSelection,
              let outlineView = notification.object as? NSOutlineView else { return }
        let row = outlineView.selectedRow
        guard row >= 0, let sessionNode = outlineView.item(atRow: row) as? SessionOutlineItem else { return }
        onUserSelectSession?(sessionNode.session.id)
    }

    private func configureSessionCell(_ cell: SessionItemCellView, node: SessionOutlineItem, now: Date) {
        let activity = activityProvider(node.session.id)
        let isPrivate = privacyState.isSessionPrivate(node.session)
        let sourceTag: String? = isFlatMode
            ? (isPrivate || node.isSourcePrivate ? SessionStore.privacyMask : node.sourceTag)
            : nil
        cell.configure(
            session: node.session,
            activity: activity,
            theme: currentTheme,
            isPrivate: isPrivate,
            sourceTag: sourceTag,
            animationsSuspended: animationsSuspended,
            now: now
        )
    }
}

// MARK: - Archive Outline Adapter (Virtual Folders + Unfiled + Drag-and-Drop)

final class ArchiveOutlineAdapter: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    static let archiveDragType = NSPasteboard.PasteboardType("com.myagy.archived-session")

    private static let rowViewId = NSUserInterfaceItemIdentifier("ThemedSidebarRowView")
    private static let folderCellId = NSUserInterfaceItemIdentifier("ArchiveFolderCell")
    private static let sessionCellId = NSUserInterfaceItemIdentifier("ArchiveSessionCell")

    private(set) var rootNodes: [NSObject] = []
    private var folderNodeCache: [String: ArchiveFolderOutlineItem] = [:]
    private var sessionNodeCache: [String: SessionOutlineItem] = [:]

    var isProgrammaticSelection: Bool = false
    var isRestoringExpansion: Bool = false
    var currentTheme: AppTheme = ThemeID.claudeCode.theme
    var privacyState: PrivacyState = PrivacyState()
    var animationsSuspended: Bool = false
    var activityProvider: (String) -> SessionActivity = { _ in .hibernated }

    var onUserSelectSession: ((String) -> Void)?
    var onRowClickedSession: ((String) -> Void)?
    var onRowDoubleClickedSession: ((String) -> Void)?
    var onToggleFolderHeader: ((ArchiveFolderOutlineItem) -> Void)?
    var onFolderExpansionChanged: ((String, Bool) -> Void)?
    var onDropSessionToFolder: ((String, String?) -> Void)?

    func nodeForFolder(id: String) -> ArchiveFolderOutlineItem? {
        folderNodeCache[id]
    }

    func nodeForSession(id: String) -> SessionOutlineItem? {
        sessionNodeCache[id]
    }

    func rebuildNodes(folders: [ArchiveFolderGroup], unfiled: [SessionItem]) {
        var nextRoots: [NSObject] = []
        var activeFolderIds: Set<String> = []
        var activeSessionIds: Set<String> = []

        for group in folders {
            activeFolderIds.insert(group.folder.id)
            let node = folderNodeCache[group.folder.id] ?? ArchiveFolderOutlineItem(group: group)
            node.group = group
            node.childNodes = group.sessions.map { session in
                activeSessionIds.insert(session.id)
                let child = sessionNodeCache[session.id] ?? SessionOutlineItem(session: session)
                child.session = session
                sessionNodeCache[session.id] = child
                return child
            }
            folderNodeCache[group.folder.id] = node
            nextRoots.append(node)
        }

        for session in unfiled {
            activeSessionIds.insert(session.id)
            let node = sessionNodeCache[session.id] ?? SessionOutlineItem(session: session)
            node.session = session
            sessionNodeCache[session.id] = node
            nextRoots.append(node)
        }

        for key in folderNodeCache.keys where !activeFolderIds.contains(key) {
            folderNodeCache.removeValue(forKey: key)
        }
        for key in sessionNodeCache.keys where !activeSessionIds.contains(key) {
            sessionNodeCache.removeValue(forKey: key)
        }
        rootNodes = nextRoots
    }

    func refreshVisibleCells(in outlineView: NSOutlineView, now: Date) {
        outlineView.enumerateAvailableRowViews { [weak self] rowView, row in
            guard let self, let item = outlineView.item(atRow: row),
                  let cellView = rowView.view(atColumn: 0) else { return }
            if let folderNode = item as? ArchiveFolderOutlineItem,
               let folderCell = cellView as? ArchiveFolderCellView {
                let isPrivate = self.privacyState.isArchiveFolderPrivate(folderNode.group.folder.id)
                folderCell.configure(group: folderNode.group, theme: self.currentTheme, isPrivate: isPrivate)
            } else if let sessionNode = item as? SessionOutlineItem,
                      let sessionCell = cellView as? SessionItemCellView {
                self.configureSessionCell(sessionCell, session: sessionNode.session, now: now)
            }
        }
    }

    @objc func handleRowClick(_ sender: NSOutlineView) {
        let row = sender.clickedRow
        guard row >= 0, let item = sender.item(atRow: row) else { return }
        if let event = NSApp.currentEvent {
            let pt = sender.convert(event.locationInWindow, from: nil)
            if sender.frameOfOutlineCell(atRow: row).contains(pt) {
                return
            }
        }
        if let folderNode = item as? ArchiveFolderOutlineItem {
            onToggleFolderHeader?(folderNode)
        } else if let sessionNode = item as? SessionOutlineItem {
            onRowClickedSession?(sessionNode.session.id)
        }
    }

    @objc func handleRowDoubleClick(_ sender: NSOutlineView) {
        let row = sender.clickedRow
        guard row >= 0, let sessionNode = sender.item(atRow: row) as? SessionOutlineItem else { return }
        if let event = NSApp.currentEvent {
            let pt = sender.convert(event.locationInWindow, from: nil)
            if sender.frameOfOutlineCell(atRow: row).contains(pt) {
                return
            }
        }
        onRowDoubleClickedSession?(sessionNode.session.id)
    }

    // MARK: - NSOutlineViewDataSource & Delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return rootNodes.count }
        if let folderNode = item as? ArchiveFolderOutlineItem { return folderNode.childNodes.count }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return rootNodes[index] }
        if let folderNode = item as? ArchiveFolderOutlineItem { return folderNode.childNodes[index] }
        fatalError("Unexpected archive outline parent")
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is ArchiveFolderOutlineItem
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        let base: CGFloat = (item is ArchiveFolderOutlineItem) ? 28.0 : 30.0
        return (base * AppFonts.scale).rounded()
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is SessionOutlineItem
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isRestoringExpansion,
              let folderNode = notification.userInfo?["NSObject"] as? ArchiveFolderOutlineItem else { return }
        onFolderExpansionChanged?(folderNode.group.folder.id, true)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isRestoringExpansion,
              let folderNode = notification.userInfo?["NSObject"] as? ArchiveFolderOutlineItem else { return }
        onFolderExpansionChanged?(folderNode.group.folder.id, false)
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = outlineView.dequeueOrCreateCell(identifier: Self.rowViewId) { ThemedSidebarRowView() }
        rowView.applyTheme(currentTheme)
        return rowView
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let folderNode = item as? ArchiveFolderOutlineItem {
            let cell = outlineView.dequeueOrCreateCell(identifier: Self.folderCellId) { ArchiveFolderCellView() }
            cell.configure(
                group: folderNode.group,
                theme: currentTheme,
                isPrivate: privacyState.isArchiveFolderPrivate(folderNode.group.folder.id)
            )
            return cell
        }
        if let sessionNode = item as? SessionOutlineItem {
            let cell = outlineView.dequeueOrCreateCell(identifier: Self.sessionCellId) { SessionItemCellView() }
            configureSessionCell(cell, session: sessionNode.session, now: Date())
            return cell
        }
        return nil
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let sessionNode = item as? SessionOutlineItem else { return nil }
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
        guard let sid = info.draggingPasteboard.string(forType: Self.archiveDragType), !sid.isEmpty else {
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
        guard let sid = info.draggingPasteboard.string(forType: Self.archiveDragType), !sid.isEmpty else {
            return false
        }
        let folderId = (item as? ArchiveFolderOutlineItem)?.group.folder.id
        onDropSessionToFolder?(sid, folderId)
        return true
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isProgrammaticSelection,
              let outlineView = notification.object as? NSOutlineView else { return }
        let row = outlineView.selectedRow
        guard row >= 0, let sessionNode = outlineView.item(atRow: row) as? SessionOutlineItem else { return }
        onUserSelectSession?(sessionNode.session.id)
    }

    private func configureSessionCell(_ cell: SessionItemCellView, session: SessionItem, now: Date) {
        let activity = activityProvider(session.id)
        let isPrivate = privacyState.isSessionPrivate(session)
        cell.configure(
            session: session,
            activity: activity,
            theme: currentTheme,
            isPrivate: isPrivate,
            origin: session.displayPath,
            animationsSuspended: animationsSuspended,
            now: now
        )
    }
}

// MARK: - Default Workspace Sessions Table Adapter

final class DefaultSessionsTableAdapter: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private static let rowViewId = NSUserInterfaceItemIdentifier("ThemedSidebarRowView")
    private static let cellId = NSUserInterfaceItemIdentifier("DefaultSessionCell")

    /// Always kept strictly synchronized with `defaultTableView.reloadData()`.
    private(set) var displayedSessions: [SessionItem] = []

    var isProgrammaticSelection: Bool = false
    var currentTheme: AppTheme = ThemeID.claudeCode.theme
    var privacyState: PrivacyState = PrivacyState()
    var animationsSuspended: Bool = false
    var activityProvider: (String) -> SessionActivity = { _ in .hibernated }

    var onUserSelectSession: ((String) -> Void)?
    var onRowClickedSession: ((String) -> Void)?
    var onRowDoubleClickedSession: ((String) -> Void)?

    @objc func handleRowClick(_ sender: NSTableView) {
        let row = sender.clickedRow
        guard row >= 0, row < displayedSessions.count else { return }
        onRowClickedSession?(displayedSessions[row].id)
    }

    @objc func handleRowDoubleClick(_ sender: NSTableView) {
        let row = sender.clickedRow
        guard row >= 0, row < displayedSessions.count else { return }
        onRowDoubleClickedSession?(displayedSessions[row].id)
    }

    func updateDisplayedSessions(_ sessions: [SessionItem]) {
        displayedSessions = sessions
    }

    func refreshVisibleCells(in tableView: NSTableView, now: Date) {
        tableView.enumerateAvailableRowViews { [weak self] rowView, row in
            guard let self, row >= 0, row < self.displayedSessions.count,
                  let cell = rowView.view(atColumn: 0) as? SessionItemCellView else { return }
            let session = self.displayedSessions[row]
            let activity = self.activityProvider(session.id)
            let isPrivate = self.privacyState.isSessionPrivate(session)
            cell.configure(
                session: session,
                activity: activity,
                theme: self.currentTheme,
                isPrivate: isPrivate,
                animationsSuspended: self.animationsSuspended,
                now: now
            )
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        displayedSessions.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = tableView.dequeueOrCreateCell(identifier: Self.rowViewId) { ThemedSidebarRowView() }
        rowView.applyTheme(currentTheme)
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < displayedSessions.count else { return nil }
        let session = displayedSessions[row]
        let cell = tableView.dequeueOrCreateCell(identifier: Self.cellId) { SessionItemCellView() }
        cell.configure(
            session: session,
            activity: activityProvider(session.id),
            theme: currentTheme,
            isPrivate: privacyState.isSessionPrivate(session),
            animationsSuspended: animationsSuspended
        )
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isProgrammaticSelection,
              let tableView = notification.object as? NSTableView else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < displayedSessions.count else { return }
        onUserSelectSession?(displayedSessions[row].id)
    }
}

// MARK: - Pinned Section Outline Adapter (Pinned Sessions + Expandable Pinned Workspaces)

struct PinnedSessionEntry: Equatable {
    let session: SessionItem
    let rawSourceLabel: String
    let isSourcePrivate: Bool
}

final class PinnedOutlineAdapter: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private static let rowViewId = NSUserInterfaceItemIdentifier("ThemedSidebarRowView")
    private static let groupCellId = NSUserInterfaceItemIdentifier("PinnedWorkspaceGroupCell")
    private static let sessionCellId = NSUserInterfaceItemIdentifier("PinnedSessionCell")

    private(set) var rootNodes: [NSObject] = []
    private(set) var pinnedSessionNodes: [SessionOutlineItem] = []
    private(set) var workspaceNodes: [WorkspaceOutlineItem] = []
    // Separate caches guarantee NSOutlineView never sees duplicate NSObject pointers
    // if a pinned session also belongs to a pinned workspace.
    private var pinnedSessionNodeCache: [String: SessionOutlineItem] = [:]
    private var workspaceNodeCache: [String: WorkspaceOutlineItem] = [:]
    private var workspaceChildSessionNodeCache: [String: SessionOutlineItem] = [:]

    var isProgrammaticSelection: Bool = false
    var isRestoringExpansion: Bool = false
    var currentTheme: AppTheme = ThemeID.claudeCode.theme
    var privacyState: PrivacyState = PrivacyState()
    var animationsSuspended: Bool = false
    var activityProvider: (String) -> SessionActivity = { _ in .hibernated }

    var onAddSessionInWorkspace: ((String) -> Void)?
    var onUserSelectSession: ((String) -> Void)?
    var onRowClickedSession: ((String) -> Void)?
    var onRowDoubleClickedSession: ((String) -> Void)?
    var onToggleWorkspaceHeader: ((WorkspaceOutlineItem) -> Void)?
    var onWorkspaceExpansionChanged: ((String, Bool) -> Void)?

    var totalPinnedRootCount: Int { rootNodes.count }
    var isEmpty: Bool { rootNodes.isEmpty }

    func nodeForWorkspace(path: String) -> WorkspaceOutlineItem? {
        workspaceNodeCache[path]
    }

    func nodeForSession(id: String) -> SessionOutlineItem? {
        pinnedSessionNodeCache[id] ?? workspaceChildSessionNodeCache[id]
    }

    func rebuildNodes(sessions: [PinnedSessionEntry], workspaces: [WorkspaceGroup]) {
        var nextRoots: [NSObject] = []
        var nextSessionNodes: [SessionOutlineItem] = []
        var nextWorkspaceNodes: [WorkspaceOutlineItem] = []

        var activePinnedSessionIds: Set<String> = []
        var activeWorkspacePaths: Set<String> = []
        var activeChildSessionIds: Set<String> = []

        for entry in sessions {
            activePinnedSessionIds.insert(entry.session.id)
            let node = pinnedSessionNodeCache[entry.session.id] ?? SessionOutlineItem(session: entry.session)
            node.session = entry.session
            node.sourceTag = entry.rawSourceLabel
            node.isSourcePrivate = entry.isSourcePrivate
            pinnedSessionNodeCache[entry.session.id] = node
            nextSessionNodes.append(node)
            nextRoots.append(node)
        }

        for group in workspaces {
            activeWorkspacePaths.insert(group.path)
            let node = workspaceNodeCache[group.path] ?? WorkspaceOutlineItem(group: group)
            node.group = group
            node.childNodes = group.sessions.map { session in
                activeChildSessionIds.insert(session.id)
                let child = workspaceChildSessionNodeCache[session.id] ?? SessionOutlineItem(session: session)
                child.session = session
                child.sourceTag = nil
                child.isSourcePrivate = false
                workspaceChildSessionNodeCache[session.id] = child
                return child
            }
            workspaceNodeCache[group.path] = node
            nextWorkspaceNodes.append(node)
            nextRoots.append(node)
        }

        for key in pinnedSessionNodeCache.keys where !activePinnedSessionIds.contains(key) {
            pinnedSessionNodeCache.removeValue(forKey: key)
        }
        for key in workspaceNodeCache.keys where !activeWorkspacePaths.contains(key) {
            workspaceNodeCache.removeValue(forKey: key)
        }
        for key in workspaceChildSessionNodeCache.keys where !activeChildSessionIds.contains(key) {
            workspaceChildSessionNodeCache.removeValue(forKey: key)
        }

        pinnedSessionNodes = nextSessionNodes
        workspaceNodes = nextWorkspaceNodes
        rootNodes = nextRoots
    }

    func refreshVisibleCells(in outlineView: NSOutlineView, now: Date) {
        outlineView.enumerateAvailableRowViews { [weak self] rowView, row in
            guard let self, let item = outlineView.item(atRow: row),
                  let cellView = rowView.view(atColumn: 0) else { return }
            if let groupNode = item as? WorkspaceOutlineItem,
               let groupCell = cellView as? WorkspaceGroupCellView {
                let isPrivate = self.privacyState.isWorkspacePrivate(groupNode.group.path)
                groupCell.configure(group: groupNode.group, theme: self.currentTheme, isPrivate: isPrivate) { [weak self] path in
                    self?.onAddSessionInWorkspace?(path)
                }
            } else if let sessionNode = item as? SessionOutlineItem,
                      let sessionCell = cellView as? SessionItemCellView {
                self.configureSessionCell(sessionCell, node: sessionNode, now: now)
            }
        }
    }

    @objc func handleRowClick(_ sender: NSOutlineView) {
        let row = sender.clickedRow
        guard row >= 0, let item = sender.item(atRow: row) else { return }
        if let event = NSApp.currentEvent {
            let pt = sender.convert(event.locationInWindow, from: nil)
            if sender.frameOfOutlineCell(atRow: row).contains(pt) {
                return
            }
        }
        if let groupNode = item as? WorkspaceOutlineItem {
            onToggleWorkspaceHeader?(groupNode)
        } else if let sessionNode = item as? SessionOutlineItem {
            onRowClickedSession?(sessionNode.session.id)
        }
    }

    @objc func handleRowDoubleClick(_ sender: NSOutlineView) {
        let row = sender.clickedRow
        guard row >= 0, let sessionNode = sender.item(atRow: row) as? SessionOutlineItem else { return }
        if let event = NSApp.currentEvent {
            let pt = sender.convert(event.locationInWindow, from: nil)
            if sender.frameOfOutlineCell(atRow: row).contains(pt) {
                return
            }
        }
        onRowDoubleClickedSession?(sessionNode.session.id)
    }

    // MARK: - NSOutlineViewDataSource & Delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return rootNodes.count }
        if let groupNode = item as? WorkspaceOutlineItem { return groupNode.childNodes.count }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return rootNodes[index] }
        if let groupNode = item as? WorkspaceOutlineItem { return groupNode.childNodes[index] }
        fatalError("Unexpected pinned outline parent")
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is WorkspaceOutlineItem
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        let base: CGFloat = (item is WorkspaceOutlineItem) ? 28.0 : 30.0
        return (base * AppFonts.scale).rounded()
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is SessionOutlineItem
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isRestoringExpansion,
              let groupNode = notification.userInfo?["NSObject"] as? WorkspaceOutlineItem else { return }
        onWorkspaceExpansionChanged?(groupNode.group.path, true)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isRestoringExpansion,
              let groupNode = notification.userInfo?["NSObject"] as? WorkspaceOutlineItem else { return }
        onWorkspaceExpansionChanged?(groupNode.group.path, false)
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = outlineView.dequeueOrCreateCell(identifier: Self.rowViewId) { ThemedSidebarRowView() }
        rowView.applyTheme(currentTheme)
        return rowView
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let groupNode = item as? WorkspaceOutlineItem {
            let cell = outlineView.dequeueOrCreateCell(identifier: Self.groupCellId) { WorkspaceGroupCellView() }
            let isPrivate = privacyState.isWorkspacePrivate(groupNode.group.path)
            cell.configure(group: groupNode.group, theme: currentTheme, isPrivate: isPrivate) { [weak self] path in
                self?.onAddSessionInWorkspace?(path)
            }
            return cell
        }
        if let sessionNode = item as? SessionOutlineItem {
            let cell = outlineView.dequeueOrCreateCell(identifier: Self.sessionCellId) { SessionItemCellView() }
            configureSessionCell(cell, node: sessionNode, now: Date())
            return cell
        }
        return nil
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isProgrammaticSelection,
              let outlineView = notification.object as? NSOutlineView else { return }
        let row = outlineView.selectedRow
        guard row >= 0, let sessionNode = outlineView.item(atRow: row) as? SessionOutlineItem else { return }
        onUserSelectSession?(sessionNode.session.id)
    }

    private func configureSessionCell(_ cell: SessionItemCellView, node: SessionOutlineItem, now: Date) {
        let activity = activityProvider(node.session.id)
        let isPrivate = privacyState.isSessionPrivate(node.session)
        let resolvedSource: String?
        if let rawSource = node.sourceTag {
            resolvedSource = (isPrivate || node.isSourcePrivate) ? SessionStore.privacyMask : rawSource
        } else {
            resolvedSource = nil
        }
        cell.configure(
            session: node.session,
            activity: activity,
            theme: currentTheme,
            isPrivate: isPrivate,
            sourceTag: resolvedSource,
            animationsSuspended: animationsSuspended,
            now: now
        )
    }
}

// MARK: - Cloud Outline Adapter (Cloud Agent View + Remote Projects & Cloud Sessions)

final class CloudOutlineAdapter: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private static let rowViewId = NSUserInterfaceItemIdentifier("ThemedSidebarRowView")
    private static let projectCellId = NSUserInterfaceItemIdentifier("CloudProjectGroupCell")
    private static let sessionCellId = NSUserInterfaceItemIdentifier("CloudSessionCell")

    private(set) var rootNodes: [NSObject] = []
    private(set) var projectNodes: [CloudProjectOutlineItem] = []
    private var agentViewNode: SessionOutlineItem?
    private var projectNodeCache: [String: CloudProjectOutlineItem] = [:]
    private var sessionNodeCache: [String: SessionOutlineItem] = [:]

    var isProgrammaticSelection: Bool = false
    var isRestoringExpansion: Bool = false
    var currentTheme: AppTheme = ThemeID.claudeCode.theme
    var privacyState: PrivacyState = PrivacyState()
    var animationsSuspended: Bool = false
    var activityProvider: (String) -> SessionActivity = { _ in .hibernated }

    var onAddSessionInCloudProject: ((String?) -> Void)?
    var onUserSelectSession: ((String) -> Void)?
    var onRowClickedSession: ((String) -> Void)?
    var onRowDoubleClickedSession: ((String) -> Void)?
    var onToggleProjectHeader: ((CloudProjectOutlineItem) -> Void)?
    var onProjectExpansionChanged: ((String, Bool) -> Void)?

    var isEmpty: Bool { rootNodes.isEmpty }

    var totalCloudSessionCount: Int {
        projectNodes.reduce(0) { $0 + $1.group.sessions.count }
    }

    func nodeForProject(key: String) -> CloudProjectOutlineItem? {
        projectNodeCache[key]
    }

    func nodeForSession(id: String) -> SessionOutlineItem? {
        if let av = agentViewNode, av.session.id == id {
            return av
        }
        return sessionNodeCache[id]
    }

    func rebuildNodes(projects: [CloudProjectGroup], agentViewSession: SessionItem?) {
        var nextRoots: [NSObject] = []
        var nextProjects: [CloudProjectOutlineItem] = []
        var activeProjectKeys: Set<String> = []
        var activeSessionIds: Set<String> = []

        if let av = agentViewSession {
            let node = agentViewNode ?? SessionOutlineItem(session: av)
            node.session = av
            node.sourceTag = "总览"
            node.isSourcePrivate = false
            agentViewNode = node
            nextRoots.append(node)
        } else {
            agentViewNode = nil
        }

        for group in projects {
            activeProjectKeys.insert(group.key)
            let node = projectNodeCache[group.key] ?? CloudProjectOutlineItem(group: group)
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
            projectNodeCache[group.key] = node
            nextProjects.append(node)
            nextRoots.append(node)
        }

        for key in projectNodeCache.keys where !activeProjectKeys.contains(key) {
            projectNodeCache.removeValue(forKey: key)
        }
        for key in sessionNodeCache.keys where !activeSessionIds.contains(key) {
            sessionNodeCache.removeValue(forKey: key)
        }

        projectNodes = nextProjects
        rootNodes = nextRoots
    }

    func refreshVisibleCells(in outlineView: NSOutlineView, now: Date) {
        outlineView.enumerateAvailableRowViews { [weak self] rowView, row in
            guard let self, let item = outlineView.item(atRow: row),
                  let cellView = rowView.view(atColumn: 0) else { return }
            if let groupNode = item as? CloudProjectOutlineItem,
               let groupCell = cellView as? CloudProjectGroupCellView {
                let isPrivate = self.privacyState.isCloudProjectPrivate(groupNode.group.key)
                groupCell.configure(group: groupNode.group, theme: self.currentTheme, isPrivate: isPrivate) { [weak self] projectName in
                    self?.onAddSessionInCloudProject?(projectName)
                }
            } else if let sessionNode = item as? SessionOutlineItem,
                      let sessionCell = cellView as? SessionItemCellView {
                self.configureSessionCell(sessionCell, node: sessionNode, now: now)
            }
        }
    }

    @objc func handleRowClick(_ sender: NSOutlineView) {
        let row = sender.clickedRow
        guard row >= 0, let item = sender.item(atRow: row) else { return }
        if let event = NSApp.currentEvent {
            let pt = sender.convert(event.locationInWindow, from: nil)
            if sender.frameOfOutlineCell(atRow: row).contains(pt) {
                return
            }
        }
        if let groupNode = item as? CloudProjectOutlineItem {
            onToggleProjectHeader?(groupNode)
        } else if let sessionNode = item as? SessionOutlineItem {
            onRowClickedSession?(sessionNode.session.id)
        }
    }

    @objc func handleRowDoubleClick(_ sender: NSOutlineView) {
        let row = sender.clickedRow
        guard row >= 0, let sessionNode = sender.item(atRow: row) as? SessionOutlineItem else { return }
        if let event = NSApp.currentEvent {
            let pt = sender.convert(event.locationInWindow, from: nil)
            if sender.frameOfOutlineCell(atRow: row).contains(pt) {
                return
            }
        }
        onRowDoubleClickedSession?(sessionNode.session.id)
    }

    // MARK: - NSOutlineViewDataSource & Delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return rootNodes.count }
        if let groupNode = item as? CloudProjectOutlineItem { return groupNode.childNodes.count }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return rootNodes[index] }
        if let groupNode = item as? CloudProjectOutlineItem { return groupNode.childNodes[index] }
        fatalError("Unexpected cloud outline parent")
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is CloudProjectOutlineItem
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        let base: CGFloat = (item is CloudProjectOutlineItem) ? 28.0 : 30.0
        return (base * AppFonts.scale).rounded()
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is SessionOutlineItem
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isRestoringExpansion,
              let groupNode = notification.userInfo?["NSObject"] as? CloudProjectOutlineItem else { return }
        onProjectExpansionChanged?(groupNode.group.key, true)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isRestoringExpansion,
              let groupNode = notification.userInfo?["NSObject"] as? CloudProjectOutlineItem else { return }
        onProjectExpansionChanged?(groupNode.group.key, false)
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = outlineView.dequeueOrCreateCell(identifier: Self.rowViewId) { ThemedSidebarRowView() }
        rowView.applyTheme(currentTheme)
        return rowView
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let groupNode = item as? CloudProjectOutlineItem {
            let cell = outlineView.dequeueOrCreateCell(identifier: Self.projectCellId) { CloudProjectGroupCellView() }
            let isPrivate = privacyState.isCloudProjectPrivate(groupNode.group.key)
            cell.configure(group: groupNode.group, theme: currentTheme, isPrivate: isPrivate) { [weak self] projectName in
                self?.onAddSessionInCloudProject?(projectName)
            }
            return cell
        }
        if let sessionNode = item as? SessionOutlineItem {
            let cell = outlineView.dequeueOrCreateCell(identifier: Self.sessionCellId) { SessionItemCellView() }
            configureSessionCell(cell, node: sessionNode, now: Date())
            return cell
        }
        return nil
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isProgrammaticSelection,
              let outlineView = notification.object as? NSOutlineView else { return }
        let row = outlineView.selectedRow
        guard row >= 0, let sessionNode = outlineView.item(atRow: row) as? SessionOutlineItem else { return }
        onUserSelectSession?(sessionNode.session.id)
    }

    private func configureSessionCell(_ cell: SessionItemCellView, node: SessionOutlineItem, now: Date) {
        let activity = activityProvider(node.session.id)
        let isPrivate = privacyState.isSessionPrivate(node.session)
        let resolvedSource: String?
        if let rawSource = node.sourceTag {
            resolvedSource = (isPrivate || node.isSourcePrivate) ? SessionStore.privacyMask : rawSource
        } else {
            resolvedSource = nil
        }
        cell.configure(
            session: node.session,
            activity: activity,
            theme: currentTheme,
            isPrivate: isPrivate,
            sourceTag: resolvedSource,
            animationsSuspended: animationsSuspended,
            now: now
        )
    }
}
