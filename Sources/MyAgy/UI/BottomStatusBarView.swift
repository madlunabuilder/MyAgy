import AppKit
import QuartzCore

final class BottomStatusBarView: NSView {
    private let topBorder = NSView()
    private let infoLabel = NSTextField(labelWithString: "")
    private let pomodoroCapsule = PomodoroStatusCapsuleView()

    // Independent telemetry capsules laid out with explicit non-clipping constraints.
    private let metricsContainer = NSView()
    private let cpuPill = StatusMeterPillView(symbolName: "cpu", accessibility: "CPU")
    private let memoryPill = StatusMeterPillView(symbolName: "memorychip", accessibility: "内存")
    private let tempPill = StatusTempPillView()
    private let cliUpdatePill = StatusCLIUpdatePillView()
    private let cliPill = StatusCLIPillView()
    private var activeMetricsPillConstraints: [NSLayoutConstraint] = []
    private var displayConfig = StatusBarDisplayConfig()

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
    private var lastRenderedCLIUpdateKey: String = ""
    private var lastRenderedCLIKey: String = ""
    private var measuredMemoryTotalBytes: UInt64 = ProcessInfo.processInfo.physicalMemory

    private var cpuSlotUpdateCount: Int = 0
    private var memorySlotUpdateCount: Int = 0
    private var tempSlotUpdateCount: Int = 0
    private var cliSlotUpdateCount: Int = 0

    private var latestPomodoroSnapshot: PomodoroStatusSnapshot?
    private var isPomodoroSuppressedByPanel: Bool = false
    private var rawCLIVersion: String?
    private var hasResolvedCLIVersion: Bool = false
    private var availableCLIUpdateVersion: String?
    private var isCLIUpdateDismissed: Bool = false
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
            cpuPill.valueText,
            memoryPill.valueText,
            tempPill.valueText,
            cliPill.valueText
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

    var visibleMetricsPillCountForTesting: Int {
        [cpuPill, memoryPill, tempPill, cliUpdatePill, cliPill].filter { !$0.isHidden }.count
    }

    var cliUpdateStateForTesting: (isVisible: Bool, text: String, isBeforeCLIPill: Bool) {
        let visible = !cliUpdatePill.isHidden
        let beforeCLI = visible && !cliPill.isHidden && (cliUpdatePill.frame.maxX <= cliPill.frame.minX + 0.5)
        return (visible, cliUpdatePill.valueText, beforeCLI)
    }

    var isMetricsTimerActiveForTesting: Bool {
        metricsTimer != nil || initialMetricsTimer != nil
    }

    var metricsPillLayoutValidForTesting: Bool {
        let visiblePills: [NSView] = [cpuPill, memoryPill, tempPill, cliUpdatePill, cliPill].filter { !$0.isHidden }
        if visiblePills.isEmpty {
            return metricsContainer.isHidden && !hasAmbiguousLayout
        }
        guard visiblePills.allSatisfy({ $0.frame.width >= 36 && $0.frame.height >= 18 }) else {
            return false
        }
        for idx in 0..<(visiblePills.count - 1) {
            if visiblePills[idx].frame.maxX > visiblePills[idx + 1].frame.minX + 0.5 {
                return false
            }
        }
        return !hasAmbiguousLayout && !metricsContainer.hasAmbiguousLayout
    }

    var areMetricsLabelsCenteredForTesting: Bool {
        cpuPill.valueLabel.alignment == .center
            && memoryPill.valueLabel.alignment == .center
            && tempPill.valueLabel.alignment == .center
            && cliUpdatePill.valueLabel.alignment == .center
            && cliPill.titleLabel.alignment == .center
            && cliPill.valueLabel.alignment == .center
    }

