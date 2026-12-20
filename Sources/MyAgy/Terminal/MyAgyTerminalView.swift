import AppKit
import Darwin
import Foundation
import SwiftTerm

/// Subclass of `LocalProcessTerminalView` that:
/// 1. Briefly coalesces burst/split PTY chunks into a single atomic `feed` call so
///    multi-write TUI frames (especially right after keystrokes, where SwiftTerm's
///    150ms immediate-display window bypasses frame throttling) never paint half-drawn
///    intermediate states that cause upper rows to flicker.
/// 2. Provides reliable `TIOCSWINSZ` synchronization when layout settles after launch.
final class MyAgyTerminalView: LocalProcessTerminalView {
    private static let syncStartSequence: [UInt8] = [0x1B, 0x5B, 0x3F, 0x32, 0x30, 0x32, 0x36, 0x68] // ESC [ ? 2026 h
    private static let syncEndSequence: [UInt8] = [0x1B, 0x5B, 0x3F, 0x32, 0x30, 0x32, 0x36, 0x6C]   // ESC [ ? 2026 l

    private static let defaultCoalesceDelay: TimeInterval = 0.004       // 4ms: snappy interactive typing echo
    private static let streamingCoalesceDelay: TimeInterval = 0.020     // 20ms (~50 FPS): merges heavy TUI streaming/spinners
    private static let backgroundCoalesceDelay: TimeInterval = 0.150    // 150ms: near-zero CPU when hidden/detached/occluded
    private static let interactiveWindowSeconds: TimeInterval = 0.20    // keep 4ms coalesce for 200ms after keystrokes
    private static let syncPendingCoalesceDelay: TimeInterval = 0.016   // 16ms max wait while ESC[?2026h is unclosed
    private static let immediateFlushThreshold = 64 * 1024

    private var pendingBytes: [UInt8] = []
    private var flushWorkItem: DispatchWorkItem?
    private var waitingForSyncEnd = false
    private var syncWaitStartedUptime: TimeInterval? = nil
    private var lastKeystrokeUptime: TimeInterval = 0
    private var isTerminated = false
    private var lastSyncedSize: (cols: Int, rows: Int) = (0, 0)

    /// Invoked whenever the user clicks or focuses this terminal view so split-pane hosts
    /// can track which pane is active without interfering with terminal input.
    var onTerminalFocused: (() -> Void)?

    /// Current session working directory used to resolve relative file links in terminal output.
    var sessionWorkingDirectory: String?

    /// Invoked on single left-click of a local file/directory link (OSC 8 or implicit path).
    var onOpenLocalFile: ((TerminalFileLinkTarget) -> Void)?

    /// Invoked on right-click of a local file/directory link to immediately reveal in Finder.
    var onRevealFileInFinder: ((TerminalFileLinkTarget) -> Void)?

    var pendingByteCountForTesting: Int {
        pendingBytes.count
    }

    var hasVisibleBuiltInScrollerForTesting: Bool {
        subviews.contains { view in
            guard let scroller = view as? NSScroller else { return false }
            return !scroller.isHidden || scroller.alphaValue > 0.001
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureLinkInteraction()
        hideBuiltInScrollers(recalculateLayout: true)
    }

    override init(frame: CGRect, font: NSFont? = nil, options: TerminalOptions) {
        super.init(frame: frame, font: font, options: options)
        configureLinkInteraction()
        hideBuiltInScrollers(recalculateLayout: true)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLinkInteraction()
        hideBuiltInScrollers(recalculateLayout: true)
    }

    private func configureLinkInteraction() {
        // Enable hover underline & single left-click link activation without requiring Command.
        linkReporting = .implicit
        linkHighlightMode = .hover
    }

    deinit {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        pendingBytes.removeAll(keepingCapacity: false)
    }

    /// Hides SwiftTerm's standalone vertical NSScroller so no white scrollbar track appears
    /// along the right edge; SwiftTerm's `reservedScrollerWidth` automatically drops to 0pt
    /// when `scroller.isHidden == true`, while trackpad/mouse wheel scrolling keeps working.
    func hideBuiltInScrollers(recalculateLayout: Bool = false) {
        var didHideAny = false
        for subview in subviews {
            guard let scroller = subview as? NSScroller else { continue }
            if !scroller.isHidden || scroller.alphaValue > 0 {
                scroller.isHidden = true
                scroller.alphaValue = 0
                didHideAny = true
            }
        }
        if recalculateLayout && didHideAny && frame.width > 0 && frame.height > 0 {
            setFrameSize(frame.size)
        }
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        guard !slice.isEmpty else { return }
        if !Thread.isMainThread {
            let copy = Array(slice)
            DispatchQueue.main.async { [weak self] in
                self?.enqueueData(copy[...])
            }
            return
        }
        enqueueData(slice)
    }

    func prepareForTermination() {
        discardPendingData()
        isTerminated = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hideBuiltInScrollers(recalculateLayout: false)
        if window != nil {
            registerForDraggedTypes([.fileURL])
            syncWindowSizeToProcess(force: false)
            if !isHidden && !pendingBytes.isEmpty {
                flushPendingDataNow()
            }
        }
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        lastKeystrokeUptime = ProcessInfo.processInfo.systemUptime
        super.send(source: source, data: data)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        lastKeystrokeUptime = ProcessInfo.processInfo.systemUptime
        super.insertText(string, replacementRange: replacementRange)
    }

    override func mouseDown(with event: NSEvent) {
        onTerminalFocused?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onTerminalFocused?()
        if let target = localFileTarget(at: event) {
            if let handler = onRevealFileInFinder {
                handler(target)
            } else {
                TerminalFileLinkResolver.revealInFinder(target)
            }
            return
        }
        super.rightMouseDown(with: event)
    }

    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let resolution = TerminalFileLinkResolver.resolve(
            rawLink: link,
            workingDirectory: sessionWorkingDirectory
        ) {
            switch resolution {
            case .localFile(let target):
                if let handler = onOpenLocalFile {
                    handler(target)
                } else if target.exists {
                    NSWorkspace.shared.open(target.fileURL)
                }
                return
            case .externalURL(let url):
                NSWorkspace.shared.open(url)
                return
            }
        }
        super.requestOpenLink(source: source, link: link, params: params)
    }

