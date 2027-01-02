import AppKit
import QuartzCore

// MARK: - Generic Cell Dequeue Helper

extension NSTableView {
    func dequeueOrCreateCell<T: NSView>(
        identifier: NSUserInterfaceItemIdentifier,
        make: () -> T
    ) -> T {
        if let existing = makeView(withIdentifier: identifier, owner: nil) as? T {
            return existing
        }
        let created = make()
        created.identifier = identifier
        return created
    }
}

// MARK: - Outline Item Wrappers

final class WorkspaceOutlineItem: NSObject {
    var group: WorkspaceGroup
    var childNodes: [SessionOutlineItem] = []

    init(group: WorkspaceGroup) {
        self.group = group
    }
}

final class CloudProjectOutlineItem: NSObject {
    var group: CloudProjectGroup
    var childNodes: [SessionOutlineItem] = []

    init(group: CloudProjectGroup) {
        self.group = group
    }
}

final class ArchiveFolderOutlineItem: NSObject {
    var group: ArchiveFolderGroup
    var childNodes: [SessionOutlineItem] = []

    init(group: ArchiveFolderGroup) {
        self.group = group
    }
}

final class SessionOutlineItem: NSObject {
    var session: SessionItem
    var sourceTag: String?
    var isSourcePrivate: Bool = false

    init(session: SessionItem, sourceTag: String? = nil, isSourcePrivate: Bool = false) {
        self.session = session
        self.sourceTag = sourceTag
        self.isSourcePrivate = isSourcePrivate
    }
}

// MARK: - Card & Header Controls

final class FramedCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: AppTheme) {
        layer?.backgroundColor = theme.cardBackground.cgColor
        layer?.borderColor = theme.borderColor.cgColor
    }
}

final class SidebarHeaderIconButton: NSButton {
    private var theme: AppTheme = ThemeID.claudeCode.theme
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    var isHighlightedAccent: Bool = false {
        didSet {
            if oldValue != isHighlightedAccent {
                refreshColors()
            }
        }
    }

    override var isEnabled: Bool {
        didSet {
            if oldValue != isEnabled {
                if !isEnabled { isHovered = false }
                refreshColors()
            }
        }
    }

