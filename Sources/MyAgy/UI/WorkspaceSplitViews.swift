import AppKit

enum WorkspacePaneSlot: Int, Equatable {
    case primary = 0
    case secondary = 1

    var opposite: WorkspacePaneSlot {
        self == .primary ? .secondary : .primary
    }
}

enum SplitPaneFocusKeyPolicy {
    static let tabKeyCode: UInt16 = 48

    /// Intercepts plain `Tab` (without Shift/Cmd/Ctrl/Option) in split mode to switch pane focus,
    /// while leaving `Shift+Tab` (agy auto/plan mode toggle), single-pane Tab autocomplete,
    /// text-field editing, and active IME composition untouched.
    static func shouldToggleSplitPaneFocus(
        isSplitMode: Bool,
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        isEditingTextInput: Bool,
        hasMarkedText: Bool
    ) -> Bool {
        guard isSplitMode,
              keyCode == tabKeyCode,
              !isEditingTextInput,
              !hasMarkedText else {
            return false
        }
        let blockingModifiers: NSEvent.ModifierFlags = [.shift, .command, .control, .option]
        return modifierFlags.intersection(blockingModifiers).isEmpty
    }
}

struct SplitQuickPickCandidate: Equatable {
    let sessionId: String
    let title: String
    let subtitle: String
    let activity: SessionActivity
    let workspacePath: String?
}

enum SplitSessionSelectionPolicy {
    static let maxQuickPickCount = 5

    /// Strategy A:
    /// 1. If there is another non-archived, non-private live session already running in memory,
    ///    immediately pick the highest-priority live session (zero extra process/memory cost):
    ///    `.generating` < `.waiting` < `.ready`, then most recently modified.
    /// 2. Otherwise return `nil` so the secondary pane opens the lightweight Quick Split Launcher.
    static func defaultSecondarySessionId(
        excluding primarySessionId: String?,
        allSessions: [SessionItem],
        runningSessionIds: Set<String>,
        privacyState: PrivacyState,
        activityProvider: (String) -> SessionActivity
    ) -> String? {
        let candidates = allSessions.filter { session in
            guard session.id != primarySessionId,
                  !session.isArchived,
                  runningSessionIds.contains(session.id),
                  !isExplicitlyOrInheritedPrivate(session, privacyState: privacyState) else {
                return false
            }
            return true
        }
        guard !candidates.isEmpty else { return nil }

        let ranked = candidates.sorted { lhs, rhs in
            let pL = activityRank(activityProvider(lhs.id))
            let pR = activityRank(activityProvider(rhs.id))
            if pL != pR { return pL < pR }
            if lhs.lastModifiedAt != rhs.lastModifiedAt {
                return lhs.lastModifiedAt > rhs.lastModifiedAt
            }
            return lhs.id < rhs.id
        }
        return ranked.first?.id
    }

    /// Returns up to `maxCount` non-archived, non-private sessions for the secondary pane's
    /// Quick Split Launcher, excluding `primarySessionId` and explicitly/inherited private sessions.
    /// Under global privacy mode, eligible sessions remain selectable with masked titles/paths.
    static func quickPickCandidates(
        excluding primarySessionId: String?,
        allSessions: [SessionItem],
        privacyState: PrivacyState,
        activityProvider: (String) -> SessionActivity,
        maxCount: Int = maxQuickPickCount
    ) -> [SplitQuickPickCandidate] {
        guard maxCount > 0 else { return [] }
        let eligible = allSessions.filter { session in
            guard session.id != primarySessionId,
                  !session.isArchived,
                  !isExplicitlyOrInheritedPrivate(session, privacyState: privacyState) else {
                return false
            }
            return true
        }
        let sorted = eligible.sorted { lhs, rhs in
            let pL = activityRank(activityProvider(lhs.id))
            let pR = activityRank(activityProvider(rhs.id))
            if pL != pR { return pL < pR }
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.lastModifiedAt != rhs.lastModifiedAt {
                return lhs.lastModifiedAt > rhs.lastModifiedAt
            }
            return lhs.id < rhs.id
        }

        return sorted.prefix(maxCount).map { session in
            let isMasked = privacyState.isSessionPrivate(session)
            let wsLabel: String
            if isMasked {
                wsLabel = SessionStore.privacyMask
            } else if let wsPath = session.workspacePath {
                let folder = URL(fileURLWithPath: wsPath).lastPathComponent
                wsLabel = folder.isEmpty ? wsPath : folder
            } else {
                wsLabel = "未绑定目录"
            }
            let subtitle = "\(wsLabel) · \(session.relativeTimeText)"
            return SplitQuickPickCandidate(
                sessionId: session.id,
                title: isMasked ? SessionStore.privacyMask : session.title,
                subtitle: subtitle,
                activity: activityProvider(session.id),
                workspacePath: session.workspacePath
            )
        }
    }

