import AppKit
import SwiftTerm

struct WorkspacePaneRenderModel {
    let session: SessionItem?
    let terminalView: LocalProcessTerminalView?
    let runtimeState: SessionRuntimeState
    let totalDiscoveredCount: Int
    let isPrivate: Bool
    let statusBadge: WorkspaceSessionStatusBadgeModel?
}

/// Click-aware header background view so clicking anywhere on a split pane's header
/// focuses that pane cleanly without blocking child button clicks.
private final class PaneHeaderBarView: NSView {
    var onMouseDownFocus: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onMouseDownFocus?()
        super.mouseDown(with: event)
    }
}

/// Click-aware container view for empty/hibernated placeholders so clicking anywhere
/// in an inactive pane focuses that pane cleanly.
private final class PaneFocusableContainerView: NSView {
    var onMouseDownFocus: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onMouseDownFocus?()
        super.mouseDown(with: event)
    }
}

/// Transparent top-most border overlay so the split-screen red focus frame sits cleanly
/// on top of header/terminal child layers without ever intercepting mouse or scroll events.
private final class PaneFocusBorderOverlayView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 2.0
        layer?.backgroundColor = nil
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func applyBorderColor(_ color: NSColor) {
        layer?.borderColor = color.cgColor
    }
}

/// Reusable pure AppKit controller for a single terminal pane (`.primary` or `.secondary`).
/// Single-pane mode mounts only `.primary`; split mode lazily creates `.secondary`.
final class TerminalPaneViewController: NSViewController {
    let slot: WorkspacePaneSlot

    private let headerView = PaneHeaderBarView()
    private var sidebarToggleButton: WorkspaceSidebarToggleButton?
    private var splitToggleButton: WorkspaceSplitToggleButton?
    private var headerLeadingDivider: NSView?
    private let titleLabel = NSTextField(labelWithString: "")
    private let sessionStatusBadge = WorkspaceSessionStatusBadgeView()
    private let trailingActionsStack = NSStackView()
    private var swapPanesButton: WorkspaceHeaderIconButton?
    private let todoCapsuleButton = WorkspaceTodoCapsuleButton()
    private var closeSplitButton: WorkspaceHeaderIconButton?
    private let headerBottomLine = NSView()
    private let focusAccentLine = NSView()
    private let focusBorderOverlay = PaneFocusBorderOverlayView()

    private var badgeTrailingToActionsConstraint: NSLayoutConstraint!
    private var badgeTrailingToHeaderConstraint: NSLayoutConstraint!
    private var titleTrailingToActionsConstraint: NSLayoutConstraint!
    private var titleTrailingToHeaderConstraint: NSLayoutConstraint!

    private let terminalContainer = PaneFocusableContainerView()
    private let placeholderView = PaneFocusableContainerView()
    private let welcomeBadgeView = WelcomeSparkleBadgeView()
    private let placeholderTitle = NSTextField(labelWithString: "")
    private let placeholderSubtitle = NSTextField(labelWithString: "")
    private let placeholderActionButton = NSButton(title: "打开会话", target: nil, action: nil)
    private let welcomeNewSessionButton = WelcomeActionPillButton(title: "新建会话")
    private let placeholderHint = NSTextField(labelWithString: "")
    private var quickLauncherView: SplitQuickLauncherView?

    private struct TerminalLayoutConstraints {
        let top: NSLayoutConstraint
        let leading: NSLayoutConstraint
        let trailing: NSLayoutConstraint
        var lastContainerSize: CGSize = .zero
        var lastMaxWidth: CGFloat? = nil
        var lastFontId: ObjectIdentifier? = nil
    }

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var currentSession: SessionItem?
    private var currentStatusBadge: WorkspaceSessionStatusBadgeModel?
    private var lastRenderedStatusSignature: String = ""
    private var totalDiscoveredCount: Int = 0
    private var greetingAccountName: String?
    private var isGreetingAccountPrivate: Bool = false
    private var isShowingWelcomeMode: Bool = false
    private var maxTerminalContentWidth: CGFloat? = nil
    private var lastReportedContainerWidth: CGFloat = 0
    private var terminalConstraints: [ObjectIdentifier: TerminalLayoutConstraints] = [:]

    private var isSplitMode: Bool = false
    private var isFocusedPane: Bool = true
    private var isSidebarCollapsed: Bool = false
    private var showsTodoCapsuleInThisPane: Bool = true
    private var floatingTodoCount: Int = 0
    private var floatingTodoHasWorkspace: Bool = false
    private var isFloatingTodoCollapsed: Bool = false

    private var quickLauncherCandidates: [SplitQuickPickCandidate] = []
    private var quickLauncherPrimaryWorkspacePath: String? = nil
    private var quickLauncherPrimaryWorkspaceName: String? = nil