    override var isHidden: Bool {
        didSet {
            if isHidden && isHovered {
                isHovered = false
                refreshColors()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil && isHovered {
            isHovered = false
            refreshColors()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshColors()
    }

    func applyTheme(_ theme: AppTheme) {
        self.theme = theme
        refreshColors()
    }

    private func refreshColors() {
        if !isEnabled {
            contentTintColor = theme.secondaryText.withAlphaComponent(0.32)
            layer?.backgroundColor = NSColor.clear.cgColor
        } else if isHighlightedAccent {
            contentTintColor = theme.accentColor
            layer?.backgroundColor = theme.accentColor.withAlphaComponent(isHovered ? 0.22 : 0.14).cgColor
        } else if isHovered {
            contentTintColor = theme.primaryText
            layer?.backgroundColor = theme.primaryText.withAlphaComponent(0.08).cgColor
        } else {
            contentTintColor = theme.secondaryText
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

// MARK: - Account & Navigation Views

final class AccountAvatarView: NSButton {
    private var initialLetter: String = "?"
    private var theme: AppTheme = ThemeID.claudeCode.theme
    private var isPrivacyMode: Bool = false

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.masksToBounds = true
        isBordered = false
        title = ""
        imagePosition = .noImage
        focusRingType = .none
        (cell as? NSButtonCell)?.highlightsBy = []
        (cell as? NSButtonCell)?.showsStateBy = []
        toolTip = "点击编辑显示名称"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    func applyTheme(_ theme: AppTheme) {
        self.theme = theme
        needsDisplay = true
    }

    func configure(initialLetter: String, isPrivacyMode: Bool, theme: AppTheme) {
        self.theme = theme
        self.isPrivacyMode = isPrivacyMode
        self.initialLetter = initialLetter
        toolTip = "点击编辑显示名称"
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds
        guard rect.width > 0, rect.height > 0 else { return }

        let circlePath = NSBezierPath(ovalIn: rect)
        if isPrivacyMode {
            let bgColor = theme.isDark
                ? NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
                : NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.17, alpha: 1.0)
            bgColor.setFill()
            circlePath.fill()

            let borderRect = rect.insetBy(dx: 0.6, dy: 0.6)
            let borderPath = NSBezierPath(ovalIn: borderRect)
            borderPath.lineWidth = 1.0
            let borderAlpha: CGFloat = theme.isDark ? 0.30 : 0.20
            NSColor.white.withAlphaComponent(borderAlpha).setStroke()
            borderPath.stroke()

            drawIncognitoSilhouette(in: rect)
        } else {
            theme.accentColor.setFill()
            circlePath.fill()

            let ringRect = rect.insetBy(dx: 0.5, dy: 0.5)
            let ringPath = NSBezierPath(ovalIn: ringRect)
            ringPath.lineWidth = 1.0
            NSColor.white.withAlphaComponent(theme.isDark ? 0.16 : 0.26).setStroke()
            ringPath.stroke()

            drawInitialLetter(in: rect)
        }
    }

    private func drawInitialLetter(in rect: NSRect) {
        let font = AppFonts.ui(12, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
        ]
        let attributed = NSAttributedString(string: initialLetter, attributes: attrs)
        let textSize = attributed.size()
        let drawPoint = NSPoint(
            x: rect.minX + (rect.width - textSize.width) / 2.0,
            y: rect.minY + (rect.height - textSize.height) / 2.0
        )
        attributed.draw(at: drawPoint)
    }

    private func drawIncognitoSilhouette(in rect: NSRect) {
        let sx: CGFloat = rect.width / 22.0
        let sy: CGFloat = rect.height / 22.0
        let ox: CGFloat = rect.minX
        let oy: CGFloat = rect.minY
        func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: ox + x * sx, y: oy + y * sy)
        }

        let ink = NSColor(calibratedRed: 0.95, green: 0.96, blue: 0.98, alpha: 1.0)
        ink.setFill()
        ink.setStroke()

        let crown = NSBezierPath()
        crown.move(to: pt(6.8, 9.4))
        crown.line(to: pt(8.1, 4.7))
        crown.curve(to: pt(11.0, 5.35), controlPoint1: pt(9.0, 4.55), controlPoint2: pt(10.1, 5.35))
        crown.curve(to: pt(13.9, 4.7), controlPoint1: pt(11.9, 5.35), controlPoint2: pt(13.0, 4.55))
        crown.line(to: pt(15.2, 9.4))
        crown.close()
        crown.fill()

        let brim = NSBezierPath()
        brim.move(to: pt(4.3, 10.45))
        brim.line(to: pt(17.7, 10.45))
        brim.lineWidth = 1.5 * sx
        brim.lineCapStyle = .round
        brim.stroke()

        let r: CGFloat = 2.25
        let lensLineW: CGFloat = 1.35 * sx
        let leftRect = NSRect(
            x: ox + (7.8 - r) * sx,
            y: oy + (15.0 - r) * sy,
            width: (r * 2.0) * sx,
            height: (r * 2.0) * sy
        )
        let rightRect = NSRect(
            x: ox + (14.2 - r) * sx,
            y: oy + (15.0 - r) * sy,
            width: (r * 2.0) * sx,
            height: (r * 2.0) * sy
        )
        let leftLens = NSBezierPath(ovalIn: leftRect)
        leftLens.lineWidth = lensLineW
        leftLens.stroke()

        let rightLens = NSBezierPath(ovalIn: rightRect)
        rightLens.lineWidth = lensLineW
        rightLens.stroke()

        let bridge = NSBezierPath()
        bridge.move(to: pt(10.0, 14.7))
        bridge.curve(to: pt(12.0, 14.7), controlPoint1: pt(10.6, 13.85), controlPoint2: pt(11.4, 13.85))
        bridge.lineWidth = 1.25 * sx
        bridge.lineCapStyle = .round
        bridge.stroke()
    }
}

final class AccountPrivacyToggleButton: HoverClickableView {
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
    private let stack = NSStackView()
    private let iconView = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "隐私中")

    private var theme: AppTheme = ThemeID.claudeCode.theme
    private var isPrivacyMode: Bool = false
    private var leadingConstraint: NSLayoutConstraint!
    private var trailingConstraint: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        showsPointingHandCursor = true
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = AppFonts.ui(11, weight: .regular)
        statusLabel.lineBreakMode = .byClipping
        statusLabel.isHidden = true

        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(statusLabel)
        addSubview(stack)

        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        leadingConstraint = stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5)
        trailingConstraint = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 22),
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalToConstant: 12),
            leadingConstraint,
            trailingConstraint,
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hoverStateDidChange() {
        refreshAppearance()
    }

    func applyFont() {
        statusLabel.font = AppFonts.ui(11, weight: .regular)
    }

    func configure(isPrivacyMode: Bool, theme: AppTheme) {
        self.isPrivacyMode = isPrivacyMode
        self.theme = theme
        statusLabel.isHidden = !isPrivacyMode
        leadingConstraint.constant = isPrivacyMode ? 7 : 5
        trailingConstraint.constant = isPrivacyMode ? -8 : -5
        toolTip = isPrivacyMode ? "全局隐私模式已开启，点击关闭" : "开启全局隐私模式"
        refreshAppearance()
    }

    private func refreshAppearance() {
        let symbolName = isPrivacyMode ? "eye.slash.fill" : "eye"
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(Self.symbolConfig)

        if isPrivacyMode {
            let accent = theme.accentColor
            iconView.contentTintColor = accent
            statusLabel.textColor = accent
            layer?.backgroundColor = accent.withAlphaComponent(isHovered ? 0.24 : 0.15).cgColor
            layer?.borderColor = accent.withAlphaComponent(isHovered ? 0.52 : 0.36).cgColor
        } else {
            iconView.contentTintColor = isHovered
                ? theme.primaryText
                : theme.secondaryText.withAlphaComponent(0.68)
            layer?.backgroundColor = isHovered
                ? theme.primaryText.withAlphaComponent(0.08).cgColor
                : NSColor.clear.cgColor
            layer?.borderColor = isHovered
                ? theme.borderColor.cgColor
                : NSColor.clear.cgColor
        }
    }
}

