import AppKit
import Darwin
import Foundation

enum FilePreviewKind: Equatable {
    case text(lineCount: Int, truncated: Bool)
    case image(width: Int, height: Int)
    case binary
    case missing
}

struct LoadedFilePreview {
    enum Payload {
        case text(content: String, lineCount: Int, truncated: Bool, fileSizeBytes: Int64)
        case image(image: NSImage, pixelWidth: Int, pixelHeight: Int, fileSizeBytes: Int64)
        case binary(fileSizeBytes: Int64, modifiedAt: Date?)
        case missing(parentExists: Bool)
    }

    let target: TerminalFileLinkTarget
    let payload: Payload

    var kind: FilePreviewKind {
        switch payload {
        case .text(_, let count, let truncated, _):
            return .text(lineCount: count, truncated: truncated)
        case .image(_, let w, let h, _):
            return .image(width: w, height: h)
        case .binary:
            return .binary
        case .missing:
            return .missing
        }
    }
}

enum FilePreviewContentLoader {
    static let maxTextPreviewBytes: Int = 512 * 1024 // 512 KB cap to protect 8GB RAM
    static let maxImagePreviewBytes: Int64 = 20 * 1024 * 1024

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "icns", "svg"
    ]

    static func load(target: TerminalFileLinkTarget, fileManager: FileManager = .default) -> LoadedFilePreview {
        let url = target.fileURL
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            let parentExists = TerminalFileLinkResolver.nearestExistingDirectory(for: url, fileManager: fileManager) != nil
            return LoadedFilePreview(target: target, payload: .missing(parentExists: parentExists))
        }

        let attrs = try? fileManager.attributesOfItem(atPath: url.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let modifiedAt = attrs?[.modificationDate] as? Date
        let ext = url.pathExtension.lowercased()

        // 1. Image preview
        if imageExtensions.contains(ext),
           fileSize > 0,
           fileSize <= maxImagePreviewBytes,
           let image = NSImage(contentsOf: url) {
            let rep = image.representations.first
            let pxW = rep?.pixelsWide ?? Int(round(image.size.width))
            let pxH = rep?.pixelsHigh ?? Int(round(image.size.height))
            return LoadedFilePreview(
                target: target,
                payload: .image(image: image, pixelWidth: max(0, pxW), pixelHeight: max(0, pxH), fileSizeBytes: fileSize)
            )
        }

        // 2. Bounded read for text vs binary detection
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return LoadedFilePreview(target: target, payload: .binary(fileSizeBytes: fileSize, modifiedAt: modifiedAt))
        }
        defer { try? handle.close() }

        let chunk: Data
        if #available(macOS 10.15.4, *) {
            chunk = (try? handle.read(upToCount: maxTextPreviewBytes)) ?? Data()
        } else {
            chunk = handle.readData(ofLength: maxTextPreviewBytes)
        }

        let truncated = fileSize > Int64(chunk.count)
        let sampleLen = min(chunk.count, 8192)
        let looksBinary = chunk.prefix(sampleLen).contains(0x00)
        if looksBinary {
            return LoadedFilePreview(target: target, payload: .binary(fileSizeBytes: fileSize, modifiedAt: modifiedAt))
        }

        let decodedText: String?
        if let utf8 = String(data: chunk, encoding: .utf8) {
            decodedText = utf8
        } else if let utf16 = String(data: chunk, encoding: .utf16) {
            decodedText = utf16
        } else if let latin1 = String(data: chunk, encoding: .isoLatin1) {
            decodedText = latin1
        } else {
            decodedText = nil
        }

        guard let text = decodedText else {
            return LoadedFilePreview(target: target, payload: .binary(fileSizeBytes: fileSize, modifiedAt: modifiedAt))
        }

        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lineCount = normalized.isEmpty ? 0 : normalized.split(separator: "\n", omittingEmptySubsequences: false).count
        return LoadedFilePreview(
            target: target,
            payload: .text(content: normalized, lineCount: lineCount, truncated: truncated, fileSizeBytes: fileSize)
        )
    }

    static func formatFileSize(_ bytes: Int64) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 {
            return String(format: "%.1f KB", kb)
        }
        let mb = kb / 1024.0
        if mb < 1024.0 {
            return String(format: "%.1f MB", mb)
        }
        return String(format: "%.2f GB", mb / 1024.0)
    }
}

