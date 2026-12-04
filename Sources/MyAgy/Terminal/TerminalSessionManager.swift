import AppKit
import Darwin
import Foundation
import SQLite3
import SwiftTerm

final class TerminalSessionManager: NSObject, LocalProcessTerminalViewDelegate {
    private struct ManagedTerminal {
        var sessionId: String
        let launchToken: UUID
        let terminalView: LocalProcessTerminalView
        let pidFilePath: String
        var state: SessionRuntimeState
        var appliedThemeId: ThemeID
        var appliedFontSize: Int
        var appliedFontFamily: String
    }

    private var terminals: [String: ManagedTerminal] = [:]
    private let pidDirectoryURL = URL(fileURLWithPath: "/tmp/myagy-pids", isDirectory: true)
    private let reapQueue = DispatchQueue(label: "com.myagy.terminal-reaper", qos: .userInitiated)
    private let importQueue = DispatchQueue(label: "com.myagy.conv-import", qos: .userInitiated)
    private let inFlightReapLock = NSLock()
    private var inFlightReapPids: Set<pid_t> = []
    private static let cachedHomePath = FileManager.default.homeDirectoryForCurrentUser.path

    private var currentTheme: AppTheme = ThemeID.claudeCode.theme
    private var currentFontSize: Int = 13
    private var currentFontFamily: String = ""
    private var currentPresetMode: String = "custom"

    var onStateChange: ((String, SessionRuntimeState) -> Void)?
    var preferencesPath: String?

