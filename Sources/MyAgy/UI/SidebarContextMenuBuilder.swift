import AppKit

enum SidebarMenuAction {
    case newSessionInWorkspace(String)
    case openWorkspaceInFinder(String)
    case toggleWorkspacePin(String)
    case toggleWorkspacePrivacy(String)
    case hibernateWorkspace(String)
    case renameWorkspace(String)
    case archiveWorkspace(String)
    case removeWorkspace(String)
    case deleteWorkspace(String)

    case toggleArchiveFolderPrivacy(String)
    case unarchiveFolder(String)
    case renameArchiveFolder(String)
    case deleteArchiveFolder(String)
    case newArchiveFolder(assigningSessionId: String?)

    case newCloudSession(projectName: String?, newProject: Bool)
    case openCloudAgentView
    case addCloudProject
    case toggleCloudProjectPrivacy(String)
    case hibernateCloudProject(String)
    case renameCloudProject(String)
    case removeCloudProject(String)
    case copyCloudConversationId(String)
    case bindCloudConversationId(String)
    case removeCloudSession(String)

    case renameSession(String)
    case togglePin(String)
    case toggleSessionPrivacy(String)
    case hibernateSession(String)
    case restartSession(String)
    case archiveSession(id: String, folderId: String?)
    case unarchiveSession(String)
    case deleteSession(String)
}

final class SidebarMenuActionBox: NSObject {
    let action: SidebarMenuAction

    init(_ action: SidebarMenuAction) {
        self.action = action
    }
}

enum SidebarContextMenuBuilder {
    static func buildWorkspaceMenu(
        _ menu: NSMenu,
        group: WorkspaceGroup,
        privacyState: PrivacyState,
        canHibernate: Bool = false,
        target: AnyObject,
        selector: Selector
    ) {
        menu.autoenablesItems = false
        let exists = WorkspaceFileService.directoryExists(at: group.path)
        let isProtected = WorkspaceFileService.isProtectedPath(group.path)

        addItem(menu, title: "在此工作区新建会话", action: .newSessionInWorkspace(group.path), enabled: exists, target: target, selector: selector)
        addItem(menu, title: "在访达中打开目录", action: .openWorkspaceInFinder(group.path), enabled: exists, target: target, selector: selector)
        menu.addItem(NSMenuItem.separator())

        addItem(menu, title: group.isPinned ? "取消置顶" : "置顶", action: .toggleWorkspacePin(group.path), enabled: true, target: target, selector: selector)
        let isWorkspacePrivate = privacyState.isWorkspaceExplicitlyPrivate(group.path)
        addItem(menu, title: isWorkspacePrivate ? "取消隐私模式" : "隐私模式", action: .toggleWorkspacePrivacy(group.path), enabled: true, target: target, selector: selector)
        addItem(menu, title: "休眠", action: .hibernateWorkspace(group.path), enabled: canHibernate, target: target, selector: selector)
        addItem(menu, title: "更改名称…", action: .renameWorkspace(group.path), enabled: exists && !isProtected, target: target, selector: selector)
        addItem(menu, title: "归档文件夹", action: .archiveWorkspace(group.path), enabled: true, target: target, selector: selector)

        if group.sessions.isEmpty {
            addItem(menu, title: "从列表移除", action: .removeWorkspace(group.path), enabled: true, target: target, selector: selector)
        }

        menu.addItem(NSMenuItem.separator())
        addItem(menu, title: "删除本地文件夹…", action: .deleteWorkspace(group.path), enabled: !isProtected, target: target, selector: selector)
    }

    static func buildArchiveBackgroundMenu(
        _ menu: NSMenu,
        target: AnyObject,
        selector: Selector
    ) {
        menu.autoenablesItems = false
        addItem(menu, title: "新建文件夹…", action: .newArchiveFolder(assigningSessionId: nil), enabled: true, target: target, selector: selector)
    }