    private static func isExplicitlyOrInheritedPrivate(_ session: SessionItem, privacyState: PrivacyState) -> Bool {
        privacyState.privateSessionIds.contains(session.id)
            || privacyState.sessionInheritedPrivacyReason(session) != nil
    }

    private static func activityRank(_ activity: SessionActivity) -> Int {
        switch activity {
        case .generating: return 0
        case .waiting: return 1
        case .ready: return 2
        case .hibernated: return 3
        case .exited: return 4
        }
    }
}

/// Pure AppKit macOS Sonoma-styled split mode toggle button paired next to `WorkspaceSidebarToggleButton`.
final class WorkspaceSplitToggleButton: HoverClickableView {
    private(set) var isSplitActive: Bool = false
    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var isPressed: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6.5
        layer?.borderWidth = 0.8
        showsPointingHandCursor = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateAccessibilityAndTooltip()
        updateSurface(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(isSplitActive: Bool, theme: AppTheme) {
        let changed = (self.isSplitActive != isSplitActive) || (currentTheme.id != theme.id)
        self.isSplitActive = isSplitActive
        currentTheme = theme
        updateAccessibilityAndTooltip()
        updateSurface(animated: changed)
        needsDisplay = true
    }

    override func hoverStateDidChange() {
        if !isHovered && isPressed {
            isPressed = false
        }
        updateSurface(animated: true)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isClickEnabled else { return }
        isPressed = true
        updateSurface(animated: false)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isClickEnabled else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        if isPressed != inside {
            isPressed = inside
            updateSurface(animated: false)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isPressed {
            isPressed = false
            updateSurface(animated: true)
            needsDisplay = true
        }
        super.mouseUp(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        isPressed = false
        super.mouseExited(with: event)
    }

    private func updateAccessibilityAndTooltip() {
        let text = isSplitActive ? "退出左右分屏" : "开启左右分屏"
        toolTip = text
        setAccessibilityLabel(text)
    }

    private func updateSurface(animated: Bool) {
        let isDark = currentTheme.isDark
        let bgColor: CGColor
        let borderColor: CGColor

        if isSplitActive {
            if isPressed {
                bgColor = currentTheme.accentColor.withAlphaComponent(isDark ? 0.26 : 0.20).cgColor
                borderColor = currentTheme.accentColor.withAlphaComponent(0.60).cgColor
            } else if isHovered {
                bgColor = currentTheme.accentColor.withAlphaComponent(isDark ? 0.20 : 0.15).cgColor
                borderColor = currentTheme.accentColor.withAlphaComponent(0.50).cgColor
            } else {
                bgColor = currentTheme.accentColor.withAlphaComponent(isDark ? 0.14 : 0.11).cgColor
                borderColor = currentTheme.accentColor.withAlphaComponent(0.36).cgColor
            }
        } else {
            if isPressed {
                bgColor = currentTheme.accentColor.withAlphaComponent(isDark ? 0.16 : 0.12).cgColor
                borderColor = currentTheme.accentColor.withAlphaComponent(0.42).cgColor
            } else if isHovered {
                bgColor = currentTheme.cardBackground.cgColor
                borderColor = currentTheme.borderColor.cgColor
            } else {
                bgColor = NSColor.clear.cgColor
                borderColor = NSColor.clear.cgColor
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(0.14)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        }
        layer?.backgroundColor = bgColor
        layer?.borderColor = borderColor
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let iconW: CGFloat = 15.0
        let iconH: CGFloat = 11.0
        let originX: CGFloat = floor((bounds.width - iconW) * 0.5) + 0.5
        let originY: CGFloat = floor((bounds.height - iconH) * 0.5) + 0.5
        let frameRect = NSRect(x: originX, y: originY, width: iconW, height: iconH)
        let cornerRadius: CGFloat = 2.5

        let isDark = currentTheme.isDark
        let accent = currentTheme.accentColor
        let strokeColor: NSColor
        if isSplitActive {
            strokeColor = accent
        } else if isPressed {
            strokeColor = accent
        } else if isHovered {
            strokeColor = currentTheme.primaryText
        } else {
            strokeColor = currentTheme.secondaryText.withAlphaComponent(isDark ? 0.92 : 0.88)
        }

        let outerPath = NSBezierPath(roundedRect: frameRect, xRadius: cornerRadius, yRadius: cornerRadius)
        let midX: CGFloat = frameRect.minX + iconW * 0.5

        NSGraphicsContext.saveGraphicsState()
        outerPath.addClip()

        if isSplitActive {
            // Both panes subtly tinted to represent active dual-terminal split
            let leftRect = NSRect(x: frameRect.minX, y: frameRect.minY, width: iconW * 0.5, height: iconH)
            let rightRect = NSRect(x: midX, y: frameRect.minY, width: iconW * 0.5, height: iconH)
            accent.withAlphaComponent(isDark ? 0.16 : 0.12).setFill()
            leftRect.fill()
            accent.withAlphaComponent(isDark ? 0.28 : 0.21).setFill()
            rightRect.fill()
        } else if isHovered || isPressed {
            // Subtle right-pane preview wash on hover hinting split creation
            let rightRect = NSRect(x: midX, y: frameRect.minY, width: iconW * 0.5, height: iconH)
            accent.withAlphaComponent(isDark ? 0.22 : 0.16).setFill()
            rightRect.fill()
        }

        // Center vertical split line
        let divider = NSBezierPath()
        divider.lineWidth = isSplitActive ? 1.25 : 1.1
        divider.move(to: NSPoint(x: midX, y: frameRect.minY + 0.4))
        divider.line(to: NSPoint(x: midX, y: frameRect.maxY - 0.4))
        if isSplitActive || isHovered || isPressed {
            strokeColor.setStroke()
        } else {
            strokeColor.withAlphaComponent(0.70).setStroke()
        }
        divider.stroke()

        NSGraphicsContext.restoreGraphicsState()

        outerPath.lineWidth = 1.2
        strokeColor.setStroke()
        outerPath.stroke()
    }
}

/// Compact pure AppKit vector header action button (Swap Panes / Close Secondary Pane).
final class WorkspaceHeaderIconButton: HoverClickableView {
    enum Kind {
        case swapPanes
        case closeSplit
    }

    private let kind: Kind
    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var isPressed: Bool = false

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6.0
        layer?.borderWidth = 0.8
        showsPointingHandCursor = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        let tip: String
        switch kind {
        case .swapPanes: tip = "互换左右会话"
        case .closeSplit: tip = "关闭右侧分屏"
        }
        toolTip = tip
        setAccessibilityLabel(tip)
        updateSurface(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        updateSurface(animated: false)
        needsDisplay = true
    }

    override func hoverStateDidChange() {
        if !isHovered && isPressed {
            isPressed = false
        }
        updateSurface(animated: true)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard isClickEnabled else { return }
        isPressed = true
        updateSurface(animated: false)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isClickEnabled else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        if isPressed != inside {
            isPressed = inside
            updateSurface(animated: false)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isPressed {
            isPressed = false
            updateSurface(animated: true)
            needsDisplay = true
        }
        super.mouseUp(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        isPressed = false
        super.mouseExited(with: event)
    }

    private func updateSurface(animated: Bool) {
        let isDark = currentTheme.isDark
        let bgColor: CGColor
        let borderColor: CGColor
        if isPressed {
            bgColor = currentTheme.accentColor.withAlphaComponent(isDark ? 0.18 : 0.14).cgColor
            borderColor = currentTheme.accentColor.withAlphaComponent(0.42).cgColor
        } else if isHovered {
            bgColor = currentTheme.cardBackground.cgColor
            borderColor = currentTheme.borderColor.cgColor
        } else {
            bgColor = NSColor.clear.cgColor
            borderColor = NSColor.clear.cgColor
        }

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(0.12)
        }
        layer?.backgroundColor = bgColor
        layer?.borderColor = borderColor
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let color: NSColor
        if isPressed {
            color = currentTheme.accentColor
        } else if isHovered {
            color = currentTheme.primaryText
        } else {
            color = currentTheme.secondaryText.withAlphaComponent(0.85)
        }
        color.setStroke()

        let cx: CGFloat = bounds.midX
        let cy: CGFloat = bounds.midY

        switch kind {
        case .swapPanes:
            // Two sleek opposing arrows (⇄)
            let p = NSBezierPath()
            p.lineWidth = 1.25
            p.lineCapStyle = .round
            p.lineJoinStyle = .round

            // Top right-pointing arrow
            let topY: CGFloat = cy + 2.2
            p.move(to: NSPoint(x: cx - 4.5, y: topY))
            p.line(to: NSPoint(x: cx + 4.5, y: topY))
            p.move(to: NSPoint(x: cx + 2.1, y: topY + 2.1))
            p.line(to: NSPoint(x: cx + 4.5, y: topY))
            p.line(to: NSPoint(x: cx + 2.1, y: topY - 2.1))

            // Bottom left-pointing arrow
            let botY: CGFloat = cy - 2.2
            p.move(to: NSPoint(x: cx + 4.5, y: botY))
            p.line(to: NSPoint(x: cx - 4.5, y: botY))
            p.move(to: NSPoint(x: cx - 2.1, y: botY + 2.1))
            p.line(to: NSPoint(x: cx - 4.5, y: botY))
            p.line(to: NSPoint(x: cx - 2.1, y: botY - 2.1))
            p.stroke()

        case .closeSplit:
            let r: CGFloat = 3.6
            let p = NSBezierPath()
            p.lineWidth = 1.3
            p.lineCapStyle = .round
            p.move(to: NSPoint(x: cx - r, y: cy - r))
            p.line(to: NSPoint(x: cx + r, y: cy + r))
            p.move(to: NSPoint(x: cx - r, y: cy + r))
            p.line(to: NSPoint(x: cx + r, y: cy - r))
            p.stroke()
        }
    }
}

/// Canvas-gutter vertical split view hosting left/right rounded terminal cards with double-click-to-equalize.
final class WorkspaceSplitView: NSSplitView {
    private var themedCanvasColor: NSColor = ThemeID.claudeCode.theme.sidebarBackground
    var onDividerDoubleClicked: (() -> Void)?

    override var dividerThickness: CGFloat { 8.0 }

    override var dividerColor: NSColor { themedCanvasColor }

    func applyTheme(_ theme: AppTheme) {
        themedCanvasColor = theme.sidebarBackground
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, subviews.count == 2 {
            let pt = convert(event.locationInWindow, from: nil)
            let dividerCenterX = subviews[0].frame.maxX + dividerThickness * 0.5
            if abs(pt.x - dividerCenterX) <= 8.0 {
                onDividerDoubleClicked?()
                return
            }
        }
        super.mouseDown(with: event)
    }
}

/// Lightweight pure AppKit Quick Split Launcher displayed in an empty secondary pane (zero extra PTY cost).
final class SplitQuickLauncherView: NSView {
    private let emblemView = SplitLauncherEmblemView()
    private let titleLabel = NSTextField(labelWithString: "右侧分屏")
    private let subtitleLabel = NSTextField(labelWithString: "选择已有会话，或开启一个新的并行对话")
    private let actionsRow = NSStackView()
    private let newWorkspaceSessionButton = SplitLauncherPillButton(isPrimary: true)
    private let newDefaultSessionButton = SplitLauncherPillButton(isPrimary: false)
    private let recentHeaderLabel = NSTextField(labelWithString: "最近会话")
    private let recentCard = NSView()
    private let recentStack = NSStackView()
    private let footerHintLabel = NSTextField(labelWithString: "也可展开左侧栏，点击任意会话载入当前聚焦分屏")

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var currentCandidates: [SplitQuickPickCandidate] = []
    private var primaryWorkspacePath: String? = nil
    private var primaryWorkspaceLabel: String? = nil

    var onRequestNewSession: ((String?) -> Void)?
    var onSelectCandidate: ((String) -> Void)?
    var onInteractionFocus: (() -> Void)?

    var displayedCandidateIdsForTesting: [String] {
        currentCandidates.map(\.sessionId)
    }

    var primaryNewButtonTitleForTesting: String {
        newWorkspaceSessionButton.titleText
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        onInteractionFocus?()
        super.mouseDown(with: event)
    }

    func render(
        candidates: [SplitQuickPickCandidate],
        primaryWorkspacePath: String?,
        primaryWorkspaceDisplayName: String?,
        theme: AppTheme
    ) {
        self.currentTheme = theme
        self.currentCandidates = candidates
        self.primaryWorkspacePath = primaryWorkspacePath
        self.primaryWorkspaceLabel = primaryWorkspaceDisplayName

        layer?.backgroundColor = theme.terminalBackground.cgColor
        emblemView.applyTheme(theme)

        titleLabel.font = AppFonts.ui(19, weight: .semibold)
        titleLabel.textColor = theme.primaryText
        subtitleLabel.font = AppFonts.ui(12.5, weight: .regular)
        subtitleLabel.textColor = theme.secondaryText

        if let wsName = primaryWorkspaceDisplayName, !wsName.isEmpty {
            newWorkspaceSessionButton.configure(title: "在 \(wsName) 新建会话", showsPlus: true, theme: theme)
            newDefaultSessionButton.configure(title: "新建默认会话", showsPlus: false, theme: theme)
            newDefaultSessionButton.isHidden = false
        } else {
            newWorkspaceSessionButton.configure(title: "新建会话", showsPlus: true, theme: theme)
            newDefaultSessionButton.isHidden = true
        }

        recentHeaderLabel.font = AppFonts.ui(11, weight: .semibold)
        recentHeaderLabel.textColor = theme.secondaryText.withAlphaComponent(0.85)
        recentCard.layer?.backgroundColor = theme.cardBackground.withAlphaComponent(theme.isDark ? 0.72 : 0.92).cgColor
        recentCard.layer?.borderColor = theme.borderColor.cgColor

        for sub in recentStack.arrangedSubviews {
            recentStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        let hasCandidates = !candidates.isEmpty
        recentHeaderLabel.isHidden = !hasCandidates
        recentCard.isHidden = !hasCandidates

        for (idx, candidate) in candidates.enumerated() {
            let row = SplitQuickPickRowView(candidate: candidate, theme: theme)
            row.onTap = { [weak self] in
                self?.onInteractionFocus?()
                self?.onSelectCandidate?(candidate.sessionId)
            }
            recentStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: recentStack.widthAnchor).isActive = true

            if idx + 1 < candidates.count {
                let sep = NSView()
                sep.translatesAutoresizingMaskIntoConstraints = false
                sep.wantsLayer = true
                sep.layer?.backgroundColor = theme.borderColor.withAlphaComponent(0.55).cgColor
                recentStack.addArrangedSubview(sep)
                NSLayoutConstraint.activate([
                    sep.widthAnchor.constraint(equalTo: recentStack.widthAnchor, constant: -24),
                    sep.heightAnchor.constraint(equalToConstant: 1),
                ])
            }
        }

        footerHintLabel.font = AppFonts.ui(11, weight: .regular)
        footerHintLabel.textColor = theme.secondaryText.withAlphaComponent(0.72)
    }

    private func setup() {
        wantsLayer = true

        emblemView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.alignment = .center

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.alignment = .center
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.maximumNumberOfLines = 2

        newWorkspaceSessionButton.translatesAutoresizingMaskIntoConstraints = false
        newWorkspaceSessionButton.onTap = { [weak self] in
            guard let self else { return }
            self.onInteractionFocus?()
            self.onRequestNewSession?(self.primaryWorkspacePath)
        }

        newDefaultSessionButton.translatesAutoresizingMaskIntoConstraints = false
        newDefaultSessionButton.onTap = { [weak self] in
            guard let self else { return }
            self.onInteractionFocus?()
            self.onRequestNewSession?(nil)
        }

        actionsRow.translatesAutoresizingMaskIntoConstraints = false
        actionsRow.orientation = .horizontal
        actionsRow.alignment = .centerY
        actionsRow.spacing = 8
        actionsRow.addArrangedSubview(newWorkspaceSessionButton)
        actionsRow.addArrangedSubview(newDefaultSessionButton)

        recentHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        recentHeaderLabel.alignment = .left

        recentCard.translatesAutoresizingMaskIntoConstraints = false
        recentCard.wantsLayer = true
        recentCard.layer?.cornerRadius = 10
        recentCard.layer?.borderWidth = 1

        recentStack.translatesAutoresizingMaskIntoConstraints = false
        recentStack.orientation = .vertical
        recentStack.alignment = .centerX
        recentStack.spacing = 0
        recentCard.addSubview(recentStack)

        footerHintLabel.translatesAutoresizingMaskIntoConstraints = false
        footerHintLabel.alignment = .center
        footerHintLabel.lineBreakMode = .byWordWrapping
        footerHintLabel.maximumNumberOfLines = 2

        let contentStack = NSStackView(views: [
            emblemView,
            titleLabel,
            subtitleLabel,
            actionsRow,
            recentHeaderLabel,
            recentCard,
            footerHintLabel,
        ])
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.orientation = .vertical
        contentStack.alignment = .centerX
        contentStack.spacing = 8
        contentStack.setCustomSpacing(12, after: emblemView)
        contentStack.setCustomSpacing(5, after: titleLabel)
        contentStack.setCustomSpacing(16, after: subtitleLabel)
        contentStack.setCustomSpacing(18, after: actionsRow)
        contentStack.setCustomSpacing(6, after: recentHeaderLabel)
        contentStack.setCustomSpacing(14, after: recentCard)

        addSubview(contentStack)

        let cardPreferredWidth = recentCard.widthAnchor.constraint(equalToConstant: 340)
        cardPreferredWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            emblemView.widthAnchor.constraint(equalToConstant: 40),
            emblemView.heightAnchor.constraint(equalToConstant: 40),

            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -10),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 360),

            cardPreferredWidth,
            recentCard.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            recentHeaderLabel.widthAnchor.constraint(equalTo: recentCard.widthAnchor, constant: -8),

            recentStack.topAnchor.constraint(equalTo: recentCard.topAnchor, constant: 4),
            recentStack.bottomAnchor.constraint(equalTo: recentCard.bottomAnchor, constant: -4),
            recentStack.leadingAnchor.constraint(equalTo: recentCard.leadingAnchor),
            recentStack.trailingAnchor.constraint(equalTo: recentCard.trailingAnchor),
        ])
    }
}

private final class SplitLauncherEmblemView: NSView {
    private var currentTheme: AppTheme = ThemeID.claudeCode.theme

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        layer?.backgroundColor = theme.accentColor.withAlphaComponent(theme.isDark ? 0.14 : 0.11).cgColor
        layer?.borderColor = theme.accentColor.withAlphaComponent(theme.isDark ? 0.30 : 0.26).cgColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let w: CGFloat = 19.0
        let h: CGFloat = 14.0
        let x: CGFloat = floor((bounds.width - w) * 0.5) + 0.5
        let y: CGFloat = floor((bounds.height - h) * 0.5) + 0.5
        let rect = NSRect(x: x, y: y, width: w, height: h)
        let accent = currentTheme.accentColor