    override init() {
        super.init()
        try? FileManager.default.createDirectory(
            at: pidDirectoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    func runtimeState(for sessionId: String) -> SessionRuntimeState {
        terminals[sessionId]?.state ?? .hibernated
    }

    func activeTerminalView(for sessionId: String) -> LocalProcessTerminalView? {
        terminals[sessionId]?.terminalView
    }

    func allMountedTerminalViews() -> [LocalProcessTerminalView] {
        terminals.values.map { $0.terminalView }
    }

    func pidFilePath(for sessionId: String) -> String {
        pidDirectoryURL.appendingPathComponent("\(sessionId).pid").path
    }

    func runningSessionIds() -> [String] {
        terminals.compactMap { $0.value.state == .running ? $0.key : nil }
    }

    var currentResolvedTerminalFont: NSFont {
        AppTheme.terminalFont(size: currentFontSize, family: currentFontFamily)
    }

    func updateAppearance(theme: AppTheme, fontSize: Int, presetMode: String, fontFamily: String = "") {
        currentTheme = theme
        currentFontSize = fontSize
        currentFontFamily = fontFamily
        currentPresetMode = presetMode

        let resolvedFont = AppTheme.terminalFont(size: fontSize, family: fontFamily)
        for key in Array(terminals.keys) {
            guard var entry = terminals[key] else { continue }
            let themeChanged = (entry.appliedThemeId != theme.id)
            let fontChanged = (entry.appliedFontSize != fontSize || entry.appliedFontFamily != fontFamily)
            guard themeChanged || fontChanged else { continue }

            applyAppearance(
                theme: theme,
                font: resolvedFont,
                applyFont: fontChanged,
                applyThemeColors: themeChanged,
                to: entry.terminalView
            )
            entry.appliedThemeId = theme.id
            entry.appliedFontSize = fontSize
            entry.appliedFontFamily = fontFamily
            terminals[key] = entry
        }
    }

    @discardableResult
    func startOrGetTerminal(for session: SessionItem, initialFrame: NSRect? = nil) -> LocalProcessTerminalView {
        if let existing = terminals[session.id], existing.state == .running {
            return existing.terminalView
        }

        if terminals[session.id] != nil {
            cleanupEntry(for: session.id, terminateProcess: true, asyncReap: true)
        }

        let effectiveFrame: NSRect
        if let initialFrame, initialFrame.width >= 100, initialFrame.height >= 100 {
            effectiveFrame = initialFrame
        } else {
            effectiveFrame = NSRect(x: 0, y: 0, width: 800, height: 600)
        }

        let terminalView = MyAgyTerminalView(frame: effectiveFrame)
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        terminalView.disableFullRedrawOnAnyChanges = true
        #if canImport(MetalKit)
        terminalView.metalBufferingMode = .perRowPersistent
        #endif
        terminalView.processDelegate = self

        let resolvedFont = AppTheme.terminalFont(size: currentFontSize, family: currentFontFamily)
        applyAppearance(
            theme: currentTheme,
            font: resolvedFont,
            applyFont: true,
            applyThemeColors: true,
            to: terminalView
        )

        let pidFile = pidFilePath(for: session.id)
        try? FileManager.default.removeItem(atPath: pidFile)

        let launchToken = UUID()
        let entry = ManagedTerminal(
            sessionId: session.id,
            launchToken: launchToken,
            terminalView: terminalView,
            pidFilePath: pidFile,
            state: .running,
            appliedThemeId: currentTheme.id,
            appliedFontSize: currentFontSize,
            appliedFontFamily: currentFontFamily
        )
        terminals[session.id] = entry

        let env = buildEnvironment(for: session, pidFilePath: pidFile)
        let launchScript = buildLaunchScript()
        let workingDir = resolveWorkingDirectory(session.effectiveWorkingDirectory)

        if needsFallbackConversationImport(cid: session.agyConversationId) {
            let cid = session.agyConversationId
            let sessionId = session.id
            importQueue.async { [weak self] in
                self?.ensureFallbackConversationImported(cid: cid)
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          let current = self.terminals[sessionId],
                          current.launchToken == launchToken else {
                        return
                    }
                    current.terminalView.startProcess(
                        executable: "/bin/zsh",
                        args: ["-l", "-c", launchScript],
                        environment: env,
                        execName: "-zsh",
                        currentDirectory: workingDir
                    )
                }
            }
        } else {
            terminalView.startProcess(
                executable: "/bin/zsh",
                args: ["-l", "-c", launchScript],
                environment: env,
                execName: "-zsh",
                currentDirectory: workingDir
            )
        }

        onStateChange?(session.id, .running)
        return terminalView
    }

    func hibernateSession(id: String) {
        guard terminals[id] != nil else { return }
        cleanupEntry(for: id, terminateProcess: true, asyncReap: true)
        onStateChange?(id, .hibernated)
    }

    func rekeySession(from oldId: String, to newId: String) {
        guard oldId != newId,
              terminals[newId] == nil,
              var entry = terminals.removeValue(forKey: oldId) else {
            return
        }
        entry.sessionId = newId
        terminals[newId] = entry
    }

    @discardableResult
    func restartSession(session: SessionItem, initialFrame: NSRect? = nil) -> LocalProcessTerminalView {
        cleanupEntry(for: session.id, terminateProcess: true, asyncReap: true)
        onStateChange?(session.id, .hibernated)
        return startOrGetTerminal(for: session, initialFrame: initialFrame)
    }

    func terminateAll() {
        let entries = Array(terminals.values)
        terminals.removeAll()

        var allPids: Set<pid_t> = []
        var pidFiles: [String] = []
        pidFiles.reserveCapacity(entries.count)

        for entry in entries {
            entry.terminalView.processDelegate = nil
            let pidFromView = entry.terminalView.process?.shellPid ?? 0
            let pidFromFile = readPidFile(at: entry.pidFilePath)
            if pidFromView > 1 { allPids.insert(pidFromView) }
            if pidFromFile > 1 { allPids.insert(pidFromFile) }
            (entry.terminalView as? MyAgyTerminalView)?.prepareForTermination()
            entry.terminalView.terminate()
            entry.terminalView.removeFromSuperview()
            pidFiles.append(entry.pidFilePath)
        }

        inFlightReapLock.lock()
        allPids.formUnion(inFlightReapPids)
        inFlightReapPids.removeAll()
        inFlightReapLock.unlock()

        for path in pidFiles {
            try? FileManager.default.removeItem(atPath: path)
        }

        reapProcessGroupsParallel(pids: allPids, gracefulBudgetMs: 80, killBudgetMs: 30)

        // Second pass in case a dying shell re-created the pid file before exit
        for path in pidFiles {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard let sessionId = sessionId(for: source) else { return }
        let pidFile = terminals[sessionId]?.pidFilePath
        if let pidFile {
            try? FileManager.default.removeItem(atPath: pidFile)
        }
        terminals[sessionId]?.state = .exited(exitCode)
        onStateChange?(sessionId, .exited(exitCode))
    }

    // MARK: - Private Helpers

    private func sessionId(for view: TerminalView) -> String? {
        terminals.first(where: { $0.value.terminalView === view })?.key
    }

    private func cleanupEntry(for sessionId: String, terminateProcess: Bool, asyncReap: Bool) {
        guard let entry = terminals.removeValue(forKey: sessionId) else { return }
        entry.terminalView.processDelegate = nil
        let pidFromView = entry.terminalView.process?.shellPid ?? 0
        let pidFromFile = readPidFile(at: entry.pidFilePath)
        let pidFile = entry.pidFilePath

        if terminateProcess {
            (entry.terminalView as? MyAgyTerminalView)?.prepareForTermination()
            entry.terminalView.terminate()
        }

        try? FileManager.default.removeItem(atPath: pidFile)
        entry.terminalView.removeFromSuperview()

        guard terminateProcess else { return }

        let targets = Set([pidFromView, pidFromFile].filter { $0 > 1 })
        guard !targets.isEmpty else { return }

        // Signal immediately before returning so the child begins tearing down at once
        for pid in targets {
            _ = kill(-pid, SIGHUP)
            _ = kill(pid, SIGHUP)
            _ = kill(-pid, SIGTERM)
            _ = kill(pid, SIGTERM)
        }

        if asyncReap {
            inFlightReapLock.lock()
            inFlightReapPids.formUnion(targets)
            inFlightReapLock.unlock()

            reapQueue.async { [weak self] in
                self?.reapProcessGroupsParallel(pids: targets, gracefulBudgetMs: 150, killBudgetMs: 50, alreadySignaled: true)
                try? FileManager.default.removeItem(atPath: pidFile)
                guard let self else { return }
                self.inFlightReapLock.lock()
                self.inFlightReapPids.subtract(targets)
                self.inFlightReapLock.unlock()
            }
        } else {
            reapProcessGroupsParallel(pids: targets, gracefulBudgetMs: 80, killBudgetMs: 30, alreadySignaled: true)
            try? FileManager.default.removeItem(atPath: pidFile)
        }
    }

    private func readPidFile(at path: String) -> pid_t {
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8),
              let parsed = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsed > 1 else {
            return 0
        }
        return parsed
    }

    private func reapProcessGroupsParallel(
        pids: Set<pid_t>,
        gracefulBudgetMs: Int,
        killBudgetMs: Int,
        alreadySignaled: Bool = false
    ) {
        let targets = pids.filter { $0 > 1 }
        guard !targets.isEmpty else { return }

        if !alreadySignaled {
            for pid in targets {
                _ = kill(-pid, SIGHUP)
                _ = kill(pid, SIGHUP)
                _ = kill(-pid, SIGTERM)
                _ = kill(pid, SIGTERM)
            }
        }

        var remaining = targets
        let pollStepUs: useconds_t = 4_000 // 4ms
        let gracefulIterations = max(1, gracefulBudgetMs / 4)
        for _ in 0..<gracefulIterations {
            reapDone(from: &remaining)
            if remaining.isEmpty {
                return
            }
            usleep(pollStepUs)
        }

        for pid in remaining {
            _ = kill(-pid, SIGKILL)
            _ = kill(pid, SIGKILL)
        }

        // Bounded non-blocking reap so an uninterruptible-I/O child can never freeze quit
        let killIterations = max(1, killBudgetMs / 4)
        for _ in 0..<killIterations {
            reapDone(from: &remaining)
            if remaining.isEmpty {
                return
            }
            usleep(pollStepUs)
        }
    }

    private func reapDone(from remaining: inout Set<pid_t>) {
        for pid in remaining {
            var status: Int32 = 0
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid {
                remaining.remove(pid)
            } else if waited == -1 && errno == ECHILD {
                // Not a direct child (or already reaped); check if process is still alive
                if kill(pid, 0) != 0 && errno == ESRCH {
                    remaining.remove(pid)
                }
            }
        }
    }

    private func resolveWorkingDirectory(_ path: String) -> String {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            return path
        }
        return Self.cachedHomePath
    }

