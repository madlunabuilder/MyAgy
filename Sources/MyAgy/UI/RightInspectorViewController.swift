import AppKit
import Darwin
import SwiftUI

final class RightInspectorViewController: NSViewController {
    static let cardInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
    static let cardCornerRadius: CGFloat = 8

    let state: RightInspectorState
    let metricsStore: TokenMetricsStore

    private let cardContainerView = NSView()
    private var hostingView: NSHostingView<RightInspectorRootView>?
    private var hostingConstraints: [NSLayoutConstraint] = []

    var hasMountedHostingViewForTesting: Bool {
        hostingView != nil
    }

    var cardCornerRadiusForTesting: CGFloat {
        cardContainerView.layer?.cornerRadius ?? 0
    }

    var cardFrameInsetsForTesting: NSEdgeInsets {
        Self.cardInsets
    }

    init(state: RightInspectorState, metricsStore: TokenMetricsStore) {
        self.state = state
        self.metricsStore = metricsStore
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 468, height: 700))
        root.wantsLayer = true
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        cardContainerView.translatesAutoresizingMaskIntoConstraints = false
        cardContainerView.wantsLayer = true
        cardContainerView.layer?.cornerRadius = Self.cardCornerRadius
        cardContainerView.layer?.cornerCurve = .continuous
        cardContainerView.layer?.borderWidth = 1
        cardContainerView.layer?.masksToBounds = true

        view.addSubview(cardContainerView)

        NSLayoutConstraint.activate([
            cardContainerView.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.cardInsets.top),
            cardContainerView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Self.cardInsets.bottom),
            cardContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Self.cardInsets.left),
            cardContainerView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Self.cardInsets.right),
        ])

        applyTheme(state.activeTheme)
        if state.isVisible {
            mountHostingViewIfNeeded()
        }
    }

    /// Mounts the SwiftUI hosting view lazily when expanded, and destroys the entire
    /// SwiftUI view tree + AttributeGraph backing when collapsed to save resident memory.
    func setDrawerVisible(_ visible: Bool) {
        state.isVisible = visible
        if visible {
            mountHostingViewIfNeeded()
        } else {
            teardownHostingView()
        }
    }

    func applyTheme(_ theme: AppTheme) {
        state.activeTheme = theme
        view.layer?.backgroundColor = theme.sidebarBackground.cgColor
        cardContainerView.layer?.backgroundColor = theme.terminalBackground.cgColor
        cardContainerView.layer?.borderColor = theme.borderColor.cgColor
        hostingView?.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
    }

    private func mountHostingViewIfNeeded() {
        guard hostingView == nil else { return }
        _ = view
        let host = NSHostingView(rootView: RightInspectorRootView(state: state, metricsStore: metricsStore))
        host.translatesAutoresizingMaskIntoConstraints = false
        host.appearance = NSAppearance(named: state.activeTheme.isDark ? .darkAqua : .aqua)
        cardContainerView.addSubview(host)
        let constraints = [
            host.topAnchor.constraint(equalTo: cardContainerView.topAnchor),
            host.bottomAnchor.constraint(equalTo: cardContainerView.bottomAnchor),
            host.leadingAnchor.constraint(equalTo: cardContainerView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: cardContainerView.trailingAnchor),
        ]
        NSLayoutConstraint.activate(constraints)
        hostingConstraints = constraints
        hostingView = host
    }

    private func teardownHostingView() {
        guard let host = hostingView else { return }
        NSLayoutConstraint.deactivate(hostingConstraints)
        hostingConstraints.removeAll()
        host.removeFromSuperview()
        hostingView = nil
        DispatchQueue.global(qos: .utility).async {
            malloc_zone_pressure_relief(nil, 0)
        }
    }
}
