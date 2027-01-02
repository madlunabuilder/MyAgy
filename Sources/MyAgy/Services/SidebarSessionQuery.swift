import Foundation

enum SidebarSessionFilter: String, CaseIterable, Equatable {
    case all
    case generating
    case active
    case pinned
    case recent

    var menuTitle: String {
        switch self {
        case .all:
            return "全部（按工作区分组）"
        case .generating:
            return "生成中"
        case .active:
            return "正在活跃"
        case .pinned:
            return "已置顶"
        case .recent:
            return "最近活跃"
        }
    }

    var shortLabel: String {
        switch self {
        case .all:
            return "全部"
        case .generating:
            return "生成中"
        case .active:
            return "正在活跃"
        case .pinned:
            return "已置顶"
        case .recent:
            return "最近活跃"
        }
    }
}

struct SidebarFlatSessionEntry: Equatable {
    let session: SessionItem
    let rawSourceLabel: String
    let isSessionPrivate: Bool
    let isSourcePrivate: Bool

    var displaySourceLabel: String {
        isSourcePrivate ? SessionStore.privacyMask : rawSourceLabel
    }
}

enum SidebarSessionQuery {
    static func filter(
        workspaceGroups: [WorkspaceGroup],
        defaultSessions: [SessionItem],
        archiveFolders: [ArchiveFolderGroup],
        unfiledArchivedSessions: [SessionItem],
        cloudProjectGroups: [CloudProjectGroup] = [],
        filter: SidebarSessionFilter,
        searchQuery: String,
        privacyState: PrivacyState,
        activityProvider: (String) -> SessionActivity
    ) -> [SidebarFlatSessionEntry] {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSearching = !trimmedQuery.isEmpty

        if isSearching && privacyState.isGlobalPrivacyEnabled {
            return []
        }

        struct Candidate {
            let session: SessionItem
            let rawSourceLabel: String
            let activity: SessionActivity
            let isSessionPrivate: Bool
            let isSourcePrivate: Bool
        }

        var candidates: [Candidate] = []
        candidates.reserveCapacity(
            workspaceGroups.reduce(0) { $0 + $1.sessions.count }
                + cloudProjectGroups.reduce(0) { $0 + $1.sessions.count }
                + defaultSessions.count
                + (isSearching ? archiveFolders.reduce(0) { $0 + $1.sessions.count } + unfiledArchivedSessions.count : 0)
        )

        func appendIfMatched(
            session: SessionItem,
            rawSourceLabel: String,
            workspaceNameForMatch: String?,
            isContainerPrivate: Bool = false
        ) {
            let isSessionPrivate = privacyState.isSessionPrivate(session)
            // Strict privacy red line: searching MUST completely exclude all private sessions.
            if isSearching && isSessionPrivate {
                return
            }

            let activity = activityProvider(session.id)
            if !matchesFilter(session: session, filter: filter, activity: activity) {
                return
            }

            if isSearching {
                let titleMatched = session.title.localizedCaseInsensitiveContains(trimmedQuery)
                let workspaceMatched: Bool = {
                    guard !isContainerPrivate,
                          let wsName = workspaceNameForMatch,
                          !wsName.isEmpty else {
                        return false
                    }
                    if let wsPath = session.workspacePath, privacyState.isWorkspacePrivate(wsPath) {
                        return false
                    }
                    return wsName.localizedCaseInsensitiveContains(trimmedQuery)
                }()
                guard titleMatched || workspaceMatched else {
                    return
                }
            }

            let isWorkspacePrivate = session.workspacePath.map { privacyState.isWorkspacePrivate($0) } ?? false
            let isSourcePrivate = isSessionPrivate || isWorkspacePrivate || isContainerPrivate
            candidates.append(
                Candidate(
                    session: session,
                    rawSourceLabel: rawSourceLabel,
                    activity: activity,
                    isSessionPrivate: isSessionPrivate,
                    isSourcePrivate: isSourcePrivate
                )
            )
        }

        for group in cloudProjectGroups {
            let isCloudProjPrivate = privacyState.isCloudProjectPrivate(group.key)
            for session in group.sessions {
                appendIfMatched(
                    session: session,
                    rawSourceLabel: "☁️ \(group.name)",
                    workspaceNameForMatch: group.name,
                    isContainerPrivate: isCloudProjPrivate
                )
            }
        }

        for group in workspaceGroups {
            for session in group.sessions {
                appendIfMatched(
                    session: session,
                    rawSourceLabel: group.name,
                    workspaceNameForMatch: group.name
                )
            }
        }

        for session in defaultSessions {
            appendIfMatched(
                session: session,
                rawSourceLabel: "默认",
                workspaceNameForMatch: nil
            )
        }

        if isSearching {
            let archivedPool = archiveFolders.flatMap(\.sessions) + unfiledArchivedSessions
            for session in archivedPool {
                let wsName = session.workspacePath.map { URL(fileURLWithPath: $0).lastPathComponent }
                appendIfMatched(
                    session: session,
                    rawSourceLabel: "归档",
                    workspaceNameForMatch: wsName
                )
            }
        }

        candidates.sort { lhs, rhs in
            if filter == .active {
                let lhsRank = activePriority(lhs.activity)
                let rhsRank = activePriority(rhs.activity)
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
            }
            if lhs.session.lastModifiedAt != rhs.session.lastModifiedAt {
                return lhs.session.lastModifiedAt > rhs.session.lastModifiedAt
            }
            let titleCmp = lhs.session.title.localizedCaseInsensitiveCompare(rhs.session.title)
            if titleCmp != .orderedSame {
                return titleCmp == .orderedAscending
            }
            return lhs.session.id < rhs.session.id
        }

        return candidates.map {
            SidebarFlatSessionEntry(
                session: $0.session,
                rawSourceLabel: $0.rawSourceLabel,
                isSessionPrivate: $0.isSessionPrivate,
                isSourcePrivate: $0.isSourcePrivate
            )
        }
    }

    private static func matchesFilter(
        session: SessionItem,
        filter: SidebarSessionFilter,
        activity: SessionActivity
    ) -> Bool {
        switch filter {
        case .all, .recent:
            return true
        case .generating:
            return activity == .generating
        case .active:
            return activity == .generating || activity == .waiting || activity == .ready
        case .pinned:
            return session.isPinned
        }
    }

    private static func activePriority(_ activity: SessionActivity) -> Int {
        switch activity {
        case .generating: return 0
        case .waiting: return 1
        case .ready: return 2
        case .hibernated: return 3
        case .exited: return 4
        }
    }
}
