import AppKit

/// Pure AppKit lightweight header capsule button for toggling the workspace Todo floating card.
final class WorkspaceTodoCapsuleButton: NSView {
    private let label = NSTextField(labelWithString: "")
    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var incompleteCount: Int = 0
    private var isCardExpanded: Bool = true
    private var isHovered: Bool = false
    private var trackingArea: NSTrackingArea?

    var onTap: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 0.8

        label.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTap?()
        }
    }

    func update(count: Int, isExpanded: Bool, theme: AppTheme) {
        incompleteCount = count
        isCardExpanded = isExpanded
        currentTheme = theme
        if count > 0 {
            label.stringValue = "✓ \(count)"
            toolTip = isExpanded ? "收起工作区待办浮卡（\(count) 项未完成）" : "展开工作区待办浮卡（\(count) 项未完成）"
        } else {
            label.stringValue = "✓"
            toolTip = "当前工作区暂无待办，点击打开工具箱 Todo"
        }
        updateAppearance()
    }

    private func updateAppearance() {
        label.font = AppFonts.uiMonoDigit(11, weight: incompleteCount > 0 ? .semibold : .regular)
        if incompleteCount > 0 {
            let active = isCardExpanded || isHovered
            label.textColor = active ? currentTheme.accentColor : currentTheme.secondaryText
            layer?.backgroundColor = active
                ? currentTheme.accentColor.withAlphaComponent(0.16).cgColor
                : currentTheme.cardBackground.cgColor
            layer?.borderColor = active
                ? currentTheme.accentColor.withAlphaComponent(0.45).cgColor
                : currentTheme.borderColor.cgColor
        } else {
            label.textColor = isHovered ? currentTheme.primaryText : currentTheme.secondaryText.withAlphaComponent(0.65)
            layer?.backgroundColor = isHovered
                ? currentTheme.cardBackground.cgColor
                : NSColor.clear.cgColor
            layer?.borderColor = isHovered
                ? currentTheme.borderColor.cgColor
                : currentTheme.borderColor.withAlphaComponent(0.55).cgColor
        }
    }
}

/// Pure AppKit floating minimap card for current-workspace incomplete Todos.
/// Intentionally avoids `NSVisualEffectView` and secondary `NSHostingView` to protect terminal scroll FPS.
final class WorkspaceTodoFloatingCardView: NSView {
    static let maxVisibleItems = 5

    private let headerRow = NSView()
    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let openPanelButton = NSButton()
    private let collapseButton = NSButton()
    private let headerDivider = NSView()
    private let rowsStack = NSStackView()

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var lastRenderSignature: String = ""

