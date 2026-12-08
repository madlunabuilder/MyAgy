import AppKit
import SwiftUI

private struct TerminalWidthPresetButton: View {
    let mode: TerminalWidthMode
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        let radius: CGFloat = 7
        let borderW: CGFloat = 0.9
        let btnH: CGFloat = 48

        Button(action: onTap) {
            VStack(spacing: 2) {
                Text(mode.title)
                    .font(PanelTheme.sys(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? PanelTheme.accent : PanelTheme.text)
                    .lineLimit(1)
                Text(mode.subtitle)
                    .font(PanelTheme.sys(size: 10, design: .monospaced))
                    .foregroundColor(isSelected ? PanelTheme.accent.opacity(0.85) : PanelTheme.text3)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: btnH, maxHeight: btnH)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(isSelected ? PanelTheme.accentSoft : PanelTheme.bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(isSelected ? PanelTheme.accent.opacity(0.55) : PanelTheme.border, lineWidth: borderW)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct TerminalWidthViewportPreview: View {
    let containerWidth: CGFloat
    let maxContentWidth: CGFloat?
    let estimatedCols: Int

    private var widthRatio: CGFloat {
        let effectiveContainer = max(320.0, containerWidth)
        let horiz = TerminalLayoutCalculator.computeHorizontalLayout(
            containerWidth: effectiveContainer,
            maxContentWidth: maxContentWidth
        )
        return min(1.0, max(0.32, horiz.width / effectiveContainer))
    }

    var body: some View {
        let boxH: CGFloat = 56
        let outerRadius: CGFloat = 7
        let innerRadius: CGFloat = 5
        let borderW: CGFloat = 0.8
        let ratio = widthRatio

        GeometryReader { geo in
            let availableW = max(120.0, geo.size.width - 12.0)
            let innerW = max(84.0, availableW * ratio)

            ZStack {
                RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                    .fill(PanelTheme.bg)
                    .overlay(
                        RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                            .strokeBorder(PanelTheme.border, lineWidth: borderW)
                    )

                RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                    .fill(PanelTheme.accentSoft)
                    .overlay(
                        RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                            .strokeBorder(PanelTheme.accent.opacity(0.55), lineWidth: borderW)
                    )
                    .frame(width: innerW, height: boxH - 12.0)
                    .overlay(
                        HStack(spacing: 5) {
                            Text("~ $ agy")
                                .font(PanelTheme.sys(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundColor(PanelTheme.text)
                            Text("· 约 \(estimatedCols) 列")
                                .font(PanelTheme.sys(size: 10, design: .monospaced))
                                .foregroundColor(PanelTheme.accent)
                        }
                    )
            }
        }
        .frame(height: boxH)
    }
}

private struct DefaultPresetBanner: View {
    let onSwitchToCustom: () -> Void

    var body: some View {
        let radius: CGFloat = 8
        let borderW: CGFloat = 0.8
        let btnRadius: CGFloat = 5

        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .font(PanelTheme.sys(size: 12, weight: .medium))
                .foregroundColor(PanelTheme.accent)

            Text("当前处于「默认外观」模式，终端固定按铺满宽度显示")
                .font(PanelTheme.sys(size: 11.5))
                .foregroundColor(PanelTheme.text2)
                .lineLimit(2)

            Spacer(minLength: 6)

            Button(action: onSwitchToCustom) {
                Text("切回定制配置")
                    .font(PanelTheme.sys(size: 11, weight: .medium))
                    .foregroundColor(PanelTheme.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: btnRadius, style: .continuous)
                            .fill(PanelTheme.accentSoft)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: btnRadius, style: .continuous)
                            .strokeBorder(PanelTheme.accent.opacity(0.45), lineWidth: borderW)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(PanelTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(PanelTheme.border, lineWidth: borderW)
        )
    }
}

struct TerminalSettingsView: View {
    @ObservedObject var state: SettingsState

    private var isCustomMode: Bool {
        state.presetMode != "default"
    }

    private var effectiveMaxWidth: CGFloat? {
        TerminalWidthMode.resolvedMaxWidth(
            mode: state.terminalWidthMode,
            customWidth: state.terminalCustomWidth,
            presetMode: state.presetMode
        )
    }

    private var effectiveTerminalFont: NSFont {
        let family = isCustomMode ? state.terminalFontFamily : ""
        let size = isCustomMode ? state.terminalFontSize : 13
        return AppTheme.terminalFont(size: size, family: family)
    }

    private var estimatedCols: Int {
        TerminalLayoutCalculator.estimatedColumns(
            containerWidth: state.mainTerminalContainerWidth,
            maxContentWidth: effectiveMaxWidth,
            font: effectiveTerminalFont
        )
    }

    private var activeWidthSliderValue: Int {
        if let preset = state.terminalWidthMode.presetWidth {
            return preset
        }
        return state.terminalCustomWidth
    }

    private var widthSummaryLabel: String {
        if !isCustomMode || state.terminalWidthMode == .full {
            let actual = Int(max(120.0, state.mainTerminalContainerWidth - TerminalLayoutCalculator.horizontalPadding * 2.0).rounded())
            return "铺满窗口（当前 \(actual) pt）"
        }
        if let maxW = effectiveMaxWidth {
            let maxInt = Int(maxW.rounded())
            let available = state.mainTerminalContainerWidth - TerminalLayoutCalculator.horizontalPadding * 2.0
            if available > 120.0 && available < maxW {
                return "居中限宽 \(maxInt) pt（当前窗口较窄，已自适应 \(Int(available.rounded())) pt）"
            }
            return "居中限宽 · 最大 \(maxInt) pt"
        }
        return "铺满窗口"
    }

    private var sliderBinding: Binding<Double> {
        Binding<Double>(
            get: { Double(activeWidthSliderValue) },
            set: { newValue in
                let snapped = Int((newValue / 10.0).rounded()) * 10
                state.onSetTerminalCustomWidth?(snapped)
            }
        )
    }

    private var widthControlCard: some View {
        let sepH: CGFloat = 1
        let minSlider: Double = Double(TerminalWidthMode.customWidthRange.lowerBound)
        let maxSlider: Double = Double(TerminalWidthMode.customWidthRange.upperBound)
        let badgeRadius: CGFloat = 6

        return PanelSectionCard(title: "终端显示范围") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("内容最大宽度")
                            .font(PanelTheme.sys(size: 13, weight: .medium))
                            .foregroundColor(PanelTheme.text)
                        Text(widthSummaryLabel)
                            .font(PanelTheme.sys(size: 11))
                            .foregroundColor(PanelTheme.text2)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 8)

                    Text("当前约 \(estimatedCols) 列")
                        .font(PanelTheme.sys(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(PanelTheme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: badgeRadius, style: .continuous)
                                .fill(PanelTheme.accentSoft)
                        )
                }

                TerminalWidthViewportPreview(
                    containerWidth: state.mainTerminalContainerWidth,
                    maxContentWidth: effectiveMaxWidth,
                    estimatedCols: estimatedCols
                )

                HStack(spacing: 6) {
                    ForEach(TerminalWidthMode.allCases) { mode in
                        TerminalWidthPresetButton(
                            mode: mode,
                            isSelected: state.terminalWidthMode == mode,
                            onTap: { state.onSetTerminalWidthMode?(mode) }
                        )
                    }
                }

                Rectangle()
                    .fill(PanelTheme.separator)
                    .frame(height: sepH)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("自定义最大宽度")
                            .font(PanelTheme.sys(size: 12, weight: .medium))
                            .foregroundColor(PanelTheme.text2)

                        Spacer()

                        Text("\(activeWidthSliderValue) pt")
                            .font(PanelTheme.sys(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(PanelTheme.text)

                        if state.terminalWidthMode != .full {
                            Button {
                                state.onSetTerminalWidthMode?(.full)
                            } label: {
                                Text("恢复铺满")
                                    .font(PanelTheme.sys(size: 10.5, weight: .medium))
                                    .foregroundColor(PanelTheme.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 8) {
                        Text("\(TerminalWidthMode.customWidthRange.lowerBound)")
                            .font(PanelTheme.sys(size: 10, design: .monospaced))
                            .foregroundColor(PanelTheme.text3)

                        Slider(value: sliderBinding, in: minSlider...maxSlider, step: 10.0)
                            .tint(PanelTheme.accent)

                        Text("\(TerminalWidthMode.customWidthRange.upperBound)")
                            .font(PanelTheme.sys(size: 10, design: .monospaced))
                            .foregroundColor(PanelTheme.text3)
                    }
                }

                Text("启用限宽后，终端画布将水平居中并以当前主题背景色无缝填充两侧留白；当窗口窄于设定宽度时，自动回退到左右 6 pt 边距，确保不裁切内容并实时通知 agy 进程重排。")
                    .font(PanelTheme.sys(size: 10.5))
                    .foregroundColor(PanelTheme.text3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
    }

    var body: some View {
        let disabledOpacity: Double = isCustomMode ? 1.0 : 0.38
        let sepH: CGFloat = 1
        let horizPad: CGFloat = 20

        VStack(spacing: 0) {
            SettingsPageHeader(
                title: "终端与 CLI",
                subtitle: "拖动本窗口到一旁即可实时观察主窗口 agy 终端的宽窄与列数变化"
            )

            Rectangle().fill(PanelTheme.border).frame(height: sepH)

            ScrollView {
                VStack(alignment: .leading, spacing: PanelTheme.sectionGap) {
                    if !isCustomMode {
                        DefaultPresetBanner(onSwitchToCustom: {
                            state.onSetPresetMode?("custom")
                        })
                    }

                    widthControlCard
                        .opacity(disabledOpacity)
                        .allowsHitTesting(isCustomMode)
                }
                .padding(.horizontal, horizPad)
                .padding(.top, 14)
                .padding(.bottom, 20)
            }
        }
    }
}