        let outer = NSBezierPath(roundedRect: rect, xRadius: 3.0, yRadius: 3.0)
        NSGraphicsContext.saveGraphicsState()
        outer.addClip()
        let rightHalf = NSRect(x: rect.midX, y: rect.minY, width: rect.width * 0.5, height: rect.height)
        accent.withAlphaComponent(currentTheme.isDark ? 0.28 : 0.20).setFill()
        rightHalf.fill()
        NSGraphicsContext.restoreGraphicsState()

        let divider = NSBezierPath()
        divider.lineWidth = 1.4
        divider.move(to: NSPoint(x: rect.midX, y: rect.minY + 0.5))
        divider.line(to: NSPoint(x: rect.midX, y: rect.maxY - 0.5))
        accent.setStroke()
        divider.stroke()

        outer.lineWidth = 1.4
        accent.setStroke()
        outer.stroke()
    }
}

private final class SplitLauncherPillButton: HoverClickableView {
    private let isPrimary: Bool
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var iconLeadingConstraint: NSLayoutConstraint!
    private var labelLeadingWithIconConstraint: NSLayoutConstraint!
    private var labelLeadingNoIconConstraint: NSLayoutConstraint!

    var titleText: String { label.stringValue }

    init(isPrimary: Bool) {
        self.isPrimary = isPrimary
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        showsPointingHandCursor = true

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "新建")?
            .withSymbolConfiguration(cfg)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addSubview(iconView)
        addSubview(label)

