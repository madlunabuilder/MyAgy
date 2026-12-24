import AppKit
import Darwin
import SwiftUI

enum SettingsCategory: String, CaseIterable, Equatable, Identifiable {
    case appearance
    case terminal
    case toolbox

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appearance: return "外观与主题"
        case .terminal: return "终端与 CLI"
        case .toolbox: return "工具箱"
        }
    }

    var symbolName: String {
        switch self {
        case .appearance: return "paintbrush"
        case .terminal: return "terminal"
        case .toolbox: return "square.grid.2x2"
        }
    }
}

final class SettingsState: ObservableObject {
    @Published var selectedCategory: SettingsCategory = .appearance
    @Published var activeToolboxTab: ToolboxTab = .todo
    @Published var presetMode: String = "custom"
    @Published var selectedThemeId: ThemeID = .claudeCode
    @Published var terminalFontSize: Int = 13
    @Published var uiFontFamily: String = ""
    @Published var uiFontSize: Int = 13
    @Published var terminalFontFamily: String = ""
    @Published var terminalWidthMode: TerminalWidthMode = .full
    @Published var terminalCustomWidth: Int = TerminalWidthMode.defaultCustomWidth
    @Published var showStatusBarCPU: Bool = true
    @Published var showStatusBarMemory: Bool = true
    @Published var showStatusBarTemperature: Bool = true
    @Published var showStatusBarCLIVersion: Bool = true
    @Published var mainTerminalContainerWidth: CGFloat = 820
    @Published var fontCatalogRevision: Int = 0

    @Published var currentWorkspacePath: String? = nil
    @Published var currentWorkspaceName: String? = nil
    @Published var knownWorkspaces: [ToolboxWorkspaceOption] = []
    @Published var isGlobalPrivacyEnabled: Bool = false
    @Published var privateWorkspacePaths: Set<String> = []
    @Published var pomodoroSidebarBadge: String? = nil

    @Published var activeTheme: AppTheme = ThemeID.claudeCode.theme {
        didSet {
            PanelTheme.current = activeTheme
        }
    }

    // Lazily resolved container (intentionally NOT @Published / @ObservedObject to keep root view isolated).
    var toolbox: ToolboxContainer?

    var onSelectCategory: ((SettingsCategory) -> Void)?
    var onSelectToolboxTab: ((ToolboxTab) -> Void)?
    var onSetPresetMode: ((String) -> Void)?
    var onSelectTheme: ((ThemeID) -> Void)?
    var onAdjustFontSize: ((Int) -> Void)?
    var onSetUIFontFamily: ((String) -> Void)?
    var onAdjustUIFontSize: ((Int) -> Void)?
    var onSetTerminalFontFamily: ((String) -> Void)?
    var onSetTerminalWidthMode: ((TerminalWidthMode) -> Void)?
    var onSetTerminalCustomWidth: ((Int) -> Void)?
    var onSetShowStatusBarCPU: ((Bool) -> Void)?
    var onSetShowStatusBarMemory: ((Bool) -> Void)?
    var onSetShowStatusBarTemperature: ((Bool) -> Void)?
    var onSetShowStatusBarCLIVersion: ((Bool) -> Void)?
}