/// Custom NSWindow subclass that lets Escape dismiss the preview immediately and return focus to terminal.
private final class PreviewPanelWindow: NSWindow {
    var onEscapePressed: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }
}

/// Pure AppKit non-modal in-app file preview window.
/// Releases all text/image buffers on close for zero idle memory footprint.
final class FilePreviewWindowController: NSWindowController, NSWindowDelegate {
    private let cardView = NSView()
    private let headerView = NSView()
    private let fileIconView = NSImageView()
    private let fileNameLabel = NSTextField(labelWithString: "")
    private let lineBadgeView = PreviewLineBadgeView()
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let copyPathButton = PreviewActionPillButton(title: "拷贝路径", symbolName: "doc.on.doc", isPrimary: false)
    private let revealButton = PreviewActionPillButton(title: "打开目录", symbolName: "folder", isPrimary: false)
    private let openExternalButton = PreviewActionPillButton(title: "默认应用", symbolName: "arrow.up.forward.app", isPrimary: true)
    private let headerDivider = NSView()

    private let noticeBar = NSView()
    private let noticeLabel = NSTextField(labelWithString: "")
    private var noticeBarHeightConstraint: NSLayoutConstraint!

    private let contentHostView = NSView()
    private var activeContentView: NSView?
    private var activeTextView: NSTextView?

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var currentTerminalFont: NSFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private var currentTarget: TerminalFileLinkTarget?
    private var currentPreview: LoadedFilePreview?
    private var copyFeedbackWorkItem: DispatchWorkItem?
    private(set) var isOpen: Bool = false

    var onWindowClosed: (() -> Void)?

    var hasMountedContentForTesting: Bool {
        activeContentView != nil
    }

    var currentTargetForTesting: TerminalFileLinkTarget? {
        currentTarget
    }

    var previewKindForTesting: FilePreviewKind? {
        currentPreview?.kind
    }

    var highlightedLineRangeForTesting: ClosedRange<Int>? {
        currentTarget?.lineRange
    }

