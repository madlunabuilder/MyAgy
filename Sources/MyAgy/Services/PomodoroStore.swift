import AppKit
import Foundation
import UserNotifications

enum PomodoroPhase: String, Codable, Equatable {
    case focus
    case shortBreak
    case longBreak

    var displayName: String {
        switch self {
        case .focus: return "专注"
        case .shortBreak: return "短休息"
        case .longBreak: return "长休息"
        }
    }
}

enum PomodoroRunState: Equatable {
    case idle
    case running
    case paused
}

struct PomodoroConfig: Equatable {
    var focusMinutes: Int = 25
    var shortBreakMinutes: Int = 5
    var longBreakMinutes: Int = 15
    var soundEnabled: Bool = true

    static func clamped(
        focusMinutes: Int,
        shortBreakMinutes: Int,
        longBreakMinutes: Int,
        soundEnabled: Bool
    ) -> PomodoroConfig {
        PomodoroConfig(
            focusMinutes: max(1, min(90, focusMinutes)),
            shortBreakMinutes: max(1, min(30, shortBreakMinutes)),
            longBreakMinutes: max(1, min(60, longBreakMinutes)),
            soundEnabled: soundEnabled
        )
    }

    func durationSeconds(for phase: PomodoroPhase) -> Int {
        switch phase {
        case .focus: return focusMinutes * 60
        case .shortBreak: return shortBreakMinutes * 60
        case .longBreak: return longBreakMinutes * 60
        }
    }
}

struct PomodoroStatusSnapshot: Equatable {
    let runState: PomodoroRunState
    let phase: PomodoroPhase
    let remainingSeconds: Int
    let completedFocusRounds: Int

    var formattedTime: String {
        let clamped = max(0, remainingSeconds)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    var isActiveSession: Bool {
        runState == .running || runState == .paused
    }
}

final class PomodoroStore: ObservableObject {
    @Published private(set) var phase: PomodoroPhase = .focus
    @Published private(set) var runState: PomodoroRunState = .idle
    @Published private(set) var remainingSeconds: Int
    @Published private(set) var completedFocusRounds: Int = 0
    @Published private(set) var lastCompletionBanner: String? = nil
    @Published private(set) var config: PomodoroConfig

    var onStatusChange: ((PomodoroStatusSnapshot) -> Void)?
    var onConfigChange: ((PomodoroConfig) -> Void)?

    private var targetEndDate: Date?
    private var pausedRemaining: TimeInterval?
    private var activePhaseTotalSeconds: Int?
    private var tickTimer: Timer?
    private var completionWorkItem: DispatchWorkItem?
    private var wakeObserver: NSObjectProtocol?
    private var isWindowVisible: Bool = true
    private let suppressSystemAlerts: Bool

    var hasArmedCompletionTimerForTesting: Bool {
        completionWorkItem != nil
    }

    init(config: PomodoroConfig = PomodoroConfig(), suppressSystemAlerts: Bool = false) {
        let clamped = PomodoroConfig.clamped(
            focusMinutes: config.focusMinutes,
            shortBreakMinutes: config.shortBreakMinutes,
            longBreakMinutes: config.longBreakMinutes,
            soundEnabled: config.soundEnabled
        )
        self.config = clamped
        self.remainingSeconds = clamped.durationSeconds(for: .focus)
        self.suppressSystemAlerts = suppressSystemAlerts
        if !suppressSystemAlerts {
            self.wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.reconcile(now: Date())
            }
        }
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        stopAllTimers()
    }

    var totalPhaseSeconds: Int {
        max(1, max(remainingSeconds, activePhaseTotalSeconds ?? config.durationSeconds(for: phase)))
    }

    var progress: Double {
        let total = Double(totalPhaseSeconds)
        let elapsed = max(0.0, total - Double(remainingSeconds))
        return min(1.0, max(0.0, elapsed / total))
    }

    var currentSnapshot: PomodoroStatusSnapshot {
        PomodoroStatusSnapshot(
            runState: runState,
            phase: phase,
            remainingSeconds: remainingSeconds,
            completedFocusRounds: completedFocusRounds
        )
    }

    func start(now: Date = Date()) {
        guard runState != .running else { return }
        lastCompletionBanner = nil
        let secondsToRun: TimeInterval
        if runState == .paused, let paused = pausedRemaining, paused > 0 {
            secondsToRun = paused
            if activePhaseTotalSeconds == nil {
                activePhaseTotalSeconds = max(Int(ceil(paused)), config.durationSeconds(for: phase))
            }
        } else {
            let phaseDuration = config.durationSeconds(for: phase)
            activePhaseTotalSeconds = phaseDuration
            secondsToRun = TimeInterval(phaseDuration)
        }
        pausedRemaining = nil
        targetEndDate = now.addingTimeInterval(secondsToRun)
        remainingSeconds = max(1, Int(ceil(secondsToRun)))
        runState = .running
        scheduleTimers(from: now)
        notifyStatusChange()
    }

    func pause(now: Date = Date()) {
        guard runState == .running else { return }
        if let end = targetEndDate {
            let left = max(0, end.timeIntervalSince(now))
            if left <= 0 {
                completeCurrentPhase(now: now)
                return
            }
            pausedRemaining = left
            remainingSeconds = max(1, Int(ceil(left)))
        }
        targetEndDate = nil
        runState = .paused
        stopAllTimers()
        notifyStatusChange()
    }

    func toggleStartPause(now: Date = Date()) {
        if runState == .running {
            pause(now: now)
        } else {
            start(now: now)
        }
    }

    func skip() {
        stopAllTimers()
        targetEndDate = nil
        pausedRemaining = nil
        activePhaseTotalSeconds = nil
        lastCompletionBanner = nil
        advancePhase(countCompletedRound: phase == .focus)
        runState = .idle
        remainingSeconds = config.durationSeconds(for: phase)
        notifyStatusChange()
    }

