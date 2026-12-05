import SwiftUI

struct PomodoroToolboxView: View {
    @ObservedObject var store: PomodoroStore
    @State private var showSettings: Bool = false

    private var phaseAccentColor: Color {
        switch store.phase {
        case .focus: return PanelTheme.accent
        case .shortBreak: return PanelTheme.sage
        case .longBreak: return PanelTheme.amber
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                phaseSelectorRow
                timerCard
                if let banner = store.lastCompletionBanner {
                    completionBannerView(text: banner)
                }
                settingsDisclosureCard
            }
            .padding(.horizontal, PanelTheme.pad)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
    }

    // MARK: - Phase Selector

    private var phaseSelectorRow: some View {
        let phases: [PomodoroPhase] = [.focus, .shortBreak, .longBreak]
        return HStack(spacing: 6) {
            ForEach(phases, id: \.self) { p in
                phasePill(p)
            }
        }
    }

    private func phasePill(_ targetPhase: PomodoroPhase) -> some View {
        let isSelected = (store.phase == targetPhase)
        let radius: CGFloat = 7
        let borderW: CGFloat = 0.8
        let pillH: CGFloat = 26
        return Button {
            store.selectPhase(targetPhase)
        } label: {
            Text(targetPhase.displayName)
                .font(PanelTheme.sys(size: 11.5, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? phaseAccentColor : PanelTheme.text2)
                .frame(maxWidth: .infinity, minHeight: pillH, maxHeight: pillH)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(isSelected ? phaseAccentColor.opacity(0.15) : PanelTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(isSelected ? phaseAccentColor.opacity(0.45) : PanelTheme.border, lineWidth: borderW)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Main Timer Ring Card

    private var timerCard: some View {
        let ringSize: CGFloat = 176
        let strokeW: CGFloat = 9
        let borderW: CGFloat = 1
        let trimTo: CGFloat = CGFloat(store.progress)
        let statusText: String = {
            switch store.runState {
            case .idle: return "准备就绪"
            case .running: return "\(store.phase.displayName)进行中"
            case .paused: return "已暂停"
            }
        }()

        return VStack(spacing: 16) {
            ZStack {
                Circle()
                    .stroke(PanelTheme.border, style: StrokeStyle(lineWidth: strokeW, lineCap: .round))
                    .frame(width: ringSize, height: ringSize)

                Circle()
                    .trim(from: 0, to: trimTo)
                    .stroke(phaseAccentColor, style: StrokeStyle(lineWidth: strokeW, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: ringSize, height: ringSize)

                VStack(spacing: 6) {
                    Text(store.currentSnapshot.formattedTime)
                        .font(PanelTheme.sys(size: 34, weight: .semibold, design: .monospaced))
                        .foregroundColor(PanelTheme.text)
                        .monospacedDigit()

                    Text(statusText)
                        .font(PanelTheme.sys(size: 11, weight: .medium))
                        .foregroundColor(store.runState == .running ? phaseAccentColor : PanelTheme.text2)

                    Text("已完成 \(store.completedFocusRounds) 轮专注")
                        .font(PanelTheme.sys(size: 10))
                        .foregroundColor(PanelTheme.text3)
                }
            }
            .padding(.top, 8)

            controlButtonsRow
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                .fill(PanelTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                .strokeBorder(PanelTheme.border, lineWidth: borderW)
        )
    }

    private var controlButtonsRow: some View {
        let primaryH: CGFloat = 34
        let primaryRadius: CGFloat = 8
        let secondarySize: CGFloat = 34
        let isRunning = (store.runState == .running)
        let primaryTitle: String = {
            switch store.runState {
            case .idle: return "开始"
            case .running: return "暂停"
            case .paused: return "继续"
            }
        }()
        let primaryIcon = isRunning ? "pause.fill" : "play.fill"

        return HStack(spacing: 10) {
            Button {
                store.reset()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(PanelTheme.sys(size: 12.5, weight: .medium))
                    .foregroundColor(PanelTheme.text2)
                    .frame(width: secondarySize, height: secondarySize)
                    .background(
                        RoundedRectangle(cornerRadius: primaryRadius, style: .continuous)
                            .fill(PanelTheme.bg)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: primaryRadius, style: .continuous)
                            .strokeBorder(PanelTheme.border, lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)
            .help("重置当前阶段")

            Button {
                store.toggleStartPause()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: primaryIcon)
                        .font(PanelTheme.sys(size: 11.5, weight: .semibold))
                    Text(primaryTitle)
                        .font(PanelTheme.sys(size: 13, weight: .semibold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: primaryH, maxHeight: primaryH)
                .background(
                    RoundedRectangle(cornerRadius: primaryRadius, style: .continuous)
                        .fill(phaseAccentColor)
                )
            }
            .buttonStyle(.plain)

            Button {
                store.skip()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(PanelTheme.sys(size: 12, weight: .medium))
                    .foregroundColor(PanelTheme.text2)
                    .frame(width: secondarySize, height: secondarySize)
                    .background(
                        RoundedRectangle(cornerRadius: primaryRadius, style: .continuous)
                            .fill(PanelTheme.bg)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: primaryRadius, style: .continuous)
                            .strokeBorder(PanelTheme.border, lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)
            .help("跳到下一阶段")
        }
    }

    // MARK: - Completion Banner

    private func completionBannerView(text: String) -> some View {
        let radius: CGFloat = 8
        let borderW: CGFloat = 0.8
        return HStack(spacing: 8) {
            Image(systemName: "bell.badge.fill")
                .font(PanelTheme.sys(size: 12.5))
                .foregroundColor(PanelTheme.accent)
            Text(text)
                .font(PanelTheme.sys(size: 11.5, weight: .medium))
                .foregroundColor(PanelTheme.text)
                .lineLimit(2)
            Spacer()
            Button {
                store.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(PanelTheme.sys(size: 10, weight: .semibold))
                    .foregroundColor(PanelTheme.text3)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(PanelTheme.accentSoft)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(PanelTheme.accent.opacity(0.45), lineWidth: borderW)
        )
    }

    // MARK: - Collapsible Settings

    private var settingsDisclosureCard: some View {
        let borderW: CGFloat = 1
        return VStack(spacing: 0) {
            Button {
                showSettings.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(PanelTheme.sys(size: 11.5, weight: .medium))
                        .foregroundColor(PanelTheme.text2)
                    Text("时长与提示音设置")
                        .font(PanelTheme.sys(size: 12, weight: .medium))
                        .foregroundColor(PanelTheme.text)
                    Spacer()
                    Image(systemName: showSettings ? "chevron.down" : "chevron.right")
                        .font(PanelTheme.sys(size: 10, weight: .semibold))
                        .foregroundColor(PanelTheme.text3)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .buttonStyle(.plain)

            if showSettings {
                Rectangle().fill(PanelTheme.separator).frame(height: 1)

                VStack(spacing: 0) {
                    durationStepperRow(
                        title: "专注时长",
                        value: store.config.focusMinutes,
                        minVal: 1,
                        maxVal: 90,
                        step: 5
                    ) { next in
                        var cfg = store.config
                        cfg.focusMinutes = next
                        store.updateConfig(cfg)
                    }

                    Rectangle().fill(PanelTheme.separator).frame(height: 1)

                    durationStepperRow(
                        title: "短休息",
                        value: store.config.shortBreakMinutes,
                        minVal: 1,
                        maxVal: 30,
                        step: 1
                    ) { next in
                        var cfg = store.config
                        cfg.shortBreakMinutes = next
                        store.updateConfig(cfg)
                    }

                    Rectangle().fill(PanelTheme.separator).frame(height: 1)

                    durationStepperRow(
                        title: "长休息（每 4 轮）",
                        value: store.config.longBreakMinutes,
                        minVal: 1,
                        maxVal: 60,
                        step: 5
                    ) { next in
                        var cfg = store.config
                        cfg.longBreakMinutes = next
                        store.updateConfig(cfg)
                    }

                    Rectangle().fill(PanelTheme.separator).frame(height: 1)

                    soundToggleRow
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                .fill(PanelTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PanelTheme.cardRadius, style: .continuous)
                .strokeBorder(PanelTheme.border, lineWidth: borderW)
        )
    }

    private func durationStepperRow(
        title: String,
        value: Int,
        minVal: Int,
        maxVal: Int,
        step: Int,
        onUpdate: @escaping (Int) -> Void
    ) -> some View {
        let btnW: CGFloat = 26
        let btnH: CGFloat = 24
        let radius: CGFloat = 6
        return HStack {
            Text(title)
                .font(PanelTheme.sys(size: 12))
                .foregroundColor(PanelTheme.text)
            Spacer()
            HStack(spacing: 4) {
                Button {
                    onUpdate(max(minVal, value - step))
                } label: {
                    Text("−")
                        .font(PanelTheme.sys(size: 12, weight: .semibold))
                        .foregroundColor(value <= minVal ? PanelTheme.text4 : PanelTheme.text)
                        .frame(width: btnW, height: btnH)
                        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(PanelTheme.bg))
                }
                .buttonStyle(.plain)
                .disabled(value <= minVal)

                Text("\(value) 分钟")
                    .font(PanelTheme.sys(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundColor(PanelTheme.text)
                    .frame(width: 60, alignment: .center)

                Button {
                    onUpdate(min(maxVal, value + step))
                } label: {
                    Text("+")
                        .font(PanelTheme.sys(size: 12, weight: .semibold))
                        .foregroundColor(value >= maxVal ? PanelTheme.text4 : PanelTheme.text)
                        .frame(width: btnW, height: btnH)
                        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(PanelTheme.bg))
                }
                .buttonStyle(.plain)
                .disabled(value >= maxVal)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var soundToggleRow: some View {
        let isOn = store.config.soundEnabled
        let radius: CGFloat = 6
        return HStack {
            Text("到点提示音")
                .font(PanelTheme.sys(size: 12))
                .foregroundColor(PanelTheme.text)
            Spacer()
            Button {
                var cfg = store.config
                cfg.soundEnabled.toggle()
                store.updateConfig(cfg)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(PanelTheme.sys(size: 10.5))
                    Text(isOn ? "已开启" : "已静音")
                        .font(PanelTheme.sys(size: 11, weight: .medium))
                }
                .foregroundColor(isOn ? PanelTheme.accent : PanelTheme.text3)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(isOn ? PanelTheme.accentSoft : PanelTheme.bg)
                )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
