import Foundation

struct TodoItem: Identifiable, Codable, Equatable {
    let id: String
    var title: String
    var isCompleted: Bool
    var isPinned: Bool
    var workspacePath: String?
    let createdAt: Date
    var completedAt: Date?

    init(
        id: String = UUID().uuidString,
        title: String,
        isCompleted: Bool = false,
        isPinned: Bool = false,
        workspacePath: String? = nil,
        createdAt: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.isCompleted = isCompleted
        self.isPinned = isPinned
        self.workspacePath = TodoStore.normalizeWorkspacePath(workspacePath)
        self.createdAt = createdAt
        self.completedAt = completedAt
    }
}

enum TodoFilter: Equatable {
    case all
    case currentWorkspace
    case global
    case workspace(String)
}

final class TodoStore: ObservableObject {
    @Published private(set) var items: [TodoItem] = []
    @Published var activeFilter: TodoFilter = .all
    @Published var draftTitle: String = ""
    @Published var draftAssignToCurrentWorkspace: Bool = true
    @Published var showCompleted: Bool = false

    let storageFileURL: URL
    var onDidChange: (() -> Void)?

    private let persistenceQueue = DispatchQueue(label: "com.myagy.todo-persistence", qos: .utility)
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var hasLoaded = false
    private var pendingSaveWorkItem: DispatchWorkItem?
    private var hasDirtyWrites = false

