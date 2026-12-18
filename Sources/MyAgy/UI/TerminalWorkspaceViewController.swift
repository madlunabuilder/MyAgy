import AppKit
import CoreText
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
    func workspaceDidRequestToggleHibernateCurrentSession()
    func workspaceDidRequestNewSession()
    func workspaceDidToggleFloatingTodoCollapsed()
    func workspaceDidCompleteFloatingTodo(id: String)
    func workspaceDidRequestOpenTodoPanel()
}

final class TerminalWorkspaceViewController: NSViewController {
    weak var delegate: TerminalWorkspaceViewControllerDelegate?

    private let headerView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let sessionStatusBadge = WorkspaceSessionStatusBadgeView()
    private let todoCapsuleButton = WorkspaceTodoCapsuleButton()
    private let headerBottomLine = NSView()

    private var badgeTrailingToTodoConstraint: NSLayoutConstraint!
    private var badgeTrailingToHeaderConstraint: NSLayoutConstraint!
    private var titleTrailingToTodoConstraint: NSLayoutConstraint!
    private var titleTrailingToHeaderConstraint: NSLayoutConstraint!

    private let terminalContainer = NSView()
    private let todoFloatingCard = WorkspaceTodoFloatingCardView()
    private let placeholderView = NSView()
    private let welcomeBadgeView = WelcomeSparkleBadgeView()
    private let placeholderTitle = NSTextField(labelWithString: "")
    private let placeholderSubtitle = NSTextField(labelWithString: "")
    private let placeholderActionButton = NSButton(title: "打开会话", target: nil, action: nil)
    private let welcomeNewSessionButton = WelcomeActionPillButton(title: "新建会话")
    private let placeholderHint = NSTextField(labelWithString: "")

    private struct TerminalLayoutConstraints {
        let top: NSLayoutConstraint
        let leading: NSLayoutConstraint
        let trailing: NSLayoutConstraint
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
    private var floatingTodoItems: [TodoItem] = []
    private var floatingTodoHasWorkspace: Bool = false
    private var isFloatingTodoCollapsed: Bool = false

    var onTerminalContainerWidthChanged: ((CGFloat) -> Void)?

    var currentTerminalContainerWidth: CGFloat {
        terminalContainer.bounds.width
    }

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

