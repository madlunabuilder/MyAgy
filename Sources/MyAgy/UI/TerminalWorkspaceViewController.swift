import AppKit
import CoreText
import SwiftTerm

enum TerminalLayoutCalculator {
    static let horizontalPadding: CGFloat = 6
    static let minTopPadding: CGFloat = 2
    static let bottomPadding: CGFloat = 0

    static func cellHeight(for font: NSFont, backingScale: CGFloat) -> CGFloat {
        let ctFont = font as CTFont
        let rawHeight = ceil(CTFontGetAscent(ctFont) + CTFontGetDescent(ctFont) + CTFontGetLeading(ctFont))
        let scale = max(1.0, backingScale)
        let snapped = ceil(rawHeight * scale) / scale
        return max(1.0, min(snapped, 8192.0))
    }

    static func computeTopPadding(containerHeight: CGFloat, cellHeight: CGFloat, backingScale: CGFloat) -> CGFloat {
        guard containerHeight > 0, cellHeight.isFinite, cellHeight >= 1.0 else {
            return minTopPadding
        }
        let scale = max(1.0, backingScale)
        let availableHeight = max(cellHeight, containerHeight - minTopPadding - bottomPadding)
        let targetRows = max(1, Int(floor(availableHeight / cellHeight)))
        var exactHeight = CGFloat(targetRows) * cellHeight
        if Int(exactHeight / cellHeight) < targetRows {
            exactHeight += 1.0 / scale
        }
        let rawTop = containerHeight - bottomPadding - exactHeight
        let snappedTop = floor(rawTop * scale) / scale
        return max(minTopPadding, snappedTop)
    }

    static func expectedTerminalFrame(containerBounds: NSRect, font: NSFont, backingScale: CGFloat) -> NSRect {
        guard containerBounds.width >= 160, containerBounds.height >= 120 else {
            return NSRect(x: 0, y: 0, width: 800, height: 600)
        }
        let ch = cellHeight(for: font, backingScale: backingScale)
        let top = computeTopPadding(containerHeight: containerBounds.height, cellHeight: ch, backingScale: backingScale)
        let width = max(120, containerBounds.width - horizontalPadding * 2)
        let height = max(ch, containerBounds.height - top - bottomPadding)
        return NSRect(x: 0, y: 0, width: width, height: height)
    }
}

protocol TerminalWorkspaceViewControllerDelegate: AnyObject {
    func workspaceDidRequestToggleHibernateCurrentSession()
    func workspaceDidToggleFloatingTodoCollapsed()
    func workspaceDidCompleteFloatingTodo(id: String)
    func workspaceDidRequestOpenTodoPanel()
}

final class TerminalWorkspaceViewController: NSViewController {
    weak var delegate: TerminalWorkspaceViewControllerDelegate?

    private let headerView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let todoCapsuleButton = WorkspaceTodoCapsuleButton()
    private let headerBottomLine = NSView()

