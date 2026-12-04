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

    private static let defaultCoalesceDelay: TimeInterval = 0.004     // 4ms: coalesces split TUI writes imperceptibly
    private static let syncPendingCoalesceDelay: TimeInterval = 0.016 // 16ms max wait while ESC[?2026h is unclosed
    private static let immediateFlushThreshold = 64 * 1024

    private var pendingBytes: [UInt8] = []
    private var flushWorkItem: DispatchWorkItem?
    private var waitingForSyncEnd = false
    private var isTerminated = false
    private var lastSyncedSize: (cols: Int, rows: Int) = (0, 0)

    deinit {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        pendingBytes.removeAll(keepingCapacity: false)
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
        if window != nil {
            syncWindowSizeToProcess(force: false)
        }
    }

    /// Discards any buffered, un-fed PTY bytes (e.g. before tearing down the terminal).
    func discardPendingData() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        waitingForSyncEnd = false
        pendingBytes.removeAll(keepingCapacity: false)
    }

    /// Flushes any buffered PTY bytes immediately into SwiftTerm.
    func flushPendingDataNow() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        waitingForSyncEnd = false
        guard !isTerminated, !pendingBytes.isEmpty else {
            pendingBytes.removeAll(keepingCapacity: true)
            return
        }
        let batch = pendingBytes
        pendingBytes.removeAll(keepingCapacity: true)
        if pendingBytes.capacity > 256 * 1024 {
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

    // MARK: - Pure Helper (also verified by SelfTestRunner)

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

        let unclosedSync = Self.hasUnclosedSynchronizedUpdate(pendingBytes)
        if unclosedSync {
            waitingForSyncEnd = true
            scheduleFlush(after: Self.syncPendingCoalesceDelay)
        } else if waitingForSyncEnd {
            // The closing ESC[?2026l just arrived: flush on the next run-loop turn
            // so any remaining chunks in the current drain loop still merge cleanly.
            waitingForSyncEnd = false
            scheduleFlush(after: 0)
        } else if flushWorkItem == nil {
            scheduleFlush(after: Self.defaultCoalesceDelay)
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