final class SidebarNavButtonView: HoverClickableView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()
    private var isActive = false
    private var badgeHighlighted = false
    private var theme: AppTheme = ThemeID.claudeCode.theme

    init(symbolName: String, fallbackSymbol: String, title: String, badge: String) {
        super.init(frame: .zero)
        wantsLayer = true

        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)
            ?? NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: title) {
            iconView.image = img
        }
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = title
        titleLabel.font = AppFonts.ui(12.5, weight: .medium)

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.stringValue = badge
        badgeLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        badgeLabel.alignment = .right
        badgeLabel.lineBreakMode = .byTruncatingTail

        if let chev = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) {
            chevronView.image = chev
        }
        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.imageScaling = .scaleProportionallyDown

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(badgeLabel)
        addSubview(chevronView)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            badgeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 6),
            badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            chevronView.leadingAnchor.constraint(equalTo: badgeLabel.trailingAnchor, constant: 4),
            chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 9),
            chevronView.heightAnchor.constraint(equalToConstant: 11),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hoverStateDidChange() {
        refreshColors()
    }

    func setBadge(_ text: String, highlighted: Bool) {
        badgeLabel.stringValue = text
        badgeHighlighted = highlighted
        refreshColors()
    }

    func applyTheme(_ theme: AppTheme, isActive: Bool) {
        self.theme = theme
        self.isActive = isActive
        titleLabel.font = AppFonts.ui(12.5, weight: .medium)
        badgeLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        refreshColors()
    }

    private func refreshColors() {
        if isActive {
            layer?.backgroundColor = theme.accentColor.withAlphaComponent(0.16).cgColor
            iconView.contentTintColor = theme.accentColor
            titleLabel.textColor = theme.accentColor
            chevronView.contentTintColor = theme.accentColor
        } else if isHovered {
            layer?.backgroundColor = theme.primaryText.withAlphaComponent(0.05).cgColor
            iconView.contentTintColor = theme.primaryText
            titleLabel.textColor = theme.primaryText
            chevronView.contentTintColor = theme.secondaryText
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            iconView.contentTintColor = theme.secondaryText
            titleLabel.textColor = theme.primaryText
            chevronView.contentTintColor = theme.secondaryText
        }
        badgeLabel.textColor = (badgeHighlighted || isActive) ? theme.accentColor : theme.secondaryText
    }
}