    func expectedTerminalFrame(for font: NSFont) -> NSRect {
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        return TerminalLayoutCalculator.expectedTerminalFrame(
            containerBounds: terminalContainer.bounds,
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

    private func reportContainerWidthIfChanged() {
        let w = terminalContainer.bounds.width
        guard w >= 160, abs(w - lastReportedContainerWidth) >= 1.0 else { return }
        lastReportedContainerWidth = w
        onTerminalContainerWidthChanged?(w)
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

    private func updateTerminalAlignment(for terminalView: LocalProcessTerminalView) {
        guard let constraints = terminalConstraints[ObjectIdentifier(terminalView)] else { return }
        let containerBounds = terminalContainer.bounds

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

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        view.layer?.backgroundColor = theme.terminalBackground.cgColor
        headerView.layer?.backgroundColor = theme.headerBackground.cgColor
        headerBottomLine.layer?.backgroundColor = theme.borderColor.cgColor
        terminalContainer.layer?.backgroundColor = theme.terminalBackground.cgColor
        placeholderView.layer?.backgroundColor = theme.terminalBackground.cgColor

        titleLabel.font = AppFonts.ui(13.5, weight: .semibold)
        titleLabel.textColor = theme.primaryText
        renderSessionStatusBadge(force: true)
        welcomeBadgeView.applyTheme(theme)
        welcomeNewSessionButton.applyTheme(theme)
        applyPlaceholderTypography(for: theme)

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
        updateHeaderTrailingConstraints()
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

    func updateGreetingContext(accountName: String?, isAccountPrivate: Bool) {
        let changed = (greetingAccountName != accountName) || (isGreetingAccountPrivate != isAccountPrivate)
        greetingAccountName = accountName
        isGreetingAccountPrivate = isAccountPrivate
        if changed && currentSession == nil && !placeholderView.isHidden {
            renderWelcomeGreeting()
        }
    }

    func refreshGreetingIfVisible() {
        if currentSession == nil && !placeholderView.isHidden {
            renderWelcomeGreeting()
        }
    }

    private func applyPlaceholderTypography(for theme: AppTheme) {
        if isShowingWelcomeMode {
            placeholderTitle.font = AppFonts.ui(24, weight: .semibold)
            placeholderTitle.textColor = theme.primaryText
            placeholderSubtitle.font = AppFonts.ui(14, weight: .regular)
            placeholderSubtitle.textColor = theme.secondaryText
        } else {
            placeholderTitle.font = AppFonts.ui(15.5, weight: .semibold)
            placeholderTitle.textColor = theme.primaryText
            placeholderSubtitle.font = AppFonts.ui(12.5, weight: .regular)
            placeholderSubtitle.textColor = theme.secondaryText
        }
        placeholderActionButton.font = AppFonts.ui(12.5, weight: .medium)
        placeholderHint.font = AppFonts.ui(11.5, weight: .regular)
        placeholderHint.textColor = theme.secondaryText.withAlphaComponent(0.75)
    }

    private func renderWelcomeGreeting() {
        isShowingWelcomeMode = true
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

    func updateSessionStatus(_ status: WorkspaceSessionStatusBadgeModel?) {
        currentStatusBadge = status
        renderSessionStatusBadge(force: false)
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
        guard badgeTrailingToTodoConstraint != nil else { return }
        let showBadge = !sessionStatusBadge.isHidden
        let showTodo = !todoCapsuleButton.isHidden

        badgeTrailingToTodoConstraint.isActive = showBadge && showTodo
        badgeTrailingToHeaderConstraint.isActive = showBadge && !showTodo
        titleTrailingToTodoConstraint.isActive = !showBadge && showTodo
        titleTrailingToHeaderConstraint.isActive = !showBadge && !showTodo
    }

    func showSession(
        _ session: SessionItem?,
        terminalView: LocalProcessTerminalView?,
        runtimeState: SessionRuntimeState,
        allMountedViews: [LocalProcessTerminalView],
        totalDiscoveredCount: Int,
        isPrivate: Bool = false,
        statusBadge: WorkspaceSessionStatusBadgeModel? = nil
    ) {
        self.currentSession = session
        self.totalDiscoveredCount = totalDiscoveredCount
        _ = runtimeState

        for mounted in allMountedViews where mounted !== terminalView {
            mounted.isHidden = true
        }

        guard let session else {
            titleLabel.stringValue = ""
            titleLabel.toolTip = nil
            updateSessionStatus(nil)

            renderWelcomeGreeting()
            placeholderView.isHidden = false
            return
        }

        titleLabel.stringValue = isPrivate ? SessionStore.privacyMask : session.title
        titleLabel.toolTip = isPrivate ? SessionStore.privacyMask : session.effectiveWorkingDirectory
        updateSessionStatus(statusBadge)

        if let terminalView {
            if terminalView.superview !== terminalContainer {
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
            terminalView.isHidden = false
            placeholderView.isHidden = true
            enableMetalIfNeeded(on: terminalView)
            updateTerminalAlignment(for: terminalView)
            view.window?.makeFirstResponder(terminalView)
            if let myAgyTerm = terminalView as? MyAgyTerminalView {
                DispatchQueue.main.async { [weak self, weak myAgyTerm] in
                    guard let self, let myAgyTerm, !myAgyTerm.isHidden else { return }
                    self.updateTerminalAlignment(for: myAgyTerm)
                    myAgyTerm.syncWindowSizeToProcess(force: false)
                }
            }
        } else {
            isShowingWelcomeMode = false
            applyPlaceholderTypography(for: currentTheme)
            welcomeBadgeView.isHidden = true
            welcomeNewSessionButton.isHidden = true
            placeholderHint.isHidden = true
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
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sessionStatusBadge.translatesAutoresizingMaskIntoConstraints = false
        sessionStatusBadge.isHidden = true
        sessionStatusBadge.setContentHuggingPriority(.required, for: .horizontal)
        sessionStatusBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        todoCapsuleButton.translatesAutoresizingMaskIntoConstraints = false
        todoCapsuleButton.isHidden = true
        todoCapsuleButton.setContentHuggingPriority(.required, for: .horizontal)
        todoCapsuleButton.setContentCompressionResistancePriority(.required, for: .horizontal)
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
        headerView.addSubview(sessionStatusBadge)
        headerView.addSubview(todoCapsuleButton)
        headerView.addSubview(headerBottomLine)

        view.addSubview(headerView)

        badgeTrailingToTodoConstraint = sessionStatusBadge.trailingAnchor.constraint(
            lessThanOrEqualTo: todoCapsuleButton.leadingAnchor,
            constant: -10
        )
        badgeTrailingToHeaderConstraint = sessionStatusBadge.trailingAnchor.constraint(
            lessThanOrEqualTo: headerView.trailingAnchor,
            constant: -12
        )
        titleTrailingToTodoConstraint = titleLabel.trailingAnchor.constraint(
            lessThanOrEqualTo: todoCapsuleButton.leadingAnchor,
            constant: -10
        )
        titleTrailingToHeaderConstraint = titleLabel.trailingAnchor.constraint(
            lessThanOrEqualTo: headerView.trailingAnchor,
            constant: -12
        )

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: view.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 38),

            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            sessionStatusBadge.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            sessionStatusBadge.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            todoCapsuleButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -12),
            todoCapsuleButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerBottomLine.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            headerBottomLine.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            headerBottomLine.bottomAnchor.constraint(equalTo: headerView.bottomAnchor),
            headerBottomLine.heightAnchor.constraint(equalToConstant: 1),
        ])
        updateHeaderTrailingConstraints()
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

        welcomeBadgeView.translatesAutoresizingMaskIntoConstraints = false

        placeholderTitle.translatesAutoresizingMaskIntoConstraints = false
        placeholderTitle.font = AppFonts.ui(24, weight: .semibold)
        placeholderTitle.alignment = .center

        placeholderSubtitle.translatesAutoresizingMaskIntoConstraints = false
        placeholderSubtitle.font = AppFonts.ui(14, weight: .regular)
        placeholderSubtitle.alignment = .center

        placeholderActionButton.translatesAutoresizingMaskIntoConstraints = false
        placeholderActionButton.bezelStyle = .rounded
        placeholderActionButton.controlSize = .large
        placeholderActionButton.font = AppFonts.ui(12.5, weight: .medium)
        placeholderActionButton.target = self
        placeholderActionButton.action = #selector(handlePlaceholderAction)

        welcomeNewSessionButton.translatesAutoresizingMaskIntoConstraints = false
        welcomeNewSessionButton.onTap = { [weak self] in
            self?.delegate?.workspaceDidRequestNewSession()
        }

        placeholderHint.translatesAutoresizingMaskIntoConstraints = false
        placeholderHint.font = AppFonts.ui(11.5, weight: .regular)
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

private final class WorkspaceSessionStatusBadgeView: NSView {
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
        label.font = AppFonts.uiMonoDigit(10, weight: .semibold)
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

private final class WelcomeSparkleBadgeView: NSView {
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

private final class WelcomeActionPillButton: HoverClickableView {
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