    var areAllStatusFontsRegularForTesting: Bool {
        let fm = NSFontManager.shared
        let labels = [
            cpuPill.valueLabel,
            memoryPill.valueLabel,
            tempPill.valueLabel,
            cliUpdatePill.valueLabel,
            cliPill.titleLabel,
            cliPill.valueLabel,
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
    var onRequestCLIUpdateCheck: (() -> Void)?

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
                if displayConfig.needsSystemMetricsSampling {
                    startMetricsTimers()
                } else {
                    stopMetricsTimers()
                }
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
                        if self.displayConfig.needsSystemMetricsSampling {
                            self.startMetricsTimers()
                        } else {
                            self.stopMetricsTimers()
                        }
                    } else if self.displayConfig.needsSystemMetricsSampling {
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
        lastRenderedCLIUpdateKey = ""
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
        let versionChanged = !hasResolvedCLIVersion || rawCLIVersion != rawVersion
        hasResolvedCLIVersion = true
        rawCLIVersion = rawVersion

        var layoutChanged = false
        if let available = availableCLIUpdateVersion,
           !CLIUpdateChecker.isVersion(available, newerThan: rawVersion) {
            availableCLIUpdateVersion = nil
            layoutChanged = true
        }
        if layoutChanged {
            rebuildMetricsPillLayout()
        }
        if versionChanged || layoutChanged {
            renderMetrics()
        }
    }

    func updateAvailableCLIVersion(_ latestVersion: String?) {
        let normalized = AccountService.normalizedCLIVersionNumber(latestVersion)
        let effective: String?
        if let normalized, CLIUpdateChecker.isVersion(normalized, newerThan: rawCLIVersion) {
            effective = normalized
        } else {
            effective = nil
        }

        let wasVisible = shouldShowCLIUpdatePill
        if effective != availableCLIUpdateVersion {
            if effective != nil {
                isCLIUpdateDismissed = false
            }
            availableCLIUpdateVersion = effective
        }
        let isNowVisible = shouldShowCLIUpdatePill
        if wasVisible != isNowVisible {
            rebuildMetricsPillLayout()
        }
        renderMetrics()
    }

    private var shouldShowCLIUpdatePill: Bool {
        displayConfig.showCLIVersion && !isCLIUpdateDismissed && availableCLIUpdateVersion != nil
    }

    func updateDisplayConfig(_ config: StatusBarDisplayConfig) {
        guard config != displayConfig else { return }
        displayConfig = config
        rebuildMetricsPillLayout()
        if displayConfig.needsSystemMetricsSampling {
            if window != nil && isWindowVisible && metricsTimer == nil {
                startMetricsTimers()
            }
        } else {
            stopMetricsTimers()
        }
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

    // MARK: - Private Setup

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

        setupMetricsCluster()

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
            infoLabel.trailingAnchor.constraint(lessThanOrEqualTo: metricsContainer.leadingAnchor, constant: -10),
            infoLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            pomodoroCapsule.centerXAnchor.constraint(equalTo: centerXAnchor),
            pomodoroCapsule.centerYAnchor.constraint(equalTo: centerYAnchor),

            metricsContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            metricsContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            metricsContainer.heightAnchor.constraint(equalToConstant: 20),
        ])

