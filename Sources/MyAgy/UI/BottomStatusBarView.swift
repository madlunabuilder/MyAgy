import AppKit

final class BottomStatusBarView: NSView {
    private let topBorder = NSView()
    private let infoLabel = NSTextField(labelWithString: "")
    private let pomodoroCapsule = PomodoroStatusCapsuleView()
    private let metricsLabel = NSTextField(labelWithString: "")

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var alignmentTimer: Timer?
    private var minuteTimer: Timer?
    private var initialMetricsTimer: Timer?
    private var metricsTimer: Timer?

    private let metricsQueue = DispatchQueue(label: "com.myagy.system-monitor", qos: .utility)
    private let systemMonitor = SystemMonitorService()
    private var latestMetrics: SystemMetricsSnapshot?
    private var isSamplingMetrics = false
    private var lastRenderedClockKey: String = ""
    private var lastRenderedMetricsKey: String = ""
    private var lastRenderedPomodoroKey: String = ""
    private var latestPomodoroSnapshot: PomodoroStatusSnapshot?
    private var isPomodoroSuppressedByPanel: Bool = false
    private var rawCLIVersion: String?
    private var hasResolvedCLIVersion: Bool = false
    private var occlusionObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var isWindowVisible: Bool = true
    private var infoBeforePomodoro: NSLayoutConstraint!
    private var pomodoroBeforeMetrics: NSLayoutConstraint!

    var isPomodoroSpacingActiveForTesting: Bool {
        infoBeforePomodoro.isActive && pomodoroBeforeMetrics.isActive
    }