    static func buildArchiveFolderMenu(
        _ menu: NSMenu,
        group: ArchiveFolderGroup,
        privacyState: PrivacyState,
        target: AnyObject,
        selector: Selector
    ) {
        menu.autoenablesItems = false
        let isFolderPrivate = privacyState.isArchiveFolderExplicitlyPrivate(group.folder.id)
        addItem(menu, title: isFolderPrivate ? "取消隐私模式" : "隐私模式", action: .toggleArchiveFolderPrivacy(group.folder.id), enabled: true, target: target, selector: selector)
        let canUnarchiveFolder = (group.folder.sourceWorkspacePath != nil) || !group.sessions.isEmpty
        addItem(menu, title: "取消归档", action: .unarchiveFolder(group.folder.id), enabled: canUnarchiveFolder, target: target, selector: selector)
        menu.addItem(NSMenuItem.separator())
        addItem(menu, title: "重命名文件夹…", action: .renameArchiveFolder(group.folder.id), enabled: true, target: target, selector: selector)
        addItem(menu, title: "删除文件夹…", action: .deleteArchiveFolder(group.folder.id), enabled: true, target: target, selector: selector)
        menu.addItem(NSMenuItem.separator())
        addItem(menu, title: "新建文件夹…", action: .newArchiveFolder(assigningSessionId: nil), enabled: true, target: target, selector: selector)
    }

    static func buildCloudBackgroundMenu(
        _ menu: NSMenu,
        target: AnyObject,
        selector: Selector
    ) {
        menu.autoenablesItems = false
        addItem(menu, title: "新建云端会话", action: .newCloudSession(projectName: nil, newProject: false), enabled: true, target: target, selector: selector)
        addItem(menu, title: "新建云端项目…", action: .addCloudProject, enabled: true, target: target, selector: selector)
        addItem(menu, title: "使用 --new-project 新建云端会话", action: .newCloudSession(projectName: nil, newProject: true), enabled: true, target: target, selector: selector)
        menu.addItem(NSMenuItem.separator())
        addItem(menu, title: "打开云端总览 (Agent View)", action: .openCloudAgentView, enabled: true, target: target, selector: selector)
    }

    static func buildCloudProjectMenu(
        _ menu: NSMenu,
        group: CloudProjectGroup,
        privacyState: PrivacyState,
        canHibernate: Bool = false,
        target: AnyObject,
        selector: Selector
    ) {
        menu.autoenablesItems = false
        addItem(
            menu,
            title: "在此项目新建云端会话",
            action: .newCloudSession(projectName: group.projectName, newProject: false),
            enabled: true,
            target: target,
            selector: selector
        )
        if group.isDefaultProject {
            addItem(
                menu,
                title: "使用 --new-project 新建云端会话",
                action: .newCloudSession(projectName: nil, newProject: true),
                enabled: true,
                target: target,
                selector: selector
            )
        }
        menu.addItem(NSMenuItem.separator())

        let isPrivate = privacyState.isCloudProjectExplicitlyPrivate(group.key)
        addItem(
            menu,
            title: isPrivate ? "取消隐私模式" : "隐私模式",
            action: .toggleCloudProjectPrivacy(group.key),
            enabled: true,
            target: target,
            selector: selector
        )
        addItem(
            menu,
            title: "休眠",
            action: .hibernateCloudProject(group.key),
            enabled: canHibernate,
            target: target,
            selector: selector
        )
        if let projectName = group.projectName {
            addItem(
                menu,
                title: "重命名项目…",
                action: .renameCloudProject(projectName),
                enabled: true,
                target: target,
                selector: selector
            )
        }
        menu.addItem(NSMenuItem.separator())
        addItem(
            menu,
            title: group.isDefaultProject ? "清空默认项目记录…" : "移除云端项目…",
            action: .removeCloudProject(group.key),
            enabled: true,
            target: target,
            selector: selector
        )
    }