        applyTheme(currentTheme)
    }

    private func setupMetricsCluster() {
        metricsContainer.translatesAutoresizingMaskIntoConstraints = false
        metricsContainer.setContentHuggingPriority(.required, for: .horizontal)
        metricsContainer.setContentCompressionResistancePriority(.required, for: .horizontal)

        for pill in [cpuPill, memoryPill, tempPill, cliUpdatePill, cliPill] {
            pill.translatesAutoresizingMaskIntoConstraints = false
            metricsContainer.addSubview(pill)
        }

        cliUpdatePill.onDismiss = { [weak self] in
            guard let self else { return }
            self.isCLIUpdateDismissed = true
            self.rebuildMetricsPillLayout()
        }
        cliUpdatePill.onRecheck = { [weak self] in
            self?.onRequestCLIUpdateCheck?()
        }

        rebuildMetricsPillLayout()
    }

    private func rebuildMetricsPillLayout() {
        NSLayoutConstraint.deactivate(activeMetricsPillConstraints)
        activeMetricsPillConstraints.removeAll(keepingCapacity: true)

        cpuPill.isHidden = !displayConfig.showCPU
        memoryPill.isHidden = !displayConfig.showMemory
        tempPill.isHidden = !displayConfig.showTemperature
        cliUpdatePill.isHidden = !shouldShowCLIUpdatePill
        cliPill.isHidden = !displayConfig.showCLIVersion

        let visiblePills: [NSView] = [cpuPill, memoryPill, tempPill, cliUpdatePill, cliPill].filter { !$0.isHidden }
        if visiblePills.isEmpty {
            metricsContainer.isHidden = true
            let collapsedW = metricsContainer.widthAnchor.constraint(equalToConstant: 0)
            activeMetricsPillConstraints = [collapsedW]
            NSLayoutConstraint.activate(activeMetricsPillConstraints)
            return
        }

        metricsContainer.isHidden = false
        let gap: CGFloat = 6
        var constraints: [NSLayoutConstraint] = []
        constraints.reserveCapacity(visiblePills.count * 3 + 1)

        var previous: NSView?
        for pill in visiblePills {
            constraints.append(pill.topAnchor.constraint(equalTo: metricsContainer.topAnchor))
            constraints.append(pill.bottomAnchor.constraint(equalTo: metricsContainer.bottomAnchor))
            if let prev = previous {
                constraints.append(pill.leadingAnchor.constraint(equalTo: prev.trailingAnchor, constant: gap))
            } else {
                constraints.append(pill.leadingAnchor.constraint(equalTo: metricsContainer.leadingAnchor))
            }
            previous = pill
        }
        if let last = visiblePills.last {
            constraints.append(last.trailingAnchor.constraint(equalTo: metricsContainer.trailingAnchor))
        }

        activeMetricsPillConstraints = constraints
        NSLayoutConstraint.activate(activeMetricsPillConstraints)
    }

    // MARK: - Rendering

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

    private func applyMetricsStyleIfNeeded(totalMemoryBytes: UInt64) {
        let effectiveTotal = totalMemoryBytes > 0 ? totalMemoryBytes : measuredMemoryTotalBytes
        let styleKey = "\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)|\(effectiveTotal)"
        guard styleKey != lastRenderedMetricsStyleKey else { return }
        lastRenderedMetricsStyleKey = styleKey
        measuredMemoryTotalBytes = effectiveTotal

        let uiRegularFont = AppFonts.ui(10.5, weight: .regular)
        let digitRegularFont = AppFonts.uiMonoDigit(10.5, weight: .regular)

        let cpuMinW = max(measureWidth("100%", font: digitRegularFont), measureWidth("--%", font: digitRegularFont))
        let memTemplate = SystemMonitorService.maxMemoryTemplateString(totalBytes: effectiveTotal)
        let memMinW = max(measureWidth(memTemplate, font: digitRegularFont), measureWidth("--", font: digitRegularFont))
        let tempMinW = max(measureWidth("100°C", font: digitRegularFont), measureWidth("--°C", font: digitRegularFont))

        cpuPill.applyTypography(digitFont: digitRegularFont, minValueWidth: cpuMinW, theme: currentTheme)
        memoryPill.applyTypography(digitFont: digitRegularFont, minValueWidth: memMinW, theme: currentTheme)
        tempPill.applyTypography(digitFont: digitRegularFont, minValueWidth: tempMinW, theme: currentTheme)
        cliUpdatePill.applyTypography(digitFont: digitRegularFont, theme: currentTheme)
        cliPill.applyTypography(titleFont: uiRegularFont, digitFont: digitRegularFont, theme: currentTheme)
    }

    private func renderMetrics() {
        let totalMemBytes = latestStabilizedMetrics?.snapshot.memoryTotalBytes ?? measuredMemoryTotalBytes
        applyMetricsStyleIfNeeded(totalMemoryBytes: totalMemBytes)

        let styleTag = "\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)"
        let cliValue = hasResolvedCLIVersion ? AccountService.formatCompactCLIVersion(rawCLIVersion) : "--"
        let hasCLIVersion = hasResolvedCLIVersion && AccountService.normalizedCLIVersionNumber(rawCLIVersion) != nil
        let cliTooltipLine = hasResolvedCLIVersion
            ? AccountService.formatCLIVersionLabel(rawCLIVersion)
            : "Antigravity CLI 检测中…"

        // 1. CPU Capsule
        let cpuValue: String
        let cpuFraction: CGFloat
        let cpuTier: StatusTelemetryTier
        let cpuPlaceholder: Bool
        let cpuTooltip: String
        if let stabilized = latestStabilizedMetrics {
            let pct = stabilized.snapshot.cpuUsagePercent
            cpuValue = SystemMonitorService.formatCPU(pct)
            cpuPlaceholder = (pct == nil)
            cpuFraction = CGFloat(max(0.0, min(100.0, pct ?? 0.0)) / 100.0)
            if stabilized.isHighCPU {
                cpuTier = .high
            } else if let pct, pct >= 60.0 {
                cpuTier = .elevated
            } else {
                cpuTier = .normal
            }
            cpuTooltip = "CPU 使用率：\(cpuValue)"
        } else {
            cpuValue = "--%"
            cpuFraction = 0
            cpuTier = .normal
            cpuPlaceholder = true
            cpuTooltip = "正在读取 CPU 状态…"
        }
        let cpuBucket = Int((cpuFraction * 24.0).rounded())
        let cpuKey = "\(styleTag)|\(cpuValue)|\(cpuBucket)|\(cpuTier.rawValue)|\(cpuPlaceholder)"
        if cpuKey != lastRenderedCPUKey {
            lastRenderedCPUKey = cpuKey
            cpuPill.render(
                value: cpuValue,
                fraction: cpuFraction,
                tier: cpuTier,
                isPlaceholder: cpuPlaceholder,
                tooltip: cpuTooltip,
                theme: currentTheme
            )
            cpuSlotUpdateCount += 1
        }

        // 2. Memory Capsule
        let memValue: String
        let memFraction: CGFloat
        let memTier: StatusTelemetryTier
        let memPlaceholder: Bool
        let memTooltip: String
        if let stabilized = latestStabilizedMetrics {
            memValue = SystemMonitorService.formatMemory(
                usedBytes: stabilized.snapshot.memoryUsedBytes,
                totalBytes: stabilized.snapshot.memoryTotalBytes
            )
            memPlaceholder = (stabilized.snapshot.memoryTotalBytes == 0)
            let pct = stabilized.snapshot.memoryUsagePercent
            memFraction = CGFloat(max(0.0, min(100.0, pct)) / 100.0)
            if stabilized.isHighMemory {
                memTier = .high
            } else if pct >= 75.0 {
                memTier = .elevated
            } else {
                memTier = .normal
            }
            let roundedPct = Int(max(0.0, min(100.0, pct.rounded())))
            memTooltip = "内存占用：\(memValue)（\(roundedPct)%）"
        } else {
            memValue = "--"
            memFraction = 0
            memTier = .normal
            memPlaceholder = true
            memTooltip = "正在读取内存状态…"
        }
        let memBucket = Int((memFraction * 24.0).rounded())
        let memKey = "\(styleTag)|\(memValue)|\(memBucket)|\(memTier.rawValue)|\(memPlaceholder)"
        if memKey != lastRenderedMemoryKey {
            lastRenderedMemoryKey = memKey
            memoryPill.render(
                value: memValue,
                fraction: memFraction,
                tier: memTier,
                isPlaceholder: memPlaceholder,
                tooltip: memTooltip,
                theme: currentTheme
            )
            memorySlotUpdateCount += 1
        }

        // 3. Temperature Capsule
        let tempValue: String
        let tempTier: StatusTelemetryTier
        let tempPlaceholder: Bool
        let tempTooltip: String
        if let stabilized = latestStabilizedMetrics {
            let c = stabilized.snapshot.temperatureCelsius
            tempValue = SystemMonitorService.formatTemperature(c)
            tempPlaceholder = (c == nil)
            if stabilized.isHighTemperature {
                tempTier = .high
            } else if let c, c >= 65.0 {
                tempTier = .elevated
            } else {
                tempTier = .normal
            }
            if let c, c.isFinite {
                let sourceSuffix = stabilized.snapshot.temperatureSource.map { "（\($0)）" } ?? ""
                tempTooltip = String(format: "温度：%.1f°C%@", c, sourceSuffix)
            } else {
                tempTooltip = "温度：暂无传感器读数"
            }
        } else {
            tempValue = "--°C"
            tempTier = .normal
            tempPlaceholder = true
            tempTooltip = "正在读取温度传感器…"
        }
        let tempKey = "\(styleTag)|\(tempValue)|\(tempTier.rawValue)|\(tempPlaceholder)"
        if tempKey != lastRenderedTempKey {
            lastRenderedTempKey = tempKey
            tempPill.render(
                value: tempValue,
                tier: tempTier,
                isPlaceholder: tempPlaceholder,
                tooltip: tempTooltip,
                theme: currentTheme
            )
            tempSlotUpdateCount += 1
        }

        // 4. CLI Update Reminder Capsule (positioned directly before CLI Version Capsule when available)
        let updateVersionText = availableCLIUpdateVersion ?? ""
        let updateKey = "\(styleTag)|\(shouldShowCLIUpdatePill)|\(cliValue)|\(updateVersionText)"
        if updateKey != lastRenderedCLIUpdateKey {
            lastRenderedCLIUpdateKey = updateKey
            if shouldShowCLIUpdatePill, let latest = availableCLIUpdateVersion {
                cliUpdatePill.render(
                    currentVersion: cliValue,
                    latestVersion: latest,
                    theme: currentTheme
                )
            }
        }

        // 5. CLI Version Capsule
        let cliKey = "\(styleTag)|\(cliValue)|\(hasCLIVersion)"
        if cliKey != lastRenderedCLIKey {
            lastRenderedCLIKey = cliKey
            cliPill.render(
                version: cliValue,
                isDetected: hasCLIVersion,
                tooltip: cliTooltipLine,
                theme: currentTheme
            )
            cliSlotUpdateCount += 1
        }
    }

    // MARK: - Sampling & Timers

    private func triggerMetricsSample() {
        guard displayConfig.needsSystemMetricsSampling else { return }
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
        cliUpdatePill.cancelPendingFeedbackTimer()
    }
}