    private func buildEnvironment(for session: SessionItem, pidFilePath: String) -> [String] {
        var env = ProcessInfo.processInfo.environment
        let home = Self.cachedHomePath

        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"

        let currentLang = env["LANG"] ?? ""
        if currentLang.isEmpty || !currentLang.uppercased().contains("UTF-8") {
            env["LANG"] = "zh_CN.UTF-8"
        }
        env["LC_CTYPE"] = env["LC_CTYPE"] ?? "UTF-8"

        let requiredPaths = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        var pathParts = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        for p in requiredPaths.reversed() where !pathParts.contains(p) {
            pathParts.insert(p, at: 0)
        }
        env["PATH"] = pathParts.joined(separator: ":")

        env["MYAGY_SESSION_ID"] = session.id
        env["MYAGY_CWD"] = resolveWorkingDirectory(session.effectiveWorkingDirectory)
        env["MYAGY_PID_FILE"] = pidFilePath
        env["MYAGY_EMBEDDED"] = "1"
        if let preferencesPath, !preferencesPath.isEmpty {
            env["MYAGY_PREFS_PATH"] = preferencesPath
        } else {
            env.removeValue(forKey: "MYAGY_PREFS_PATH")
        }

        if currentPresetMode != "default" {
            env["MYAGY_SETTINGS_JSON"] = "{\"altScreenMode\":\"always\",\"colorScheme\":\"\(currentTheme.agyColorScheme)\"}"
        } else {
            env.removeValue(forKey: "MYAGY_SETTINGS_JSON")
        }

        if let convId = session.agyConversationId, !convId.isEmpty {
            env["MYAGY_CONV_ID"] = convId
        } else {
            env.removeValue(forKey: "MYAGY_CONV_ID")
        }

        return env.map { "\($0.key)=\($0.value)" }
    }