// MARK: - Table / Outline Cells & Row View

final class WorkspaceGroupCellView: NSTableCellView {
    private let folderLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let addButton = SidebarHeaderIconButton(frame: .zero)
    private var workspacePath: String = ""
    private var onAddSession: ((String) -> Void)?

    var displayedTitleForTesting: String { folderLabel.stringValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        folderLabel.translatesAutoresizingMaskIntoConstraints = false
        folderLabel.font = AppFonts.ui(12, weight: .semibold)
        folderLabel.lineBreakMode = .byTruncatingTail
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addButton.translatesAutoresizingMaskIntoConstraints = false
        let plusCfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "在此工作区新建 AI 会话")?
            .withSymbolConfiguration(plusCfg)
        addButton.target = self
        addButton.action = #selector(handleAdd)
        addButton.toolTip = "在此工作区新建 AI 会话"

        addSubview(folderLabel)
        addSubview(countLabel)
        addSubview(addButton)

        NSLayoutConstraint.activate([
            folderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            folderLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            countLabel.leadingAnchor.constraint(equalTo: folderLabel.trailingAnchor, constant: 5),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: addButton.leadingAnchor, constant: -4),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            addButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 18),
            addButton.heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    func configure(group: WorkspaceGroup, theme: AppTheme, isPrivate: Bool, onAdd: @escaping (String) -> Void) {
        self.workspacePath = group.path
        self.onAddSession = onAdd
        folderLabel.font = AppFonts.ui(12, weight: .semibold)
        countLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        folderLabel.stringValue = isPrivate ? "📁 \(SessionStore.privacyMask)" : "📁 \(group.name)"
        folderLabel.textColor = theme.primaryText
        folderLabel.toolTip = isPrivate ? SessionStore.privacyMask : group.displayPath
        countLabel.stringValue = "(\(group.sessions.count))"
        countLabel.textColor = theme.secondaryText
        addButton.applyTheme(theme)
    }

    @objc private func handleAdd() {
        onAddSession?(workspacePath)
    }
}

final class CloudProjectGroupCellView: NSTableCellView {
    private let projectLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let addButton = SidebarHeaderIconButton(frame: .zero)
    private var projectName: String? = nil
    private var onAddSession: ((String?) -> Void)?

    var displayedTitleForTesting: String { projectLabel.stringValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        projectLabel.translatesAutoresizingMaskIntoConstraints = false
        projectLabel.font = AppFonts.ui(12, weight: .semibold)
        projectLabel.lineBreakMode = .byTruncatingTail
        projectLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addButton.translatesAutoresizingMaskIntoConstraints = false
        let plusCfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "在此云端项目新建会话")?
            .withSymbolConfiguration(plusCfg)
        addButton.target = self
        addButton.action = #selector(handleAdd)
        addButton.toolTip = "在此云端项目新建会话"

        addSubview(projectLabel)
        addSubview(countLabel)
        addSubview(addButton)

        NSLayoutConstraint.activate([
            projectLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            projectLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            countLabel.leadingAnchor.constraint(equalTo: projectLabel.trailingAnchor, constant: 5),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: addButton.leadingAnchor, constant: -4),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            addButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 18),
            addButton.heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    func configure(group: CloudProjectGroup, theme: AppTheme, isPrivate: Bool, onAdd: @escaping (String?) -> Void) {
        self.projectName = group.projectName
        self.onAddSession = onAdd
        projectLabel.font = AppFonts.ui(12, weight: .semibold)
        countLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        projectLabel.stringValue = isPrivate ? "☁️ \(SessionStore.privacyMask)" : "☁️ \(group.name)"
        projectLabel.textColor = theme.primaryText
        if isPrivate {
            projectLabel.toolTip = SessionStore.privacyMask
        } else if let proj = group.projectName {
            projectLabel.toolTip = "云端项目：--project \(proj)"
        } else {
            projectLabel.toolTip = "本机默认云端项目 (agy --remote-agent)"
        }
        countLabel.stringValue = "(\(group.sessions.count))"
        countLabel.textColor = theme.secondaryText
        addButton.applyTheme(theme)
    }

