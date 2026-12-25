import AppKit
import CoreText
import Darwin
import SwiftTerm

enum TerminalLayoutCalculator {
    static let horizontalPadding: CGFloat = 6
    static let minTopPadding: CGFloat = 2
    static let bottomPadding: CGFloat = 0

    struct HorizontalLayout: Equatable {
        let inset: CGFloat
        let width: CGFloat
    }

    static func computeHorizontalLayout(containerWidth: CGFloat, maxContentWidth: CGFloat?) -> HorizontalLayout {
        let fullAvailable = max(120, containerWidth - horizontalPadding * 2)
        guard let maxContentWidth, maxContentWidth.isFinite, maxContentWidth > 0 else {
            return HorizontalLayout(inset: horizontalPadding, width: fullAvailable)
        }
        if fullAvailable <= maxContentWidth {
            return HorizontalLayout(inset: horizontalPadding, width: fullAvailable)
        }
        let targetWidth = max(120, maxContentWidth)
        let inset = max(horizontalPadding, floor((containerWidth - targetWidth) / 2.0))
        let actualWidth = max(120, containerWidth - inset * 2.0)
        return HorizontalLayout(inset: inset, width: actualWidth)
    }

    static func cellWidth(for font: NSFont) -> CGFloat {
        let ctFont = font as CTFont
        var chars: [UniChar] = [0x4D, 0x30] // 'M', '0'
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        if CTFontGetGlyphsForCharacters(ctFont, &chars, &glyphs, chars.count),
           glyphs[0] != 0 {
            var advances = [CGSize](repeating: .zero, count: chars.count)
            _ = CTFontGetAdvancesForGlyphs(ctFont, .horizontal, glyphs, &advances, chars.count)
            let measured = advances[0].width
            if measured.isFinite, measured >= 2.0 {
                return measured
            }
        }
        let fallback = NSAttributedString(string: "M", attributes: [.font: font]).size().width
        return max(4.0, fallback.isFinite && fallback > 0 ? fallback : font.pointSize * 0.6)
    }

    static func estimatedColumns(containerWidth: CGFloat, maxContentWidth: CGFloat?, font: NSFont) -> Int {
        let effectiveContainer = containerWidth >= 160 ? containerWidth : 820
        let horiz = computeHorizontalLayout(containerWidth: effectiveContainer, maxContentWidth: maxContentWidth)
        let cw = cellWidth(for: font)
        return max(10, Int(floor(horiz.width / cw)))
    }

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

    static func expectedTerminalFrame(
        containerBounds: NSRect,
        font: NSFont,
        backingScale: CGFloat,
        maxContentWidth: CGFloat? = nil
    ) -> NSRect {
        guard containerBounds.width >= 160, containerBounds.height >= 120 else {
            let fallbackW: CGFloat
            if let maxContentWidth, maxContentWidth.isFinite, maxContentWidth > 0 {
                fallbackW = min(800, max(120, maxContentWidth))
            } else {
                fallbackW = 800
            }
            return NSRect(x: 0, y: 0, width: fallbackW, height: 600)
        }
        let ch = cellHeight(for: font, backingScale: backingScale)
        let top = computeTopPadding(containerHeight: containerBounds.height, cellHeight: ch, backingScale: backingScale)
        let horiz = computeHorizontalLayout(containerWidth: containerBounds.width, maxContentWidth: maxContentWidth)
        let height = max(ch, containerBounds.height - top - bottomPadding)
        return NSRect(x: horiz.inset, y: 0, width: horiz.width, height: height)
    }
}

enum WelcomeGreetingFormatter {
    static func greetingPrefix(
        for date: Date = Date(),
        calendar: Calendar = LunarDateFormatter.shanghaiCalendar
    ) -> String {
        let hour = calendar.component(.hour, from: date)
        switch hour {
        case 5..<12:
            return "早上好"
        case 12..<14:
            return "中午好"
        case 14..<18:
            return "下午好"
        case 18..<23:
            return "晚上好"
        default:
            return "夜深了"
        }
    }

    static func headline(
        accountName: String?,
        isPrivate: Bool,
        date: Date = Date(),
        calendar: Calendar = LunarDateFormatter.shanghaiCalendar
    ) -> String {
        let prefix = greetingPrefix(for: date, calendar: calendar)
        guard !isPrivate,
              let trimmed = accountName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return prefix
        }
        return "\(prefix)，\(trimmed)"
    }

    static func promptSubtitle(
        for date: Date = Date(),
        calendar: Calendar = LunarDateFormatter.shanghaiCalendar
    ) -> String {
        let hour = calendar.component(.hour, from: date)
        switch hour {
        case 5..<12:
            return "今天想推进点什么？"
        case 12..<14:
            return "午间小憩，或继续手头的想法？"
        case 14..<18:
            return "准备继续推进哪项任务？"
        case 18..<23:
            return "今晚想完成哪件事？"
        default:
            return "夜色已深，还想收尾哪件事？"
        }
    }
}

enum WorkspaceSessionStatusKind: Equatable {
    case ready
    case working
    case waiting
    case toolUse
    case reviewing
    case error
    case exited
}

struct WorkspaceSessionStatusBadgeModel: Equatable {
    let kind: WorkspaceSessionStatusKind
    let symbol: String
    let label: String
    let tooltip: String

    var displayText: String {
        "\(symbol) \(label)"
    }
}

