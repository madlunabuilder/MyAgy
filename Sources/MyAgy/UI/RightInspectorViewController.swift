import AppKit
import SwiftUI

final class RightInspectorViewController: NSViewController {
    let state: RightInspectorState
    let metricsStore: TokenMetricsStore

    private let borderView = NSView()
    private var hostingView: NSHostingView<RightInspectorRootView>!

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
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 456, height: 700))
        root.wantsLayer = true
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        borderView.translatesAutoresizingMaskIntoConstraints = false
        borderView.wantsLayer = true

        hostingView = NSHostingView(rootView: RightInspectorRootView(state: state, metricsStore: metricsStore))
        hostingView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(borderView)
        view.addSubview(hostingView)

        NSLayoutConstraint.activate([
            borderView.topAnchor.constraint(equalTo: view.topAnchor),
            borderView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            borderView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            borderView.widthAnchor.constraint(equalToConstant: 1),

            hostingView.topAnchor.constraint(equalTo: view.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hostingView.leadingAnchor.constraint(equalTo: borderView.trailingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        applyTheme(state.activeTheme)
    }

    func applyTheme(_ theme: AppTheme) {
        state.activeTheme = theme
        borderView.layer?.backgroundColor = theme.borderColor.cgColor
        hostingView?.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
    }
}