    var onRequestToggleSidebar: (() -> Void)?
    var onRequestToggleSplit: (() -> Void)?
    var onRequestSwapPanes: (() -> Void)?
    var onRequestCloseSplit: (() -> Void)?
    var onRequestFocusPane: ((WorkspacePaneSlot) -> Void)?
    var onRequestToggleHibernate: ((WorkspacePaneSlot) -> Void)?
    var onRequestNewSession: ((WorkspacePaneSlot, String?) -> Void)?
    var onSelectQuickLauncherSession: ((String) -> Void)?
    var onRequestTodoCapsuleTap: (() -> Void)?
    var onContainerWidthChanged: ((CGFloat) -> Void)?

    var currentTerminalContainerWidth: CGFloat {
        terminalContainer.bounds.width
    }

    var isSidebarCollapsedForTesting: Bool {
        sidebarToggleButton?.isSidebarCollapsed ?? isSidebarCollapsed
    }

    var sidebarToggleTooltipForTesting: String? {
        sidebarToggleButton?.toolTip
    }

    var isSplitToggleActiveForTesting: Bool {
        splitToggleButton?.isSplitActive ?? isSplitMode
    }

    var splitToggleTooltipForTesting: String? {
        splitToggleButton?.toolTip
    }

    var isHeaderLeadingDividerHiddenForTesting: Bool {
        headerLeadingDivider?.isHidden ?? true
    }

    var isFocusAccentLineVisibleForTesting: Bool {
        !focusAccentLine.isHidden
    }

    var isFocusBorderVisibleForTesting: Bool {
        !focusBorderOverlay.isHidden
    }

    var focusBorderWidthForTesting: CGFloat {
        focusBorderOverlay.layer?.borderWidth ?? 0
    }

    var isQuickLauncherVisibleForTesting: Bool {
        guard let launcher = quickLauncherView else { return false }
        return !launcher.isHidden
    }

    var quickLauncherCandidateIdsForTesting: [String] {
        quickLauncherView?.displayedCandidateIdsForTesting ?? []
    }

    var displayedTitleForTesting: String {
        titleLabel.stringValue
    }