enum WorkspaceSessionStatusFormatter {
    static func resolve(
        runtimeState: SessionRuntimeState,
        rawAgentState: String?,
        agentStateUpdatedAt: Double?,
        isWaitingForBackgroundTask: Bool = false,
        now: Date = Date()
    ) -> WorkspaceSessionStatusBadgeModel? {
        switch runtimeState {
        case .hibernated:
            return nil
        case .exited(let code):
            let tip = code.map { "会话进程已退出（退出码 \($0)）" } ?? "会话进程已退出"
            return WorkspaceSessionStatusBadgeModel(
                kind: .exited,
                symbol: "◌",
                label: "EXITED",
                tooltip: tip
            )
        case .running:
            if let raw = rawAgentState?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !raw.isEmpty {
                let isWaitingState = (
                    raw == "waiting"
                    || raw == "waiting_for_task"
                    || raw == "waiting_for_background"
                    || raw == "background_waiting"
                    || raw == "not_fully_idle"
                )
                let isFresh: Bool
                if let updatedAt = agentStateUpdatedAt {
                    let maxAge: TimeInterval = isWaitingState ? 21600.0 : 90.0
                    isFresh = (now.timeIntervalSince1970 - updatedAt) <= maxAge
                } else {
                    isFresh = true
                }
                if isFresh {
                    switch raw {
                    case "working", "thinking":
                        return WorkspaceSessionStatusBadgeModel(
                            kind: .working,
                            symbol: "◆",
                            label: "WORKING",
                            tooltip: "AI 正在生成或思考"
                        )
                    case "tool_use":
                        return WorkspaceSessionStatusBadgeModel(
                            kind: .toolUse,
                            symbol: "⚙",
                            label: "TOOL",
                            tooltip: "AI 正在调用工具"
                        )
                    case "reviewing":
                        return WorkspaceSessionStatusBadgeModel(
                            kind: .reviewing,
                            symbol: "◈",
                            label: "REVIEW",
                            tooltip: "AI 正在审查结果"
                        )
                    case "error":
                        return WorkspaceSessionStatusBadgeModel(
                            kind: .error,
                            symbol: "✖",
                            label: "ERROR",
                            tooltip: "会话最近发生错误"
                        )
                    case "waiting", "waiting_for_task", "waiting_for_background", "background_waiting", "not_fully_idle":
                        return WorkspaceSessionStatusBadgeModel(
                            kind: .waiting,
                            symbol: "◷",
                            label: "WAITING",
                            tooltip: "等待后台任务完成"
                        )
                    case "idle", "ready":
                        if isWaitingForBackgroundTask {
                            return WorkspaceSessionStatusBadgeModel(
                                kind: .waiting,
                                symbol: "◷",
                                label: "WAITING",
                                tooltip: "等待后台任务完成"
                            )
                        }
                        return WorkspaceSessionStatusBadgeModel(
                            kind: .ready,
                            symbol: "●",
                            label: "READY",
                            tooltip: "就绪 · 等待输入"
                        )
                    default:
                        break
                    }
                }
            }
            if isWaitingForBackgroundTask {
                return WorkspaceSessionStatusBadgeModel(
                    kind: .waiting,
                    symbol: "◷",
                    label: "WAITING",
                    tooltip: "等待后台任务完成"
                )
            }
            return WorkspaceSessionStatusBadgeModel(
                kind: .ready,
                symbol: "●",
                label: "READY",
                tooltip: "就绪 · 等待输入"
            )
        }
    }
}

protocol TerminalWorkspaceViewControllerDelegate: AnyObject {
    func workspaceDidRequestToggleSidebar()
    func workspaceDidRequestToggleSplitMode()
    func workspaceDidRequestCloseSecondaryPane()
    func workspaceDidRequestSwapSplitPanes()
    func workspaceDidFocusPane(_ slot: WorkspacePaneSlot)
    func workspaceDidRequestToggleHibernateSession(in slot: WorkspacePaneSlot)
    func workspaceDidRequestNewSession(in slot: WorkspacePaneSlot, workspacePath: String?)
    func workspaceDidSelectSessionFromSplitLauncher(_ sessionId: String)
    func workspaceDidToggleFloatingTodoCollapsed()
    func workspaceDidCompleteFloatingTodo(id: String)
    func workspaceDidRequestOpenTodoPanel()
}

/// Host controller managing single-pane (`primaryPane`) or side-by-side split-pane
/// (`primaryPane` + lazily instantiated `secondaryPane` in a `WorkspaceSplitView`),
/// plus the workspace-level floating Todo card.
final class TerminalWorkspaceViewController: NSViewController, NSSplitViewDelegate {
    weak var delegate: TerminalWorkspaceViewControllerDelegate?

    private let primaryPane = TerminalPaneViewController(slot: .primary)
    private var secondaryPane: TerminalPaneViewController?
    private var splitContainerView: WorkspaceSplitView?
    private var singlePaneConstraints: [NSLayoutConstraint] = []
    private var splitContainerConstraints: [NSLayoutConstraint] = []
    private var activeContentLeadingConstraint: NSLayoutConstraint?
    private var activeContentTrailingConstraint: NSLayoutConstraint?
    private var todoFloatingCardTrailingConstraint: NSLayoutConstraint?
    private let todoFloatingCard = WorkspaceTodoFloatingCardView()

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var maxTerminalContentWidth: CGFloat? = nil
    private var isSidebarCollapsed: Bool = false
    private var isInspectorVisible: Bool = false
    private(set) var isSplitMode: Bool = false
    private(set) var activePane: WorkspacePaneSlot = .primary
    private var splitRatio: CGFloat = 0.5
    private var isApplyingSplitLayout: Bool = false