    private let terminalContainer = NSView()
    private let todoFloatingCard = WorkspaceTodoFloatingCardView()
    private let placeholderView = NSView()
    private let placeholderTitle = NSTextField(labelWithString: "")
    private let placeholderSubtitle = NSTextField(labelWithString: "")
    private let placeholderActionButton = NSButton(title: "打开会话", target: nil, action: nil)

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var currentSession: SessionItem?
    private var totalDiscoveredCount: Int = 0
    private var terminalTopConstraints: [ObjectIdentifier: NSLayoutConstraint] = [:]
    private var floatingTodoItems: [TodoItem] = []
    private var floatingTodoHasWorkspace: Bool = false
    private var isFloatingTodoCollapsed: Bool = false

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 600))
        root.wantsLayer = true
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupHeader()
        setupTerminalContainer()
        setupPlaceholder()
        setupTodoFloatingCard()
        applyTheme(currentTheme)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        for subview in terminalContainer.subviews {
            if let term = subview as? LocalProcessTerminalView, !term.isHidden {
                enableMetalIfNeeded(on: term)
                updateTerminalVerticalAlignment(for: term)
            }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        pruneStaleTerminalConstraints()
        for subview in terminalContainer.subviews {
            if let term = subview as? LocalProcessTerminalView, !term.isHidden {
                updateTerminalVerticalAlignment(for: term)
            }
        }
    }

    func expectedTerminalFrame(for font: NSFont) -> NSRect {
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        return TerminalLayoutCalculator.expectedTerminalFrame(
            containerBounds: terminalContainer.bounds,
            font: font,
            backingScale: scale
        )
    }

    func refreshActiveTerminalLayout() {
        for subview in terminalContainer.subviews {
            if let term = subview as? LocalProcessTerminalView, !term.isHidden {
                updateTerminalVerticalAlignment(for: term)
                if let myAgyTerm = term as? MyAgyTerminalView {
                    myAgyTerm.syncWindowSizeToProcess(force: false)
                }
            }
        }
    }

    private func enableMetalIfNeeded(on terminalView: LocalProcessTerminalView) {
        #if canImport(MetalKit)
        // SwiftTerm 1.21.0's experimental Metal renderer causes typing flicker on Intel GPUs
        // (single-frame semaphore drops + full-screen invalidation on synchronized output end).
        // Default to CoreGraphics with partial-dirty-rect redraws; keep Metal opt-in for testing.
        guard ProcessInfo.processInfo.environment["MYAGY_ENABLE_METAL"] == "1" else { return }
        guard terminalView.window != nil, !terminalView.isUsingMetalRenderer else { return }
        terminalView.metalBufferingMode = .perRowPersistent
        try? terminalView.setUseMetal(true)
        #endif
    }

    private func updateTerminalVerticalAlignment(for terminalView: LocalProcessTerminalView) {
        guard let topConstraint = terminalTopConstraints[ObjectIdentifier(terminalView)] else { return }
        let containerHeight = terminalContainer.bounds.height
        guard containerHeight > 0 else { return }

        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let rows = max(1, terminalView.terminal.rows)
        let optimalHeight = terminalView.getOptimalFrameSize().height
        let measuredCellHeight = optimalHeight / CGFloat(rows)
        let cellHeight = (measuredCellHeight.isFinite && measuredCellHeight >= 6)
            ? measuredCellHeight
            : TerminalLayoutCalculator.cellHeight(for: terminalView.font, backingScale: scale)

        let desiredTop = TerminalLayoutCalculator.computeTopPadding(
            containerHeight: containerHeight,
            cellHeight: cellHeight,
            backingScale: scale
        )
        if abs(topConstraint.constant - desiredTop) > 0.25 {
            topConstraint.constant = desiredTop
        }
    }

    private func pruneStaleTerminalConstraints() {
        guard !terminalTopConstraints.isEmpty else { return }
        let liveIds = Set(terminalContainer.subviews.map { ObjectIdentifier($0) })
        terminalTopConstraints = terminalTopConstraints.filter { liveIds.contains($0.key) }
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        view.layer?.backgroundColor = theme.terminalBackground.cgColor
        headerView.layer?.backgroundColor = theme.headerBackground.cgColor
        headerBottomLine.layer?.backgroundColor = theme.borderColor.cgColor
        terminalContainer.layer?.backgroundColor = theme.terminalBackground.cgColor
        placeholderView.layer?.backgroundColor = theme.terminalBackground.cgColor

        titleLabel.font = AppFonts.ui(13.5, weight: .semibold)
        titleLabel.textColor = theme.primaryText
        placeholderTitle.font = AppFonts.ui(15.5, weight: .semibold)
        placeholderTitle.textColor = theme.primaryText
        placeholderSubtitle.font = AppFonts.ui(12.5, weight: .regular)
        placeholderSubtitle.textColor = theme.secondaryText
        placeholderActionButton.font = AppFonts.ui(12.5, weight: .medium)

        todoCapsuleButton.update(
            count: floatingTodoItems.count,
            isExpanded: !isFloatingTodoCollapsed,
            theme: theme
        )
        if !todoFloatingCard.isHidden {
            todoFloatingCard.applyTheme(theme, items: floatingTodoItems)
        }
    }

    func updateFloatingTodos(
        items: [TodoItem],
        hasWorkspace: Bool,
        isCollapsed: Bool
    ) {
        floatingTodoItems = items
        floatingTodoHasWorkspace = hasWorkspace
        isFloatingTodoCollapsed = isCollapsed

        todoCapsuleButton.isHidden = !hasWorkspace
        if hasWorkspace {
            todoCapsuleButton.update(
                count: items.count,
                isExpanded: !isCollapsed,
                theme: currentTheme
            )
        }

        let shouldShowCard = hasWorkspace && !items.isEmpty && !isCollapsed
        todoFloatingCard.isHidden = !shouldShowCard
        if shouldShowCard {
            todoFloatingCard.render(items: items, theme: currentTheme)
        }
    }

    func showSession(
        _ session: SessionItem?,
        terminalView: LocalProcessTerminalView?,
        runtimeState: SessionRuntimeState,
        allMountedViews: [LocalProcessTerminalView],
        totalDiscoveredCount: Int,
        isPrivate: Bool = false
    ) {
        self.currentSession = session
        self.totalDiscoveredCount = totalDiscoveredCount
        _ = runtimeState

        for mounted in allMountedViews where mounted !== terminalView {
            mounted.isHidden = true
        }

        guard let session else {
            titleLabel.stringValue = "未选择会话"
            titleLabel.toolTip = nil

            placeholderTitle.stringValue = "从左侧选择一个 CLI 会话"
            placeholderSubtitle.stringValue = "已发现 \(totalDiscoveredCount) 个历史会话 · 点击任意会话立即加载对话历史，无需手动打开空白终端"
            placeholderActionButton.isHidden = true
            placeholderView.isHidden = false
            return
        }

        titleLabel.stringValue = isPrivate ? SessionStore.privacyMask : session.title
        titleLabel.toolTip = isPrivate ? SessionStore.privacyMask : session.effectiveWorkingDirectory

        if let terminalView {
            if terminalView.superview !== terminalContainer {
                terminalContainer.addSubview(terminalView)
                let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
                let initialTop = TerminalLayoutCalculator.computeTopPadding(
                    containerHeight: terminalContainer.bounds.height,
                    cellHeight: TerminalLayoutCalculator.cellHeight(for: terminalView.font, backingScale: scale),
                    backingScale: scale
                )
                let topConstraint = terminalView.topAnchor.constraint(
                    equalTo: terminalContainer.topAnchor,
                    constant: initialTop
                )
                terminalTopConstraints[ObjectIdentifier(terminalView)] = topConstraint
                NSLayoutConstraint.activate([
                    topConstraint,
                    terminalView.bottomAnchor.constraint(
                        equalTo: terminalContainer.bottomAnchor,
                        constant: -TerminalLayoutCalculator.bottomPadding
                    ),
                    terminalView.leadingAnchor.constraint(
                        equalTo: terminalContainer.leadingAnchor,
                        constant: TerminalLayoutCalculator.horizontalPadding
                    ),
                    terminalView.trailingAnchor.constraint(
                        equalTo: terminalContainer.trailingAnchor,
                        constant: -TerminalLayoutCalculator.horizontalPadding
                    ),
                ])
            }
            terminalView.isHidden = false
            placeholderView.isHidden = true
            enableMetalIfNeeded(on: terminalView)
            updateTerminalVerticalAlignment(for: terminalView)
            view.window?.makeFirstResponder(terminalView)
            if let myAgyTerm = terminalView as? MyAgyTerminalView {
                DispatchQueue.main.async { [weak self, weak myAgyTerm] in
                    guard let self, let myAgyTerm, !myAgyTerm.isHidden else { return }
                    self.updateTerminalVerticalAlignment(for: myAgyTerm)
                    myAgyTerm.syncWindowSizeToProcess(force: false)
                }
            }
        } else {
            placeholderTitle.stringValue = "当前会话已休眠，后台内存已释放"
            placeholderSubtitle.stringValue = isPrivate ? SessionStore.privacyMask : session.displayPath
            placeholderActionButton.title = "恢复此会话"
            placeholderActionButton.isHidden = false
            placeholderView.isHidden = false
        }
    }

    func focusActiveTerminal(from views: [LocalProcessTerminalView]) {
        if let active = views.first(where: { !$0.isHidden }) {
            view.window?.makeFirstResponder(active)
        }
    }

    // MARK: - Setup

    private func setupHeader() {
        headerView.translatesAutoresizingMaskIntoConstraints = false
        headerView.wantsLayer = true

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = AppFonts.ui(13.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        todoCapsuleButton.translatesAutoresizingMaskIntoConstraints = false
        todoCapsuleButton.isHidden = true
        todoCapsuleButton.onTap = { [weak self] in
            guard let self else { return }
            if self.floatingTodoItems.isEmpty {
                self.delegate?.workspaceDidRequestOpenTodoPanel()
            } else {
                self.delegate?.workspaceDidToggleFloatingTodoCollapsed()
            }
        }

        headerBottomLine.translatesAutoresizingMaskIntoConstraints = false
        headerBottomLine.wantsLayer = true

        headerView.addSubview(titleLabel)
        headerView.addSubview(todoCapsuleButton)
        headerView.addSubview(headerBottomLine)

        view.addSubview(headerView)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: view.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 38),

            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: todoCapsuleButton.leadingAnchor, constant: -10),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            todoCapsuleButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -12),
            todoCapsuleButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerBottomLine.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            headerBottomLine.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            headerBottomLine.bottomAnchor.constraint(equalTo: headerView.bottomAnchor),
            headerBottomLine.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    private func setupTerminalContainer() {
        terminalContainer.translatesAutoresizingMaskIntoConstraints = false
        terminalContainer.wantsLayer = true
        view.addSubview(terminalContainer)

        NSLayoutConstraint.activate([
            terminalContainer.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            terminalContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            terminalContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            terminalContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func setupPlaceholder() {
        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        placeholderView.wantsLayer = true
        placeholderView.isHidden = true

        placeholderTitle.translatesAutoresizingMaskIntoConstraints = false
        placeholderTitle.font = AppFonts.ui(15.5, weight: .semibold)
        placeholderTitle.alignment = .center

        placeholderSubtitle.translatesAutoresizingMaskIntoConstraints = false
        placeholderSubtitle.font = AppFonts.ui(12.5, weight: .regular)
        placeholderSubtitle.alignment = .center

        placeholderActionButton.translatesAutoresizingMaskIntoConstraints = false
        placeholderActionButton.bezelStyle = .rounded
        placeholderActionButton.controlSize = .large
        placeholderActionButton.font = AppFonts.ui(12.5, weight: .medium)
        placeholderActionButton.target = self
        placeholderActionButton.action = #selector(handlePlaceholderAction)

        let stack = NSStackView(views: [placeholderTitle, placeholderSubtitle, placeholderActionButton])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10

        placeholderView.addSubview(stack)
        terminalContainer.addSubview(placeholderView)

        NSLayoutConstraint.activate([
            placeholderView.topAnchor.constraint(equalTo: terminalContainer.topAnchor),
            placeholderView.bottomAnchor.constraint(equalTo: terminalContainer.bottomAnchor),
            placeholderView.leadingAnchor.constraint(equalTo: terminalContainer.leadingAnchor),
            placeholderView.trailingAnchor.constraint(equalTo: terminalContainer.trailingAnchor),

            stack.centerXAnchor.constraint(equalTo: placeholderView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: placeholderView.centerYAnchor),
        ])
    }

    private func setupTodoFloatingCard() {
        todoFloatingCard.translatesAutoresizingMaskIntoConstraints = false
        todoFloatingCard.isHidden = true
        todoFloatingCard.onToggleComplete = { [weak self] id in
            self?.delegate?.workspaceDidCompleteFloatingTodo(id: id)
        }
        todoFloatingCard.onOpenTodoPanel = { [weak self] in
            self?.delegate?.workspaceDidRequestOpenTodoPanel()
        }
        todoFloatingCard.onCollapse = { [weak self] in
            self?.delegate?.workspaceDidToggleFloatingTodoCollapsed()
        }

        // Mounted as a sibling above terminalContainer so new terminalViews never cover it
        // and terminalContainer.subviews stays exclusively terminal views + placeholder.
        view.addSubview(todoFloatingCard)

        NSLayoutConstraint.activate([
            todoFloatingCard.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 8),
            todoFloatingCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
        ])
    }

    // MARK: - Actions

    @objc private func handlePlaceholderAction() {
        delegate?.workspaceDidRequestToggleHibernateCurrentSession()
    }
}