    static func buildSessionMenu(
        _ menu: NSMenu,
        session: SessionItem,
        activity: SessionActivity,
        archiveFolderGroups: [ArchiveFolderGroup],
        privacyState: PrivacyState,
        target: AnyObject,
        selector: Selector
    ) {
        menu.autoenablesItems = false

        if session.isCloud {
            if session.cloudLaunchMode == .agentView {
                let canHibernate: Bool
                switch activity {
                case .generating, .waiting, .ready, .exited:
                    canHibernate = true
                case .hibernated:
                    canHibernate = false
                }
                addItem(menu, title: "休眠", action: .hibernateSession(session.id), enabled: canHibernate, target: target, selector: selector)
                addItem(menu, title: "重新启动", action: .restartSession(session.id), enabled: true, target: target, selector: selector)
                menu.addItem(NSMenuItem.separator())
                addItem(menu, title: "关闭云端总览", action: .removeCloudSession(session.id), enabled: true, target: target, selector: selector)
                return
            }

            addItem(menu, title: "重命名…", action: .renameSession(session.id), enabled: true, target: target, selector: selector)
            addItem(menu, title: session.isPinned ? "取消置顶" : "置顶", action: .togglePin(session.id), enabled: true, target: target, selector: selector)

            if let inheritedReason = privacyState.sessionInheritedPrivacyReason(session), inheritedReason == .cloudProject {
                let disabledItem = menu.addItem(withTitle: "所属云端项目已启用隐私模式", action: nil, keyEquivalent: "")
                disabledItem.isEnabled = false
            } else {
                let isPrivate = privacyState.isSessionExplicitlyPrivate(session.id)
                addItem(menu, title: isPrivate ? "取消隐私模式" : "隐私模式", action: .toggleSessionPrivacy(session.id), enabled: true, target: target, selector: selector)
            }

            let canHibernate: Bool
            switch activity {
            case .generating, .waiting, .ready, .exited:
                canHibernate = true
            case .hibernated:
                canHibernate = false
            }
            addItem(menu, title: "休眠", action: .hibernateSession(session.id), enabled: canHibernate, target: target, selector: selector)
            addItem(menu, title: "重新启动", action: .restartSession(session.id), enabled: true, target: target, selector: selector)

            menu.addItem(NSMenuItem.separator())
            let hasCid = (session.agyConversationId?.isEmpty == false)
            addItem(menu, title: "复制云端会话 ID", action: .copyCloudConversationId(session.id), enabled: hasCid, target: target, selector: selector)
            addItem(menu, title: hasCid ? "修改绑定的会话 ID…" : "绑定云端会话 ID…", action: .bindCloudConversationId(session.id), enabled: true, target: target, selector: selector)
            menu.addItem(NSMenuItem.separator())
            addItem(menu, title: "从列表移除…", action: .removeCloudSession(session.id), enabled: true, target: target, selector: selector)
            return
        }

        addItem(menu, title: "重命名…", action: .renameSession(session.id), enabled: true, target: target, selector: selector)
        addItem(menu, title: session.isPinned ? "取消置顶" : "置顶", action: .togglePin(session.id), enabled: true, target: target, selector: selector)

        if let inheritedReason = privacyState.sessionInheritedPrivacyReason(session) {
            let reasonTitle: String
            switch inheritedReason {
            case .workspace:
                reasonTitle = "所属工作区已启用隐私模式"
            case .archiveFolder:
                reasonTitle = "所属文件夹已启用隐私模式"
            case .cloudProject:
                reasonTitle = "所属云端项目已启用隐私模式"
            }
            let disabledItem = menu.addItem(withTitle: reasonTitle, action: nil, keyEquivalent: "")
            disabledItem.isEnabled = false
        } else {
            let isPrivate = privacyState.isSessionExplicitlyPrivate(session.id)
            addItem(menu, title: isPrivate ? "取消隐私模式" : "隐私模式", action: .toggleSessionPrivacy(session.id), enabled: true, target: target, selector: selector)
        }

        let canHibernate: Bool
        switch activity {
        case .generating, .waiting, .ready, .exited:
            canHibernate = true
        case .hibernated:
            canHibernate = false
        }
        addItem(menu, title: "休眠", action: .hibernateSession(session.id), enabled: canHibernate, target: target, selector: selector)
        if case .exited = activity {
            addItem(menu, title: "重新启动", action: .restartSession(session.id), enabled: true, target: target, selector: selector)
        }

        if !session.isArchived {
            if archiveFolderGroups.isEmpty {
                addItem(menu, title: "归档", action: .archiveSession(id: session.id, folderId: nil), enabled: true, target: target, selector: selector)
            } else {
                let archiveItem = menu.addItem(withTitle: "归档", action: nil, keyEquivalent: "")
                archiveItem.submenu = buildArchiveDestinationSubmenu(
                    sessionId: session.id,
                    currentFolderId: nil,
                    markCurrentFolder: false,
                    archiveFolderGroups: archiveFolderGroups,
                    privacyState: privacyState,
                    target: target,
                    selector: selector
                )
            }
        } else {
            let currentFolderId = archiveFolderGroups.first(where: { group in
                group.sessions.contains(where: { $0.id == session.id })
            })?.folder.id

            let moveItem = menu.addItem(withTitle: "移动到", action: nil, keyEquivalent: "")
            moveItem.submenu = buildArchiveDestinationSubmenu(
                sessionId: session.id,
                currentFolderId: currentFolderId,
                markCurrentFolder: true,
                archiveFolderGroups: archiveFolderGroups,
                privacyState: privacyState,
                target: target,
                selector: selector
            )

            addItem(menu, title: "取消归档", action: .unarchiveSession(session.id), enabled: true, target: target, selector: selector)
        }

        menu.addItem(NSMenuItem.separator())
        addItem(menu, title: "删除…", action: .deleteSession(session.id), enabled: true, target: target, selector: selector)
    }