    init() {
        let win = PreviewPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true
        )
        win.title = "文件预览"
        win.titleVisibility = .hidden
        win.minSize = NSSize(width: 520, height: 360)
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        win.onEscapePressed = { [weak self] in
            self?.closePreview()
        }
        setupWindowContent(on: win)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        copyFeedbackWorkItem?.cancel()
    }

    func open(
        target: TerminalFileLinkTarget,
        theme: AppTheme,
        terminalFont: NSFont,
        relativeTo parentWindow: NSWindow? = nil,
        activateWindow: Bool = true
    ) {
        currentTheme = theme
        currentTerminalFont = terminalFont
        currentTarget = target

        let loaded = FilePreviewContentLoader.load(target: target)
        currentPreview = loaded

        if let win = window {
            win.title = target.displayFileName
            if !isOpen, let parent = parentWindow {
                positionWindow(win, relativeTo: parent)
            }
        }

        renderLoadedPreview(loaded)
        applyTheme(theme, terminalFont: terminalFont)

        isOpen = true
        if activateWindow {
            window?.makeKeyAndOrderFront(nil)
            if let textView = activeTextView {
                window?.makeFirstResponder(textView)
            }
        }
    }

    func applyTheme(_ theme: AppTheme, terminalFont: NSFont? = nil) {
        currentTheme = theme
        if let terminalFont {
            currentTerminalFont = terminalFont
        }
        guard let win = window else { return }
        win.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        win.backgroundColor = theme.sidebarBackground
        win.contentView?.layer?.backgroundColor = theme.sidebarBackground.cgColor

        cardView.layer?.backgroundColor = theme.terminalBackground.cgColor
        cardView.layer?.borderColor = theme.borderColor.cgColor
        headerView.layer?.backgroundColor = theme.headerBackground.cgColor
        headerDivider.layer?.backgroundColor = theme.borderColor.cgColor

        noticeBar.layer?.backgroundColor = theme.accentColor.withAlphaComponent(theme.isDark ? 0.14 : 0.11).cgColor
        noticeLabel.font = AppFonts.ui(11.5, weight: .medium)
        noticeLabel.textColor = theme.accentColor

        fileNameLabel.font = AppFonts.ui(13.5, weight: .semibold)
        fileNameLabel.textColor = theme.primaryText
        subtitleLabel.font = AppFonts.ui(11, weight: .regular)
        subtitleLabel.textColor = theme.secondaryText

        lineBadgeView.applyTheme(theme)
        copyPathButton.applyTheme(theme)
        revealButton.applyTheme(theme)
        openExternalButton.applyTheme(theme)

        if let loaded = currentPreview, isOpen {
            renderLoadedPreview(loaded)
        }
    }

    func closePreview() {
        copyFeedbackWorkItem?.cancel()
        copyFeedbackWorkItem = nil
        window?.orderOut(nil)
        teardownContent()
        let wasOpen = isOpen
        isOpen = false
        if wasOpen {
            onWindowClosed?()
        }
    }

    func windowWillClose(_ notification: Notification) {
        copyFeedbackWorkItem?.cancel()
        copyFeedbackWorkItem = nil
        teardownContent()
        let wasOpen = isOpen
        isOpen = false
        if wasOpen {
            onWindowClosed?()
        }
    }

    // MARK: - Setup

    private func setupWindowContent(on win: NSWindow) {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 780, height: 560))
        root.wantsLayer = true
        win.contentView = root

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 8
        cardView.layer?.cornerCurve = .continuous
        cardView.layer?.borderWidth = 1
        cardView.layer?.masksToBounds = true
        root.addSubview(cardView)

        headerView.translatesAutoresizingMaskIntoConstraints = false
        headerView.wantsLayer = true

        fileIconView.translatesAutoresizingMaskIntoConstraints = false
        fileIconView.imageScaling = .scaleProportionallyUpOrDown

        fileNameLabel.translatesAutoresizingMaskIntoConstraints = false
        fileNameLabel.lineBreakMode = .byTruncatingMiddle
        fileNameLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        fileNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        lineBadgeView.translatesAutoresizingMaskIntoConstraints = false
        lineBadgeView.isHidden = true
        lineBadgeView.setContentHuggingPriority(.required, for: .horizontal)
        lineBadgeView.setContentCompressionResistancePriority(.required, for: .horizontal)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleRow = NSStackView(views: [fileNameLabel, lineBadgeView])
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6

        let titleStack = NSStackView(views: [titleRow, subtitleLabel])
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 1

        copyPathButton.translatesAutoresizingMaskIntoConstraints = false
        copyPathButton.onTap = { [weak self] in self?.handleCopyPath() }

        revealButton.translatesAutoresizingMaskIntoConstraints = false
        revealButton.onTap = { [weak self] in self?.handleRevealInFinder() }

        openExternalButton.translatesAutoresizingMaskIntoConstraints = false
        openExternalButton.onTap = { [weak self] in self?.handleOpenExternal() }

        let actionStack = NSStackView(views: [copyPathButton, revealButton, openExternalButton])
        actionStack.translatesAutoresizingMaskIntoConstraints = false
        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 6
        actionStack.setContentHuggingPriority(.required, for: .horizontal)
        actionStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.wantsLayer = true

        headerView.addSubview(fileIconView)
        headerView.addSubview(titleStack)
        headerView.addSubview(actionStack)
        headerView.addSubview(headerDivider)

        noticeBar.translatesAutoresizingMaskIntoConstraints = false
        noticeBar.wantsLayer = true
        noticeBar.isHidden = true
        noticeLabel.translatesAutoresizingMaskIntoConstraints = false
        noticeLabel.lineBreakMode = .byTruncatingTail
        noticeBar.addSubview(noticeLabel)

        contentHostView.translatesAutoresizingMaskIntoConstraints = false
        contentHostView.wantsLayer = true

        cardView.addSubview(headerView)
        cardView.addSubview(noticeBar)
        cardView.addSubview(contentHostView)

        noticeBarHeightConstraint = noticeBar.heightAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            cardView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            cardView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            cardView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),

            headerView.topAnchor.constraint(equalTo: cardView.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 50),

            fileIconView.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 12),
            fileIconView.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            fileIconView.widthAnchor.constraint(equalToConstant: 22),
            fileIconView.heightAnchor.constraint(equalToConstant: 22),

            titleStack.leadingAnchor.constraint(equalTo: fileIconView.trailingAnchor, constant: 9),
            titleStack.trailingAnchor.constraint(lessThanOrEqualTo: actionStack.leadingAnchor, constant: -12),
            titleStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            actionStack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -12),
            actionStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerDivider.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            headerDivider.bottomAnchor.constraint(equalTo: headerView.bottomAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: 1),

            noticeBar.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            noticeBar.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            noticeBar.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            noticeBarHeightConstraint,

            noticeLabel.leadingAnchor.constraint(equalTo: noticeBar.leadingAnchor, constant: 14),
            noticeLabel.trailingAnchor.constraint(lessThanOrEqualTo: noticeBar.trailingAnchor, constant: -14),
            noticeLabel.centerYAnchor.constraint(equalTo: noticeBar.centerYAnchor),

            contentHostView.topAnchor.constraint(equalTo: noticeBar.bottomAnchor),
            contentHostView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            contentHostView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            contentHostView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
        ])
    }

    // MARK: - Rendering

    private func renderLoadedPreview(_ loaded: LoadedFilePreview) {
        teardownContentViewOnly()

        let target = loaded.target
        let path = target.fileURL.path
        fileIconView.image = NSWorkspace.shared.icon(forFile: path)
        fileNameLabel.stringValue = target.displayFileName
        fileNameLabel.toolTip = path

        if let badge = target.lineBadgeText {
            lineBadgeView.setText(badge)
            lineBadgeView.isHidden = false
        } else {
            lineBadgeView.isHidden = true
        }

        let shortPath = SessionItem.abbreviatePath(path)
        openExternalButton.isHidden = !target.exists

        switch loaded.payload {
        case .text(let content, let lineCount, let truncated, let fileSize):
            let sizeText = FilePreviewContentLoader.formatFileSize(fileSize)
            subtitleLabel.stringValue = "\(shortPath) · \(sizeText) · \(lineCount) 行"
            if truncated {
                noticeLabel.stringValue = "文件较大（\(sizeText)），当前已预览前 512 KB · 点击右上角「默认应用」查看完整文件"
                noticeBar.isHidden = false
                noticeBarHeightConstraint.constant = 28
            } else {
                noticeBar.isHidden = true
                noticeBarHeightConstraint.constant = 0
            }
            mountTextPreview(content: content, lineCount: lineCount, fileExtension: target.fileURL.pathExtension.lowercased(), lineRange: target.lineRange)

        case .image(let image, let pxW, let pxH, let fileSize):
            let sizeText = FilePreviewContentLoader.formatFileSize(fileSize)
            let dimText = (pxW > 0 && pxH > 0) ? "\(pxW) × \(pxH)" : ""
            subtitleLabel.stringValue = dimText.isEmpty ? "\(shortPath) · \(sizeText)" : "\(shortPath) · \(dimText) · \(sizeText)"
            noticeBar.isHidden = true
            noticeBarHeightConstraint.constant = 0
            mountImagePreview(image: image)

        case .binary(let fileSize, let modifiedAt):
            let sizeText = FilePreviewContentLoader.formatFileSize(fileSize)
            subtitleLabel.stringValue = "\(shortPath) · \(sizeText)"
            noticeBar.isHidden = true
            noticeBarHeightConstraint.constant = 0
            mountInfoCard(
                icon: NSWorkspace.shared.icon(forFile: path),
                title: target.displayFileName,
                detail: buildBinaryDetail(sizeText: sizeText, modifiedAt: modifiedAt),
                pathText: path,
                canOpenExternal: true,
                canReveal: true
            )

        case .missing(let parentExists):
            subtitleLabel.stringValue = shortPath
            noticeBar.isHidden = true
            noticeBarHeightConstraint.constant = 0
            mountInfoCard(
                icon: NSImage(systemSymbolName: "doc.questionmark", accessibilityDescription: "文件不存在"),
                title: "文件不存在或已被移动",
                detail: "无法在本地找到该路径，可能已被删除或重命名。",
                pathText: path,
                canOpenExternal: false,
                canReveal: parentExists
            )
        }
    }

    private func mountTextPreview(
        content: String,
        lineCount: Int,
        fileExtension: String,
        lineRange: ClosedRange<Int>?
    ) {
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = true
        scrollView.backgroundColor = currentTheme.terminalBackground
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = true
        textView.backgroundColor = currentTheme.terminalBackground
        textView.textContainerInset = NSSize(width: 10, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        let (attributed, scrollTargetRange) = buildAttributedCodeText(
            content: content,
            lineCount: lineCount,
            fileExtension: fileExtension,
            highlightRange: lineRange
        )
        textView.textStorage?.setAttributedString(attributed)
        scrollView.documentView = textView
        activeTextView = textView

        mountContentView(scrollView)

        if let scrollTargetRange {
            DispatchQueue.main.async { [weak textView, weak scrollView] in
                guard let textView, let scrollView else { return }
                textView.layoutManager?.ensureLayout(for: textView.textContainer!)
                if let lm = textView.layoutManager, let tc = textView.textContainer {
                    let glyphRange = lm.glyphRange(forCharacterRange: scrollTargetRange, actualCharacterRange: nil)
                    let rect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
                    let visibleH = scrollView.contentView.bounds.height
                    let targetY = max(0, rect.minY + textView.textContainerInset.height - visibleH * 0.35)
                    scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                } else {
                    textView.scrollRangeToVisible(scrollTargetRange)
                }
            }
        }
    }

    private func buildAttributedCodeText(
        content: String,
        lineCount: Int,
        fileExtension: String,
        highlightRange: ClosedRange<Int>?
    ) -> (NSAttributedString, NSRange?) {
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        let digits = max(3, String(max(1, lineCount)).count)
        let monoFont = NSFont(name: currentTerminalFont.fontName, size: currentTerminalFont.pointSize)
            ?? currentTerminalFont
        let boldMonoFont = NSFontManager.shared.convert(monoFont, toHaveTrait: .boldFontMask)

        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3.0

        let normalTextColor = currentTheme.terminalForeground
        let mutedGutterColor = currentTheme.secondaryText.withAlphaComponent(currentTheme.isDark ? 0.50 : 0.62)
        let separatorColor = currentTheme.borderColor.withAlphaComponent(0.75)
        let commentColor = currentTheme.secondaryText.withAlphaComponent(0.85)
        let accentColor = currentTheme.accentColor
        let highlightBg = accentColor.withAlphaComponent(currentTheme.isDark ? 0.20 : 0.14)

        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: normalTextColor,
            .paragraphStyle: para,
        ]
        let gutterAttrs: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: mutedGutterColor,
            .paragraphStyle: para,
        ]
        let highlightGutterAttrs: [NSAttributedString.Key: Any] = [
            .font: boldMonoFont,
            .foregroundColor: accentColor,
            .paragraphStyle: para,
            .backgroundColor: highlightBg,
        ]
        let sepAttrs: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: separatorColor,
            .paragraphStyle: para,
        ]

        let isMarkdown = (fileExtension == "md" || fileExtension == "markdown")
        let result = NSMutableAttributedString()
        var firstHighlightRange: NSRange? = nil

        for (index, rawLine) in lines.enumerated() {
            let lineNum = index + 1
            let isHighlighted = highlightRange?.contains(lineNum) ?? false
            let lineStartLocation = result.length

            let numStr = String(lineNum)
            let paddedNum = String(repeating: " ", count: max(0, digits - numStr.count)) + numStr
            result.append(NSAttributedString(string: paddedNum, attributes: isHighlighted ? highlightGutterAttrs : gutterAttrs))

            var barAttrs = sepAttrs
            if isHighlighted {
                barAttrs[.backgroundColor] = highlightBg
            }
            result.append(NSAttributedString(string: " │ ", attributes: barAttrs))

            let lineText = String(rawLine)
            let trimmedLead = lineText.drop(while: { $0 == " " || $0 == "\t" })
            var bodyAttrs = baseAttrs
            if isHighlighted {
                bodyAttrs[.backgroundColor] = highlightBg
            }
            if isMarkdown && trimmedLead.hasPrefix("#") {
                bodyAttrs[.font] = boldMonoFont
                bodyAttrs[.foregroundColor] = accentColor
            } else if !isMarkdown && (trimmedLead.hasPrefix("//") || trimmedLead.hasPrefix("# ")) {
                bodyAttrs[.foregroundColor] = commentColor
            }

            let suffix = (index + 1 < lines.count) ? "\n" : ""
            result.append(NSAttributedString(string: lineText + suffix, attributes: bodyAttrs))

            if isHighlighted && firstHighlightRange == nil {
                firstHighlightRange = NSRange(location: lineStartLocation, length: max(1, result.length - lineStartLocation))
            }
        }

        return (result, firstHighlightRange)
    }

    private func mountImagePreview(image: NSImage) {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.wantsLayer = true
        container.layer?.backgroundColor = currentTheme.terminalBackground.cgColor

        let imgView = NSImageView()
        imgView.translatesAutoresizingMaskIntoConstraints = false
        imgView.image = image
        imgView.imageScaling = .scaleProportionallyDown
        imgView.imageAlignment = .alignCenter
        container.addSubview(imgView)

        NSLayoutConstraint.activate([
            imgView.topAnchor.constraint(equalTo: container.topAnchor, constant: 20),
            imgView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20),
            imgView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            imgView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
        ])
        mountContentView(container)
    }

    private func mountInfoCard(
        icon: NSImage?,
        title: String,
        detail: String,
        pathText: String,
        canOpenExternal: Bool,
        canReveal: Bool
    ) {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.wantsLayer = true
        container.layer?.backgroundColor = currentTheme.terminalBackground.cgColor

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = AppFonts.ui(16, weight: .semibold)
        titleLbl.textColor = currentTheme.primaryText
        titleLbl.alignment = .center

        let detailLbl = NSTextField(labelWithString: detail)
        detailLbl.translatesAutoresizingMaskIntoConstraints = false
        detailLbl.font = AppFonts.ui(12.5, weight: .regular)
        detailLbl.textColor = currentTheme.secondaryText
        detailLbl.alignment = .center

        let pathLbl = NSTextField(labelWithString: pathText)
        pathLbl.translatesAutoresizingMaskIntoConstraints = false
        pathLbl.font = AppFonts.uiMonoDigit(11, weight: .regular)
        pathLbl.textColor = currentTheme.secondaryText.withAlphaComponent(0.80)
        pathLbl.alignment = .center
        pathLbl.lineBreakMode = .byTruncatingMiddle

        var buttons: [NSView] = []
        if canOpenExternal {
            let btn = PreviewActionPillButton(title: "用系统默认应用打开", symbolName: "arrow.up.forward.app", isPrimary: true)
            btn.applyTheme(currentTheme)
            btn.onTap = { [weak self] in self?.handleOpenExternal() }
            buttons.append(btn)
        }
        if canReveal {
            let btn = PreviewActionPillButton(title: "在访达中打开所在目录", symbolName: "folder", isPrimary: !canOpenExternal)
            btn.applyTheme(currentTheme)
            btn.onTap = { [weak self] in self?.handleRevealInFinder() }
            buttons.append(btn)
        }

        let buttonRow = NSStackView(views: buttons)
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 10

        let stack = NSStackView(views: [iconView, titleLbl, detailLbl, pathLbl, buttonRow])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(14, after: iconView)
        stack.setCustomSpacing(16, after: pathLbl)
        container.addSubview(stack)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 52),
            iconView.heightAnchor.constraint(equalToConstant: 52),
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: -10),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -32),
        ])
        mountContentView(container)
    }

    private func mountContentView(_ contentView: NSView) {
        contentHostView.addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.topAnchor.constraint(equalTo: contentHostView.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: contentHostView.bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: contentHostView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: contentHostView.trailingAnchor),
        ])
        activeContentView = contentView
    }

    private func teardownContentViewOnly() {
        activeTextView?.string = ""
        activeTextView = nil
        activeContentView?.removeFromSuperview()
        activeContentView = nil
    }

    private func teardownContent() {
        teardownContentViewOnly()
        currentPreview = nil
        currentTarget = nil
        DispatchQueue.global(qos: .utility).async {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func buildBinaryDetail(sizeText: String, modifiedAt: Date?) -> String {
        if let modifiedAt {
            return "二进制或富媒体文件 · 大小 \(sizeText) · 修改于 \(SessionItem.fullDateTimeText(for: modifiedAt))"
        }
        return "二进制或富媒体文件 · 大小 \(sizeText)"
    }

    private func positionWindow(_ win: NSWindow, relativeTo parent: NSWindow) {
        let pf = parent.frame
        let wf = win.frame
        let screen = (parent.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let targetX = max(screen.minX, min(screen.maxX - wf.width, pf.midX - wf.width * 0.5 + 24))
        let targetY = max(screen.minY, min(screen.maxY - wf.height, pf.midY - wf.height * 0.5))
        win.setFrameOrigin(NSPoint(x: targetX, y: targetY))
    }

    // MARK: - Actions

    private func handleCopyPath() {
        guard let target = currentTarget else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(target.fileURL.path, forType: .string)

        copyFeedbackWorkItem?.cancel()
        copyPathButton.setTitle("已拷贝")
        let item = DispatchWorkItem { [weak self] in
            self?.copyPathButton.setTitle("拷贝路径")
        }
        copyFeedbackWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: item)
    }

    private func handleRevealInFinder() {
        guard let target = currentTarget else { return }
        TerminalFileLinkResolver.revealInFinder(target)
    }

    private func handleOpenExternal() {
        guard let target = currentTarget, target.exists else { return }
        NSWorkspace.shared.open(target.fileURL)
    }
}

private final class PreviewLineBadgeView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 0.8

        label.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setText(_ text: String) {
        label.stringValue = text
    }

    func applyTheme(_ theme: AppTheme) {
        label.font = AppFonts.uiMonoDigit(10, weight: .semibold)
        label.textColor = theme.accentColor
        layer?.backgroundColor = theme.accentColor.withAlphaComponent(theme.isDark ? 0.16 : 0.12).cgColor
        layer?.borderColor = theme.accentColor.withAlphaComponent(0.38).cgColor
    }
}

