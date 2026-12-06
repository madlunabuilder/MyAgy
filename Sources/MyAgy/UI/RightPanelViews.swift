import AppKit
import SwiftUI

enum RightInspectorTab: Equatable {
    case tokens
    case appearance
    case toolbox
}

enum ToolboxTab: String, CaseIterable, Equatable, Identifiable {
    case todo
    case pomodoro
    case exchangeRate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .todo: return "Todo"
        case .pomodoro: return "番茄钟"
        case .exchangeRate: return "汇率"
        }
    }

    var symbolName: String {
        switch self {
        case .todo: return "checklist"
        case .pomodoro: return "timer"
        case .exchangeRate: return "arrow.left.arrow.right.circle"
        }
    }
}

struct ToolboxWorkspaceOption: Identifiable, Equatable {
    let path: String
    let name: String
    var id: String { path }
}

final class RightInspectorState: ObservableObject {
    @Published var isVisible: Bool = false
    @Published var activeTab: RightInspectorTab = .tokens
    @Published var activeToolboxTab: ToolboxTab = .todo
    @Published var currentWorkspacePath: String? = nil
    @Published var currentWorkspaceName: String? = nil
    @Published var knownWorkspaces: [ToolboxWorkspaceOption] = []
    @Published var isGlobalPrivacyEnabled: Bool = false
    @Published var privateWorkspacePaths: Set<String> = []
    @Published var presetMode: String = "custom"
    @Published var selectedThemeId: ThemeID = .claudeCode
    @Published var terminalFontSize: Int = 13
    @Published var uiFontFamily: String = ""
    @Published var uiFontSize: Int = 13
    @Published var terminalFontFamily: String = ""
    @Published var activeTheme: AppTheme = ThemeID.claudeCode.theme {
        didSet {
            PanelTheme.current = activeTheme
        }
    }

    // Lazily resolved container (intentionally NOT @Published / @ObservedObject to keep root view isolated).
    var toolbox: ToolboxContainer?

    var onClose: (() -> Void)?
    var onSelectToolboxTab: ((ToolboxTab) -> Void)?
    var onSetPresetMode: ((String) -> Void)?
    var onSelectTheme: ((ThemeID) -> Void)?
    var onAdjustFontSize: ((Int) -> Void)?
    var onSetUIFontFamily: ((String) -> Void)?
    var onAdjustUIFontSize: ((Int) -> Void)?
    var onSetTerminalFontFamily: ((String) -> Void)?
}

// MARK: - Panel Palette (Follows Active AppTheme)

enum PanelTheme {
    static var current: AppTheme = ThemeID.claudeCode.theme

    static var bg: Color         { Color(nsColor: current.sidebarBackground) }
    static var surface: Color    { Color(nsColor: current.cardBackground) }
    static var border: Color     { Color(nsColor: current.borderColor) }
    static var separator: Color  { border.opacity(0.75) }
    static var accent: Color     { Color(nsColor: current.accentColor) }
    static var accentSoft: Color { accent.opacity(0.14) }
    static var text: Color       { Color(nsColor: current.primaryText) }
    static var text2: Color      { Color(nsColor: current.secondaryText) }
    static var text3: Color      { Color(nsColor: current.secondaryText).opacity(0.65) }
    static var text4: Color      { Color(nsColor: current.idleColor) }
    static var barNeutral: Color { Color(nsColor: current.borderColor) }
    static var sage: Color       { Color(nsColor: current.runningColor) }
    static var amber: Color      { Color(nsColor: current.exitedColor) }
    static var danger: Color {
        current.isDark
            ? Color(red: 229.0 / 255.0, green: 83.0 / 255.0, blue: 75.0 / 255.0)
            : Color(red: 198.0 / 255.0, green: 59.0 / 255.0, blue: 50.0 / 255.0)
    }
    static var hover: Color      { Color(nsColor: current.primaryText).opacity(0.05) }

    static let cardRadius: CGFloat = 10
    static let innerRadius: CGFloat = 6
    static let pad: CGFloat = 16
    static let sectionGap: CGFloat = 16

    static func sys(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        let s = (size * AppFonts.scale * 2).rounded() / 2
        if design == .default, !AppFonts.uiFamily.isEmpty {
            return Font.custom(AppFonts.uiFamily, size: s).weight(weight)
        }
        return .system(size: s, weight: weight, design: design)
    }
}

// MARK: - Shared Inspector Header Bar

struct InspectorHeaderBar<Trailing: View>: View {
    let title: String
    let subtitle: String
    let onClose: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        let closeSize: CGFloat = 24
        let minH: CGFloat = 50
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PanelTheme.sys(size: 15, weight: .semibold))
                    .foregroundColor(PanelTheme.text)
                Text(subtitle)
                    .font(PanelTheme.sys(size: 11))
                    .foregroundColor(PanelTheme.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 6)

            trailing()

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(PanelTheme.sys(size: 10.5, weight: .semibold))
                    .foregroundColor(PanelTheme.text2)
                    .frame(width: closeSize, height: closeSize)
                    .background(Circle().fill(PanelTheme.surface))
                    .overlay(Circle().strokeBorder(PanelTheme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("收起面板")
        }
        .frame(minHeight: minH)
        .padding(.horizontal, PanelTheme.pad)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }
}

extension InspectorHeaderBar where Trailing == EmptyView {
    init(title: String, subtitle: String, onClose: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.onClose = onClose
        self.trailing = { EmptyView() }
    }
}

// MARK: - Root Right Inspector View

struct RightInspectorRootView: View {
    @ObservedObject var state: RightInspectorState
    let metricsStore: TokenMetricsStore

    private var themeRefreshId: String {
        "\(state.activeTheme.id.rawValue)|\(state.presetMode)|\(state.uiFontFamily)|\(state.uiFontSize)"
    }

    var body: some View {
        Group {
            if state.isVisible {
                ZStack {
                    switch state.activeTab {
                    case .tokens:
                        TokenInspectorView(store: metricsStore, onClose: { state.onClose?() })
                            .id(themeRefreshId)
                    case .appearance:
                        AppearanceInspectorView(state: state)
                    case .toolbox:
                        ToolboxInspectorView(state: state)
                            .id(themeRefreshId)
                    }
                }
                .environment(\.colorScheme, state.activeTheme.isDark ? .dark : .light)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PanelTheme.bg)
    }
}