    private var floatingTodoItems: [TodoItem] = []
    private var floatingTodoHasWorkspace: Bool = false
    private var isFloatingTodoCollapsed: Bool = false

    var onTerminalContainerWidthChanged: ((CGFloat) -> Void)?

    var currentTerminalContainerWidth: CGFloat {
        if isSplitMode {
            return view.bounds.width
        }
        return primaryPane.currentTerminalContainerWidth
    }

    // MARK: - Testing Inspection Accessors

    var isSidebarCollapsedForTesting: Bool {
        primaryPane.isSidebarCollapsedForTesting
    }

    var sidebarToggleTooltipForTesting: String? {
        primaryPane.sidebarToggleTooltipForTesting
    }

    var isHeaderLeadingDividerHiddenForTesting: Bool {
        primaryPane.isHeaderLeadingDividerHiddenForTesting
    }

    var isSplitModeForTesting: Bool {
        isSplitMode && secondaryPane != nil && splitContainerView != nil
    }

    var hasSecondaryPaneAllocatedForTesting: Bool {
        secondaryPane != nil
    }

    var splitToggleTooltipForTesting: String? {
        primaryPane.splitToggleTooltipForTesting
    }

    var isPrimaryFocusAccentVisibleForTesting: Bool {
        primaryPane.isFocusAccentLineVisibleForTesting
    }

    var isSecondaryFocusAccentVisibleForTesting: Bool {
        secondaryPane?.isFocusAccentLineVisibleForTesting ?? false
    }

    var isPrimaryFocusBorderVisibleForTesting: Bool {
        primaryPane.isFocusBorderVisibleForTesting
    }

    var isSecondaryFocusBorderVisibleForTesting: Bool {
        secondaryPane?.isFocusBorderVisibleForTesting ?? false
    }

    var primaryFocusBorderWidthForTesting: CGFloat {
        primaryPane.focusBorderWidthForTesting
    }

    var isSecondaryQuickLauncherVisibleForTesting: Bool {
        secondaryPane?.isQuickLauncherVisibleForTesting ?? false
    }

    var secondaryQuickLauncherCandidateIdsForTesting: [String] {
        secondaryPane?.quickLauncherCandidateIdsForTesting ?? []
    }

    var primaryDisplayedTitleForTesting: String {
        primaryPane.displayedTitleForTesting
    }

    var secondaryDisplayedTitleForTesting: String? {
        secondaryPane?.displayedTitleForTesting
    }

    var workspaceCardInsetsForTesting: NSEdgeInsets {
        NSEdgeInsets(
            top: Self.cardVerticalInset,
            left: currentLeadingInset,
            bottom: Self.cardVerticalInset,
            right: currentTrailingInset
        )
    }

    var primaryPaneCornerRadiusForTesting: CGFloat {
        primaryPane.view.layer?.cornerRadius ?? 0
    }

    private static let cardVerticalInset: CGFloat = 10
    private static let cardOuterHorizontalInset: CGFloat = 10

    private var currentLeadingInset: CGFloat {
        isSidebarCollapsed ? Self.cardOuterHorizontalInset : 0
    }

    private var currentTrailingInset: CGFloat {
        isInspectorVisible ? 0 : Self.cardOuterHorizontalInset
    }

