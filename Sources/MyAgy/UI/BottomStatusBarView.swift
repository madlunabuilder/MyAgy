import AppKit

final class BottomStatusBarView: NSView {
    private let topBorder = NSView()
    private let infoLabel = NSTextField(labelWithString: "")
    private let pomodoroCapsule = PomodoroStatusCapsuleView()

    // Independent right-aligned metric slots (prevents reflow & sibling redraw flicker).
    private let metricsContainer = NSStackView()
    private let cpuTitleLabel = NSTextField(labelWithString: "CPU")
    private let cpuValueLabel = NSTextField(labelWithString: "--%")
    private let sep1Label = NSTextField(labelWithString: "|")
    private let memoryTitleLabel = NSTextField(labelWithString: "内存")
    private let memoryValueLabel = NSTextField(labelWithString: "--")
    private let sep2Label = NSTextField(labelWithString: "|")
    private let tempValueLabel = NSTextField(labelWithString: "--°C")
    private let sep3Label = NSTextField(labelWithString: "|")
    private let cliTitleLabel = NSTextField(labelWithString: "CLI")
    private let cliValueLabel = NSTextField(labelWithString: "--")

    private var cpuWidthConstraint: NSLayoutConstraint!
    private var memoryWidthConstraint: NSLayoutConstraint!
    private var tempWidthConstraint: NSLayoutConstraint!

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var alignmentTimer: Timer?
    private var minuteTimer: Timer?
    private var initialMetricsTimer: Timer?
    private var metricsTimer: Timer?

    private let metricsQueue = DispatchQueue(label: "com.myagy.system-monitor", qos: .utility)
    private let systemMonitor = SystemMonitorService()
    private var metricsStabilizer = SystemMetricsStabilizer()
    private var latestStabilizedMetrics: StabilizedSystemMetrics?
    private var isSamplingMetrics = false

    private var lastRenderedClockKey: String = ""
    private var lastRenderedPomodoroKey: String = ""
    private var lastRenderedMetricsStyleKey: String = ""
    private var lastRenderedCPUKey: String = ""
    private var lastRenderedMemoryKey: String = ""
    private var lastRenderedTempKey: String = ""
    private var lastRenderedCLIKey: String = ""
    private var lastRenderedTooltipKey: String = ""
    private var measuredMemoryTotalBytes: UInt64 = ProcessInfo.processInfo.physicalMemory

    private var cpuSlotUpdateCount: Int = 0
    private var memorySlotUpdateCount: Int = 0
    private var tempSlotUpdateCount: Int = 0
    private var cliSlotUpdateCount: Int = 0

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

    var metricsSlotValuesForTesting: (cpu: String, memory: String, temp: String, cli: String) {
        (
            cpuValueLabel.stringValue,
            memoryValueLabel.stringValue,
            tempValueLabel.stringValue,
            cliValueLabel.stringValue
        )
    }

    var metricsSlotUpdateCountsForTesting: (cpu: Int, memory: Int, temp: Int, cli: Int) {
        (cpuSlotUpdateCount, memorySlotUpdateCount, tempSlotUpdateCount, cliSlotUpdateCount)
    }

    var metricsSlotWarningStatesForTesting: (cpu: Bool, memory: Bool, temp: Bool) {
        (
            latestStabilizedMetrics?.isHighCPU ?? false,
            latestStabilizedMetrics?.isHighMemory ?? false,
            latestStabilizedMetrics?.isHighTemperature ?? false
        )
    }

    var areAllStatusFontsRegularForTesting: Bool {
        let fm = NSFontManager.shared
        let labels = [
            cpuTitleLabel, cpuValueLabel,
            memoryTitleLabel, memoryValueLabel,
            tempValueLabel,
            cliTitleLabel, cliValueLabel,
            sep1Label, sep2Label, sep3Label,
        ]
        for label in labels {
            guard let font = label.font, fm.weight(of: font) <= 5 else {
                return false
            }
        }
        let attr = infoLabel.attributedStringValue
        var allRegular = true
        attr.enumerateAttribute(.font, in: NSRange(location: 0, length: attr.length), options: []) { value, _, stop in
            if let font = value as? NSFont, fm.weight(of: font) > 5 {
                allRegular = false
                stop.pointee = true
            }
        }
        return allRegular
    }