    private func buildLaunchScript() -> String {
        """
        echo $$ > "$MYAGY_PID_FILE"
        cd -- "$MYAGY_CWD" 2>/dev/null || cd "$HOME"
        if [ -n "${MYAGY_TEST_CMD:-}" ]; then
          exec /bin/sh -c "$MYAGY_TEST_CMD"
        fi
        if ! command -v agy >/dev/null 2>&1; then
          printf '\\033[31m[MyAgy] 未找到 agy 可执行文件 (~/.local/bin/agy)。\\033[0m\\n'
          exit 127
        fi
        if [ -n "${MYAGY_CONV_ID:-}" ] && [ -n "${MYAGY_SETTINGS_JSON:-}" ]; then
          exec agy --settings "$MYAGY_SETTINGS_JSON" --conversation "$MYAGY_CONV_ID"
        elif [ -n "${MYAGY_CONV_ID:-}" ]; then
          exec agy --conversation "$MYAGY_CONV_ID"
        elif [ -n "${MYAGY_SETTINGS_JSON:-}" ]; then
          exec agy --settings "$MYAGY_SETTINGS_JSON"
        else
          exec agy
        fi
        """
    }

    private func needsFallbackConversationImport(cid: String?) -> Bool {
        if let envDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"], !envDir.isEmpty {
            return false
        }
        guard let rawCid = cid?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCid.isEmpty,
              !rawCid.contains("/"),
              !rawCid.contains("\\"),
              !rawCid.contains("..") else {
            return false
        }
        let fm = FileManager.default
        let ideBase = Self.cachedHomePath + "/.gemini/antigravity"
        let cliBase = Self.cachedHomePath + "/.gemini/antigravity-cli"
        let srcDBPath = ideBase + "/conversations/\(rawCid).db"
        guard fm.fileExists(atPath: srcDBPath) else { return false }

        let dstDBPath = cliBase + "/conversations/\(rawCid).db"
        if !fm.fileExists(atPath: dstDBPath) { return true }

        let srcAnn = ideBase + "/annotations/\(rawCid).pbtxt"
        let dstAnn = cliBase + "/annotations/\(rawCid).pbtxt"
        if fm.fileExists(atPath: srcAnn) && !fm.fileExists(atPath: dstAnn) { return true }