    private static func buildArchiveDestinationSubmenu(
        sessionId: String,
        currentFolderId: String?,
        markCurrentFolder: Bool,
        archiveFolderGroups: [ArchiveFolderGroup],
        privacyState: PrivacyState,
        target: AnyObject,
        selector: Selector
    ) -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false

        let unfiledItem = addItem(
            sub,
            title: "未分类",
            action: .archiveSession(id: sessionId, folderId: nil),
            enabled: !markCurrentFolder || currentFolderId != nil,
            target: target,
            selector: selector
        )
        if markCurrentFolder {
            unfiledItem.state = (currentFolderId == nil) ? .on : .off
        } else {
            sub.addItem(NSMenuItem.separator())
        }

        for group in archiveFolderGroups {
            let isCurrent = markCurrentFolder && (currentFolderId == group.folder.id)
            let folderTitle = privacyState.isArchiveFolderPrivate(group.folder.id)
                ? SessionStore.privacyMask
                : group.folder.name
            let fItem = addItem(
                sub,
                title: folderTitle,
                action: .archiveSession(id: sessionId, folderId: group.folder.id),
                enabled: !isCurrent,
                target: target,
                selector: selector
            )
            if markCurrentFolder {
                fItem.state = isCurrent ? .on : .off
            }
        }

        sub.addItem(NSMenuItem.separator())
        addItem(
            sub,
            title: "新建文件夹…",
            action: .newArchiveFolder(assigningSessionId: sessionId),
            enabled: true,
            target: target,
            selector: selector
        )
        return sub
    }

    static func canHibernateWorkspace(
        _ group: WorkspaceGroup,
        activityProvider: (String) -> SessionActivity
    ) -> Bool {
        group.sessions.contains { session in
            switch activityProvider(session.id) {
            case .generating, .waiting, .ready, .exited:
                return true
            case .hibernated:
                return false
            }
        }
    }

    static func hibernatableWorkspaceSessionIds(
        in sessions: [SessionItem],
        workspacePath: String,
        runtimeStateProvider: (String) -> SessionRuntimeState
    ) -> [String] {
        guard let normalized = AgyDataService.normalizeWorkspacePath(workspacePath) else {
            return []
        }
        return sessions.compactMap { session in
            guard !session.isArchived,
                  session.workspacePath == normalized,
                  runtimeStateProvider(session.id) != .hibernated else {
                return nil
            }
            return session.id
        }
    }

    static func canHibernateCloudProject(
        _ group: CloudProjectGroup,
        activityProvider: (String) -> SessionActivity
    ) -> Bool {
        group.sessions.contains { session in
            switch activityProvider(session.id) {
            case .generating, .waiting, .ready, .exited:
                return true
            case .hibernated:
                return false
            }
        }
    }

    static func hibernatableCloudProjectSessionIds(
        in sessions: [SessionItem],
        projectKey: String,
        runtimeStateProvider: (String) -> SessionRuntimeState
    ) -> [String] {
        sessions.compactMap { session in
            guard session.isCloud,
                  session.cloudLaunchMode != .agentView,
                  session.cloudProjectKey == projectKey,
                  runtimeStateProvider(session.id) != .hibernated else {
                return nil
            }
            return session.id
        }
    }

    @discardableResult
    private static func addItem(
        _ menu: NSMenu,
        title: String,
        action: SidebarMenuAction,
        enabled: Bool,
        target: AnyObject,
        selector: Selector
    ) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
        item.target = target
        item.representedObject = SidebarMenuActionBox(action)
        item.isEnabled = enabled
        return item
    }
}