// MARK: - Telemetry Micro-Capsule Views (Pure Lightweight AppKit)

private enum StatusTelemetryTier: Int {
    case normal = 0
    case elevated = 1
    case high = 2

    func indicatorColor(in theme: AppTheme) -> NSColor {
        switch self {
        case .normal: return theme.runningColor
        case .elevated: return theme.exitedColor
        case .high: return theme.accentColor
        }
    }

    func capsuleFill(in theme: AppTheme) -> CGColor {
        switch self {
        case .high:
            return theme.accentColor.withAlphaComponent(theme.isDark ? 0.16 : 0.12).cgColor
        case .normal, .elevated:
            return theme.cardBackground.withAlphaComponent(theme.isDark ? 0.85 : 0.78).cgColor
        }
    }

    func capsuleBorder(in theme: AppTheme) -> CGColor {
        switch self {
        case .high:
            return theme.accentColor.withAlphaComponent(0.48).cgColor
        case .normal, .elevated:
            return theme.borderColor.withAlphaComponent(theme.isDark ? 0.90 : 0.80).cgColor
        }
    }
}

private final class MicroMeterBarView: NSView {
    private let trackLayer = CALayer()
    private let fillLayer = CALayer()
    private var currentFraction: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        trackLayer.cornerRadius = 2
        fillLayer.cornerRadius = 2
        layer?.addSublayer(trackLayer)
        layer?.addSublayer(fillLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        updateLayerFrames()
    }

