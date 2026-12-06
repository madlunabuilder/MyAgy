import AppKit

/// Manages collapse state, safe optional constraints, chevron button sync, and dirty-reload tracking
/// for collapsible sidebar cards (Default Workspace & Archive).
final class SidebarCollapsibleCardController {
    private(set) var isCollapsed: Bool
    var needsReloadOnExpand: Bool = false

    private var collapsedConstraint: NSLayoutConstraint?
    private var expandedConstraints: [NSLayoutConstraint] = []
    private weak var dividerView: NSView?
    private weak var scrollView: NSScrollView?
    private weak var collapseButton: NSButton?
    private var expandTooltip: String = ""
    private var collapseTooltip: String = ""
    private var symbolProvider: ((String, String) -> NSImage?)?

    init(initialCollapsed: Bool) {
        self.isCollapsed = initialCollapsed
    }

    func attach(
        collapsedConstraint: NSLayoutConstraint,
        expandedConstraints: [NSLayoutConstraint],
        dividerView: NSView,
        scrollView: NSScrollView,
        collapseButton: NSButton,
        expandTooltip: String,
        collapseTooltip: String,
        symbolProvider: @escaping (String, String) -> NSImage?
    ) {
        self.collapsedConstraint = collapsedConstraint
        self.expandedConstraints = expandedConstraints
        self.dividerView = dividerView
        self.scrollView = scrollView
        self.collapseButton = collapseButton
        self.expandTooltip = expandTooltip
        self.collapseTooltip = collapseTooltip
        self.symbolProvider = symbolProvider
    }

    func setCollapsed(
        _ collapsed: Bool,
        onNotify: (() -> Void)? = nil,
        onBeforeShowExpanded: (() -> Void)? = nil,
        onAfterStateApplied: (() -> Void)? = nil
    ) {
        isCollapsed = collapsed
        onNotify?()

        guard let collapsedConstraint else {
            // Safe when restoreExpansionState is called before viewDidLoad().
            return
        }

        if collapsed {
            NSLayoutConstraint.deactivate(expandedConstraints)
            collapsedConstraint.isActive = true
            dividerView?.isHidden = true
            scrollView?.isHidden = true
        } else {
            collapsedConstraint.isActive = false
            NSLayoutConstraint.activate(expandedConstraints)
            onBeforeShowExpanded?()
            dividerView?.isHidden = false
            scrollView?.isHidden = false
        }

        let symbolName = collapsed ? "chevron.right" : "chevron.down"
        let tip = collapsed ? expandTooltip : collapseTooltip
        collapseButton?.image = symbolProvider?(symbolName, tip)
        collapseButton?.toolTip = tip

        onAfterStateApplied?()
    }
}