        let srcBrain = ideBase + "/brain/\(rawCid)"
        let dstBrain = cliBase + "/brain/\(rawCid)"
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: srcBrain, isDirectory: &isDir), isDir.boolValue, !fm.fileExists(atPath: dstBrain) {
            return true
        }
        return false
    }

    private func ensureFallbackConversationImported(cid: String?) {
        if let envDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"], !envDir.isEmpty {
            return
        }
        guard let rawCid = cid?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCid.isEmpty,
              !rawCid.contains("/"),
              !rawCid.contains("\\"),
              !rawCid.contains("..") else {
            return
        }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let ideBase = home + "/.gemini/antigravity"
        let cliBase = home + "/.gemini/antigravity-cli"

        let srcDBPath = ideBase + "/conversations/\(rawCid).db"
        let dstDBPath = cliBase + "/conversations/\(rawCid).db"
        guard fm.fileExists(atPath: srcDBPath) else { return }

        if !fm.fileExists(atPath: dstDBPath) {
            let dstDir = (dstDBPath as NSString).deletingLastPathComponent
            try? fm.createDirectory(atPath: dstDir, withIntermediateDirectories: true)
            let tmpPath = dstDBPath + ".tmp.\(getpid())"
            try? fm.removeItem(atPath: tmpPath)

            var srcDB: OpaquePointer?
            if sqlite3_open_v2(srcDBPath, &srcDB, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) != SQLITE_OK {
                if let sdb = srcDB { sqlite3_close(sdb) }
                srcDB = nil
                let srcURI = URL(fileURLWithPath: srcDBPath).absoluteString + "?immutable=1"
                _ = sqlite3_open_v2(srcURI, &srcDB, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil)
            }
            var dstDB: OpaquePointer?
            var copied = false
            if let sdb = srcDB,
               sqlite3_open_v2(tmpPath, &dstDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
               let ddb = dstDB {
                if let backup = sqlite3_backup_init(ddb, "main", sdb, "main") {
                    let rc = sqlite3_backup_step(backup, -1)
                    sqlite3_backup_finish(backup)
                    if rc == SQLITE_DONE {
                        copied = true
                    }
                }
            }
            if let ddb = dstDB { sqlite3_close(ddb) }
            if let sdb = srcDB { sqlite3_close(sdb) }

            if copied {
                chmod(tmpPath, 0o600)
                try? fm.removeItem(atPath: dstDBPath)
                do {
                    try fm.moveItem(atPath: tmpPath, toPath: dstDBPath)
                } catch {
                    try? fm.removeItem(atPath: tmpPath)
                }
            } else {
                try? fm.removeItem(atPath: tmpPath)
                if (try? fm.copyItem(atPath: srcDBPath, toPath: tmpPath)) != nil {
                    chmod(tmpPath, 0o600)
                    try? fm.moveItem(atPath: tmpPath, toPath: dstDBPath)
                } else {
                    try? fm.removeItem(atPath: tmpPath)
                }
            }
        }

        let srcAnn = ideBase + "/annotations/\(rawCid).pbtxt"
        let dstAnn = cliBase + "/annotations/\(rawCid).pbtxt"
        if fm.fileExists(atPath: srcAnn) && !fm.fileExists(atPath: dstAnn) {
            try? fm.createDirectory(atPath: (dstAnn as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? fm.copyItem(atPath: srcAnn, toPath: dstAnn)
        }

        let srcBrain = ideBase + "/brain/\(rawCid)"
        let dstBrain = cliBase + "/brain/\(rawCid)"
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: srcBrain, isDirectory: &isDir), isDir.boolValue, !fm.fileExists(atPath: dstBrain) {
            try? fm.createDirectory(atPath: (dstBrain as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? fm.copyItem(atPath: srcBrain, toPath: dstBrain)
        }
    }

    private func applyAppearance(
        theme: AppTheme,
        font: NSFont,
        applyFont: Bool,
        applyThemeColors: Bool,
        to terminalView: LocalProcessTerminalView
    ) {
        if applyFont {
            terminalView.font = font
        }
        if applyThemeColors {
            terminalView.nativeBackgroundColor = theme.terminalBackground
            terminalView.nativeForegroundColor = theme.terminalForeground
            terminalView.caretColor = theme.caretColor
            terminalView.selectedTextBackgroundColor = theme.selectionColor
            terminalView.installColors(theme.ansiColors)
        }
        if !terminalView.isUsingMetalRenderer {
            terminalView.needsDisplay = true
        }
    }
}