    func update(fraction: CGFloat, fillColor: NSColor, trackColor: NSColor) {
        currentFraction = max(0, min(1, fraction))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.backgroundColor = trackColor.cgColor
        fillLayer.backgroundColor = fillColor.cgColor
        updateLayerFrames()
        CATransaction.commit()
    }

    private func updateLayerFrames() {
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        trackLayer.frame = CGRect(x: 0, y: 0, width: w, height: h)
        let fillW: CGFloat
        if currentFraction <= 0.005 {
            fillW = 0
        } else {
            fillW = max(2.5, (w * currentFraction).rounded())
        }
        fillLayer.frame = CGRect(x: 0, y: 0, width: min(w, fillW), height: h)
    }
}

private final class StatusMeterPillView: NSView {
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .regular)

    private let iconView = NSImageView()
    private let meterBar = MicroMeterBarView()
    let valueLabel = NSTextField(labelWithString: "--")
    private var valueWidthConstraint: NSLayoutConstraint!

    var valueText: String { valueLabel.stringValue }

    init(symbolName: String, accessibility: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 0.75

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibility)?
            .withSymbolConfiguration(Self.symbolConfig)
        iconView.imageScaling = .scaleProportionallyDown

        meterBar.translatesAutoresizingMaskIntoConstraints = false

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.alignment = .center
        valueLabel.lineBreakMode = .byClipping
        valueLabel.usesSingleLineMode = true
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(meterBar)
        addSubview(valueLabel)

        valueWidthConstraint = valueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 30)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 11),
            iconView.heightAnchor.constraint(equalToConstant: 11),

            meterBar.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            meterBar.centerYAnchor.constraint(equalTo: centerYAnchor),
            meterBar.widthAnchor.constraint(equalToConstant: 22),
            meterBar.heightAnchor.constraint(equalToConstant: 4),

            valueLabel.leadingAnchor.constraint(equalTo: meterBar.trailingAnchor, constant: 5),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueWidthConstraint,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTypography(digitFont: NSFont, minValueWidth: CGFloat, theme: AppTheme) {
        valueLabel.font = digitFont
        valueWidthConstraint.constant = minValueWidth
        layer?.backgroundColor = StatusTelemetryTier.normal.capsuleFill(in: theme)
        layer?.borderColor = StatusTelemetryTier.normal.capsuleBorder(in: theme)
    }

    func render(
        value: String,
        fraction: CGFloat,
        tier: StatusTelemetryTier,
        isPlaceholder: Bool,
        tooltip: String,
        theme: AppTheme
    ) {
        valueLabel.stringValue = value
        toolTip = tooltip

        let tint = tier.indicatorColor(in: theme)
        if isPlaceholder {
            iconView.contentTintColor = theme.secondaryText.withAlphaComponent(0.75)
            valueLabel.textColor = theme.secondaryText
        } else {
            iconView.contentTintColor = (tier == .normal)
                ? theme.secondaryText
                : tint
            valueLabel.textColor = (tier == .high) ? theme.accentColor : theme.primaryText
        }

        let trackColor = theme.borderColor.withAlphaComponent(theme.isDark ? 0.9 : 0.7)
        meterBar.update(fraction: isPlaceholder ? 0 : fraction, fillColor: tint, trackColor: trackColor)
        layer?.backgroundColor = tier.capsuleFill(in: theme)
        layer?.borderColor = tier.capsuleBorder(in: theme)
    }
}