    var onWindowOcclusionChanged: ((Bool) -> Void)?
    var onPomodoroTogglePause: (() -> Void)?
    var onPomodoroCancel: (() -> Void)?
    var onPomodoroOpenPanel: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopTimers()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let obs = occlusionObserver {
            NotificationCenter.default.removeObserver(obs)
            occlusionObserver = nil
        }
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            wakeObserver = nil
        }
        if let win = window {
            isWindowVisible = win.occlusionState.contains(.visible)
            refresh()
            if isWindowVisible {
                startMinuteAlignedTimer()
                startMetricsTimers()
            } else {
                stopClockTimers()
                stopMetricsTimers()
            }
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: win,
                queue: .main
            ) { [weak self] _ in
                guard let self, let w = self.window else { return }
                let visible = w.occlusionState.contains(.visible)
                let changed = (visible != self.isWindowVisible)
                self.isWindowVisible = visible
                self.onWindowOcclusionChanged?(visible)
                if visible {
                    self.refresh()
                    if changed {
                        self.startMinuteAlignedTimer()
                        self.startMetricsTimers()
                    } else {
                        self.triggerMetricsSample()
                    }
                } else {
                    self.stopClockTimers()
                    self.stopMetricsTimers()
                }
            }
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self, self.window != nil, self.isWindowVisible else { return }
                self.refresh()
                self.startMinuteAlignedTimer()
            }
        } else {
            stopTimers()
        }
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        layer?.backgroundColor = theme.headerBackground.cgColor
        topBorder.layer?.backgroundColor = theme.borderColor.cgColor
        lastRenderedClockKey = ""
        lastRenderedMetricsKey = ""
        lastRenderedPomodoroKey = ""
        refresh()
        renderMetrics()
        renderPomodoro()
    }

    func updatePomodoro(snapshot: PomodoroStatusSnapshot?, suppressedByPanel: Bool) {
        latestPomodoroSnapshot = snapshot
        isPomodoroSuppressedByPanel = suppressedByPanel
        renderPomodoro()
    }

    func updateCLIVersion(_ rawVersion: String?) {
        if hasResolvedCLIVersion && rawCLIVersion == rawVersion { return }
        hasResolvedCLIVersion = true
        rawCLIVersion = rawVersion
        renderMetrics()
    }

    func refresh() {
        let now = Date()
        let p = LunarDateFormatter.parts(for: now)
        let clockKey = "\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)|\(p.date)|\(p.weekday)|\(p.time)|\(p.lunar)"
        guard clockKey != lastRenderedClockKey else { return }
        lastRenderedClockKey = clockKey

        let regularFont = AppFonts.uiMonoDigit(11, weight: .regular)
        let semiboldFont = AppFonts.uiMonoDigit(11, weight: .semibold)

        let secondaryAttrs: [NSAttributedString.Key: Any] = [
            .font: regularFont,
            .foregroundColor: currentTheme.secondaryText,
        ]
        let primaryAttrs: [NSAttributedString.Key: Any] = [
            .font: semiboldFont,
            .foregroundColor: currentTheme.primaryText,
        ]
        let accentAttrs: [NSAttributedString.Key: Any] = [
            .font: regularFont,
            .foregroundColor: currentTheme.accentColor,
        ]

        let attr = NSMutableAttributedString()
        attr.append(NSAttributedString(string: p.date, attributes: secondaryAttrs))
        attr.append(NSAttributedString(string: " \(p.weekday) ", attributes: secondaryAttrs))
        attr.append(NSAttributedString(string: p.time, attributes: primaryAttrs))
        if !p.lunar.isEmpty {
            attr.append(NSAttributedString(string: "  ·  农历", attributes: secondaryAttrs))
            attr.append(NSAttributedString(string: p.lunar, attributes: accentAttrs))
        }
        infoLabel.attributedStringValue = attr
    }

    // MARK: - Private

    private func setup() {
        wantsLayer = true

        topBorder.translatesAutoresizingMaskIntoConstraints = false
        topBorder.wantsLayer = true

        infoLabel.translatesAutoresizingMaskIntoConstraints = false
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        metricsLabel.translatesAutoresizingMaskIntoConstraints = false
        metricsLabel.alignment = .right
        metricsLabel.lineBreakMode = .byTruncatingHead
        metricsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        metricsLabel.setContentHuggingPriority(.required, for: .horizontal)

        pomodoroCapsule.translatesAutoresizingMaskIntoConstraints = false
        pomodoroCapsule.isHidden = true
        pomodoroCapsule.onTap = { [weak self] in
            self?.onPomodoroTogglePause?()
        }
        pomodoroCapsule.onCancel = { [weak self] in
            self?.onPomodoroCancel?()
        }
        pomodoroCapsule.onOpenPanel = { [weak self] in
            self?.onPomodoroOpenPanel?()
        }

        addSubview(topBorder)
        addSubview(infoLabel)
        addSubview(pomodoroCapsule)
        addSubview(metricsLabel)

        infoBeforePomodoro = infoLabel.trailingAnchor.constraint(
            lessThanOrEqualTo: pomodoroCapsule.leadingAnchor,
            constant: -10
        )
        infoBeforePomodoro.priority = .defaultHigh
        pomodoroBeforeMetrics = pomodoroCapsule.trailingAnchor.constraint(
            lessThanOrEqualTo: metricsLabel.leadingAnchor,
            constant: -10
        )
        pomodoroBeforeMetrics.priority = .defaultHigh

        NSLayoutConstraint.activate([
            topBorder.topAnchor.constraint(equalTo: topAnchor),
            topBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBorder.heightAnchor.constraint(equalToConstant: 1),

            infoLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            infoLabel.trailingAnchor.constraint(lessThanOrEqualTo: metricsLabel.leadingAnchor, constant: -12),
            infoLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            pomodoroCapsule.centerXAnchor.constraint(equalTo: centerXAnchor),
            pomodoroCapsule.centerYAnchor.constraint(equalTo: centerYAnchor),

            metricsLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            metricsLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        applyTheme(currentTheme)
    }

    private func renderPomodoro() {
        let shouldShow: Bool
        if let snap = latestPomodoroSnapshot, snap.isActiveSession, !isPomodoroSuppressedByPanel {
            shouldShow = true
        } else {
            shouldShow = false
        }

        infoBeforePomodoro.isActive = shouldShow
        pomodoroBeforeMetrics.isActive = shouldShow

        let key: String
        if shouldShow, let snap = latestPomodoroSnapshot {
            key = "show|\(snap.runState)|\(snap.phase.rawValue)|\(snap.formattedTime)|\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)"
        } else {
            key = "hidden"
        }
        guard key != lastRenderedPomodoroKey else { return }
        lastRenderedPomodoroKey = key

        guard shouldShow, let snap = latestPomodoroSnapshot else {
            pomodoroCapsule.isHidden = true
            return
        }
        pomodoroCapsule.isHidden = false
        pomodoroCapsule.render(snapshot: snap, theme: currentTheme)
    }

    private func renderMetrics() {
        let styleKey = "\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)"
        let cliValue = hasResolvedCLIVersion ? AccountService.formatCompactCLIVersion(rawCLIVersion) : "--"
        let hasCLIVersion = hasResolvedCLIVersion && AccountService.normalizedCLIVersionNumber(rawCLIVersion) != nil
        let cliTooltipLine = hasResolvedCLIVersion
            ? AccountService.formatCLIVersionLabel(rawCLIVersion)
            : "Antigravity CLI 检测中…"

        let regularFont = AppFonts.uiMonoDigit(11, weight: .regular)
        let semiboldFont = AppFonts.uiMonoDigit(11, weight: .semibold)
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: regularFont,
            .foregroundColor: currentTheme.secondaryText,
        ]
        let separatorAttrs: [NSAttributedString.Key: Any] = [
            .font: regularFont,
            .foregroundColor: currentTheme.secondaryText.withAlphaComponent(0.55),
        ]
        let valueAttrs: [NSAttributedString.Key: Any] = [
            .font: semiboldFont,
            .foregroundColor: currentTheme.primaryText,
        ]
        let warnValueAttrs: [NSAttributedString.Key: Any] = [
            .font: semiboldFont,
            .foregroundColor: currentTheme.accentColor,
        ]

        if let snapshot = latestMetrics {
            let cpuValue = SystemMonitorService.formatCPU(snapshot.cpuUsagePercent)
            let memValue = SystemMonitorService.formatMemory(
                usedBytes: snapshot.memoryUsedBytes,
                totalBytes: snapshot.memoryTotalBytes
            )
            let tempValue = SystemMonitorService.formatTemperature(snapshot.temperatureCelsius)
            let metricsKey = "\(styleKey)|\(cpuValue)|\(snapshot.hasHighCPU)|\(memValue)|\(snapshot.hasHighMemory)|\(tempValue)|\(snapshot.hasHighTemperature)|\(cliValue)|\(hasCLIVersion)"
            guard metricsKey != lastRenderedMetricsKey else { return }
            lastRenderedMetricsKey = metricsKey

            let attr = NSMutableAttributedString()
            attr.append(NSAttributedString(string: "CPU ", attributes: labelAttrs))
            attr.append(NSAttributedString(string: cpuValue, attributes: snapshot.hasHighCPU ? warnValueAttrs : valueAttrs))
            attr.append(NSAttributedString(string: " | ", attributes: separatorAttrs))
            attr.append(NSAttributedString(string: "内存 ", attributes: labelAttrs))
            attr.append(NSAttributedString(string: memValue, attributes: snapshot.hasHighMemory ? warnValueAttrs : valueAttrs))
            attr.append(NSAttributedString(string: " | ", attributes: separatorAttrs))
            attr.append(NSAttributedString(string: tempValue, attributes: snapshot.hasHighTemperature ? warnValueAttrs : valueAttrs))
            attr.append(NSAttributedString(string: " | ", attributes: separatorAttrs))
            attr.append(NSAttributedString(string: "CLI ", attributes: labelAttrs))
            attr.append(NSAttributedString(string: cliValue, attributes: hasCLIVersion ? valueAttrs : labelAttrs))

            metricsLabel.attributedStringValue = attr
            metricsLabel.toolTip = "\(SystemMonitorService.formatTooltip(snapshot))\n\(cliTooltipLine)"
        } else {
            let placeholderKey = "\(styleKey)|placeholder|\(cliValue)|\(hasCLIVersion)"
            guard placeholderKey != lastRenderedMetricsKey else { return }
            lastRenderedMetricsKey = placeholderKey

            let attr = NSMutableAttributedString()
            attr.append(NSAttributedString(string: "CPU --% | 内存 -- | --°C", attributes: labelAttrs))
            attr.append(NSAttributedString(string: " | ", attributes: separatorAttrs))
            attr.append(NSAttributedString(string: "CLI ", attributes: labelAttrs))
            attr.append(NSAttributedString(string: cliValue, attributes: hasCLIVersion ? valueAttrs : labelAttrs))

            metricsLabel.attributedStringValue = attr
            metricsLabel.toolTip = "正在读取系统状态…\n\(cliTooltipLine)"
        }
    }

    private func triggerMetricsSample() {
        if let win = window, !win.occlusionState.contains(.visible) {
            return
        }
        guard !isSamplingMetrics else { return }
        isSamplingMetrics = true

        let monitor = systemMonitor
        metricsQueue.async { [weak self] in
            let snapshot = monitor.sample()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isSamplingMetrics = false
                self.latestMetrics = snapshot
                self.renderMetrics()
            }
        }
    }

    private func startMetricsTimers() {
        stopMetricsTimers()

        // First call establishes CPU tick baseline + populates memory & temperature immediately.
        triggerMetricsSample()

        // Follow up briefly so CPU% shows a real delta right away rather than waiting 3s.
        let initial = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.triggerMetricsSample()
        }
        initial.tolerance = 0.05
        RunLoop.main.add(initial, forMode: .common)
        initialMetricsTimer = initial

        let repeating = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.triggerMetricsSample()
        }
        repeating.tolerance = 0.5
        RunLoop.main.add(repeating, forMode: .common)
        metricsTimer = repeating
    }

    private func stopMetricsTimers() {
        initialMetricsTimer?.invalidate()
        initialMetricsTimer = nil
        metricsTimer?.invalidate()
        metricsTimer = nil
    }

    private func startMinuteAlignedTimer() {
        stopClockTimers()

        let now = Date()
        let secondsIntoMinute = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60.0)
        let normalized = secondsIntoMinute >= 0 ? secondsIntoMinute : (secondsIntoMinute + 60.0)
        let delay = max(0.2, 60.0 - normalized + 0.05)

        let oneShot = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.refresh()
            let repeating = Timer(timeInterval: 60.0, repeats: true) { [weak self] _ in
                self?.refresh()
            }
            repeating.tolerance = 1.0
            RunLoop.main.add(repeating, forMode: .common)
            self.minuteTimer = repeating
        }
        oneShot.tolerance = 0.5
        RunLoop.main.add(oneShot, forMode: .common)
        alignmentTimer = oneShot
    }

    private func stopClockTimers() {
        alignmentTimer?.invalidate()
        alignmentTimer = nil
        minuteTimer?.invalidate()
        minuteTimer = nil
    }

    func stopTimers() {
        if let obs = occlusionObserver {
            NotificationCenter.default.removeObserver(obs)
            occlusionObserver = nil
        }
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            wakeObserver = nil
        }
        stopClockTimers()
        stopMetricsTimers()
    }
}

