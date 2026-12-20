import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let sessionStore = SessionStore()
    private let terminalManager = TerminalSessionManager()
    private let metricsStore = TokenMetricsStore()
    private var mainWindowController: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()
        sessionStore.loadPreferencesOnly()

        let controller = MainWindowController(
            sessionStore: sessionStore,
            terminalManager: terminalManager,
            metricsStore: metricsStore
        )
        self.mainWindowController = controller
        controller.showWindow(nil)
        controller.performInitialDiscoveryAsync()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        mainWindowController?.prepareForTermination()
        terminalManager.terminateAll()
        sessionStore.flushPendingWrites()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    // MARK: - Global Menu Forwarding (works regardless of which window is key)

    @objc func openSettingsWindow(_ sender: Any?) {
        mainWindowController?.openSettingsWindow(sender)
    }

    @objc func openToolboxSettings(_ sender: Any?) {
        mainWindowController?.openToolboxSettings(sender)
    }

    @objc func toggleSidebar(_ sender: Any?) {
        mainWindowController?.toggleSidebar(sender)
    }

    @objc func toggleTokensInspector(_ sender: Any?) {
        mainWindowController?.toggleTokensInspector(sender)
    }

    // MARK: - Main Menu

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        // 1. App Menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 MyAgy", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        let settingsItem = NSMenuItem(title: "设置…", action: #selector(AppDelegate.openSettingsWindow(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出 MyAgy", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        // 2. Session Menu
        let sessionMenuItem = NSMenuItem()
        mainMenu.addItem(sessionMenuItem)
        let sessionMenu = NSMenu(title: "会话")

        sessionMenu.addItem(withTitle: "新建 AI 会话", action: #selector(MainWindowController.newAgySession(_:)), keyEquivalent: "n")

        let addDirItem = NSMenuItem(title: "添加工作区目录…", action: #selector(MainWindowController.addWorkspaceFolder(_:)), keyEquivalent: "o")
        addDirItem.keyEquivalentModifierMask = [.command, .shift]
        sessionMenu.addItem(addDirItem)

        sessionMenu.addItem(withTitle: "刷新会话与 Token 统计", action: #selector(MainWindowController.refreshDataNow(_:)), keyEquivalent: "r")

        let renameItem = NSMenuItem(title: "重命名当前会话…", action: #selector(MainWindowController.renameSelectedSession(_:)), keyEquivalent: "r")
        renameItem.keyEquivalentModifierMask = [.command, .shift]
        sessionMenu.addItem(renameItem)

        let hibernateItem = NSMenuItem(title: "休眠当前会话", action: #selector(MainWindowController.hibernateSelectedSession(_:)), keyEquivalent: "w")
        hibernateItem.keyEquivalentModifierMask = [.command, .shift]
        sessionMenu.addItem(hibernateItem)

        sessionMenu.addItem(NSMenuItem.separator())
        let sidebarItem = NSMenuItem(title: "切换侧边栏", action: #selector(AppDelegate.toggleSidebar(_:)), keyEquivalent: "b")
        sidebarItem.target = self
        sessionMenu.addItem(sidebarItem)
        let tokensItem = NSMenuItem(title: "统计", action: #selector(AppDelegate.toggleTokensInspector(_:)), keyEquivalent: "k")
        tokensItem.target = self
        sessionMenu.addItem(tokensItem)
        let toolboxItem = NSMenuItem(title: "工具箱", action: #selector(AppDelegate.openToolboxSettings(_:)), keyEquivalent: "j")
        toolboxItem.target = self
        sessionMenu.addItem(toolboxItem)
        sessionMenu.addItem(NSMenuItem.separator())

        for idx in 1...9 {
            let item = NSMenuItem(title: "切换到会话 \(idx)", action: #selector(MainWindowController.selectSessionByIndex(_:)), keyEquivalent: "\(idx)")
            item.tag = idx
            sessionMenu.addItem(item)
        }
        sessionMenuItem.submenu = sessionMenu

        // 3. Edit Menu
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        // 4. Window Menu
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }
}