    @objc private func handleAdd() {
        onAddSession?(projectName)
    }
}

final class ArchiveFolderCellView: NSTableCellView {
    private let folderLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")

    var displayedTitleForTesting: String { folderLabel.stringValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        folderLabel.translatesAutoresizingMaskIntoConstraints = false
        folderLabel.font = AppFonts.ui(12, weight: .semibold)
        folderLabel.lineBreakMode = .byTruncatingTail
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(folderLabel)
        addSubview(countLabel)

        NSLayoutConstraint.activate([
            folderLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            folderLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            countLabel.leadingAnchor.constraint(equalTo: folderLabel.trailingAnchor, constant: 5),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func configure(group: ArchiveFolderGroup, theme: AppTheme, isPrivate: Bool) {
        folderLabel.font = AppFonts.ui(12, weight: .semibold)
        countLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        folderLabel.stringValue = isPrivate ? "🗂 \(SessionStore.privacyMask)" : "🗂 \(group.folder.name)"
        folderLabel.textColor = theme.primaryText
        folderLabel.toolTip = isPrivate ? SessionStore.privacyMask : group.folder.name
        countLabel.stringValue = "(\(group.sessions.count))"
        countLabel.textColor = theme.secondaryText
    }
}

final class SessionStatusIconView: NSView {
    private static let readyImage = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "就绪")
    private static let waitingImage = NSImage(systemSymbolName: "clock.fill", accessibilityDescription: "等待任务中")
        ?? NSImage(systemSymbolName: "hourglass", accessibilityDescription: "等待任务中")
    private static let hibernatedImage = NSImage(systemSymbolName: "moon.zzz.fill", accessibilityDescription: "已休眠")
        ?? NSImage(systemSymbolName: "moon.fill", accessibilityDescription: "已休眠")
    private static let exitedImage = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: "已退出")

    private let imageView = NSImageView()
    private let spinnerLayer = CAShapeLayer()
    private var currentActivity: SessionActivity?
    private var currentThemeId: ThemeID?
    private var animationsSuspended: Bool = false
    private var lastGeometrySize: CGSize = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        spinnerLayer.fillColor = nil
        spinnerLayer.lineWidth = 2.0
        spinnerLayer.lineCap = .round
        spinnerLayer.strokeStart = 0.0
        spinnerLayer.strokeEnd = 0.72
        spinnerLayer.isHidden = true
        layer?.addSublayer(spinnerLayer)
        updateSpinnerGeometry()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncSpinAnimation()
    }

    override func layout() {
        super.layout()
        updateSpinnerGeometry()
    }

    func setAnimationsSuspended(_ suspended: Bool) {
        guard animationsSuspended != suspended else { return }
        animationsSuspended = suspended
        syncSpinAnimation()
    }

    private func syncSpinAnimation() {
        if window == nil || animationsSuspended {
            spinnerLayer.removeAnimation(forKey: "spin")
        } else if case .generating = currentActivity {
            ensureSpinAnimation()
        }
    }

    private func updateSpinnerGeometry() {
        let rect = bounds.isEmpty ? CGRect(x: 0, y: 0, width: 12, height: 12) : bounds
        guard rect.size != lastGeometrySize else { return }
        lastGeometrySize = rect.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spinnerLayer.frame = rect
        let r: CGFloat = 4.5
        let circleRect = CGRect(
            x: rect.midX - r,
            y: rect.midY - r,
            width: r * 2.0,
            height: r * 2.0
        )
        spinnerLayer.path = CGPath(ellipseIn: circleRect, transform: nil)
        CATransaction.commit()
    }