        iconLeadingConstraint = iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12)
        labelLeadingWithIconConstraint = label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6)
        labelLeadingNoIconConstraint = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            iconLeadingConstraint,
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 11),
            iconView.heightAnchor.constraint(equalToConstant: 11),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -13),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, showsPlus: Bool, theme: AppTheme) {
        currentTheme = theme
        label.stringValue = title
        label.font = AppFonts.ui(12, weight: isPrimary ? .medium : .regular)
        iconView.isHidden = !showsPlus
        labelLeadingWithIconConstraint.isActive = showsPlus
        labelLeadingNoIconConstraint.isActive = !showsPlus
        updateAppearance()
    }

    override func hoverStateDidChange() {
        updateAppearance()
    }

    private func updateAppearance() {
        let accent = currentTheme.accentColor
        iconView.contentTintColor = accent
        if isPrimary {
            label.textColor = currentTheme.primaryText
            layer?.backgroundColor = isHovered
                ? accent.withAlphaComponent(currentTheme.isDark ? 0.22 : 0.17).cgColor
                : currentTheme.cardBackground.cgColor
            layer?.borderColor = isHovered
                ? accent.withAlphaComponent(0.55).cgColor
                : currentTheme.borderColor.cgColor
        } else {
            label.textColor = isHovered ? currentTheme.primaryText : currentTheme.secondaryText
            layer?.backgroundColor = isHovered
                ? currentTheme.cardBackground.cgColor
                : NSColor.clear.cgColor
            layer?.borderColor = isHovered
                ? currentTheme.borderColor.cgColor
                : currentTheme.borderColor.withAlphaComponent(0.65).cgColor
        }
    }
}