private final class StatusTempPillView: NSView {
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .regular)
    private static let normalIcon = NSImage(systemSymbolName: "thermometer.medium", accessibilityDescription: "温度")?
        .withSymbolConfiguration(symbolConfig)
    private static let highIcon = NSImage(systemSymbolName: "thermometer.high", accessibilityDescription: "高温")?
        .withSymbolConfiguration(symbolConfig)

    private let iconView = NSImageView()
    let valueLabel = NSTextField(labelWithString: "--°C")
    private var valueWidthConstraint: NSLayoutConstraint!
    private var showingHighSymbol = false

    var valueText: String { valueLabel.stringValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 0.75

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = Self.normalIcon
        iconView.imageScaling = .scaleProportionallyDown

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.alignment = .center
        valueLabel.lineBreakMode = .byClipping
        valueLabel.usesSingleLineMode = true
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(valueLabel)

        valueWidthConstraint = valueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 30)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 10),
            iconView.heightAnchor.constraint(equalToConstant: 11),

            valueLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueWidthConstraint,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTypography(digitFont: NSFont, minValueWidth: CGFloat, theme: AppTheme) {
        valueLabel.font = digitFont
        valueWidthConstraint.constant = minValueWidth
        layer?.backgroundColor = StatusTelemetryTier.normal.capsuleFill(in: theme)
        layer?.borderColor = StatusTelemetryTier.normal.capsuleBorder(in: theme)
    }

    func render(
        value: String,
        tier: StatusTelemetryTier,
        isPlaceholder: Bool,
        tooltip: String,
        theme: AppTheme
    ) {
        valueLabel.stringValue = value
        toolTip = tooltip

        let wantsHigh = (tier == .high && !isPlaceholder)
        if wantsHigh != showingHighSymbol {
            showingHighSymbol = wantsHigh
            iconView.image = wantsHigh ? (Self.highIcon ?? Self.normalIcon) : Self.normalIcon
        }

        if isPlaceholder {
            iconView.contentTintColor = theme.secondaryText.withAlphaComponent(0.75)
            valueLabel.textColor = theme.secondaryText
        } else {
            switch tier {
            case .normal:
                iconView.contentTintColor = theme.runningColor.withAlphaComponent(0.9)
                valueLabel.textColor = theme.primaryText
            case .elevated:
                iconView.contentTintColor = theme.exitedColor
                valueLabel.textColor = theme.primaryText
            case .high:
                iconView.contentTintColor = theme.accentColor
                valueLabel.textColor = theme.accentColor
            }
        }

        layer?.backgroundColor = tier.capsuleFill(in: theme)
        layer?.borderColor = tier.capsuleBorder(in: theme)
    }
}

