import SwiftUI

struct TodoToolboxView: View {
    @ObservedObject var store: TodoStore
    let currentWorkspacePath: String?
    let currentWorkspaceName: String?
    let knownWorkspaces: [ToolboxWorkspaceOption]
    let isGlobalPrivacyEnabled: Bool
    let privateWorkspacePaths: Set<String>

    @State private var editingId: String? = nil
    @State private var editingText: String = ""

    private var normalizedCurrentPath: String? {
        TodoStore.normalizeWorkspacePath(currentWorkspacePath)
    }

    private func isWorkspacePathPrivate(_ path: String) -> Bool {
        if isGlobalPrivacyEnabled { return true }
        guard let normalized = TodoStore.normalizeWorkspacePath(path) else { return false }
        return privateWorkspacePaths.contains(normalized)
    }

    private func displayWorkspaceName(for path: String) -> String {
        if isWorkspacePathPrivate(path) {
            return SessionStore.privacyMask
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private var effectiveAssignPath: String? {
        guard let current = normalizedCurrentPath, store.draftAssignToCurrentWorkspace else {
            return nil
        }
        return current
    }

    private var allWorkspaceOptions: [ToolboxWorkspaceOption] {
        var map: [String: String] = [:]
        for opt in knownWorkspaces {
            if let norm = TodoStore.normalizeWorkspacePath(opt.path) {
                map[norm] = isWorkspacePathPrivate(norm) ? SessionStore.privacyMask : opt.name
            }
        }
        for path in store.distinctWorkspacePaths() where map[path] == nil {
            map[path] = displayWorkspaceName(for: path)
        }
        return map.map { ToolboxWorkspaceOption(path: $0.key, name: $0.value) }
            .sorted {
                let lhsName = URL(fileURLWithPath: $0.path).lastPathComponent
                let rhsName = URL(fileURLWithPath: $1.path).lastPathComponent
                let cmp = lhsName.localizedCaseInsensitiveCompare(rhsName)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return $0.path < $1.path
            }
    }

    var body: some View {
        let filtered = store.filteredItems(currentWorkspacePath: normalizedCurrentPath)
        VStack(spacing: 0) {
            filterBar
            quickAddCard
                .padding(.horizontal, PanelTheme.pad)
                .padding(.top, 8)
                .padding(.bottom, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if filtered.incomplete.isEmpty && filtered.completed.isEmpty {
                        emptyStateCard
                    } else {
                        ForEach(filtered.incomplete) { item in
                            todoRow(item)
                        }
                        if !filtered.completed.isEmpty {
                            completedSection(items: filtered.completed)
                        }
                    }
                }
                .padding(.horizontal, PanelTheme.pad)
                .padding(.bottom, 16)
            }
        }
        .onAppear {
            store.ensureLoaded()
            if normalizedCurrentPath == nil && store.activeFilter == .currentWorkspace {
                store.activeFilter = .global
            }
        }
        .onChange(of: normalizedCurrentPath) { _, newValue in
            if newValue == nil && store.activeFilter == .currentWorkspace {
                store.activeFilter = .global
            }
        }
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        let hPad: CGFloat = PanelTheme.pad
        let topPad: CGFloat = 6
        return HStack(spacing: 6) {
            filterPill(title: "全部", isSelected: store.activeFilter == .all) {
                store.activeFilter = .all
            }
            if normalizedCurrentPath != nil {
                filterPill(title: "当前工作区", isSelected: store.activeFilter == .currentWorkspace) {
                    store.activeFilter = .currentWorkspace
                }
            }
            filterPill(title: "全局", isSelected: store.activeFilter == .global) {
                store.activeFilter = .global
            }

            Spacer(minLength: 4)

            if !allWorkspaceOptions.isEmpty {
                workspaceFilterMenu
            }
        }
        .padding(.horizontal, hPad)
        .padding(.top, topPad)
    }

    private var workspaceFilterMenu: some View {
        let selectedWorkspaceLabel: String = {
            if case .workspace(let path) = store.activeFilter {
                return displayWorkspaceName(for: path)
            }
            return "按工作区"
        }()
        let isCustomSelected: Bool = {
            if case .workspace = store.activeFilter { return true }
            return false
        }()
        let radius: CGFloat = 6
        let borderW: CGFloat = 0.8
        return Menu {
            Button("全部工作区") {
                store.activeFilter = .all
            }
            Divider()
            ForEach(allWorkspaceOptions) { opt in
                Button(opt.name) {
                    store.activeFilter = .workspace(opt.path)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "folder")
                    .font(PanelTheme.sys(size: 10, weight: .medium))
                Text(selectedWorkspaceLabel)
                    .font(PanelTheme.sys(size: 11, weight: isCustomSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundColor(isCustomSelected ? PanelTheme.accent : PanelTheme.text2)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(isCustomSelected ? PanelTheme.accentSoft : PanelTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(isCustomSelected ? PanelTheme.accent.opacity(0.45) : PanelTheme.border, lineWidth: borderW)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        let radius: CGFloat = 6
        let borderW: CGFloat = 0.8
        return Button(action: action) {
            Text(title)
                .font(PanelTheme.sys(size: 11, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? PanelTheme.accent : PanelTheme.text2)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(isSelected ? PanelTheme.accentSoft : PanelTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(isSelected ? PanelTheme.accent.opacity(0.45) : PanelTheme.border, lineWidth: borderW)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Quick Add

    private var quickAddCard: some View {
        let borderW: CGFloat = 1
        let padH: CGFloat = 10
        let padV: CGFloat = 8
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                TextField("添加待办事项，回车确认…", text: $store.draftTitle)
                    .textFieldStyle(.plain)
                    .font(PanelTheme.sys(size: 12.5))
                    .foregroundColor(PanelTheme.text)
                    .onSubmit {
                        submitNewTodo()
                    }

                Button {
                    submitNewTodo()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(PanelTheme.sys(size: 16, weight: .medium))
                        .foregroundColor(
                            store.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? PanelTheme.text4
                                : PanelTheme.accent
                        )
                }
                .buttonStyle(.plain)
                .disabled(store.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack(spacing: 6) {
                Text("新建归属")
                    .font(PanelTheme.sys(size: 10.5))
                    .foregroundColor(PanelTheme.text3)

                if let wsName = currentWorkspaceName, normalizedCurrentPath != nil {
                    scopeToggleChip(
                        title: wsName,
                        icon: "folder",
                        isSelected: store.draftAssignToCurrentWorkspace
                    ) {
                        store.draftAssignToCurrentWorkspace = true
                    }
                    scopeToggleChip(
                        title: "全局",
                        icon: "globe",
                        isSelected: !store.draftAssignToCurrentWorkspace
                    ) {
                        store.draftAssignToCurrentWorkspace = false
                    }
                } else {
                    scopeToggleChip(title: "全局", icon: "globe", isSelected: true) {}
                }

                Spacer()
            }
        }
        .padding(.horizontal, padH)
        .padding(.vertical, padV)
        .background(
            RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                .fill(PanelTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                .strokeBorder(PanelTheme.border, lineWidth: borderW)
        )
    }

    private func scopeToggleChip(
        title: String,
        icon: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let radius: CGFloat = 5
        let borderW: CGFloat = 0.75
        return Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(PanelTheme.sys(size: 9.5, weight: .medium))
                Text(title)
                    .font(PanelTheme.sys(size: 10.5, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundColor(isSelected ? PanelTheme.accent : PanelTheme.text2)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(isSelected ? PanelTheme.accentSoft : PanelTheme.bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(isSelected ? PanelTheme.accent.opacity(0.45) : PanelTheme.border, lineWidth: borderW)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Todo Row

    private func todoRow(_ item: TodoItem) -> some View {
        let isEditing = (editingId == item.id)
        let radius: CGFloat = 8
        let borderW: CGFloat = 0.8
        let padH: CGFloat = 10
        let padV: CGFloat = 8

        return HStack(alignment: .center, spacing: 8) {
            Button {
                store.toggleComplete(id: item.id)
            } label: {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(PanelTheme.sys(size: 14.5, weight: .medium))
                    .foregroundColor(item.isCompleted ? PanelTheme.sage : PanelTheme.text3)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                if isEditing {
                    TextField("待办内容", text: $editingText)
                        .textFieldStyle(.plain)
                        .font(PanelTheme.sys(size: 12.5))
                        .foregroundColor(PanelTheme.text)
                        .onSubmit {
                            commitEdit(for: item.id)
                        }
                } else {
                    Text(item.title)
                        .font(PanelTheme.sys(size: 12.5, weight: item.isPinned && !item.isCompleted ? .medium : .regular))
                        .foregroundColor(item.isCompleted ? PanelTheme.text3 : PanelTheme.text)
                        .strikethrough(item.isCompleted, color: PanelTheme.text3)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            beginEdit(item)
                        }
                }

                todoMetaLine(item)
            }

            if isEditing {
                Button {
                    commitEdit(for: item.id)
                } label: {
                    Image(systemName: "checkmark")
                        .font(PanelTheme.sys(size: 11, weight: .semibold))
                        .foregroundColor(PanelTheme.sage)
                }
                .buttonStyle(.plain)
                .help("保存")

                Button {
                    editingId = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(PanelTheme.sys(size: 10.5, weight: .medium))
                        .foregroundColor(PanelTheme.text3)
                }
                .buttonStyle(.plain)
                .help("取消")
            } else {
                rowActions(for: item)
            }
        }
        .padding(.horizontal, padH)
        .padding(.vertical, padV)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(PanelTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    item.isPinned && !item.isCompleted ? PanelTheme.accent.opacity(0.35) : PanelTheme.border,
                    lineWidth: borderW
                )
        )
    }

    private func todoMetaLine(_ item: TodoItem) -> some View {
        let scopeLabel: String = {
            if let ws = item.workspacePath {
                return displayWorkspaceName(for: ws)
            }
            return "全局"
        }()
        let isGlobal = (item.workspacePath == nil)
        return HStack(spacing: 6) {
            HStack(spacing: 3) {
                Image(systemName: isGlobal ? "globe" : "folder")
                    .font(PanelTheme.sys(size: 9))
                Text(scopeLabel)
                    .font(PanelTheme.sys(size: 10))
                    .lineLimit(1)
            }
            .foregroundColor(isGlobal ? PanelTheme.text3 : PanelTheme.accent.opacity(0.9))

            if item.isPinned && !item.isCompleted {
                HStack(spacing: 2) {
                    Image(systemName: "pin.fill")
                        .font(PanelTheme.sys(size: 8.5))
                    Text("置顶")
                        .font(PanelTheme.sys(size: 9.5))
                }
                .foregroundColor(PanelTheme.accent)
            }
        }
    }

    private func rowActions(for item: TodoItem) -> some View {
        HStack(spacing: 5) {
            if !item.isCompleted {
                Button {
                    store.togglePin(id: item.id)
                } label: {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(PanelTheme.sys(size: 10.5))
                        .foregroundColor(item.isPinned ? PanelTheme.accent : PanelTheme.text3)
                }
                .buttonStyle(.plain)
                .help(item.isPinned ? "取消置顶" : "置顶")
            }

            Button {
                beginEdit(item)
            } label: {
                Image(systemName: "pencil")
                    .font(PanelTheme.sys(size: 10.5))
                    .foregroundColor(PanelTheme.text3)
            }
            .buttonStyle(.plain)
            .help("编辑")

            Button {
                store.delete(id: item.id)
            } label: {
                Image(systemName: "trash")
                    .font(PanelTheme.sys(size: 10.5))
                    .foregroundColor(PanelTheme.text3)
            }
            .buttonStyle(.plain)
            .help("删除")
        }
    }

    // MARK: - Completed Section & Empty State

    private func completedSection(items: [TodoItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    store.showCompleted.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: store.showCompleted ? "chevron.down" : "chevron.right")
                            .font(PanelTheme.sys(size: 9.5, weight: .semibold))
                        Text("已完成（\(items.count)）")
                            .font(PanelTheme.sys(size: 11, weight: .medium))
                    }
                    .foregroundColor(PanelTheme.text2)
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    store.clearCompleted(currentWorkspacePath: normalizedCurrentPath)
                } label: {
                    Text("清理已完成")
                        .font(PanelTheme.sys(size: 10.5, weight: .medium))
                        .foregroundColor(PanelTheme.text3)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 8)
            .padding(.horizontal, 2)

            if store.showCompleted {
                ForEach(items) { item in
                    todoRow(item)
                }
            }
        }
    }

    private var emptyStateCard: some View {
        let padV: CGFloat = 28
        return VStack(spacing: 8) {
            Image(systemName: "checklist")
                .font(PanelTheme.sys(size: 24, weight: .light))
                .foregroundColor(PanelTheme.text4)
            Text("当前筛选下暂无待办")
                .font(PanelTheme.sys(size: 12.5, weight: .medium))
                .foregroundColor(PanelTheme.text2)
            Text("在上方输入内容回车即可快速记录，工作区待办也会同步显示在终端右上角浮卡")
                .font(PanelTheme.sys(size: 11))
                .foregroundColor(PanelTheme.text3)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, padV)
    }

    // MARK: - Helpers

    private func submitNewTodo() {
        let title = store.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        _ = store.add(title: title, workspacePath: effectiveAssignPath)
        store.draftTitle = ""
    }

    private func beginEdit(_ item: TodoItem) {
        editingId = item.id
        editingText = item.title
    }

    private func commitEdit(for id: String) {
        store.updateTitle(id: id, newTitle: editingText)
        editingId = nil
    }
}