private final class SplitQuickPickRowView: HoverClickableView {
    private let dotView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let currentTheme: AppTheme

    init(candidate: SplitQuickPickCandidate, theme: AppTheme) {
        self.currentTheme = theme
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        showsPointingHandCursor = true

        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5

        let dotColor: NSColor
        switch candidate.activity {
        case .generating:
            dotColor = theme.accentColor
        case .waiting:
            dotColor = theme.isDark
                ? NSColor(calibratedRed: 0.88, green: 0.70, blue: 0.34, alpha: 1.0)
                : NSColor(calibratedRed: 0.68, green: 0.45, blue: 0.08, alpha: 1.0)
        case .ready:
            dotColor = theme.runningColor
        case .hibernated, .exited:
            dotColor = theme.secondaryText.withAlphaComponent(0.45)
        }
        dotView.layer?.backgroundColor = dotColor.cgColor

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = candidate.title
        titleLabel.font = AppFonts.ui(12.5, weight: .medium)
        titleLabel.textColor = theme.primaryText
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.stringValue = candidate.subtitle
        subtitleLabel.font = AppFonts.ui(11, weight: .regular)
        subtitleLabel.textColor = theme.secondaryText
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentHuggingPriority(.required, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        addSubview(dotView)
        addSubview(titleLabel)
        addSubview(subtitleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),

            dotView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),
            dotView.widthAnchor.constraint(equalToConstant: 7),
            dotView.heightAnchor.constraint(equalToConstant: 7),

            titleLabel.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 9),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            subtitleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 10),
            subtitleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            subtitleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hoverStateDidChange() {
        layer?.backgroundColor = isHovered
            ? currentTheme.accentColor.withAlphaComponent(currentTheme.isDark ? 0.14 : 0.10).cgColor
            : NSColor.clear.cgColor
    }
}