    func reset() {
        stopAllTimers()
        targetEndDate = nil
        pausedRemaining = nil
        activePhaseTotalSeconds = nil
        lastCompletionBanner = nil
        runState = .idle
        remainingSeconds = config.durationSeconds(for: phase)
        notifyStatusChange()
    }

    /// Cancels the active/paused session completely (used by bottom bar right-click menu).
    func cancelSession() {
        stopAllTimers()
        targetEndDate = nil
        pausedRemaining = nil
        activePhaseTotalSeconds = nil
        lastCompletionBanner = nil
        phase = .focus
        runState = .idle
        remainingSeconds = config.durationSeconds(for: .focus)
        notifyStatusChange()
    }

    func selectPhase(_ newPhase: PomodoroPhase) {
        guard newPhase != phase || runState != .idle else { return }
        stopAllTimers()
        targetEndDate = nil
        pausedRemaining = nil
        activePhaseTotalSeconds = nil
        lastCompletionBanner = nil
        phase = newPhase
        runState = .idle
        remainingSeconds = config.durationSeconds(for: newPhase)
        notifyStatusChange()
    }

    func updateConfig(_ newConfig: PomodoroConfig) {
        let clamped = PomodoroConfig.clamped(
            focusMinutes: newConfig.focusMinutes,
            shortBreakMinutes: newConfig.shortBreakMinutes,
            longBreakMinutes: newConfig.longBreakMinutes,
            soundEnabled: newConfig.soundEnabled
        )
        guard clamped != config else { return }
        config = clamped
        if runState == .idle {
            remainingSeconds = clamped.durationSeconds(for: phase)
        }
        onConfigChange?(clamped)
        notifyStatusChange()
    }

    func dismissBanner() {
        lastCompletionBanner = nil
    }

    /// Suspends 1s UI ticks while the window is occluded/hidden, keeping only the single completion trigger.
    func setWindowVisible(_ visible: Bool, now: Date = Date()) {
        guard isWindowVisible != visible else { return }
        isWindowVisible = visible
        guard runState == .running else { return }
        if visible {
            reconcile(now: now)
            if runState == .running {
                startUITickTimer()
            }
        } else {
            stopUITickTimer()
        }
    }

    /// Computes remaining time from absolute `targetEndDate` so sleep/App Nap never causes drift.
    func reconcile(now: Date = Date()) {
        guard runState == .running, let end = targetEndDate else { return }
        let left = end.timeIntervalSince(now)
        if left <= 0.05 {
            completeCurrentPhase(now: now)
            return
        }
        let nextDisplay = max(1, Int(ceil(left)))
        if nextDisplay != remainingSeconds {
            remainingSeconds = nextDisplay
            notifyStatusChange()
        }
        if !isWindowVisible {
            scheduleCompletionWorkItem(delay: left)
        }
    }

    func stopAllTimers() {
        stopUITickTimer()
        completionWorkItem?.cancel()
        completionWorkItem = nil
    }

    // MARK: - Private

    private func completeCurrentPhase(now: Date) {
        _ = now
        let finishedPhase = phase
        stopAllTimers()
        targetEndDate = nil
        pausedRemaining = nil
        activePhaseTotalSeconds = nil
        advancePhase(countCompletedRound: finishedPhase == .focus)
        runState = .idle
        remainingSeconds = config.durationSeconds(for: phase)

        switch finishedPhase {
        case .focus:
            let nextMins = phase == .longBreak ? config.longBreakMinutes : config.shortBreakMinutes
            lastCompletionBanner = "本轮专注完成，建议休息 \(nextMins) 分钟"
        case .shortBreak, .longBreak:
            lastCompletionBanner = "休息结束，随时开始下一轮专注"
        }

        if !suppressSystemAlerts {
            deliverCompletionAlert(finishedPhase: finishedPhase)
        }
        notifyStatusChange()
    }

    private func advancePhase(countCompletedRound: Bool) {
        switch phase {
        case .focus:
            if countCompletedRound {
                completedFocusRounds += 1
            }
            if completedFocusRounds > 0 && completedFocusRounds % 4 == 0 {
                phase = .longBreak
            } else {
                phase = .shortBreak
            }
        case .shortBreak, .longBreak:
            phase = .focus
        }
    }

    private func scheduleTimers(from now: Date) {
        stopAllTimers()
        guard let end = targetEndDate else { return }
        scheduleCompletionWorkItem(delay: end.timeIntervalSince(now))

        if isWindowVisible {
            startUITickTimer()
        }
    }

    private func scheduleCompletionWorkItem(delay: TimeInterval) {
        completionWorkItem?.cancel()
        let clampedDelay = max(0.05, delay)
        let item = DispatchWorkItem { [weak self] in
            self?.reconcile(now: Date())
        }
        completionWorkItem = item
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + clampedDelay, execute: item)
    }

    private func startUITickTimer() {
        stopUITickTimer()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.reconcile(now: Date())
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func stopUITickTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func notifyStatusChange() {
        onStatusChange?(currentSnapshot)
    }

    private func deliverCompletionAlert(finishedPhase: PomodoroPhase) {
        if config.soundEnabled {
            if let sound = NSSound(named: NSSound.Name("Glass")) {
                sound.play()
            } else {
                NSSound.beep()
            }
        }
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil else {
            return
        }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "MyAgy 番茄时钟"
            content.body = finishedPhase == .focus
                ? "专注时间到，休息一下吧"
                : "休息时间结束，可以开始下一轮专注了"
            let req = UNNotificationRequest(
                identifier: "com.myagy.pomodoro.\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            center.add(req, withCompletionHandler: nil)
        }
    }
}