    /// Resolves any explicit OSC 8 or implicit local file link located at the given mouse event.
    func localFileTarget(at event: NSEvent) -> TerminalFileLinkTarget? {
        let point = convert(event.locationInWindow, from: nil)
        return localFileTarget(atPoint: point)
    }

    /// Resolves any explicit OSC 8 or implicit local file link located at a view-local point.
    func localFileTarget(atPoint point: CGPoint) -> TerminalFileLinkTarget? {
        guard bounds.contains(point) else { return nil }
        let cols = max(1, terminal.cols)
        let rows = max(1, terminal.rows)
        let optimal = getOptimalFrameSize()
        let cellW = optimal.width > 0 ? (optimal.width / CGFloat(cols)) : (bounds.width / CGFloat(cols))
        let cellH = optimal.height > 0 ? (optimal.height / CGFloat(rows)) : (bounds.height / CGFloat(rows))
        guard cellW.isFinite, cellH.isFinite, cellW > 0, cellH > 0 else { return nil }

        let col = max(0, min(cols - 1, Int(floor(point.x / cellW))))
        let row = max(0, min(rows - 1, Int(floor((frame.height - point.y) / cellH))))
        guard let rawLink = terminal.link(
            at: .screen(Position(col: col, row: row)),
            mode: .explicitAndImplicit
        ) else {
            return nil
        }
        guard case .localFile(let target) = TerminalFileLinkResolver.resolve(
            rawLink: rawLink,
            workingDirectory: sessionWorkingDirectory
        ) else {
            return nil
        }
        return target
    }

