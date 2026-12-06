import Foundation

/// Lazily owns the three Toolbox stores so App startup does zero file I/O,
/// zero URLSession creation, and zero extra Timer scheduling until needed.
final class ToolboxContainer {
    let storageDirectoryURL: URL
    private let pomodoroConfigProvider: () -> PomodoroConfig
    private let onPomodoroConfigChanged: (PomodoroConfig) -> Void

    var onTodoStoreChanged: (() -> Void)?
    var onPomodoroStatusChanged: ((PomodoroStatusSnapshot) -> Void)?

    private var _todoStore: TodoStore?
    private var _pomodoroStore: PomodoroStore?
    private var _exchangeRateStore: ExchangeRateStore?

    init(
        storageDirectoryURL: URL,
        pomodoroConfigProvider: @escaping () -> PomodoroConfig,
        onPomodoroConfigChanged: @escaping (PomodoroConfig) -> Void
    ) {
        self.storageDirectoryURL = storageDirectoryURL
        self.pomodoroConfigProvider = pomodoroConfigProvider
        self.onPomodoroConfigChanged = onPomodoroConfigChanged
    }

    var todoStoreIfLoaded: TodoStore? { _todoStore }
    var pomodoroStoreIfLoaded: PomodoroStore? { _pomodoroStore }
    var exchangeRateStoreIfLoaded: ExchangeRateStore? { _exchangeRateStore }

    var todoStore: TodoStore {
        if let existing = _todoStore {
            return existing
        }
        let created = TodoStore(storageDirectoryURL: storageDirectoryURL)
        created.onDidChange = { [weak self] in
            self?.onTodoStoreChanged?()
        }
        created.ensureLoaded()
        _todoStore = created
        return created
    }

    /// Only allocates and loads `TodoStore` if `todos.json` already exists on disk.
    func loadTodoStoreIfPersisted() -> TodoStore? {
        if let existing = _todoStore {
            existing.ensureLoaded()
            return existing
        }
        guard TodoStore.hasPersistedFile(in: storageDirectoryURL) else {
            return nil
        }
        let store = todoStore
        store.ensureLoaded()
        return store
    }

    var pomodoroStore: PomodoroStore {
        if let existing = _pomodoroStore {
            return existing
        }
        let created = PomodoroStore(config: pomodoroConfigProvider())
        created.onStatusChange = { [weak self] snapshot in
            self?.onPomodoroStatusChanged?(snapshot)
        }
        created.onConfigChange = { [weak self] config in
            self?.onPomodoroConfigChanged(config)
        }
        _pomodoroStore = created
        return created
    }

    var exchangeRateStore: ExchangeRateStore {
        if let existing = _exchangeRateStore {
            return existing
        }
        let created = ExchangeRateStore(storageDirectoryURL: storageDirectoryURL)
        _exchangeRateStore = created
        return created
    }

    func handleWorkspaceRenamed(from oldPath: String, to newPath: String) {
        loadTodoStoreIfPersisted()?.handleWorkspaceRenamed(from: oldPath, to: newPath)
    }

    func handleWorkspaceRemovedOrDeleted(path: String) {
        loadTodoStoreIfPersisted()?.handleWorkspaceRemovedOrDeleted(path: path)
    }

    func setWindowVisible(_ visible: Bool) {
        _pomodoroStore?.setWindowVisible(visible)
    }

    func flushAndStopForTermination() {
        _todoStore?.flushPendingWrites()
        _pomodoroStore?.stopAllTimers()
        _exchangeRateStore?.cancelInFlight()
        _exchangeRateStore?.flushPendingWrites()
    }
}