    func applyMetricsSnapshotForTesting(_ snapshot: SystemMetricsSnapshot) {
        latestStabilizedMetrics = metricsStabilizer.process(snapshot)
        renderMetrics()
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
        lastRenderedPomodoroKey = ""
        lastRenderedMetricsStyleKey = ""
        lastRenderedCPUKey = ""
        lastRenderedMemoryKey = ""
        lastRenderedTempKey = ""
        lastRenderedCLIKey = ""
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
        let p = LunarDateFormatter.parts(for: now, timeZone: LunarDateFormatter.shanghaiTimeZone)
        let clockKey = "\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)|\(p.date)|\(p.weekday)|\(p.time)|\(p.lunar)"
        guard clockKey != lastRenderedClockKey else { return }
        lastRenderedClockKey = clockKey

        let uiRegularFont = AppFonts.ui(11, weight: .regular)
        let digitRegularFont = AppFonts.uiMonoDigit(11, weight: .regular)

        let secondaryTextAttrs: [NSAttributedString.Key: Any] = [
            .font: uiRegularFont,
            .foregroundColor: currentTheme.secondaryText,
        ]
        let secondaryDigitAttrs: [NSAttributedString.Key: Any] = [
            .font: digitRegularFont,
            .foregroundColor: currentTheme.secondaryText,
        ]
        let primaryDigitAttrs: [NSAttributedString.Key: Any] = [
            .font: digitRegularFont,
            .foregroundColor: currentTheme.primaryText,
        ]
        let accentTextAttrs: [NSAttributedString.Key: Any] = [
            .font: uiRegularFont,
            .foregroundColor: currentTheme.accentColor,
        ]

        let attr = NSMutableAttributedString()
        attr.append(NSAttributedString(string: p.date, attributes: secondaryDigitAttrs))
        attr.append(NSAttributedString(string: " \(p.weekday) ", attributes: secondaryTextAttrs))
        attr.append(NSAttributedString(string: p.time, attributes: primaryDigitAttrs))
        if !p.lunar.isEmpty {
            attr.append(NSAttributedString(string: "  ·  农历", attributes: secondaryTextAttrs))
            attr.append(NSAttributedString(string: p.lunar, attributes: accentTextAttrs))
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

        setupMetricsSlots()

        addSubview(topBorder)
        addSubview(infoLabel)
        addSubview(pomodoroCapsule)
        addSubview(metricsContainer)

        infoBeforePomodoro = infoLabel.trailingAnchor.constraint(
            lessThanOrEqualTo: pomodoroCapsule.leadingAnchor,
            constant: -10
        )
        infoBeforePomodoro.priority = .defaultHigh
        pomodoroBeforeMetrics = pomodoroCapsule.trailingAnchor.constraint(
            lessThanOrEqualTo: metricsContainer.leadingAnchor,
            constant: -10
        )
        pomodoroBeforeMetrics.priority = .defaultHigh

        NSLayoutConstraint.activate([
            topBorder.topAnchor.constraint(equalTo: topAnchor),
            topBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBorder.heightAnchor.constraint(equalToConstant: 1),

            infoLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            infoLabel.trailingAnchor.constraint(lessThanOrEqualTo: metricsContainer.leadingAnchor, constant: -12),
            infoLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            pomodoroCapsule.centerXAnchor.constraint(equalTo: centerXAnchor),
            pomodoroCapsule.centerYAnchor.constraint(equalTo: centerYAnchor),

            metricsContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            metricsContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        applyTheme(currentTheme)
    }

    private func configureMetricLabel(_ label: NSTextField, alignment: NSTextAlignment) {
        label.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = alignment
        label.lineBreakMode = .byClipping
        label.usesSingleLineMode = true
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private func makeSlotGroup(title: NSTextField, value: NSTextField) -> NSStackView {
        let group = NSStackView(views: [title, value])
        group.translatesAutoresizingMaskIntoConstraints = false
        group.orientation = .horizontal
        group.alignment = .centerY
        group.spacing = 3
        group.setHuggingPriority(.required, for: .horizontal)
        return group
    }

    private func setupMetricsSlots() {
        for titleLabel in [cpuTitleLabel, memoryTitleLabel, cliTitleLabel, sep1Label, sep2Label, sep3Label] {
            configureMetricLabel(titleLabel, alignment: .left)
        }
        for valueLabel in [cpuValueLabel, memoryValueLabel, tempValueLabel, cliValueLabel] {
            configureMetricLabel(valueLabel, alignment: .right)
        }

        cpuWidthConstraint = cpuValueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 32)
        memoryWidthConstraint = memoryValueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 56)
        tempWidthConstraint = tempValueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 32)
        NSLayoutConstraint.activate([cpuWidthConstraint, memoryWidthConstraint, tempWidthConstraint])

        let cpuGroup = makeSlotGroup(title: cpuTitleLabel, value: cpuValueLabel)
        let memoryGroup = makeSlotGroup(title: memoryTitleLabel, value: memoryValueLabel)
        let cliGroup = makeSlotGroup(title: cliTitleLabel, value: cliValueLabel)

        metricsContainer.translatesAutoresizingMaskIntoConstraints = false
        metricsContainer.orientation = .horizontal
        metricsContainer.alignment = .centerY
        metricsContainer.spacing = 6
        metricsContainer.setHuggingPriority(.required, for: .horizontal)
        metricsContainer.setContentCompressionResistancePriority(.required, for: .horizontal)

        metricsContainer.addArrangedSubview(cpuGroup)
        metricsContainer.addArrangedSubview(sep1Label)
        metricsContainer.addArrangedSubview(memoryGroup)
        metricsContainer.addArrangedSubview(sep2Label)
        metricsContainer.addArrangedSubview(tempValueLabel)
        metricsContainer.addArrangedSubview(sep3Label)
        metricsContainer.addArrangedSubview(cliGroup)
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

    private func measureWidth(_ text: String, font: NSFont) -> CGFloat {
        let width = NSAttributedString(string: text, attributes: [.font: font]).size().width
        return ceil(width) + 1.0
    }

    private func applyMetricsSlotStyleIfNeeded(totalMemoryBytes: UInt64) {
        let effectiveTotal = totalMemoryBytes > 0 ? totalMemoryBytes : measuredMemoryTotalBytes
        let styleKey = "\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)|\(effectiveTotal)"
        guard styleKey != lastRenderedMetricsStyleKey else { return }
        lastRenderedMetricsStyleKey = styleKey
        measuredMemoryTotalBytes = effectiveTotal

        let uiRegularFont = AppFonts.ui(11, weight: .regular)
        let digitRegularFont = AppFonts.uiMonoDigit(11, weight: .regular)
        let separatorColor = currentTheme.secondaryText.withAlphaComponent(0.55)

        for label in [cpuTitleLabel, memoryTitleLabel, cliTitleLabel] {
            label.font = uiRegularFont
            label.textColor = currentTheme.secondaryText
        }
        for sep in [sep1Label, sep2Label, sep3Label] {
            sep.font = uiRegularFont
            sep.textColor = separatorColor
        }
        for valueLabel in [cpuValueLabel, memoryValueLabel, tempValueLabel, cliValueLabel] {
            valueLabel.font = digitRegularFont
        }

        let cpuMinW = max(measureWidth("100%", font: digitRegularFont), measureWidth("--%", font: digitRegularFont))
        let memTemplate = SystemMonitorService.maxMemoryTemplateString(totalBytes: effectiveTotal)
        let memMinW = max(measureWidth(memTemplate, font: digitRegularFont), measureWidth("--", font: digitRegularFont))
        let tempMinW = max(measureWidth("100°C", font: digitRegularFont), measureWidth("--°C", font: digitRegularFont))

        cpuWidthConstraint.constant = cpuMinW
        memoryWidthConstraint.constant = memMinW
        tempWidthConstraint.constant = tempMinW
    }

    private func renderMetrics() {
        let totalMemBytes = latestStabilizedMetrics?.snapshot.memoryTotalBytes ?? measuredMemoryTotalBytes
        applyMetricsSlotStyleIfNeeded(totalMemoryBytes: totalMemBytes)

        let styleTag = "\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)"
        let cliValue = hasResolvedCLIVersion ? AccountService.formatCompactCLIVersion(rawCLIVersion) : "--"
        let hasCLIVersion = hasResolvedCLIVersion && AccountService.normalizedCLIVersionNumber(rawCLIVersion) != nil
        let cliTooltipLine = hasResolvedCLIVersion
            ? AccountService.formatCLIVersionLabel(rawCLIVersion)
            : "Antigravity CLI 检测中…"

        // 1. CPU Slot
        let cpuValue: String
        let cpuWarn: Bool
        let cpuPlaceholder: Bool
        if let stabilized = latestStabilizedMetrics {
            cpuValue = SystemMonitorService.formatCPU(stabilized.snapshot.cpuUsagePercent)
            cpuWarn = stabilized.isHighCPU
            cpuPlaceholder = (stabilized.snapshot.cpuUsagePercent == nil)
        } else {
            cpuValue = "--%"
            cpuWarn = false
            cpuPlaceholder = true
        }
        let cpuKey = "\(styleTag)|\(cpuValue)|\(cpuWarn)|\(cpuPlaceholder)"
        if cpuKey != lastRenderedCPUKey {
            lastRenderedCPUKey = cpuKey
            cpuValueLabel.stringValue = cpuValue
            if cpuWarn {
                cpuValueLabel.textColor = currentTheme.accentColor
            } else if cpuPlaceholder {
                cpuValueLabel.textColor = currentTheme.secondaryText
            } else {
                cpuValueLabel.textColor = currentTheme.primaryText
            }
            cpuSlotUpdateCount += 1
        }

        // 2. Memory Slot
        let memValue: String
        let memWarn: Bool
        let memPlaceholder: Bool
        if let stabilized = latestStabilizedMetrics {
            memValue = SystemMonitorService.formatMemory(
                usedBytes: stabilized.snapshot.memoryUsedBytes,
                totalBytes: stabilized.snapshot.memoryTotalBytes
            )
            memWarn = stabilized.isHighMemory
            memPlaceholder = (stabilized.snapshot.memoryTotalBytes == 0)
        } else {
            memValue = "--"
            memWarn = false
            memPlaceholder = true
        }
        let memKey = "\(styleTag)|\(memValue)|\(memWarn)|\(memPlaceholder)"
        if memKey != lastRenderedMemoryKey {
            lastRenderedMemoryKey = memKey
            memoryValueLabel.stringValue = memValue
            if memWarn {
                memoryValueLabel.textColor = currentTheme.accentColor
            } else if memPlaceholder {
                memoryValueLabel.textColor = currentTheme.secondaryText
            } else {
                memoryValueLabel.textColor = currentTheme.primaryText
            }
            memorySlotUpdateCount += 1
        }

        // 3. Temperature Slot
        let tempValue: String
        let tempWarn: Bool
        let tempPlaceholder: Bool
        if let stabilized = latestStabilizedMetrics {
            tempValue = SystemMonitorService.formatTemperature(stabilized.snapshot.temperatureCelsius)
            tempWarn = stabilized.isHighTemperature
            tempPlaceholder = (stabilized.snapshot.temperatureCelsius == nil)
        } else {
            tempValue = "--°C"
            tempWarn = false
            tempPlaceholder = true
        }
        let tempKey = "\(styleTag)|\(tempValue)|\(tempWarn)|\(tempPlaceholder)"
        if tempKey != lastRenderedTempKey {
            lastRenderedTempKey = tempKey
            tempValueLabel.stringValue = tempValue
            if tempWarn {
                tempValueLabel.textColor = currentTheme.accentColor
            } else if tempPlaceholder {
                tempValueLabel.textColor = currentTheme.secondaryText
            } else {
                tempValueLabel.textColor = currentTheme.primaryText
            }
            tempSlotUpdateCount += 1
        }

        // 4. CLI Slot
        let cliKey = "\(styleTag)|\(cliValue)|\(hasCLIVersion)"
        if cliKey != lastRenderedCLIKey {
            lastRenderedCLIKey = cliKey
            cliValueLabel.stringValue = cliValue
            cliValueLabel.textColor = hasCLIVersion ? currentTheme.primaryText : currentTheme.secondaryText
            cliSlotUpdateCount += 1
        }

        // 5. Tooltip
        let tooltip: String
        if let stabilized = latestStabilizedMetrics {
            tooltip = "\(SystemMonitorService.formatTooltip(stabilized.snapshot))\n\(cliTooltipLine)"
        } else {
            tooltip = "正在读取系统状态…\n\(cliTooltipLine)"
        }
        if tooltip != lastRenderedTooltipKey {
            lastRenderedTooltipKey = tooltip
            metricsContainer.toolTip = tooltip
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
                self.latestStabilizedMetrics = self.metricsStabilizer.process(snapshot)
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
        label.font = AppFonts.uiMonoDigit(11, weight: .regular)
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