    var onToggleComplete: ((String) -> Void)?
    var onOpenTodoPanel: (() -> Void)?
    var onCollapse: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: AppTheme, items: [TodoItem]) {
        currentTheme = theme
        lastRenderSignature = ""
        render(items: items, theme: theme)
    }

    func render(items: [TodoItem], theme: AppTheme) {
        currentTheme = theme
        let visible = Array(items.prefix(Self.maxVisibleItems))
        let overflowCount = max(0, items.count - visible.count)
        let sigParts = visible.map { "\($0.id)|\($0.title)|\($0.isPinned)" }.joined(separator: ";")
        let signature = "\(theme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)|\(items.count)|\(sigParts)"
        guard signature != lastRenderSignature else { return }
        lastRenderSignature = signature

        layer?.backgroundColor = theme.cardBackground.withAlphaComponent(0.92).cgColor
        layer?.borderColor = theme.borderColor.cgColor
        headerDivider.layer?.backgroundColor = theme.borderColor.cgColor

        headerTitleLabel.stringValue = "工作区待办 · \(items.count)"
        headerTitleLabel.font = AppFonts.uiMonoDigit(10.5, weight: .semibold)
        headerTitleLabel.textColor = theme.secondaryText

        openPanelButton.contentTintColor = theme.secondaryText
        collapseButton.contentTintColor = theme.secondaryText

        for view in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        for item in visible {
            let row = FloatingTodoRowView(item: item, theme: theme)
            row.onToggle = { [weak self] id in
                self?.onToggleComplete?(id)
            }
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }

        if overflowCount > 0 {
            let moreRow = FloatingTodoMoreButton(overflowCount: overflowCount, theme: theme)
            moreRow.onTap = { [weak self] in
                self?.onOpenTodoPanel?()
            }
            rowsStack.addArrangedSubview(moreRow)
            moreRow.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1

        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerTitleLabel.lineBreakMode = .byTruncatingTail
        headerTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configureMiniButton(openPanelButton, symbol: "arrow.up.right.square", tooltip: "在右侧工具箱中管理全部 Todo", action: #selector(handleOpenPanel))
        configureMiniButton(collapseButton, symbol: "chevron.up", tooltip: "收起浮卡", action: #selector(handleCollapse))

        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.wantsLayer = true

        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 2
        rowsStack.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 6, right: 6)

        headerRow.addSubview(headerTitleLabel)
        headerRow.addSubview(openPanelButton)
        headerRow.addSubview(collapseButton)

        addSubview(headerRow)
        addSubview(headerDivider)
        addSubview(rowsStack)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 216),

            headerRow.topAnchor.constraint(equalTo: topAnchor),
            headerRow.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerRow.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerRow.heightAnchor.constraint(equalToConstant: 26),

            headerTitleLabel.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor, constant: 9),
            headerTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: openPanelButton.leadingAnchor, constant: -4),
            headerTitleLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),

            collapseButton.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor, constant: -6),
            collapseButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            collapseButton.widthAnchor.constraint(equalToConstant: 18),
            collapseButton.heightAnchor.constraint(equalToConstant: 18),

            openPanelButton.trailingAnchor.constraint(equalTo: collapseButton.leadingAnchor, constant: -2),
            openPanelButton.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            openPanelButton.widthAnchor.constraint(equalToConstant: 18),
            openPanelButton.heightAnchor.constraint(equalToConstant: 18),

            headerDivider.topAnchor.constraint(equalTo: headerRow.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: 1),

            rowsStack.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func configureMiniButton(_ button: NSButton, symbol: String, tooltip: String, action: Selector) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.bezelStyle = .inline
        button.imagePosition = .imageOnly
        let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?.withSymbolConfiguration(cfg)
        button.toolTip = tooltip
        button.target = self
        button.action = action
    }

    @objc private func handleOpenPanel() {
        onOpenTodoPanel?()
    }

    @objc private func handleCollapse() {
        onCollapse?()
    }
}

private final class FloatingTodoRowView: NSView {
    private let itemId: String
    private let isPinned: Bool
    private let theme: AppTheme
    private let checkImage = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    var onToggle: ((String) -> Void)?

    init(item: TodoItem, theme: AppTheme) {
        self.itemId = item.id
        self.isPinned = item.isPinned
        self.theme = theme
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5

        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        let symbol = item.isPinned ? "pin.circle" : "circle"
        checkImage.translatesAutoresizingMaskIntoConstraints = false
        checkImage.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "完成待办")?.withSymbolConfiguration(cfg)
        checkImage.contentTintColor = item.isPinned ? theme.accentColor : theme.secondaryText

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = item.title
        titleLabel.font = AppFonts.ui(11.5, weight: item.isPinned ? .medium : .regular)
        titleLabel.textColor = theme.primaryText
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        toolTip = "点击勾选完成：\(item.title)"

        addSubview(checkImage)
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),

            checkImage.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            checkImage.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkImage.widthAnchor.constraint(equalToConstant: 13),
            checkImage.heightAnchor.constraint(equalToConstant: 13),

            titleLabel.leadingAnchor.constraint(equalTo: checkImage.trailingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        layer?.backgroundColor = theme.primaryText.withAlphaComponent(0.06).cgColor
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        checkImage.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: "完成待办")?.withSymbolConfiguration(cfg)
        checkImage.contentTintColor = theme.runningColor
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        layer?.backgroundColor = NSColor.clear.cgColor
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        let symbol = isPinned ? "pin.circle" : "circle"
        checkImage.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "完成待办")?.withSymbolConfiguration(cfg)
        checkImage.contentTintColor = isPinned ? theme.accentColor : theme.secondaryText
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onToggle?(itemId)
        }
    }
}

private final class FloatingTodoMoreButton: NSView {
    private let label = NSTextField(labelWithString: "")
    private let theme: AppTheme
    private var trackingArea: NSTrackingArea?

    var onTap: (() -> Void)?

    init(overflowCount: Int, theme: AppTheme) {
        self.theme = theme
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5

        label.translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = "+\(overflowCount) 更多…"
        label.font = AppFonts.ui(10.5, weight: .medium)
        label.textColor = theme.accentColor
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 23),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = theme.accentColor.withAlphaComponent(0.10).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTap?()
        }
    }
}