private final class StatusCLIUpdatePillView: HoverClickableView {
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .regular)
    private static let updateIcon = NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: "有可用更新")?
        .withSymbolConfiguration(symbolConfig)
    private static let copiedIcon = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "已复制")?
        .withSymbolConfiguration(symbolConfig)

    private let iconView = NSImageView()
    let valueLabel = NSTextField(labelWithString: "")

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var latestVersion: String = ""
    private var currentVersion: String = "--"
    private var isShowingCopiedFeedback: Bool = false
    private var feedbackResetTimer: Timer?

    var onDismiss: (() -> Void)?
    var onRecheck: (() -> Void)?

    var valueText: String { valueLabel.stringValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 0.75
        showsPointingHandCursor = true

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = Self.updateIcon
        iconView.imageScaling = .scaleProportionallyDown

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.alignment = .center
        valueLabel.lineBreakMode = .byClipping
        valueLabel.usesSingleLineMode = true
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(valueLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 11),
            iconView.heightAnchor.constraint(equalToConstant: 11),

            valueLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        onTap = { [weak self] in
            self?.copyUpdateCommand()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        cancelPendingFeedbackTimer()
    }

    func cancelPendingFeedbackTimer() {
        feedbackResetTimer?.invalidate()
        feedbackResetTimer = nil
        isShowingCopiedFeedback = false
    }

    func applyTypography(digitFont: NSFont, theme: AppTheme) {
        currentTheme = theme
        valueLabel.font = digitFont
        updateAppearance()
    }

    func render(currentVersion: String, latestVersion: String, theme: AppTheme) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.currentTheme = theme
        if !isShowingCopiedFeedback {
            valueLabel.stringValue = "可更新 v\(latestVersion)"
        }
        toolTip = "Antigravity CLI 有可用更新：\(currentVersion) → v\(latestVersion)\n左键复制 agy update · 右键更多选项"
        updateAppearance()
    }

    override func hoverStateDidChange() {
        updateAppearance()
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()

        let copyItem = NSMenuItem(title: "复制更新命令 (agy update)", action: #selector(handleCopyCommand), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        let changelogItem = NSMenuItem(title: "查看 CLI 更新日志", action: #selector(handleOpenChangelog), keyEquivalent: "")
        changelogItem.target = self
        menu.addItem(changelogItem)

        menu.addItem(.separator())

        let recheckItem = NSMenuItem(title: "重新检测更新", action: #selector(handleRecheck), keyEquivalent: "")
        recheckItem.target = self
        menu.addItem(recheckItem)

        let dismissItem = NSMenuItem(title: "本次会话隐藏提醒", action: #selector(handleDismiss), keyEquivalent: "")
        dismissItem.target = self
        menu.addItem(dismissItem)

        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func updateAppearance() {
        if isShowingCopiedFeedback {
            let tint = currentTheme.runningColor
            iconView.image = Self.copiedIcon ?? Self.updateIcon
            iconView.contentTintColor = tint
            valueLabel.textColor = tint
            layer?.backgroundColor = tint.withAlphaComponent(currentTheme.isDark ? 0.18 : 0.13).cgColor
            layer?.borderColor = tint.withAlphaComponent(0.50).cgColor
            return
        }

        let tint = currentTheme.accentColor
        iconView.image = Self.updateIcon
        iconView.contentTintColor = tint
        valueLabel.textColor = tint
        let fillAlpha: CGFloat = isHovered
            ? (currentTheme.isDark ? 0.24 : 0.18)
            : (currentTheme.isDark ? 0.15 : 0.11)
        let borderAlpha: CGFloat = isHovered ? 0.68 : 0.45
        layer?.backgroundColor = tint.withAlphaComponent(fillAlpha).cgColor
        layer?.borderColor = tint.withAlphaComponent(borderAlpha).cgColor
    }

    private func copyUpdateCommand() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("agy update", forType: .string)

        feedbackResetTimer?.invalidate()
        isShowingCopiedFeedback = true
        valueLabel.stringValue = "已复制 agy update"
        updateAppearance()

        let timer = Timer(timeInterval: 1.8, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.feedbackResetTimer = nil
            self.isShowingCopiedFeedback = false
            self.valueLabel.stringValue = "可更新 v\(self.latestVersion)"
            self.updateAppearance()
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        feedbackResetTimer = timer
    }

    @objc private func handleCopyCommand() {
        copyUpdateCommand()
    }

    @objc private func handleOpenChangelog() {
        guard let url = URL(string: CLIUpdateChecker.changelogURLString) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func handleRecheck() {
        onRecheck?()
    }

    @objc private func handleDismiss() {
        onDismiss?()
    }
}

private final class StatusCLIPillView: NSView {
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 9.0, weight: .regular)

    private let iconView = NSImageView()
    let titleLabel = NSTextField(labelWithString: "CLI")
    let valueLabel = NSTextField(labelWithString: "--")

    var valueText: String { valueLabel.stringValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 0.75

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: "CLI")?
            .withSymbolConfiguration(Self.symbolConfig)
        iconView.imageScaling = .scaleProportionallyDown

        for label in [titleLabel, valueLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byClipping
            label.usesSingleLineMode = true
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        titleLabel.alignment = .center
        valueLabel.alignment = .center

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(valueLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 11),
            iconView.heightAnchor.constraint(equalToConstant: 11),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            valueLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTypography(titleFont: NSFont, digitFont: NSFont, theme: AppTheme) {
        titleLabel.font = titleFont
        valueLabel.font = digitFont
        titleLabel.textColor = theme.secondaryText
        layer?.backgroundColor = StatusTelemetryTier.normal.capsuleFill(in: theme)
        layer?.borderColor = StatusTelemetryTier.normal.capsuleBorder(in: theme)
    }

    func render(version: String, isDetected: Bool, tooltip: String, theme: AppTheme) {
        valueLabel.stringValue = version
        toolTip = tooltip
        titleLabel.textColor = theme.secondaryText
        if isDetected {
            iconView.contentTintColor = theme.runningColor
            valueLabel.textColor = theme.primaryText
            layer?.backgroundColor = StatusTelemetryTier.normal.capsuleFill(in: theme)
            layer?.borderColor = StatusTelemetryTier.normal.capsuleBorder(in: theme)
        } else {
            iconView.contentTintColor = theme.secondaryText.withAlphaComponent(0.75)
            valueLabel.textColor = theme.secondaryText
            layer?.backgroundColor = StatusTelemetryTier.normal.capsuleFill(in: theme)
            layer?.borderColor = StatusTelemetryTier.normal.capsuleBorder(in: theme)
        }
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
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.75
        showsPointingHandCursor = true

        label.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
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
        label.font = AppFonts.uiMonoDigit(10.5, weight: .regular)
        if isRunning {
            let tint: NSColor = (snap.phase == .focus) ? currentTheme.accentColor : currentTheme.runningColor
            label.textColor = tint
            layer?.backgroundColor = tint.withAlphaComponent(isHovered ? 0.22 : 0.13).cgColor
            layer?.borderColor = tint.withAlphaComponent(isHovered ? 0.55 : 0.38).cgColor
        } else {
            label.textColor = isHovered ? currentTheme.primaryText : currentTheme.secondaryText
            layer?.backgroundColor = isHovered
                ? currentTheme.primaryText.withAlphaComponent(0.08).cgColor
                : currentTheme.cardBackground.withAlphaComponent(0.6).cgColor
            layer?.borderColor = currentTheme.borderColor.withAlphaComponent(0.75).cgColor
        }
    }

    @objc private func handleCancel() {
        onCancel?()
    }

    @objc private func handleOpenPanel() {
        onOpenPanel?()
    }
}