    // MARK: - Context Menu, Enhanced Paste & File Drag-and-Drop

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: "终端")

        let copyItem = NSMenuItem(title: "拷贝", action: #selector(copy(_:)), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)

        let pasteItem = NSMenuItem(title: "粘贴", action: #selector(paste(_:)), keyEquivalent: "v")
        pasteItem.target = self
        menu.addItem(pasteItem)

        return menu
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(paste(_:)):
            return Self.hasPasteableContent(in: .general)
        case #selector(copy(_:)):
            return selection?.active == true
        case #selector(selectAll(_:)):
            return true
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    override func paste(_ sender: Any) {
        let fileURLs = Self.fileURLs(from: .general)
        if let formatted = Self.formatFilePathsForTerminal(fileURLs) {
            sendPastedText(formatted)
            return
        }
        super.paste(sender)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.fileURLs(from: sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.fileURLs(from: sender.draggingPasteboard).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.fileURLs(from: sender.draggingPasteboard)
        guard let formatted = Self.formatFilePathsForTerminal(urls) else {
            return false
        }
        window?.makeFirstResponder(self)
        sendPastedText(formatted)
        return true
    }

    private func sendPastedText(_ text: String) {
        guard !text.isEmpty else { return }
        if terminal.bracketedPasteMode {
            send(txt: "\u{1B}[200~\(text)\u{1B}[201~")
        } else {
            send(txt: text)
        }
    }

    private static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
        ]
        guard let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
            return []
        }
        return objects.filter(\.isFileURL)
    }

    private static func hasPasteableContent(in pasteboard: NSPasteboard) -> Bool {
        if !fileURLs(from: pasteboard).isEmpty {
            return true
        }
        if let str = pasteboard.string(forType: .string), !str.isEmpty {
            return true
        }
        return false
    }

    /// Discards any buffered, un-fed PTY bytes (e.g. before tearing down the terminal).
    func discardPendingData() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        waitingForSyncEnd = false
        syncWaitStartedUptime = nil
        pendingBytes.removeAll(keepingCapacity: false)
    }

    /// Flushes any buffered PTY bytes immediately into SwiftTerm.
    func flushPendingDataNow() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        waitingForSyncEnd = false
        syncWaitStartedUptime = nil
        guard !isTerminated, !pendingBytes.isEmpty else {
            pendingBytes.removeAll(keepingCapacity: true)
            return
        }
        let batch = pendingBytes
        pendingBytes.removeAll(keepingCapacity: true)
        if pendingBytes.capacity > 16 * 1024 {
            pendingBytes.removeAll(keepingCapacity: false)
        }
        super.dataReceived(slice: batch[...])
    }

    /// Pushes the terminal's current `(cols, rows)` to the child PTY via `TIOCSWINSZ`.
    func syncWindowSizeToProcess(force: Bool) {
        guard !isTerminated, let proc = process, proc.running, proc.childfd >= 0 else { return }
        var size = getWindowSize()
        let cols = Int(size.ws_col)
        let rows = Int(size.ws_row)
        guard cols > 0, rows > 0 else { return }
        if !force && lastSyncedSize.cols == cols && lastSyncedSize.rows == rows {
            return
        }
        lastSyncedSize = (cols, rows)
        _ = ioctl(proc.childfd, TIOCSWINSZ, &size)
    }

    // MARK: - Pure Helpers (also verified by SelfTestRunner)

    private static let shellSpecialChars: Set<Character> = Set(" \t\\\"'`$&;|<>()[]{}*?!#~")

    static func shellEscapedPath(_ path: String) -> String {
        var result = ""
        result.reserveCapacity(path.count + 8)
        for ch in path {
            if ch == "\n" || ch == "\r" {
                result.append(" ")
            } else if shellSpecialChars.contains(ch) {
                result.append("\\")
                result.append(ch)
            } else if ch.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
                // Strip ESC / BEL / NUL / control bytes so pasted filenames cannot inject terminal escape sequences.
                continue
            } else {
                result.append(ch)
            }
        }
        return result
    }

    static func formatFilePathsForTerminal(_ urls: [URL]) -> String? {
        let paths = urls
            .filter(\.isFileURL)
            .map(\.path)
            .filter { !$0.isEmpty }
            .map(shellEscapedPath)
        guard !paths.isEmpty else { return nil }
        return paths.joined(separator: " ")
    }

    static func hasUnclosedSynchronizedUpdate(_ bytes: [UInt8]) -> Bool {
        let lastStart = lastIndex(of: syncStartSequence, in: bytes)
        guard let startIdx = lastStart else { return false }
        let lastEnd = lastIndex(of: syncEndSequence, in: bytes)
        guard let endIdx = lastEnd else { return true }
        return startIdx > endIdx
    }

    // MARK: - Private

    private func enqueueData(_ slice: ArraySlice<UInt8>) {
        guard !isTerminated else { return }
        pendingBytes.append(contentsOf: slice)

        if pendingBytes.count >= Self.immediateFlushThreshold {
            flushPendingDataNow()
            return
        }

        let isBackgroundOrOccluded: Bool = {
            if isHidden { return true }
            if let win = window, !win.occlusionState.contains(.visible) { return true }
            return false
        }()

        if isBackgroundOrOccluded {
            // Detached / hidden / occluded terminal: accumulate gently to save main-thread CPU
            if flushWorkItem == nil {
                scheduleFlush(after: Self.backgroundCoalesceDelay)
            }
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let unclosedSync = Self.hasUnclosedSynchronizedUpdate(pendingBytes)
        if unclosedSync {
            waitingForSyncEnd = true
            if let started = syncWaitStartedUptime {
                let elapsed = now - started
                if elapsed >= Self.syncPendingCoalesceDelay {
                    flushPendingDataNow()
                    return
                }
                if flushWorkItem == nil {
                    scheduleFlush(after: max(0.001, Self.syncPendingCoalesceDelay - elapsed))
                }
            } else {
                syncWaitStartedUptime = now
                scheduleFlush(after: Self.syncPendingCoalesceDelay)
            }
        } else if waitingForSyncEnd {
            // The closing ESC[?2026l just arrived: flush on the next run-loop turn
            // so any remaining chunks in the current drain loop still merge cleanly.
            waitingForSyncEnd = false
            syncWaitStartedUptime = nil
            scheduleFlush(after: 0)
        } else if flushWorkItem == nil {
            let isInteractive = (now - lastKeystrokeUptime) <= Self.interactiveWindowSeconds
            let delay = isInteractive ? Self.defaultCoalesceDelay : Self.streamingCoalesceDelay
            scheduleFlush(after: delay)
        }
    }

    private func scheduleFlush(after delay: TimeInterval) {
        flushWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.flushPendingDataNow()
        }
        flushWorkItem = item
        if delay <= 0 {
            DispatchQueue.main.async(execute: item)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private static func lastIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        let nCount = needle.count
        let hCount = haystack.count
        guard nCount > 0, hCount >= nCount else { return nil }
        let firstByte = needle[0]
        var idx = hCount - nCount
        while idx >= 0 {
            if haystack[idx] == firstByte {
                var matched = true
                for offset in 1..<nCount {
                    if haystack[idx + offset] != needle[offset] {
                        matched = false
                        break
                    }
                }
                if matched {
                    return idx
                }
            }
            idx -= 1
        }
        return nil
    }
}
