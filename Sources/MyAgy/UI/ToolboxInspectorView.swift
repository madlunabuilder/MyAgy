import SwiftUI

struct ToolboxInspectorView: View {
    @ObservedObject var state: RightInspectorState

    private var headerBar: some View {
        let closeSize: CGFloat = 24
        let minH: CGFloat = 50
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("工具箱")
                    .font(PanelTheme.sys(size: 15, weight: .semibold))
                    .foregroundColor(PanelTheme.text)
                Text("工作区待办 · 番茄时钟 · 汇率速查")
                    .font(PanelTheme.sys(size: 11))
                    .foregroundColor(PanelTheme.text2)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                state.onClose?()
            } label: {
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

    private var tabSegmentBar: some View {
        let containerRadius: CGFloat = 8
        let borderW: CGFloat = 1
        return HStack(spacing: 4) {
            ForEach(ToolboxTab.allCases) { tab in
                segmentButton(for: tab)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: containerRadius, style: .continuous)
                .fill(PanelTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: containerRadius, style: .continuous)
                .strokeBorder(PanelTheme.border, lineWidth: borderW)
        )
        .padding(.horizontal, PanelTheme.pad)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func segmentButton(for tab: ToolboxTab) -> some View {
        let isSelected = (state.activeToolboxTab == tab)
        let pillH: CGFloat = 28
        let pillRadius: CGFloat = 6
        let borderW: CGFloat = 0.8
        return Button {
            state.onSelectToolboxTab?(tab)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.symbolName)
                    .font(PanelTheme.sys(size: 11, weight: .medium))
                Text(tab.title)
                    .font(PanelTheme.sys(size: 12, weight: isSelected ? .semibold : .regular))
            }
            .foregroundColor(isSelected ? PanelTheme.accent : PanelTheme.text2)
            .frame(maxWidth: .infinity, minHeight: pillH, maxHeight: pillH)
            .background(
                RoundedRectangle(cornerRadius: pillRadius, style: .continuous)
                    .fill(isSelected ? PanelTheme.accentSoft : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: pillRadius, style: .continuous)
                    .strokeBorder(isSelected ? PanelTheme.accent.opacity(0.45) : Color.clear, lineWidth: borderW)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var activeTabContent: some View {
        if let container = state.toolbox {
            switch state.activeToolboxTab {
            case .todo:
                TodoToolboxView(
                    store: container.todoStore,
                    currentWorkspacePath: state.currentWorkspacePath,
                    currentWorkspaceName: state.currentWorkspaceName,
                    knownWorkspaces: state.knownWorkspaces,
                    isGlobalPrivacyEnabled: state.isGlobalPrivacyEnabled,
                    privateWorkspacePaths: state.privateWorkspacePaths
                )
            case .pomodoro:
                PomodoroToolboxView(store: container.pomodoroStore)
            case .exchangeRate:
                ExchangeRateToolboxView(store: container.exchangeRateStore)
            }
        } else {
            Color.clear
        }
    }

    var body: some View {
        let sepH: CGFloat = 1
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(PanelTheme.border).frame(height: sepH)
            tabSegmentBar
            activeTabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}