private final class SettingsPanelWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    let state: SettingsState

    private var hostingView: NSHostingView<SettingsRootView>?
    private var hasPositionedInitially: Bool = false
    private(set) var isOpen: Bool = false

    var onWindowClosed: (() -> Void)?

    var hasMountedHostingViewForTesting: Bool {
        hostingView != nil
    }

    init(state: SettingsState) {
        self.state = state

        let initialTheme = state.activeTheme
        let window = SettingsPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true
        )
        window.title = "设置"
        window.minSize = NSSize(width: 680, height: 480)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: initialTheme.isDark ? .darkAqua : .aqua)
        window.backgroundColor = initialTheme.sidebarBackground

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func open(
        category: SettingsCategory? = nil,
        toolboxTab: ToolboxTab? = nil,
        relativeTo parentWindow: NSWindow? = nil,
        activateWindow: Bool = true
    ) {
        FontCatalog.refresh()
        state.fontCatalogRevision &+= 1

        if let category {
            state.selectedCategory = category
        }
        if let toolboxTab {
            state.activeToolboxTab = toolboxTab
        }

        mountHostingViewIfNeeded()
        applyTheme(state.activeTheme)

        if let window {
            if !hasPositionedInitially {
                positionWindowInitially(window, relativeTo: parentWindow)
                hasPositionedInitially = true
            }
            isOpen = true
            if activateWindow {
                showWindow(nil)
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    func applyTheme(_ theme: AppTheme) {
        state.activeTheme = theme
        let appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        window?.appearance = appearance
        window?.backgroundColor = theme.sidebarBackground
        hostingView?.appearance = appearance
    }

    func closeSettings() {
        if let window, window.isVisible {
            window.close()
        } else if isOpen || hostingView != nil {
            teardownViewTree()
            onWindowClosed?()
        }
    }

    func windowWillClose(_ notification: Notification) {
        teardownViewTree()
        onWindowClosed?()
    }

    private func mountHostingViewIfNeeded() {
        guard hostingView == nil, let window else { return }
        let host = NSHostingView(rootView: SettingsRootView(state: state))
        host.appearance = NSAppearance(named: state.activeTheme.isDark ? .darkAqua : .aqua)
        window.contentView = host
        hostingView = host
    }

    private func teardownViewTree() {
        isOpen = false
        hostingView = nil
        window?.contentView = NSView()
        DispatchQueue.global(qos: .utility).async {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func positionWindowInitially(_ window: NSWindow, relativeTo parentWindow: NSWindow?) {
        let visibleFrame = (parentWindow?.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = window.frame.size
        if let parentFrame = parentWindow?.frame {
            var x = parentFrame.midX - size.width / 2.0 + 36.0
            var y = parentFrame.midY - size.height / 2.0
            x = min(max(x, visibleFrame.minX + 16), max(visibleFrame.minX + 16, visibleFrame.maxX - size.width - 16))
            y = min(max(y, visibleFrame.minY + 16), max(visibleFrame.minY + 16, visibleFrame.maxY - size.height - 16))
            window.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            window.center()
        }
    }
}

// MARK: - Dual-Pane Settings Root View

struct SettingsPageHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        let minH: CGFloat = 52
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PanelTheme.sys(size: 16, weight: .semibold))
                    .foregroundColor(PanelTheme.text)
                Text(subtitle)
                    .font(PanelTheme.sys(size: 11.5))
                    .foregroundColor(PanelTheme.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
        }
        .frame(minHeight: minH)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }
}

private struct SettingsSidebarRow: View {
    let category: SettingsCategory
    let isSelected: Bool
    let badgeText: String?
    let onTap: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        let rowHeight: CGFloat = 34
        let radius: CGFloat = 7
        let borderW: CGFloat = 0.8
        let iconW: CGFloat = 16

        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: category.symbolName)
                    .font(PanelTheme.sys(size: 12.5, weight: .medium))
                    .foregroundColor(isSelected ? PanelTheme.accent : PanelTheme.text2)
                    .frame(width: iconW, alignment: .center)

                Text(category.title)
                    .font(PanelTheme.sys(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? PanelTheme.accent : PanelTheme.text)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let badgeText, !badgeText.isEmpty {
                    Text(badgeText)
                        .font(PanelTheme.sys(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(PanelTheme.accent)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(isSelected ? PanelTheme.accentSoft : (isHovered ? PanelTheme.hover : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(isSelected ? PanelTheme.accent.opacity(0.42) : Color.clear, lineWidth: borderW)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct SettingsNavigationSidebar: View {
    @ObservedObject var state: SettingsState

    var body: some View {
        let sidebarW: CGFloat = 172

        VStack(alignment: .leading, spacing: 4) {
            Text("MyAgy 设置")
                .font(PanelTheme.sys(size: 11, weight: .medium))
                .foregroundColor(PanelTheme.text3)
                .padding(.horizontal, 10)
                .padding(.top, 14)
                .padding(.bottom, 6)

            ForEach(SettingsCategory.allCases) { category in
                SettingsSidebarRow(
                    category: category,
                    isSelected: state.selectedCategory == category,
                    badgeText: category == .toolbox ? state.pomodoroSidebarBadge : nil,
                    onTap: {
                        state.selectedCategory = category
                        state.onSelectCategory?(category)
                    }
                )
            }

            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10)
        .frame(width: sidebarW)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(PanelTheme.bg)
    }
}

struct SettingsRootView: View {
    @ObservedObject var state: SettingsState

    private var themeRefreshId: String {
        "\(state.activeTheme.id.rawValue)|\(state.presetMode)|\(state.uiFontFamily)|\(state.uiFontSize)"
    }

    var body: some View {
        let sepW: CGFloat = 1
        HStack(spacing: 0) {
            SettingsNavigationSidebar(state: state)
                .id(themeRefreshId)

            Rectangle()
                .fill(PanelTheme.border)
                .frame(width: sepW)

            activeDetailView
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(PanelTheme.bg)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PanelTheme.bg)
        .environment(\.colorScheme, state.activeTheme.isDark ? .dark : .light)
    }

    @ViewBuilder
    private var activeDetailView: some View {
        switch state.selectedCategory {
        case .appearance:
            AppearanceInspectorView(state: state)
        case .terminal:
            TerminalSettingsView(state: state)
        case .toolbox:
            ToolboxInspectorView(state: state)
                .id(themeRefreshId)
        }
    }
}