    // MARK: - Lifecycle

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 600))
        root.wantsLayer = true
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupTodoFloatingCard()
        addChild(primaryPane)
        wirePaneCallbacks(primaryPane)
        mountSinglePanePrimary()
        primaryPane.setSplitAppearance(isSplit: false, isFocused: true)
        applyTheme(currentTheme)
    }

    // MARK: - Sidebar & Split Mode Controls

    func setSidebarCollapsed(_ collapsed: Bool) {
        isSidebarCollapsed = collapsed
        primaryPane.setSidebarCollapsed(collapsed)
        updateOuterCardHorizontalInsets()
    }

    func setInspectorVisible(_ visible: Bool) {
        guard isInspectorVisible != visible else { return }
        isInspectorVisible = visible
        updateOuterCardHorizontalInsets()
    }

    private func updateOuterCardHorizontalInsets() {
        let leading = currentLeadingInset
        let trailing = currentTrailingInset
        if let leadingC = activeContentLeadingConstraint, abs(leadingC.constant - leading) > 0.25 {
            leadingC.constant = leading
        }
        if let trailingC = activeContentTrailingConstraint, abs(trailingC.constant - (-trailing)) > 0.25 {
            trailingC.constant = -trailing
        }
        if let todoTrailing = todoFloatingCardTrailingConstraint {
            let targetTodoTrailing = -(trailing + 12)
            if abs(todoTrailing.constant - targetTodoTrailing) > 0.25 {
                todoTrailing.constant = targetTodoTrailing
            }
        }
    }

    func setSplitMode(_ enabled: Bool, activePane targetActive: WorkspacePaneSlot = .primary) {
        guard isSplitMode != enabled else {
            setActivePane(targetActive)
            return
        }
        isSplitMode = enabled
        activePane = enabled ? targetActive : .primary

        if enabled {
            mountSplitPanes()
        } else {
            teardownSplitPanesToSingle()
        }

        primaryPane.setSplitAppearance(isSplit: isSplitMode, isFocused: activePane == .primary)
        secondaryPane?.setSplitAppearance(isSplit: true, isFocused: activePane == .secondary)
        syncTodoCapsuleAcrossPanes()
        refreshActiveTerminalLayout()
    }

    func setActivePane(_ slot: WorkspacePaneSlot) {
        let resolved: WorkspacePaneSlot = isSplitMode ? slot : .primary
        activePane = resolved
        primaryPane.setSplitAppearance(isSplit: isSplitMode, isFocused: resolved == .primary)
        secondaryPane?.setSplitAppearance(isSplit: true, isFocused: resolved == .secondary)
    }

    @discardableResult
    func toggleActivePane() -> WorkspacePaneSlot {
        guard isSplitMode else { return .primary }
        let next = activePane.opposite
        setActivePane(next)
        return next
    }

    func setMaxTerminalContentWidth(_ maxWidth: CGFloat?) {
        guard maxTerminalContentWidth != maxWidth else { return }
        maxTerminalContentWidth = maxWidth
        primaryPane.setMaxTerminalContentWidth(maxWidth)
        secondaryPane?.setMaxTerminalContentWidth(maxWidth)
    }

    func expectedTerminalFrame(for font: NSFont) -> NSRect {
        expectedTerminalFrame(for: font, in: .primary)
    }

    func expectedTerminalFrame(for font: NSFont, in slot: WorkspacePaneSlot) -> NSRect {
        let fallbackHalf: CGFloat? = isSplitMode ? max(240, floor((view.bounds.width - 1) * 0.5)) : nil
        switch slot {
        case .primary:
            return primaryPane.expectedTerminalFrame(for: font, fallbackContainerWidth: fallbackHalf)
        case .secondary:
            if let secondary = secondaryPane {
                return secondary.expectedTerminalFrame(for: font, fallbackContainerWidth: fallbackHalf)
            }
            return primaryPane.expectedTerminalFrame(for: font, fallbackContainerWidth: fallbackHalf)
        }
    }

    func refreshActiveTerminalLayout() {
        primaryPane.refreshActiveTerminalLayout()
        secondaryPane?.refreshActiveTerminalLayout()
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        view.layer?.backgroundColor = theme.sidebarBackground.cgColor
        splitContainerView?.applyTheme(theme)
        primaryPane.applyTheme(theme)
        secondaryPane?.applyTheme(theme)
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

        syncTodoCapsuleAcrossPanes()

        let shouldShowCard = hasWorkspace && !items.isEmpty && !isCollapsed
        todoFloatingCard.isHidden = !shouldShowCard
        if shouldShowCard {
            todoFloatingCard.render(items: items, theme: currentTheme)
        }
    }

    func updateGreetingContext(accountName: String?, isAccountPrivate: Bool) {
        primaryPane.updateGreetingContext(accountName: accountName, isAccountPrivate: isAccountPrivate)
    }

    func refreshGreetingIfVisible() {
        primaryPane.refreshGreetingIfVisible()
    }

    func updateSessionStatus(_ status: WorkspaceSessionStatusBadgeModel?) {
        updateSessionStatus(status, for: .primary)
    }

    func updateSessionStatus(_ status: WorkspaceSessionStatusBadgeModel?, for slot: WorkspacePaneSlot) {
        switch slot {
        case .primary:
            primaryPane.updateSessionStatus(status)
        case .secondary:
            secondaryPane?.updateSessionStatus(status)
        }
    }

    /// Single-pane rendering convenience method (preserves existing call sites and self-tests).
    func showSession(
        _ session: SessionItem?,
        terminalView: LocalProcessTerminalView?,
        runtimeState: SessionRuntimeState,
        allMountedViews: [LocalProcessTerminalView],
        totalDiscoveredCount: Int,
        isPrivate: Bool = false,
        statusBadge: WorkspaceSessionStatusBadgeModel? = nil,
        shouldFocusTerminal: Bool = true
    ) {
        var detachedAny = false
        for mounted in allMountedViews where mounted !== terminalView {
            mounted.isHidden = true
            if mounted.superview != nil {
                mounted.removeFromSuperview()
                detachedAny = true
            }
        }
        if detachedAny {
            DispatchQueue.global(qos: .utility).async {
                malloc_zone_pressure_relief(nil, 0)
            }
        }
        let model = WorkspacePaneRenderModel(
            session: session,
            terminalView: terminalView,
            runtimeState: runtimeState,
            totalDiscoveredCount: totalDiscoveredCount,
            isPrivate: isPrivate,
            statusBadge: statusBadge
        )
        primaryPane.render(model: model, shouldFocusTerminal: shouldFocusTerminal)
    }

    /// Split-pane rendering method: keeps both panes' terminal views visible while hiding
    /// all other background terminal views cleanly, and updates the secondary Quick Split Launcher.
    func showSplitPanes(
        primary: WorkspacePaneRenderModel,
        secondary: WorkspacePaneRenderModel,
        allMountedViews: [LocalProcessTerminalView],
        quickLauncherCandidates: [SplitQuickPickCandidate],
        primaryWorkspacePath: String?,
        primaryWorkspaceDisplayName: String?,
        focusSlot: WorkspacePaneSlot?
    ) {
        var visibleIds: Set<ObjectIdentifier> = []
        if let v1 = primary.terminalView { visibleIds.insert(ObjectIdentifier(v1)) }
        if let v2 = secondary.terminalView { visibleIds.insert(ObjectIdentifier(v2)) }

        var detachedAny = false
        for mounted in allMountedViews where !visibleIds.contains(ObjectIdentifier(mounted)) {
            mounted.isHidden = true
            if mounted.superview != nil {
                mounted.removeFromSuperview()
                detachedAny = true
            }
        }
        if detachedAny {
            DispatchQueue.global(qos: .utility).async {
                malloc_zone_pressure_relief(nil, 0)
            }
        }

        secondaryPane?.updateQuickLauncherContext(
            candidates: quickLauncherCandidates,
            primaryWorkspacePath: primaryWorkspacePath,
            primaryWorkspaceDisplayName: primaryWorkspaceDisplayName
        )

        primaryPane.render(model: primary, shouldFocusTerminal: focusSlot == .primary)
        secondaryPane?.render(model: secondary, shouldFocusTerminal: focusSlot == .secondary)
    }

    func focusActiveTerminal(from views: [LocalProcessTerminalView]) {
        if isSplitMode {
            if focusTerminal(for: activePane) {
                return
            }
            let other: WorkspacePaneSlot = (activePane == .primary) ? .secondary : .primary
            if focusTerminal(for: other) {
                return
            }
        }
        if primaryPane.focusVisibleTerminal() {
            return
        }
        if let active = views.first(where: { !$0.isHidden }) {
            view.window?.makeFirstResponder(active)
        }
    }

    @discardableResult
    func focusTerminal(for slot: WorkspacePaneSlot) -> Bool {
        switch slot {
        case .primary:
            return primaryPane.focusVisibleTerminal()
        case .secondary:
            return secondaryPane?.focusVisibleTerminal() ?? false
        }
    }

    // MARK: - NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let minPane: CGFloat = min(320, max(160, floor(splitView.bounds.width * 0.32)))
        return max(proposedMinimumPosition, minPane)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let minPane: CGFloat = min(320, max(160, floor(splitView.bounds.width * 0.32)))
        return min(proposedMaximumPosition, max(minPane, splitView.bounds.width - minPane))
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        guard splitView.subviews.count == 2 else {
            splitView.adjustSubviews()
            return
        }
        let divider = splitView.dividerThickness
        let newWidth = splitView.bounds.width
        let newHeight = splitView.bounds.height
        let available = max(0, newWidth - divider)
        guard available > 0 else {
            splitView.adjustSubviews()
            return
        }

        let minPane: CGFloat = min(320, max(160, floor(newWidth * 0.32)))
        let rawLeft = floor(available * splitRatio)
        let clampedLeft = max(minPane, min(available - minPane, rawLeft))
        let rightWidth = max(0, available - clampedLeft)

        isApplyingSplitLayout = true
        splitView.subviews[0].frame = NSRect(x: 0, y: 0, width: clampedLeft, height: newHeight)
        splitView.subviews[1].frame = NSRect(x: clampedLeft + divider, y: 0, width: rightWidth, height: newHeight)
        isApplyingSplitLayout = false
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !isApplyingSplitLayout,
              let splitView = splitContainerView,
              splitView.subviews.count == 2 else {
            return
        }
        let available = splitView.bounds.width - splitView.dividerThickness
        if available > 100 {
            let ratio = splitView.subviews[0].frame.width / available
            if ratio.isFinite, ratio > 0.15, ratio < 0.85 {
                splitRatio = ratio
            }
        }
        refreshActiveTerminalLayout()
        if view.bounds.width >= 160 {
            onTerminalContainerWidthChanged?(view.bounds.width)
        }
    }

    // MARK: - Private Layout & Wiring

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

        // Always stays topmost above primaryPane / splitContainerView so terminal views never cover it.
        view.addSubview(todoFloatingCard)

        let trailingC = todoFloatingCard.trailingAnchor.constraint(
            equalTo: view.trailingAnchor,
            constant: -(currentTrailingInset + 12)
        )
        todoFloatingCardTrailingConstraint = trailingC

        NSLayoutConstraint.activate([
            todoFloatingCard.topAnchor.constraint(
                equalTo: view.topAnchor,
                constant: Self.cardVerticalInset + 38 + 8
            ),
            trailingC,
        ])
    }

    private func wirePaneCallbacks(_ pane: TerminalPaneViewController) {
        pane.onRequestToggleSidebar = { [weak self] in
            self?.delegate?.workspaceDidRequestToggleSidebar()
        }
        pane.onRequestToggleSplit = { [weak self] in
            self?.delegate?.workspaceDidRequestToggleSplitMode()
        }
        pane.onRequestSwapPanes = { [weak self] in
            self?.delegate?.workspaceDidRequestSwapSplitPanes()
        }
        pane.onRequestCloseSplit = { [weak self] in
            self?.delegate?.workspaceDidRequestCloseSecondaryPane()
        }
        pane.onRequestFocusPane = { [weak self] slot in
            self?.delegate?.workspaceDidFocusPane(slot)
        }
        pane.onRequestToggleHibernate = { [weak self] slot in
            self?.delegate?.workspaceDidRequestToggleHibernateSession(in: slot)
        }
        pane.onRequestNewSession = { [weak self] slot, wsPath in
            self?.delegate?.workspaceDidRequestNewSession(in: slot, workspacePath: wsPath)
        }
        pane.onSelectQuickLauncherSession = { [weak self] sessionId in
            self?.delegate?.workspaceDidSelectSessionFromSplitLauncher(sessionId)
        }
        pane.onRequestTodoCapsuleTap = { [weak self] in
            guard let self else { return }
            if self.floatingTodoItems.isEmpty {
                self.delegate?.workspaceDidRequestOpenTodoPanel()
            } else {
                self.delegate?.workspaceDidToggleFloatingTodoCollapsed()
            }
        }
        if pane.slot == .primary {
            pane.onContainerWidthChanged = { [weak self] width in
                guard let self else { return }
                let reported = self.isSplitMode ? self.view.bounds.width : width
                if reported >= 160 {
                    self.onTerminalContainerWidthChanged?(reported)
                }
            }
        }
    }

    private func mountSinglePanePrimary() {
        let pView = primaryPane.view
        if pView.superview != nil {
            pView.removeFromSuperview()
        }
        pView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pView, positioned: .below, relativeTo: todoFloatingCard)

        let leadingC = pView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: currentLeadingInset)
        let trailingC = pView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -currentTrailingInset)
        activeContentLeadingConstraint = leadingC
        activeContentTrailingConstraint = trailingC

        singlePaneConstraints = [
            pView.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.cardVerticalInset),
            leadingC,
            trailingC,
            pView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Self.cardVerticalInset),
        ]
        NSLayoutConstraint.activate(singlePaneConstraints)
    }

    private func mountSplitPanes() {
        NSLayoutConstraint.deactivate(singlePaneConstraints)
        singlePaneConstraints.removeAll()
        activeContentLeadingConstraint = nil
        activeContentTrailingConstraint = nil
        primaryPane.view.removeFromSuperview()

        let secondary = TerminalPaneViewController(slot: .secondary)
        addChild(secondary)
        wirePaneCallbacks(secondary)
        secondary.setMaxTerminalContentWidth(maxTerminalContentWidth)
        secondary.applyTheme(currentTheme)
        secondaryPane = secondary

        let split = WorkspaceSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        split.delegate = self
        split.applyTheme(currentTheme)
        split.onDividerDoubleClicked = { [weak self] in
            self?.equalizeSplitDivider()
        }
        splitContainerView = split

        let bounds = view.bounds
        let width = max(400, bounds.width - currentLeadingInset - currentTrailingInset)
        let height = max(200, bounds.height - Self.cardVerticalInset * 2)
        splitRatio = 0.5
        let halfW = floor((width - split.dividerThickness) * 0.5)

        let pView = primaryPane.view
        pView.translatesAutoresizingMaskIntoConstraints = true
        pView.autoresizingMask = [.width, .height]
        pView.frame = NSRect(x: 0, y: 0, width: halfW, height: height)

        let sView = secondary.view
        sView.translatesAutoresizingMaskIntoConstraints = true
        sView.autoresizingMask = [.width, .height]
        sView.frame = NSRect(x: halfW + split.dividerThickness, y: 0, width: max(160, width - halfW - split.dividerThickness), height: height)

        isApplyingSplitLayout = true
        split.addSubview(pView)
        split.addSubview(sView)

        view.addSubview(split, positioned: .below, relativeTo: todoFloatingCard)
        let leadingC = split.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: currentLeadingInset)
        let trailingC = split.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -currentTrailingInset)
        activeContentLeadingConstraint = leadingC
        activeContentTrailingConstraint = trailingC

        splitContainerConstraints = [
            split.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.cardVerticalInset),
            leadingC,
            trailingC,
            split.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Self.cardVerticalInset),
        ]
        NSLayoutConstraint.activate(splitContainerConstraints)
        view.layoutSubtreeIfNeeded()
        let finalWidth = max(400, split.bounds.width)
        let finalHalf = floor((finalWidth - split.dividerThickness) * 0.5)
        split.setPosition(finalHalf, ofDividerAt: 0)
        isApplyingSplitLayout = false
    }

    private func teardownSplitPanesToSingle() {
        secondaryPane?.detachAllTerminalViews()

        NSLayoutConstraint.deactivate(splitContainerConstraints)
        splitContainerConstraints.removeAll()
        activeContentLeadingConstraint = nil
        activeContentTrailingConstraint = nil

        primaryPane.view.removeFromSuperview()
        secondaryPane?.view.removeFromSuperview()
        secondaryPane?.removeFromParent()
        secondaryPane = nil

        splitContainerView?.delegate = nil
        splitContainerView?.removeFromSuperview()
        splitContainerView = nil

        mountSinglePanePrimary()
        view.layoutSubtreeIfNeeded()
        DispatchQueue.global(qos: .utility).async {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func equalizeSplitDivider() {
        guard let split = splitContainerView, split.subviews.count == 2 else { return }
        splitRatio = 0.5
        let half = floor((split.bounds.width - split.dividerThickness) * 0.5)
        split.setPosition(half, ofDividerAt: 0)
        refreshActiveTerminalLayout()
    }

    private func syncTodoCapsuleAcrossPanes() {
        primaryPane.updateFloatingTodoCapsule(
            count: floatingTodoItems.count,
            hasWorkspace: floatingTodoHasWorkspace,
            isCollapsed: isFloatingTodoCollapsed
        )
        secondaryPane?.updateFloatingTodoCapsule(
            count: floatingTodoItems.count,
            hasWorkspace: floatingTodoHasWorkspace,
            isCollapsed: isFloatingTodoCollapsed
        )
    }
}

/// Pure AppKit macOS-crafted sidebar toggle control mounted at the leading edge of the workspace header.
/// Draws a crisp vector macOS sidebar glyph with state-aware visual affordances:
/// - Expanded: quiet ghost chrome with softly filled mini left-pane & list lines; nudges left on hover.
/// - Collapsed: subtle matte pill with hollow pane, accent left rail & micro expand chevron; nudges right on hover.
final class WorkspaceSidebarToggleButton: HoverClickableView {
    private(set) var isSidebarCollapsed: Bool = false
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

    func update(isCollapsed: Bool, theme: AppTheme) {
        let changed = (isSidebarCollapsed != isCollapsed) || (currentTheme.id != theme.id)
        isSidebarCollapsed = isCollapsed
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
        let text = isSidebarCollapsed ? "显示侧边栏 (⌘B)" : "隐藏侧边栏 (⌘B)"
        toolTip = text
        setAccessibilityLabel(text)
    }

    private func updateSurface(animated: Bool) {
        let isDark = currentTheme.isDark
        let bgColor: CGColor
        let borderColor: CGColor

        if isSidebarCollapsed {
            if isPressed {
                bgColor = currentTheme.accentColor.withAlphaComponent(isDark ? 0.24 : 0.18).cgColor
                borderColor = currentTheme.accentColor.withAlphaComponent(0.58).cgColor
            } else if isHovered {
                bgColor = currentTheme.accentColor.withAlphaComponent(isDark ? 0.16 : 0.12).cgColor
                borderColor = currentTheme.accentColor.withAlphaComponent(0.45).cgColor
            } else {
                bgColor = currentTheme.cardBackground.withAlphaComponent(isDark ? 0.90 : 0.96).cgColor
                borderColor = currentTheme.borderColor.cgColor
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
        if isSidebarCollapsed {
            strokeColor = (isHovered || isPressed)
                ? accent
                : currentTheme.primaryText.withAlphaComponent(isDark ? 0.84 : 0.78)
        } else {
            if isPressed {
                strokeColor = accent
            } else if isHovered {
                strokeColor = currentTheme.primaryText
            } else {
                strokeColor = currentTheme.secondaryText.withAlphaComponent(isDark ? 0.92 : 0.88)
            }
        }

        let outerPath = NSBezierPath(roundedRect: frameRect, xRadius: cornerRadius, yRadius: cornerRadius)

        if !isSidebarCollapsed {
            // Expanded: softly tinted left pane with two crisp mini session lines.
            let hoverNudge: CGFloat = isHovered ? -0.45 : 0.0
            let splitX: CGFloat = frameRect.minX + 5.2 + hoverNudge

            NSGraphicsContext.saveGraphicsState()
            outerPath.addClip()

            let paneRect = NSRect(
                x: frameRect.minX,
                y: frameRect.minY,
                width: splitX - frameRect.minX,
                height: frameRect.height
            )
            let paneFill = (isHovered || isPressed)
                ? accent.withAlphaComponent(isDark ? 0.24 : 0.18)
                : strokeColor.withAlphaComponent(isDark ? 0.16 : 0.13)
            paneFill.setFill()
            paneRect.fill()

            // Two razor-sharp horizontal bars inside the left pane
            let barStartX: CGFloat = frameRect.minX + 1.65
            let barEndX: CGFloat = max(barStartX + 1.2, splitX - 1.55)
            let barColor = (isHovered || isPressed)
                ? strokeColor.withAlphaComponent(0.90)
                : strokeColor.withAlphaComponent(0.68)
            barColor.setStroke()
            for yOffset in [CGFloat(1.75), CGFloat(-1.75)] {
                let line = NSBezierPath()
                line.lineWidth = 1.0
                line.lineCapStyle = .round
                line.move(to: NSPoint(x: barStartX, y: frameRect.midY + yOffset))
                line.line(to: NSPoint(x: barEndX, y: frameRect.midY + yOffset))
                line.stroke()
            }

            // Inner vertical split divider
            let divider = NSBezierPath()
            divider.lineWidth = 1.1
            divider.move(to: NSPoint(x: splitX, y: frameRect.minY + 0.4))
            divider.line(to: NSPoint(x: splitX, y: frameRect.maxY - 0.4))
            strokeColor.withAlphaComponent(0.88).setStroke()
            divider.stroke()

            NSGraphicsContext.restoreGraphicsState()
        } else {
            // Collapsed: hollow pane + warm accent left rail + subtle expand chevron ›
            let hoverNudge: CGFloat = isHovered ? 0.45 : 0.0
            let railX: CGFloat = frameRect.minX + 2.45 + hoverNudge
            let rail = NSBezierPath()
            rail.lineWidth = 1.65
            rail.lineCapStyle = .round
            rail.move(to: NSPoint(x: railX, y: frameRect.minY + 2.55))
            rail.line(to: NSPoint(x: railX, y: frameRect.maxY - 2.55))
            accent.withAlphaComponent((isHovered || isPressed) ? 1.0 : 0.90).setStroke()
            rail.stroke()

            let chevMidX: CGFloat = frameRect.minX + 9.4 + hoverNudge
            let chevMidY: CGFloat = frameRect.midY
            let chevSize: CGFloat = 2.05
            let chevron = NSBezierPath()
            chevron.lineWidth = 1.15
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            chevron.move(to: NSPoint(x: chevMidX - chevSize * 0.55, y: chevMidY + chevSize))
            chevron.line(to: NSPoint(x: chevMidX + chevSize * 0.55, y: chevMidY))
            chevron.line(to: NSPoint(x: chevMidX - chevSize * 0.55, y: chevMidY - chevSize))
            let chevColor = (isHovered || isPressed)
                ? accent
                : strokeColor.withAlphaComponent(0.65)
            chevColor.setStroke()
            chevron.stroke()
        }

        // Crisp outer window border on top
        outerPath.lineWidth = 1.2
        strokeColor.setStroke()
        outerPath.stroke()
    }
}

final class WorkspaceSessionStatusBadgeView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.8

        label.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func render(model: WorkspaceSessionStatusBadgeModel, theme: AppTheme) {
        label.font = AppFonts.uiMonoDigit(11, weight: .semibold)
        label.stringValue = model.displayText
        toolTip = model.tooltip

        let tint: NSColor
        switch model.kind {
        case .ready:
            tint = theme.runningColor
        case .working:
            tint = theme.accentColor
        case .waiting:
            tint = theme.isDark
                ? NSColor(calibratedRed: 0.88, green: 0.70, blue: 0.34, alpha: 1.0)
                : NSColor(calibratedRed: 0.68, green: 0.45, blue: 0.08, alpha: 1.0)
        case .toolUse:
            tint = theme.isDark
                ? NSColor(calibratedRed: 0.36, green: 0.75, blue: 0.72, alpha: 1.0)
                : NSColor(calibratedRed: 0.07, green: 0.43, blue: 0.51, alpha: 1.0)
        case .reviewing:
            tint = theme.isDark
                ? NSColor(calibratedRed: 0.47, green: 0.67, blue: 0.94, alpha: 1.0)
                : NSColor(calibratedRed: 0.16, green: 0.32, blue: 0.75, alpha: 1.0)
        case .error:
            tint = theme.isDark
                ? NSColor(calibratedRed: 0.90, green: 0.33, blue: 0.29, alpha: 1.0)
                : NSColor(calibratedRed: 0.78, green: 0.23, blue: 0.20, alpha: 1.0)
        case .exited:
            tint = theme.secondaryText
        }

        label.textColor = tint
        let bgAlpha: CGFloat = theme.isDark ? 0.14 : 0.12
        let borderAlpha: CGFloat = theme.isDark ? 0.34 : 0.30
        layer?.backgroundColor = tint.withAlphaComponent(bgAlpha).cgColor
        layer?.borderColor = tint.withAlphaComponent(borderAlpha).cgColor
    }
}

final class WelcomeSparkleBadgeView: NSView {
    private var currentTheme: AppTheme = ThemeID.claudeCode.theme

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        layer?.backgroundColor = theme.accentColor.withAlphaComponent(theme.isDark ? 0.14 : 0.12).cgColor
        layer?.borderColor = theme.accentColor.withAlphaComponent(theme.isDark ? 0.30 : 0.28).cgColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let cx: CGFloat = bounds.midX - 1.5
        let cy: CGFloat = bounds.midY - 1.0
        let outerR: CGFloat = 10.5
        let innerR: CGFloat = 2.9

        let mainStar = NSBezierPath()
        mainStar.move(to: NSPoint(x: cx, y: cy + outerR))
        mainStar.curve(
            to: NSPoint(x: cx + outerR, y: cy),
            controlPoint1: NSPoint(x: cx + innerR * 0.45, y: cy + innerR),
            controlPoint2: NSPoint(x: cx + innerR, y: cy + innerR * 0.45)
        )
        mainStar.curve(
            to: NSPoint(x: cx, y: cy - outerR),
            controlPoint1: NSPoint(x: cx + innerR, y: cy - innerR * 0.45),
            controlPoint2: NSPoint(x: cx + innerR * 0.45, y: cy - innerR)
        )
        mainStar.curve(
            to: NSPoint(x: cx - outerR, y: cy),
            controlPoint1: NSPoint(x: cx - innerR * 0.45, y: cy - innerR),
            controlPoint2: NSPoint(x: cx - innerR, y: cy - innerR * 0.45)
        )
        mainStar.curve(
            to: NSPoint(x: cx, y: cy + outerR),
            controlPoint1: NSPoint(x: cx - innerR, y: cy + innerR * 0.45),
            controlPoint2: NSPoint(x: cx - innerR * 0.45, y: cy + innerR)
        )
        mainStar.close()
        currentTheme.accentColor.setFill()
        mainStar.fill()

        let sx: CGFloat = bounds.midX + 9.0
        let sy: CGFloat = bounds.midY + 8.5
        let smallR: CGFloat = 3.5
        let smallInner: CGFloat = 1.1
        let miniStar = NSBezierPath()
        miniStar.move(to: NSPoint(x: sx, y: sy + smallR))
        miniStar.line(to: NSPoint(x: sx + smallInner, y: sy + smallInner))
        miniStar.line(to: NSPoint(x: sx + smallR, y: sy))
        miniStar.line(to: NSPoint(x: sx + smallInner, y: sy - smallInner))
        miniStar.line(to: NSPoint(x: sx, y: sy - smallR))
        miniStar.line(to: NSPoint(x: sx - smallInner, y: sy - smallInner))
        miniStar.line(to: NSPoint(x: sx - smallR, y: sy))
        miniStar.line(to: NSPoint(x: sx - smallInner, y: sy + smallInner))
        miniStar.close()
        currentTheme.accentColor.withAlphaComponent(0.82).setFill()
        miniStar.fill()
    }
}

final class WelcomeActionPillButton: HoverClickableView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var currentTheme: AppTheme = ThemeID.claudeCode.theme

    init(title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        showsPointingHandCursor = true

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: "plus", accessibilityDescription: title)?
            .withSymbolConfiguration(config)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = title
        titleLabel.lineBreakMode = .byClipping

        addSubview(iconView)
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalToConstant: 12),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -15),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hoverStateDidChange() {
        updateAppearance()
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        titleLabel.font = AppFonts.ui(12.5, weight: .medium)
        updateAppearance()
    }

    private func updateAppearance() {
        let accent = currentTheme.accentColor
        iconView.contentTintColor = accent
        titleLabel.textColor = currentTheme.primaryText
        if isHovered {
            layer?.backgroundColor = accent.withAlphaComponent(currentTheme.isDark ? 0.22 : 0.18).cgColor
            layer?.borderColor = accent.withAlphaComponent(0.55).cgColor
        } else {
            layer?.backgroundColor = currentTheme.cardBackground.cgColor
            layer?.borderColor = currentTheme.borderColor.cgColor
        }
    }
}
