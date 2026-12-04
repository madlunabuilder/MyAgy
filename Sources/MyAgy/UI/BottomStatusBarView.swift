import AppKit

final class BottomStatusBarView: NSView {
    private let topBorder = NSView()
    private let infoLabel = NSTextField(labelWithString: "")

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var alignmentTimer: Timer?
    private var minuteTimer: Timer?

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
        if window != nil {
            refresh()
            startMinuteAlignedTimer()
        } else {
            stopTimers()
        }
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        layer?.backgroundColor = theme.headerBackground.cgColor
        topBorder.layer?.backgroundColor = theme.borderColor.cgColor
        refresh()
    }

    func refresh() {
        let now = Date()
        let p = LunarDateFormatter.parts(for: now)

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

        addSubview(topBorder)
        addSubview(infoLabel)

        NSLayoutConstraint.activate([
            topBorder.topAnchor.constraint(equalTo: topAnchor),
            topBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBorder.heightAnchor.constraint(equalToConstant: 1),

            infoLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            infoLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            infoLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        applyTheme(currentTheme)
    }

    private func startMinuteAlignedTimer() {
        stopTimers()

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

    private func stopTimers() {
        alignmentTimer?.invalidate()
        alignmentTimer = nil
        minuteTimer?.invalidate()
        minuteTimer = nil
    }
}