    private func ensureSpinAnimation() {
        guard !animationsSuspended, window != nil, spinnerLayer.animation(forKey: "spin") == nil else { return }
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.fromValue = 0.0
        anim.toValue = -Double.pi * 2.0
        anim.duration = 0.9
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.isRemovedOnCompletion = false
        spinnerLayer.add(anim, forKey: "spin")
    }

    func configure(activity: SessionActivity, theme: AppTheme, animationsSuspended: Bool = false) {
        self.animationsSuspended = animationsSuspended
        if currentActivity == activity && currentThemeId == theme.id {
            syncSpinAnimation()
            return
        }
        currentActivity = activity
        currentThemeId = theme.id
        toolTip = activity.label
        switch activity {
        case .generating:
            imageView.isHidden = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            spinnerLayer.isHidden = false
            spinnerLayer.strokeColor = theme.accentColor.cgColor
            CATransaction.commit()
            updateSpinnerGeometry()
            syncSpinAnimation()
        case .waiting:
            spinnerLayer.removeAnimation(forKey: "spin")
            spinnerLayer.isHidden = true
            imageView.isHidden = false
            imageView.image = Self.waitingImage
            imageView.contentTintColor = theme.isDark
                ? NSColor(calibratedRed: 0.88, green: 0.70, blue: 0.34, alpha: 1.0)
                : NSColor(calibratedRed: 0.68, green: 0.45, blue: 0.08, alpha: 1.0)
        case .ready:
            spinnerLayer.removeAnimation(forKey: "spin")
            spinnerLayer.isHidden = true
            imageView.isHidden = false
            imageView.image = Self.readyImage
            imageView.contentTintColor = theme.runningColor
        case .hibernated:
            spinnerLayer.removeAnimation(forKey: "spin")
            spinnerLayer.isHidden = true
            imageView.isHidden = false
            imageView.image = Self.hibernatedImage
            imageView.contentTintColor = theme.idleColor
        case .exited:
            spinnerLayer.removeAnimation(forKey: "spin")
            spinnerLayer.isHidden = true
            imageView.isHidden = false
            imageView.image = Self.exitedImage
            imageView.contentTintColor = theme.exitedColor
        }
    }
}

final class ThemedSidebarRowView: NSTableRowView {
    private var theme: AppTheme = ThemeID.claudeCode.theme
    private var appliedThemeId: ThemeID?

    override var selectionHighlightStyle: NSTableView.SelectionHighlightStyle {
        get { .none }
        set { }
    }

    override var isSelected: Bool {
        didSet {
            if oldValue != isSelected {
                needsDisplay = true
            }
        }
    }

    override var isEmphasized: Bool {
        get { false }
        set { }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        .normal
    }

    func applyTheme(_ theme: AppTheme) {
        guard appliedThemeId != theme.id else { return }
        appliedThemeId = theme.id
        self.theme = theme
        if isSelected {
            needsDisplay = true
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // Handled by drawBackground(in:) so macOS never paints a system white/gray highlight.
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isSelected else { return }
        let pillRect = bounds.insetBy(dx: 3, dy: 1)
        guard pillRect.width > 2, pillRect.height > 2 else { return }

        let fillPath = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
        theme.sidebarSelectionBackground.setFill()
        fillPath.fill()

        let strokeRect = pillRect.insetBy(dx: 0.4, dy: 0.4)
        let strokePath = NSBezierPath(roundedRect: strokeRect, xRadius: 5.6, yRadius: 5.6)
        strokePath.lineWidth = 0.8
        theme.sidebarSelectionBorder.setStroke()
        strokePath.stroke()
    }
}

final class SessionItemCellView: NSTableCellView {
    private let iconView = SessionStatusIconView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let sourceTagLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")

    private var titleToTimeConstraint: NSLayoutConstraint!
    private var titleToSourceConstraint: NSLayoutConstraint!
    private var sourceToTimeConstraint: NSLayoutConstraint!

    private var lastThemeId: ThemeID?
    private var lastFontKey: String = ""
    private var lastTitleText: String = ""
    private var lastSourceTagText: String?
    private var lastTitleTooltip: String?
    private var lastTimeText: String = ""
    private var lastModifiedEpoch: TimeInterval = -1