    init(storageDirectoryURL: URL) {
        self.storageFileURL = storageDirectoryURL.appendingPathComponent("todos.json", isDirectory: false)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    static func hasPersistedFile(in storageDirectoryURL: URL) -> Bool {
        let path = storageDirectoryURL.appendingPathComponent("todos.json", isDirectory: false).path
        return FileManager.default.fileExists(atPath: path)
    }

    static func normalizeWorkspacePath(_ rawPath: String?) -> String? {
        guard let raw = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        var path = URL(fileURLWithPath: raw).standardizedFileURL.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path.isEmpty ? nil : path
    }

    func ensureLoaded() {
        guard !hasLoaded else { return }
        hasLoaded = true
        guard let data = try? Data(contentsOf: storageFileURL) else {
            items = []
            return
        }
        if let decoded = try? decoder.decode([TodoItem].self, from: data) {
            items = decoded.map { item in
                var normalized = item
                normalized.workspacePath = Self.normalizeWorkspacePath(item.workspacePath)
                return normalized
            }
        } else {
            items = []
        }
    }

    @discardableResult
    func add(title: String, workspacePath: String?) -> TodoItem? {
        ensureLoaded()
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let item = TodoItem(
            title: trimmed,
            isCompleted: false,
            isPinned: false,
            workspacePath: workspacePath,
            createdAt: Date(),
            completedAt: nil
        )
        items.insert(item, at: 0)
        markDirtyAndNotify()
        return item
    }

    func updateTitle(id: String, newTitle: String) {
        ensureLoaded()
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = items.firstIndex(where: { $0.id == id }) else {
            return
        }
        guard items[idx].title != trimmed else { return }
        items[idx].title = trimmed
        markDirtyAndNotify()
    }

    func toggleComplete(id: String) {
        ensureLoaded()
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isCompleted.toggle()
        items[idx].completedAt = items[idx].isCompleted ? Date() : nil
        markDirtyAndNotify()
    }

    func togglePin(id: String) {
        ensureLoaded()
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isPinned.toggle()
        markDirtyAndNotify()
    }

    func setWorkspace(id: String, workspacePath: String?) {
        ensureLoaded()
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let normalized = Self.normalizeWorkspacePath(workspacePath)
        guard items[idx].workspacePath != normalized else { return }
        items[idx].workspacePath = normalized
        markDirtyAndNotify()
    }

    func delete(id: String) {
        ensureLoaded()
        let before = items.count
        items.removeAll { $0.id == id }
        guard items.count != before else { return }
        markDirtyAndNotify()
    }

    func clearCompleted(currentWorkspacePath: String?) {
        ensureLoaded()
        let normalizedCurrent = Self.normalizeWorkspacePath(currentWorkspacePath)
        let before = items.count
        items.removeAll { item in
            guard item.isCompleted else { return false }
            switch activeFilter {
            case .all:
                return true
            case .currentWorkspace:
                return normalizedCurrent != nil && item.workspacePath == normalizedCurrent
            case .global:
                return item.workspacePath == nil
            case .workspace(let path):
                return item.workspacePath == Self.normalizeWorkspacePath(path)
            }
        }
        guard items.count != before else { return }
        markDirtyAndNotify()
    }

    func incompleteItems(forWorkspace workspacePath: String?) -> [TodoItem] {
        ensureLoaded()
        guard let target = Self.normalizeWorkspacePath(workspacePath) else { return [] }
        return sortIncomplete(items.filter { !$0.isCompleted && $0.workspacePath == target })
    }

    func incompleteCount(forWorkspace workspacePath: String?) -> Int {
        ensureLoaded()
        guard let target = Self.normalizeWorkspacePath(workspacePath) else { return 0 }
        return items.reduce(into: 0) { count, item in
            if !item.isCompleted && item.workspacePath == target {
                count += 1
            }
        }
    }

    func totalIncompleteCount() -> Int {
        ensureLoaded()
        return items.reduce(into: 0) { count, item in
            if !item.isCompleted {
                count += 1
            }
        }
    }

    func distinctWorkspacePaths() -> [String] {
        ensureLoaded()
        var seen = Set<String>()
        var result: [String] = []
        for item in items {
            if let path = item.workspacePath, seen.insert(path).inserted {
                result.append(path)
            }
        }
        return result.sorted {
            URL(fileURLWithPath: $0).lastPathComponent.localizedCaseInsensitiveCompare(
                URL(fileURLWithPath: $1).lastPathComponent
            ) == .orderedAscending
        }
    }

    func filteredItems(currentWorkspacePath: String?) -> (incomplete: [TodoItem], completed: [TodoItem]) {
        ensureLoaded()
        let normalizedCurrent = Self.normalizeWorkspacePath(currentWorkspacePath)
        let matching = items.filter { item in
            switch activeFilter {
            case .all:
                return true
            case .currentWorkspace:
                guard let normalizedCurrent else { return item.workspacePath == nil }
                return item.workspacePath == normalizedCurrent
            case .global:
                return item.workspacePath == nil
            case .workspace(let path):
                return item.workspacePath == Self.normalizeWorkspacePath(path)
            }
        }
        let incomplete = sortIncomplete(matching.filter { !$0.isCompleted })
        let completed = matching.filter { $0.isCompleted }.sorted { lhs, rhs in
            let lDate = lhs.completedAt ?? lhs.createdAt
            let rDate = rhs.completedAt ?? rhs.createdAt
            return lDate > rDate
        }
        return (incomplete, completed)
    }

    func handleWorkspaceRenamed(from oldPath: String, to newPath: String) {
        if !hasLoaded && !FileManager.default.fileExists(atPath: storageFileURL.path) {
            return
        }
        ensureLoaded()
        guard let normOld = Self.normalizeWorkspacePath(oldPath),
              let normNew = Self.normalizeWorkspacePath(newPath),
              normOld != normNew else {
            return
        }
        var changed = false
        for idx in items.indices {
            if items[idx].workspacePath == normOld {
                items[idx].workspacePath = normNew
                changed = true
            }
        }
        if case .workspace(let filtered) = activeFilter,
           Self.normalizeWorkspacePath(filtered) == normOld {
            activeFilter = .workspace(normNew)
        }
        if changed {
            markDirtyAndNotify()
        }
    }

    /// Never deletes Todos when a workspace is removed or deleted; downgrades them to Global (`workspacePath = nil`).
    func handleWorkspaceRemovedOrDeleted(path: String) {
        if !hasLoaded && !FileManager.default.fileExists(atPath: storageFileURL.path) {
            return
        }
        ensureLoaded()
        guard let normPath = Self.normalizeWorkspacePath(path) else { return }
        var changed = false
        for idx in items.indices {
            if items[idx].workspacePath == normPath {
                items[idx].workspacePath = nil
                changed = true
            }
        }
        if case .workspace(let filtered) = activeFilter,
           Self.normalizeWorkspacePath(filtered) == normPath {
            activeFilter = .all
        }
        if changed {
            markDirtyAndNotify()
        }
    }

    func flushPendingWrites() {
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        guard hasDirtyWrites else { return }
        let snapshot = items
        hasDirtyWrites = false
        persistenceQueue.sync {
            writeSnapshot(snapshot)
        }
    }

    // MARK: - Private

    private func sortIncomplete(_ list: [TodoItem]) -> [TodoItem] {
        list.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned && !rhs.isPinned
            }
            return lhs.createdAt > rhs.createdAt
        }
    }

    private func markDirtyAndNotify() {
        hasDirtyWrites = true
        scheduleDebouncedSave()
        onDidChange?()
    }

    private func scheduleDebouncedSave() {
        pendingSaveWorkItem?.cancel()
        let snapshot = items
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.writeSnapshot(snapshot)
            DispatchQueue.main.async { [weak self] in
                self?.hasDirtyWrites = false
            }
        }
        pendingSaveWorkItem = workItem
        persistenceQueue.asyncAfter(deadline: .now() + 0.3, execute: workItem)
    }

    private func writeSnapshot(_ snapshot: [TodoItem]) {
        do {
            let dir = storageFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try encoder.encode(snapshot)
            try data.write(to: storageFileURL, options: .atomic)
        } catch {
            // Keep in-memory state intact if disk write fails transiently
        }
    }
}