private final class PreviewActionPillButton: HoverClickableView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let isPrimary: Bool
    private var currentTheme: AppTheme = ThemeID.claudeCode.theme

    init(title: String, symbolName: String, isPrimary: Bool) {
        self.isPrimary = isPrimary
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6.5
        layer?.borderWidth = 0.8
        showsPointingHandCursor = true

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(cfg)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = title
        label.lineBreakMode = .byClipping
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalToConstant: 12),
            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setTitle(_ title: String) {
        label.stringValue = title
    }

    func applyTheme(_ theme: AppTheme) {
        currentTheme = theme
        label.font = AppFonts.ui(11.5, weight: isPrimary ? .medium : .regular)
        updateAppearance()
    }

    override func hoverStateDidChange() {
        updateAppearance()
    }

    private func updateAppearance() {
        let accent = currentTheme.accentColor
        if isPrimary {
            iconView.contentTintColor = accent
            label.textColor = isHovered ? accent : currentTheme.primaryText
            layer?.backgroundColor = isHovered
                ? accent.withAlphaComponent(currentTheme.isDark ? 0.22 : 0.16).cgColor
                : accent.withAlphaComponent(currentTheme.isDark ? 0.13 : 0.10).cgColor
            layer?.borderColor = accent.withAlphaComponent(isHovered ? 0.55 : 0.36).cgColor
        } else {
            iconView.contentTintColor = isHovered ? currentTheme.primaryText : currentTheme.secondaryText
            label.textColor = isHovered ? currentTheme.primaryText : currentTheme.secondaryText
            layer?.backgroundColor = isHovered
                ? currentTheme.cardBackground.cgColor
                : currentTheme.cardBackground.withAlphaComponent(currentTheme.isDark ? 0.60 : 0.80).cgColor
            layer?.borderColor = currentTheme.borderColor.cgColor
        }
    }
}