private final class PomodoroStatusCapsuleView: HoverClickableView {
    private let label = NSTextField(labelWithString: "")
    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var currentSnapshot: PomodoroStatusSnapshot?

    var onCancel: (() -> Void)?
    var onOpenPanel: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 9
        showsPointingHandCursor = true

        label.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hoverStateDidChange() {
        updateColors()
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        let cancelItem = NSMenuItem(title: "取消本次计时", action: #selector(handleCancel), keyEquivalent: "")
        cancelItem.target = self
        menu.addItem(cancelItem)

        let openItem = NSMenuItem(title: "打开番茄钟面板", action: #selector(handleOpenPanel), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    func render(snapshot: PomodoroStatusSnapshot, theme: AppTheme) {
        currentSnapshot = snapshot
        currentTheme = theme
        let prefix = (snapshot.runState == .paused) ? "⏸" : "🍅"
        label.stringValue = "\(prefix) \(snapshot.formattedTime)"
        let actionHint = (snapshot.runState == .paused) ? "左键继续 · 右键取消或打开面板" : "左键暂停 · 右键取消或打开面板"
        toolTip = "番茄钟（\(snapshot.phase.displayName)）· \(actionHint)"
        updateColors()
    }

    private func updateColors() {
        guard let snap = currentSnapshot else { return }
        let isRunning = (snap.runState == .running)
        label.font = AppFonts.uiMonoDigit(11, weight: isRunning ? .semibold : .regular)
        if isRunning {
            let tint: NSColor = (snap.phase == .focus) ? currentTheme.accentColor : currentTheme.runningColor
            label.textColor = tint
            layer?.backgroundColor = tint.withAlphaComponent(isHovered ? 0.22 : 0.13).cgColor
        } else {
            label.textColor = isHovered ? currentTheme.primaryText : currentTheme.secondaryText
            layer?.backgroundColor = isHovered
                ? currentTheme.primaryText.withAlphaComponent(0.08).cgColor
                : NSColor.clear.cgColor
        }
    }

    @objc private func handleCancel() {
        onCancel?()
    }

    @objc private func handleOpenPanel() {
        onOpenPanel?()
    }
}