    init(slot: WorkspacePaneSlot) {
        self.slot = slot
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 600))
        root.wantsLayer = true
        root.layer?.cornerRadius = 8
        root.layer?.cornerCurve = .continuous
        root.layer?.borderWidth = 1
        root.layer?.masksToBounds = true
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupHeader()
        setupTerminalContainer()
        setupPlaceholder()
        if slot == .secondary {
            setupQuickLauncher()
        }
        setupFocusBorderOverlay()
        applyTheme(currentTheme)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        for subview in terminalContainer.subviews {
            if let term = subview as? LocalProcessTerminalView, !term.isHidden {
                enableMetalIfNeeded(on: term)
                updateTerminalAlignment(for: term)
            }
        }
        reportContainerWidthIfChanged()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        pruneStaleTerminalConstraints()
        for subview in terminalContainer.subviews {
            if let term = subview as? LocalProcessTerminalView {
                updateTerminalAlignment(for: term)
            }
        }
        reportContainerWidthIfChanged()
    }

    func setSidebarCollapsed(_ collapsed: Bool) {
        isSidebarCollapsed = collapsed
        sidebarToggleButton?.update(isCollapsed: collapsed, theme: currentTheme)
    }

    func setSplitAppearance(isSplit: Bool, isFocused: Bool) {
        isSplitMode = isSplit
        isFocusedPane = isFocused
        showsTodoCapsuleInThisPane = (slot == .primary) ? !isSplit : isSplit
        splitToggleButton?.update(isSplitActive: isSplit, theme: currentTheme)
        updateFocusAppearance()
        updateTodoCapsuleVisibility()
    }

    func setMaxTerminalContentWidth(_ maxWidth: CGFloat?) {
        guard maxTerminalContentWidth != maxWidth else { return }
        maxTerminalContentWidth = maxWidth
        for subview in terminalContainer.subviews {
            if let term = subview as? LocalProcessTerminalView {
                updateTerminalAlignment(for: term)
            }
        }
        terminalContainer.layoutSubtreeIfNeeded()
        refreshActiveTerminalLayout()
    }

    func expectedTerminalFrame(for font: NSFont, fallbackContainerWidth: CGFloat? = nil) -> NSRect {
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        var bounds = terminalContainer.bounds
        if bounds.width < 160, let fallbackW = fallbackContainerWidth, fallbackW >= 160 {
            bounds = NSRect(x: 0, y: 0, width: fallbackW, height: max(bounds.height, 560))
        }
        return TerminalLayoutCalculator.expectedTerminalFrame(
            containerBounds: bounds,
            font: font,
            backingScale: scale,
            maxContentWidth: maxTerminalContentWidth
        )
    }

    func refreshActiveTerminalLayout() {
        for subview in terminalContainer.subviews {
            if let term = subview as? LocalProcessTerminalView, !term.isHidden {
                updateTerminalAlignment(for: term)
                if let myAgyTerm = term as? MyAgyTerminalView {
                    DispatchQueue.main.async { [weak myAgyTerm] in
                        guard let myAgyTerm, !myAgyTerm.isHidden else { return }
                        myAgyTerm.syncWindowSizeToProcess(force: false)
                    }
                }
            }
        }
    }

    func focusVisibleTerminal() -> Bool {
        if let active = terminalContainer.subviews.compactMap({ $0 as? LocalProcessTerminalView }).first(where: { !$0.isHidden }) {
            view.window?.makeFirstResponder(active)
            return true
        }
        return false
    }

    /// Cleanly hides and detaches all mounted terminal views without terminating child PTYs.
    /// Called before tearing down the secondary pane when exiting split mode.
    func detachAllTerminalViews() {
        for subview in terminalContainer.subviews {
            if let term = subview as? LocalProcessTerminalView {
                term.isHidden = true
                if let myAgy = term as? MyAgyTerminalView {
                    myAgy.onTerminalFocused = nil
                }
                term.isHidden = true
                term.removeFromSuperview()
            }
        }
        terminalConstraints.removeAll()
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        view.layer?.backgroundColor = theme.terminalBackground.cgColor
        view.layer?.borderColor = theme.borderColor.cgColor
        headerView.layer?.backgroundColor = theme.headerBackground.cgColor
        headerLeadingDivider?.layer?.backgroundColor = theme.borderColor
            .withAlphaComponent(theme.isDark ? 0.85 : 0.72).cgColor
        headerBottomLine.layer?.backgroundColor = theme.borderColor.cgColor
        let focusRed = Self.splitFocusBorderColor(for: theme)
        focusAccentLine.layer?.backgroundColor = focusRed.cgColor
        focusBorderOverlay.applyBorderColor(focusRed)
        terminalContainer.layer?.backgroundColor = theme.terminalBackground.cgColor
        placeholderView.layer?.backgroundColor = theme.terminalBackground.cgColor

        sidebarToggleButton?.update(isCollapsed: isSidebarCollapsed, theme: theme)
        splitToggleButton?.update(isSplitActive: isSplitMode, theme: theme)
        swapPanesButton?.applyTheme(theme)
        closeSplitButton?.applyTheme(theme)

        titleLabel.font = AppFonts.ui(13, weight: .semibold)
        updateFocusAppearance()
        renderSessionStatusBadge(force: true)
        if !placeholderView.isHidden {
            welcomeBadgeView.applyTheme(theme)
            welcomeNewSessionButton.applyTheme(theme)
            applyPlaceholderTypography(for: theme)
        }

        updateTodoCapsuleVisibility()
        if let launcher = quickLauncherView, !launcher.isHidden {
            launcher.render(
                candidates: quickLauncherCandidates,
                primaryWorkspacePath: quickLauncherPrimaryWorkspacePath,
                primaryWorkspaceDisplayName: quickLauncherPrimaryWorkspaceName,
                theme: theme
            )
        }
    }

    func updateFloatingTodoCapsule(
        count: Int,
        hasWorkspace: Bool,
        isCollapsed: Bool
    ) {
        floatingTodoCount = count
        floatingTodoHasWorkspace = hasWorkspace
        isFloatingTodoCollapsed = isCollapsed
        updateTodoCapsuleVisibility()
    }

    func updateGreetingContext(accountName: String?, isAccountPrivate: Bool) {
        let changed = (greetingAccountName != accountName) || (isGreetingAccountPrivate != isAccountPrivate)
        greetingAccountName = accountName
        isGreetingAccountPrivate = isAccountPrivate
        if changed && slot == .primary && currentSession == nil && !placeholderView.isHidden {
            renderWelcomeGreeting()
        }
    }

    func refreshGreetingIfVisible() {
        if slot == .primary && currentSession == nil && !placeholderView.isHidden {
            renderWelcomeGreeting()
        }
    }

    func updateSessionStatus(_ status: WorkspaceSessionStatusBadgeModel?) {
        currentStatusBadge = status
        renderSessionStatusBadge(force: false)
    }

    func updateQuickLauncherContext(
        candidates: [SplitQuickPickCandidate],
        primaryWorkspacePath: String?,
        primaryWorkspaceDisplayName: String?
    ) {
        quickLauncherCandidates = candidates
        quickLauncherPrimaryWorkspacePath = primaryWorkspacePath
        quickLauncherPrimaryWorkspaceName = primaryWorkspaceDisplayName
        if let launcher = quickLauncherView, !launcher.isHidden {
            launcher.render(
                candidates: candidates,
                primaryWorkspacePath: primaryWorkspacePath,
                primaryWorkspaceDisplayName: primaryWorkspaceDisplayName,
                theme: currentTheme
            )
        }
    }

    func render(model: WorkspacePaneRenderModel, shouldFocusTerminal: Bool) {
        self.currentSession = model.session
        self.totalDiscoveredCount = model.totalDiscoveredCount

        // Detach any other terminal views currently residing in this pane's container
        // so hidden terminals immediately release their Retina CABackingStore / IOSurface GPU memory.
        for subview in terminalContainer.subviews {
            if let existing = subview as? LocalProcessTerminalView, existing !== model.terminalView {
                existing.isHidden = true
                existing.removeFromSuperview()
                terminalConstraints.removeValue(forKey: ObjectIdentifier(existing))
            }
        }

        guard let session = model.session else {
            updateSessionStatus(nil)
            if slot == .secondary {
                titleLabel.stringValue = "选择或新建会话"
                titleLabel.toolTip = nil
                headerLeadingDivider?.isHidden = true
                placeholderView.isHidden = true
                if let launcher = quickLauncherView {
                    launcher.isHidden = false
                    launcher.render(
                        candidates: quickLauncherCandidates,
                        primaryWorkspacePath: quickLauncherPrimaryWorkspacePath,
                        primaryWorkspaceDisplayName: quickLauncherPrimaryWorkspaceName,
                        theme: currentTheme
                    )
                }
            } else {
                titleLabel.stringValue = ""
                titleLabel.toolTip = nil
                headerLeadingDivider?.isHidden = true
                quickLauncherView?.isHidden = true
                renderWelcomeGreeting()
                placeholderView.isHidden = false
            }
            updateFocusAppearance()
            return
        }

        headerLeadingDivider?.isHidden = false
        quickLauncherView?.isHidden = true
        let nextTitle = model.isPrivate ? SessionStore.privacyMask : session.title
        let nextTooltip = model.isPrivate
            ? SessionStore.privacyMask
            : (session.isCloud ? session.displayPath : session.effectiveWorkingDirectory)
        if titleLabel.stringValue != nextTitle {
            titleLabel.stringValue = nextTitle
        }
        if titleLabel.toolTip != nextTooltip {
            titleLabel.toolTip = nextTooltip
        }
        updateFocusAppearance()
        updateSessionStatus(model.statusBadge)

        if let terminalView = model.terminalView {
            let wasAlreadyVisible = (terminalView.superview === terminalContainer && !terminalView.isHidden)
            mountTerminalViewIfNeeded(terminalView)
            terminalView.isHidden = false
            placeholderView.isHidden = true
            if let myAgy = terminalView as? MyAgyTerminalView {
                let paneSlot = self.slot
                myAgy.onTerminalFocused = { [weak self] in
                    self?.onRequestFocusPane?(paneSlot)
                }
            }
            if !wasAlreadyVisible {
                enableMetalIfNeeded(on: terminalView)
                updateTerminalAlignment(for: terminalView)
                if shouldFocusTerminal {
                    view.window?.makeFirstResponder(terminalView)
                }
                if let myAgyTerm = terminalView as? MyAgyTerminalView {
                    DispatchQueue.main.async { [weak self, weak myAgyTerm] in
                        guard let self, let myAgyTerm, !myAgyTerm.isHidden,
                              myAgyTerm.superview === self.terminalContainer else { return }
                        self.updateTerminalAlignment(for: myAgyTerm)
                        myAgyTerm.syncWindowSizeToProcess(force: false)
                    }
                }
            } else if shouldFocusTerminal && view.window?.firstResponder !== terminalView {
                view.window?.makeFirstResponder(terminalView)
            }
        } else {
            isShowingWelcomeMode = false
            applyPlaceholderTypography(for: currentTheme)
            welcomeBadgeView.isHidden = true
            welcomeNewSessionButton.isHidden = true
            placeholderHint.isHidden = true
            placeholderTitle.stringValue = "当前会话已休眠，后台内存已释放"
            placeholderSubtitle.stringValue = model.isPrivate ? SessionStore.privacyMask : session.displayPath
            placeholderActionButton.title = "恢复此会话"
            placeholderActionButton.isHidden = false
            placeholderView.isHidden = false
        }
    }

    // MARK: - Private Helpers

    private func mountTerminalViewIfNeeded(_ terminalView: LocalProcessTerminalView) {
        guard terminalView.superview !== terminalContainer else { return }
        if terminalView.superview != nil {
            terminalView.removeFromSuperview()
        }
        terminalContainer.addSubview(terminalView)
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let initialTop = TerminalLayoutCalculator.computeTopPadding(
            containerHeight: terminalContainer.bounds.height,
            cellHeight: TerminalLayoutCalculator.cellHeight(for: terminalView.font, backingScale: scale),
            backingScale: scale
        )
        let initialHoriz = TerminalLayoutCalculator.computeHorizontalLayout(
            containerWidth: terminalContainer.bounds.width,
            maxContentWidth: maxTerminalContentWidth
        )
        let topConstraint = terminalView.topAnchor.constraint(
            equalTo: terminalContainer.topAnchor,
            constant: initialTop
        )
        let leadingConstraint = terminalView.leadingAnchor.constraint(
            equalTo: terminalContainer.leadingAnchor,
            constant: initialHoriz.inset
        )
        let trailingConstraint = terminalView.trailingAnchor.constraint(
            equalTo: terminalContainer.trailingAnchor,
            constant: -initialHoriz.inset
        )
        terminalConstraints[ObjectIdentifier(terminalView)] = TerminalLayoutConstraints(
            top: topConstraint,
            leading: leadingConstraint,
            trailing: trailingConstraint
        )
        NSLayoutConstraint.activate([
            topConstraint,
            terminalView.bottomAnchor.constraint(
                equalTo: terminalContainer.bottomAnchor,
                constant: -TerminalLayoutCalculator.bottomPadding
            ),
            leadingConstraint,
            trailingConstraint,
        ])
    }

    private func reportContainerWidthIfChanged() {
        let w = terminalContainer.bounds.width
        guard w >= 160, abs(w - lastReportedContainerWidth) >= 1.0 else { return }
        lastReportedContainerWidth = w
        onContainerWidthChanged?(w)
    }

    private func enableMetalIfNeeded(on terminalView: LocalProcessTerminalView) {
        #if canImport(MetalKit)
        // Default to CoreGraphics with partial-dirty-rect redraws; keep Metal opt-in for testing.
        guard ProcessInfo.processInfo.environment["MYAGY_ENABLE_METAL"] == "1" else { return }
        guard terminalView.window != nil, !terminalView.isUsingMetalRenderer else { return }
        terminalView.metalBufferingMode = .perRowPersistent
        try? terminalView.setUseMetal(true)
        #endif
    }

    private func updateTerminalAlignment(for terminalView: LocalProcessTerminalView) {
        let key = ObjectIdentifier(terminalView)
        guard var constraints = terminalConstraints[key] else { return }
        let containerBounds = terminalContainer.bounds
        let fontId = ObjectIdentifier(terminalView.font)
        if constraints.lastContainerSize == containerBounds.size
            && constraints.lastMaxWidth == maxTerminalContentWidth
            && constraints.lastFontId == fontId {
            return
        }
        constraints.lastContainerSize = containerBounds.size
        constraints.lastMaxWidth = maxTerminalContentWidth
        constraints.lastFontId = fontId
        terminalConstraints[key] = constraints

        if containerBounds.width > 0 {
            let horiz = TerminalLayoutCalculator.computeHorizontalLayout(
                containerWidth: containerBounds.width,
                maxContentWidth: maxTerminalContentWidth
            )
            if abs(constraints.leading.constant - horiz.inset) > 0.25 {
                constraints.leading.constant = horiz.inset
            }
            if abs(constraints.trailing.constant - (-horiz.inset)) > 0.25 {
                constraints.trailing.constant = -horiz.inset
            }
        }

        let containerHeight = containerBounds.height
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
        if abs(constraints.top.constant - desiredTop) > 0.25 {
            constraints.top.constant = desiredTop
        }
    }

    private func pruneStaleTerminalConstraints() {
        guard !terminalConstraints.isEmpty else { return }
        let liveIds = Set(terminalContainer.subviews.map { ObjectIdentifier($0) })
        terminalConstraints = terminalConstraints.filter { liveIds.contains($0.key) }
    }

    private static func splitFocusBorderColor(for theme: AppTheme) -> NSColor {
        if theme.isDark {
            return NSColor(srgbRed: 0.92, green: 0.30, blue: 0.28, alpha: 0.95)
        }
        return NSColor(srgbRed: 0.85, green: 0.22, blue: 0.20, alpha: 0.92)
    }

    private func updateFocusAppearance() {
        let showFocusFrame = isSplitMode && isFocusedPane
        focusAccentLine.isHidden = !showFocusFrame
        focusBorderOverlay.isHidden = !showFocusFrame
        if showFocusFrame {
            let focusRed = Self.splitFocusBorderColor(for: currentTheme)
            focusBorderOverlay.applyBorderColor(focusRed)
            view.layer?.borderColor = focusRed.cgColor
        } else {
            view.layer?.borderColor = currentTheme.borderColor.cgColor
        }
        if slot == .secondary && currentSession == nil {
            titleLabel.textColor = isFocusedPane
                ? currentTheme.secondaryText
                : currentTheme.secondaryText.withAlphaComponent(0.60)
        } else if isSplitMode && !isFocusedPane {
            titleLabel.textColor = currentTheme.primaryText.withAlphaComponent(0.58)
        } else {
            titleLabel.textColor = currentTheme.primaryText
        }
    }

    private func setupFocusBorderOverlay() {
        focusBorderOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(focusBorderOverlay, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            focusBorderOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            focusBorderOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            focusBorderOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            focusBorderOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func updateTodoCapsuleVisibility() {
        let shouldShowTodo = showsTodoCapsuleInThisPane && floatingTodoHasWorkspace
        todoCapsuleButton.isHidden = !shouldShowTodo
        if shouldShowTodo {
            todoCapsuleButton.update(
                count: floatingTodoCount,
                isExpanded: !isFloatingTodoCollapsed,
                theme: currentTheme
            )
        }
        updateHeaderTrailingConstraints()
    }

    private func applyPlaceholderTypography(for theme: AppTheme) {
        if isShowingWelcomeMode {
            placeholderTitle.font = AppFonts.ui(24, weight: .semibold)
            placeholderTitle.textColor = theme.primaryText
            placeholderSubtitle.font = AppFonts.ui(14, weight: .regular)
            placeholderSubtitle.textColor = theme.secondaryText
        } else {
            placeholderTitle.font = AppFonts.ui(13, weight: .semibold)
            placeholderTitle.textColor = theme.primaryText
            placeholderSubtitle.font = AppFonts.ui(12, weight: .regular)
            placeholderSubtitle.textColor = theme.secondaryText
        }
        placeholderActionButton.font = AppFonts.ui(12.5, weight: .medium)
        placeholderHint.font = AppFonts.ui(11, weight: .regular)
        placeholderHint.textColor = theme.secondaryText.withAlphaComponent(0.75)
    }

    private func renderWelcomeGreeting() {
        isShowingWelcomeMode = true
        welcomeBadgeView.applyTheme(currentTheme)
        welcomeNewSessionButton.applyTheme(currentTheme)
        applyPlaceholderTypography(for: currentTheme)

        welcomeBadgeView.isHidden = false
        placeholderTitle.stringValue = WelcomeGreetingFormatter.headline(
            accountName: greetingAccountName,
            isPrivate: isGreetingAccountPrivate
        )
        placeholderSubtitle.stringValue = WelcomeGreetingFormatter.promptSubtitle()
        placeholderActionButton.isHidden = true
        welcomeNewSessionButton.isHidden = false
        if totalDiscoveredCount > 0 {
            placeholderHint.stringValue = "已发现 \(totalDiscoveredCount) 个历史会话 · 从左侧选择继续，或按 ⌘N 新建"
        } else {
            placeholderHint.stringValue = "点击上方按钮或按 ⌘N 开始你的第一个对话"
        }
        placeholderHint.isHidden = false
    }

    private func renderSessionStatusBadge(force: Bool) {
        let stateKey: String
        if let status = currentStatusBadge {
            stateKey = "\(status.kind)|\(status.displayText)|\(status.tooltip)"
        } else {
            stateKey = "hidden"
        }
        let sig = "\(stateKey)|\(currentTheme.id.rawValue)|\(AppFonts.uiFamily)|\(AppFonts.uiSize)"
        if !force && sig == lastRenderedStatusSignature {
            return
        }
        lastRenderedStatusSignature = sig

        if let status = currentStatusBadge {
            sessionStatusBadge.isHidden = false
            sessionStatusBadge.render(model: status, theme: currentTheme)
        } else {
            sessionStatusBadge.isHidden = true
        }
        updateHeaderTrailingConstraints()
    }

    private func updateHeaderTrailingConstraints() {
        guard badgeTrailingToActionsConstraint != nil else { return }
        let showBadge = !sessionStatusBadge.isHidden
        let showActions = trailingActionsStack.arrangedSubviews.contains(where: { !$0.isHidden })

        badgeTrailingToActionsConstraint.isActive = showBadge && showActions
        badgeTrailingToHeaderConstraint.isActive = showBadge && !showActions
        titleTrailingToActionsConstraint.isActive = !showBadge && showActions
        titleTrailingToHeaderConstraint.isActive = !showBadge && !showActions
    }

    // MARK: - Setup

    private func setupHeader() {
        headerView.translatesAutoresizingMaskIntoConstraints = false
        headerView.wantsLayer = true
        headerView.onMouseDownFocus = { [weak self] in
            guard let self else { return }
            self.onRequestFocusPane?(self.slot)
        }

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = AppFonts.ui(13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sessionStatusBadge.translatesAutoresizingMaskIntoConstraints = false
        sessionStatusBadge.isHidden = true
        sessionStatusBadge.setContentHuggingPriority(.required, for: .horizontal)
        sessionStatusBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        trailingActionsStack.translatesAutoresizingMaskIntoConstraints = false
        trailingActionsStack.orientation = .horizontal
        trailingActionsStack.alignment = .centerY
        trailingActionsStack.spacing = 6
        trailingActionsStack.detachesHiddenViews = true
        trailingActionsStack.setContentHuggingPriority(.required, for: .horizontal)
        trailingActionsStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        todoCapsuleButton.translatesAutoresizingMaskIntoConstraints = false
        todoCapsuleButton.isHidden = true
        todoCapsuleButton.setContentHuggingPriority(.required, for: .horizontal)
        todoCapsuleButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        todoCapsuleButton.onTap = { [weak self] in
            self?.onRequestTodoCapsuleTap?()
        }

        if slot == .secondary {
            let swapBtn = WorkspaceHeaderIconButton(kind: .swapPanes)
            swapBtn.translatesAutoresizingMaskIntoConstraints = false
            swapBtn.onTap = { [weak self] in
                self?.onRequestSwapPanes?()
            }
            NSLayoutConstraint.activate([
                swapBtn.widthAnchor.constraint(equalToConstant: 24),
                swapBtn.heightAnchor.constraint(equalToConstant: 22),
            ])
            swapPanesButton = swapBtn
            trailingActionsStack.addArrangedSubview(swapBtn)
        }

        trailingActionsStack.addArrangedSubview(todoCapsuleButton)

        if slot == .secondary {
            let closeBtn = WorkspaceHeaderIconButton(kind: .closeSplit)
            closeBtn.translatesAutoresizingMaskIntoConstraints = false
            closeBtn.onTap = { [weak self] in
                self?.onRequestCloseSplit?()
            }
            NSLayoutConstraint.activate([
                closeBtn.widthAnchor.constraint(equalToConstant: 24),
                closeBtn.heightAnchor.constraint(equalToConstant: 22),
            ])
            closeSplitButton = closeBtn
            trailingActionsStack.addArrangedSubview(closeBtn)
        }

        headerBottomLine.translatesAutoresizingMaskIntoConstraints = false
        headerBottomLine.wantsLayer = true

        focusAccentLine.translatesAutoresizingMaskIntoConstraints = false
        focusAccentLine.wantsLayer = true
        focusAccentLine.isHidden = true

        headerView.addSubview(titleLabel)
        headerView.addSubview(sessionStatusBadge)
        headerView.addSubview(trailingActionsStack)
        headerView.addSubview(headerBottomLine)
        headerView.addSubview(focusAccentLine)

        view.addSubview(headerView)

        var constraints: [NSLayoutConstraint] = [
            headerView.topAnchor.constraint(equalTo: view.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 38),

            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            sessionStatusBadge.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            sessionStatusBadge.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            trailingActionsStack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -10),
            trailingActionsStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerBottomLine.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            headerBottomLine.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            headerBottomLine.bottomAnchor.constraint(equalTo: headerView.bottomAnchor),
            headerBottomLine.heightAnchor.constraint(equalToConstant: 1),

            focusAccentLine.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            focusAccentLine.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            focusAccentLine.bottomAnchor.constraint(equalTo: headerView.bottomAnchor),
            focusAccentLine.heightAnchor.constraint(equalToConstant: 1.5),
        ]

        if slot == .primary {
            let sidebarBtn = WorkspaceSidebarToggleButton()
            sidebarBtn.translatesAutoresizingMaskIntoConstraints = false
            sidebarBtn.setContentHuggingPriority(.required, for: .horizontal)
            sidebarBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
            sidebarBtn.onTap = { [weak self] in
                self?.onRequestToggleSidebar?()
            }
            sidebarToggleButton = sidebarBtn

            let splitBtn = WorkspaceSplitToggleButton()
            splitBtn.translatesAutoresizingMaskIntoConstraints = false
            splitBtn.setContentHuggingPriority(.required, for: .horizontal)
            splitBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
            splitBtn.onTap = { [weak self] in
                self?.onRequestToggleSplit?()
            }
            splitToggleButton = splitBtn

            let divider = NSView()
            divider.translatesAutoresizingMaskIntoConstraints = false
            divider.wantsLayer = true
            divider.layer?.cornerRadius = 0.5
            divider.isHidden = true
            headerLeadingDivider = divider

            headerView.addSubview(sidebarBtn)
            headerView.addSubview(splitBtn)
            headerView.addSubview(divider)

            constraints.append(contentsOf: [
                sidebarBtn.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 10),
                sidebarBtn.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
                sidebarBtn.widthAnchor.constraint(equalToConstant: 28),
                sidebarBtn.heightAnchor.constraint(equalToConstant: 24),

                splitBtn.leadingAnchor.constraint(equalTo: sidebarBtn.trailingAnchor, constant: 4),
                splitBtn.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
                splitBtn.widthAnchor.constraint(equalToConstant: 28),
                splitBtn.heightAnchor.constraint(equalToConstant: 24),

                divider.leadingAnchor.constraint(equalTo: splitBtn.trailingAnchor, constant: 8),
                divider.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
                divider.widthAnchor.constraint(equalToConstant: 1),
                divider.heightAnchor.constraint(equalToConstant: 14),

                titleLabel.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: 10),
            ])
        } else {
            constraints.append(
                titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 14)
            )
        }

        badgeTrailingToActionsConstraint = sessionStatusBadge.trailingAnchor.constraint(
            lessThanOrEqualTo: trailingActionsStack.leadingAnchor,
            constant: -10
        )
        badgeTrailingToHeaderConstraint = sessionStatusBadge.trailingAnchor.constraint(
            lessThanOrEqualTo: headerView.trailingAnchor,
            constant: -12
        )
        titleTrailingToActionsConstraint = titleLabel.trailingAnchor.constraint(
            lessThanOrEqualTo: trailingActionsStack.leadingAnchor,
            constant: -10
        )
        titleTrailingToHeaderConstraint = titleLabel.trailingAnchor.constraint(
            lessThanOrEqualTo: headerView.trailingAnchor,
            constant: -12
        )

        NSLayoutConstraint.activate(constraints)
        updateHeaderTrailingConstraints()
    }

    private func setupTerminalContainer() {
        terminalContainer.translatesAutoresizingMaskIntoConstraints = false
        terminalContainer.wantsLayer = true
        terminalContainer.onMouseDownFocus = { [weak self] in
            guard let self else { return }
            self.onRequestFocusPane?(self.slot)
        }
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
        placeholderView.onMouseDownFocus = { [weak self] in
            guard let self else { return }
            self.onRequestFocusPane?(self.slot)
        }

        welcomeBadgeView.translatesAutoresizingMaskIntoConstraints = false

        // Defer assigning large welcome/placeholder CJK fonts until placeholderView is actually shown
        // so each pane does not eagerly allocate 372 KB per-font UIFoundation glyph caches.
        placeholderTitle.translatesAutoresizingMaskIntoConstraints = false
        placeholderTitle.alignment = .center

        placeholderSubtitle.translatesAutoresizingMaskIntoConstraints = false
        placeholderSubtitle.alignment = .center

        placeholderActionButton.translatesAutoresizingMaskIntoConstraints = false
        placeholderActionButton.bezelStyle = .rounded
        placeholderActionButton.controlSize = .large
        placeholderActionButton.target = self
        placeholderActionButton.action = #selector(handlePlaceholderAction)

        welcomeNewSessionButton.translatesAutoresizingMaskIntoConstraints = false
        welcomeNewSessionButton.onTap = { [weak self] in
            guard let self else { return }
            self.onRequestFocusPane?(self.slot)
            self.onRequestNewSession?(self.slot, nil)
        }

        placeholderHint.translatesAutoresizingMaskIntoConstraints = false
        placeholderHint.alignment = .center

        let stack = NSStackView(views: [
            welcomeBadgeView,
            placeholderTitle,
            placeholderSubtitle,
            placeholderActionButton,
            welcomeNewSessionButton,
            placeholderHint,
        ])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(16, after: welcomeBadgeView)
        stack.setCustomSpacing(8, after: placeholderTitle)
        stack.setCustomSpacing(20, after: placeholderSubtitle)
        stack.setCustomSpacing(14, after: welcomeNewSessionButton)

        placeholderView.addSubview(stack)
        terminalContainer.addSubview(placeholderView)

        NSLayoutConstraint.activate([
            placeholderView.topAnchor.constraint(equalTo: terminalContainer.topAnchor),
            placeholderView.bottomAnchor.constraint(equalTo: terminalContainer.bottomAnchor),
            placeholderView.leadingAnchor.constraint(equalTo: terminalContainer.leadingAnchor),
            placeholderView.trailingAnchor.constraint(equalTo: terminalContainer.trailingAnchor),

            welcomeBadgeView.widthAnchor.constraint(equalToConstant: 44),
            welcomeBadgeView.heightAnchor.constraint(equalToConstant: 44),

            stack.centerXAnchor.constraint(equalTo: placeholderView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: placeholderView.centerYAnchor, constant: -14),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: placeholderView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: placeholderView.trailingAnchor, constant: -24),
        ])
    }

    private func setupQuickLauncher() {
        let launcher = SplitQuickLauncherView()
        launcher.translatesAutoresizingMaskIntoConstraints = false
        launcher.isHidden = true
        launcher.onInteractionFocus = { [weak self] in
            guard let self else { return }
            self.onRequestFocusPane?(self.slot)
        }
        launcher.onRequestNewSession = { [weak self] wsPath in
            guard let self else { return }
            self.onRequestNewSession?(self.slot, wsPath)
        }
        launcher.onSelectCandidate = { [weak self] sessionId in
            self?.onSelectQuickLauncherSession?(sessionId)
        }
        terminalContainer.addSubview(launcher)
        NSLayoutConstraint.activate([
            launcher.topAnchor.constraint(equalTo: terminalContainer.topAnchor),
            launcher.bottomAnchor.constraint(equalTo: terminalContainer.bottomAnchor),
            launcher.leadingAnchor.constraint(equalTo: terminalContainer.leadingAnchor),
            launcher.trailingAnchor.constraint(equalTo: terminalContainer.trailingAnchor),
        ])
        quickLauncherView = launcher
    }

    @objc private func handlePlaceholderAction() {
        onRequestFocusPane?(slot)
        onRequestToggleHibernate?(slot)
    }
}
