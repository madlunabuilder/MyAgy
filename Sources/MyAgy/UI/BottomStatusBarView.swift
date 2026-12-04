import AppKit

final class BottomStatusBarView: NSView {
    private let topBorder = NSView()
    private let infoLabel = NSTextField(labelWithString: "")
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
    private var occlusionObserver: NSObjectProtocol?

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
        if let win = window {
            refresh()
            startMinuteAlignedTimer()
            startMetricsTimers()
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: win,
                queue: .main
            ) { [weak self] _ in
                guard let self, let w = self.window else { return }
                if w.occlusionState.contains(.visible) {
                    self.refresh()
                    self.triggerMetricsSample()
                }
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
        refresh()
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

        addSubview(topBorder)
        addSubview(infoLabel)
        addSubview(metricsLabel)

        NSLayoutConstraint.activate([
            topBorder.topAnchor.constraint(equalTo: topAnchor),
            topBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBorder.heightAnchor.constraint(equalToConstant: 1),

            infoLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            infoLabel.trailingAnchor.constraint(lessThanOrEqualTo: metricsLabel.leadingAnchor, constant: -12),
            infoLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            metricsLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            metricsLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        applyTheme(currentTheme)
    }

    private func renderMetrics() {
        let styleKey = "\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)"
        if let snapshot = latestMetrics {
            let cpuValue = SystemMonitorService.formatCPU(snapshot.cpuUsagePercent)
            let memValue = SystemMonitorService.formatMemory(
                usedBytes: snapshot.memoryUsedBytes,
                totalBytes: snapshot.memoryTotalBytes
            )
            let tempValue = SystemMonitorService.formatTemperature(snapshot.temperatureCelsius)
            let metricsKey = "\(styleKey)|\(cpuValue)|\(snapshot.hasHighCPU)|\(memValue)|\(snapshot.hasHighMemory)|\(tempValue)|\(snapshot.hasHighTemperature)"
            guard metricsKey != lastRenderedMetricsKey else { return }
            lastRenderedMetricsKey = metricsKey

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

            let attr = NSMutableAttributedString()
            attr.append(NSAttributedString(string: "CPU ", attributes: labelAttrs))
            attr.append(NSAttributedString(string: cpuValue, attributes: snapshot.hasHighCPU ? warnValueAttrs : valueAttrs))
            attr.append(NSAttributedString(string: " | ", attributes: separatorAttrs))
            attr.append(NSAttributedString(string: "内存 ", attributes: labelAttrs))
            attr.append(NSAttributedString(string: memValue, attributes: snapshot.hasHighMemory ? warnValueAttrs : valueAttrs))
            attr.append(NSAttributedString(string: " | ", attributes: separatorAttrs))
            attr.append(NSAttributedString(string: tempValue, attributes: snapshot.hasHighTemperature ? warnValueAttrs : valueAttrs))

            metricsLabel.attributedStringValue = attr
            metricsLabel.toolTip = SystemMonitorService.formatTooltip(snapshot)
        } else {
            let placeholderKey = "\(styleKey)|placeholder"
            guard placeholderKey != lastRenderedMetricsKey else { return }
            lastRenderedMetricsKey = placeholderKey

            let regularFont = AppFonts.uiMonoDigit(11, weight: .regular)
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: regularFont,
                .foregroundColor: currentTheme.secondaryText,
            ]
            metricsLabel.attributedStringValue = NSAttributedString(
                string: "CPU --% | 内存 -- | --°C",
                attributes: labelAttrs
            )
            metricsLabel.toolTip = "正在读取系统状态…"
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
        stopClockTimers()
        stopMetricsTimers()
    }
}