    var displayedTitleForTesting: String { titleLabel.stringValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = AppFonts.ui(12.5, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sourceTagLabel.translatesAutoresizingMaskIntoConstraints = false
        sourceTagLabel.font = AppFonts.ui(11, weight: .regular)
        sourceTagLabel.alignment = .right
        sourceTagLabel.lineBreakMode = .byTruncatingTail
        sourceTagLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        sourceTagLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        sourceTagLabel.isHidden = true

        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        timeLabel.alignment = .right
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(sourceTagLabel)
        addSubview(timeLabel)

        titleToTimeConstraint = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -6)
        titleToSourceConstraint = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: sourceTagLabel.leadingAnchor, constant: -5)
        sourceToTimeConstraint = sourceTagLabel.trailingAnchor.constraint(equalTo: timeLabel.leadingAnchor, constant: -6)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalToConstant: 12),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleToTimeConstraint,

            sourceTagLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            sourceTagLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 64),

            timeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            timeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func setAnimationsSuspended(_ suspended: Bool) {
        iconView.setAnimationsSuspended(suspended)
    }

    func configure(
        session: SessionItem,
        activity: SessionActivity,
        theme: AppTheme,
        isPrivate: Bool,
        origin: String? = nil,
        sourceTag: String? = nil,
        animationsSuspended: Bool = false,
        now: Date = Date()
    ) {
        iconView.configure(activity: activity, theme: theme, animationsSuspended: animationsSuspended)

        let fontKey = "\(AppFonts.uiFamily)|\(AppFonts.uiSize)"
        if lastFontKey != fontKey {
            lastFontKey = fontKey
            titleLabel.font = AppFonts.ui(12.5, weight: .medium)
            sourceTagLabel.font = AppFonts.ui(11, weight: .regular)
            timeLabel.font = AppFonts.uiMonoDigit(11, weight: .regular)
        }

        if lastThemeId != theme.id {
            lastThemeId = theme.id
            titleLabel.textColor = theme.primaryText
            sourceTagLabel.textColor = theme.secondaryText.withAlphaComponent(0.70)
            timeLabel.textColor = theme.secondaryText
        }

        let effectiveTitle = isPrivate ? SessionStore.privacyMask : session.title
        let displayTitle = session.isPinned ? ("📌 " + effectiveTitle) : effectiveTitle
        if lastTitleText != displayTitle {
            lastTitleText = displayTitle
            titleLabel.stringValue = displayTitle
        }

        if lastSourceTagText != sourceTag {
            lastSourceTagText = sourceTag
            if let tag = sourceTag, !tag.isEmpty {
                sourceTagLabel.stringValue = tag
                sourceTagLabel.isHidden = false
                titleToTimeConstraint.isActive = false
                titleToSourceConstraint.isActive = true
                sourceToTimeConstraint.isActive = true
            } else {
                sourceTagLabel.stringValue = ""
                sourceTagLabel.isHidden = true
                titleToSourceConstraint.isActive = false
                sourceToTimeConstraint.isActive = false
                titleToTimeConstraint.isActive = true
            }
        }

        let nextTooltip: String
        if isPrivate {
            nextTooltip = SessionStore.privacyMask
        } else if let origin, !origin.isEmpty {
            nextTooltip = "\(session.title)\n来自：\(origin)"
        } else if let sourceTag, !sourceTag.isEmpty {
            nextTooltip = "\(session.title)\n来源：\(sourceTag)"
        } else {
            nextTooltip = session.title
        }
        if lastTitleTooltip != nextTooltip {
            lastTitleTooltip = nextTooltip
            titleLabel.toolTip = nextTooltip
        }

        let relText = SessionItem.relativeText(for: session.lastModifiedAt, now: now)
        if lastTimeText != relText {
            lastTimeText = relText
            timeLabel.stringValue = relText
        }

        let modEpoch = session.lastModifiedAt.timeIntervalSince1970
        if lastModifiedEpoch != modEpoch {
            lastModifiedEpoch = modEpoch
            let fullTime = SessionItem.fullDateTimeText(for: session.lastModifiedAt)
            timeLabel.toolTip = fullTime.isEmpty ? nil : fullTime
        }
    }
}
