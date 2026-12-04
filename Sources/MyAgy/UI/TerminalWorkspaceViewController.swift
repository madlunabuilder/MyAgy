import AppKit
import SwiftTerm

protocol TerminalWorkspaceViewControllerDelegate: AnyObject {
    func workspaceDidRequestToggleHibernateCurrentSession()
}

final class TerminalWorkspaceViewController: NSViewController {
    weak var delegate: TerminalWorkspaceViewControllerDelegate?

    private let headerView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let headerBottomLine = NSView()

    private let terminalContainer = NSView()
    private let placeholderView = NSView()
    private let placeholderTitle = NSTextField(labelWithString: "")
    private let placeholderSubtitle = NSTextField(labelWithString: "")
    private let placeholderActionButton = NSButton(title: "打开会话", target: nil, action: nil)

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var currentSession: SessionItem?
    private var totalDiscoveredCount: Int = 0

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
        applyTheme(currentTheme)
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
    }

    func showSession(
        _ session: SessionItem?,
        terminalView: LocalProcessTerminalView?,
        runtimeState: SessionRuntimeState,
        allMountedViews: [LocalProcessTerminalView],
        totalDiscoveredCount: Int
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

        titleLabel.stringValue = session.title
        titleLabel.toolTip = session.effectiveWorkingDirectory

        if let terminalView {
            if terminalView.superview !== terminalContainer {
                terminalContainer.addSubview(terminalView)
                NSLayoutConstraint.activate([
                    terminalView.topAnchor.constraint(equalTo: terminalContainer.topAnchor, constant: 4),
                    terminalView.bottomAnchor.constraint(equalTo: terminalContainer.bottomAnchor, constant: -4),
                    terminalView.leadingAnchor.constraint(equalTo: terminalContainer.leadingAnchor, constant: 6),
                    terminalView.trailingAnchor.constraint(equalTo: terminalContainer.trailingAnchor, constant: -6),
                ])
            }
            terminalView.isHidden = false
            placeholderView.isHidden = true
            view.window?.makeFirstResponder(terminalView)
        } else {
            placeholderTitle.stringValue = "当前会话已休眠，后台内存已释放"
            placeholderSubtitle.stringValue = session.displayPath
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

        headerBottomLine.translatesAutoresizingMaskIntoConstraints = false
        headerBottomLine.wantsLayer = true

        headerView.addSubview(titleLabel)
        headerView.addSubview(headerBottomLine)

        view.addSubview(headerView)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: view.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 38),

            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerView.trailingAnchor, constant: -14),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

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

    // MARK: - Actions

    @objc private func handlePlaceholderAction() {
        delegate?.workspaceDidRequestToggleHibernateCurrentSession()
    }
}
