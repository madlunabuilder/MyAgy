import AppKit
import Darwin
import Foundation
import SQLite3
import SwiftTerm

final class TerminalSessionManager: NSObject, LocalProcessTerminalViewDelegate {
    private struct ManagedTerminal {
        var sessionId: String
        let terminalView: LocalProcessTerminalView
        let pidFilePath: String
        var state: SessionRuntimeState
    }

    private var terminals: [String: ManagedTerminal] = [:]
    private let pidDirectoryURL = URL(fileURLWithPath: "/tmp/myagy-pids", isDirectory: true)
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

    func updateAppearance(theme: AppTheme, fontSize: Int, presetMode: String, fontFamily: String = "") {
        currentTheme = theme
        currentFontSize = fontSize
        currentFontFamily = fontFamily
        currentPresetMode = presetMode
        for entry in terminals.values {
            applyAppearance(theme: theme, fontSize: fontSize, to: entry.terminalView)
        }
    }

    @discardableResult
    func startOrGetTerminal(for session: SessionItem) -> LocalProcessTerminalView {
        if let existing = terminals[session.id], existing.state == .running {
            return existing.terminalView
        }

        if terminals[session.id] != nil {
            cleanupEntry(for: session.id, terminateProcess: true)
        }

        ensureFallbackConversationImported(cid: session.agyConversationId)

        let terminalView = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        terminalView.processDelegate = self
        applyAppearance(theme: currentTheme, fontSize: currentFontSize, to: terminalView)

        let pidFile = pidFilePath(for: session.id)
        try? FileManager.default.removeItem(atPath: pidFile)

        let entry = ManagedTerminal(
            sessionId: session.id,
            terminalView: terminalView,
            pidFilePath: pidFile,
            state: .running
        )
        terminals[session.id] = entry

        let env = buildEnvironment(for: session, pidFilePath: pidFile)
        let launchScript = buildLaunchScript()
        let workingDir = resolveWorkingDirectory(session.effectiveWorkingDirectory)

        terminalView.startProcess(
            executable: "/bin/zsh",
            args: ["-l", "-c", launchScript],
            environment: env,
            execName: "-zsh",
            currentDirectory: workingDir
        )

        onStateChange?(session.id, .running)
        return terminalView
    }

    func hibernateSession(id: String) {
        guard terminals[id] != nil else { return }
        cleanupEntry(for: id, terminateProcess: true)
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
    func restartSession(session: SessionItem) -> LocalProcessTerminalView {
        cleanupEntry(for: session.id, terminateProcess: true)
        onStateChange?(session.id, .hibernated)
        return startOrGetTerminal(for: session)
    }

    func terminateAll() {
        let ids = Array(terminals.keys)
        for id in ids {
            cleanupEntry(for: id, terminateProcess: true)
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

    private func cleanupEntry(for sessionId: String, terminateProcess: Bool) {
        guard let entry = terminals.removeValue(forKey: sessionId) else { return }
        entry.terminalView.processDelegate = nil
        let pidFromView = entry.terminalView.process?.shellPid ?? 0
        let pidFromFile = readPidFile(at: entry.pidFilePath)

        if terminateProcess {
            entry.terminalView.terminate()
            reapProcessGroup(pids: [pidFromView, pidFromFile])
        }

        try? FileManager.default.removeItem(atPath: entry.pidFilePath)
        entry.terminalView.removeFromSuperview()
    }

    private func readPidFile(at path: String) -> pid_t {
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8),
              let parsed = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsed > 1 else {
            return 0
        }
        return parsed
    }

    private func reapProcessGroup(pids: [pid_t]) {
        let targets = Set(pids.filter { $0 > 1 })
        guard !targets.isEmpty else { return }

        for pid in targets {
            _ = kill(-pid, SIGHUP)
            _ = kill(pid, SIGHUP)
            _ = kill(-pid, SIGTERM)
            _ = kill(pid, SIGTERM)
        }

        var remaining = targets
        for _ in 0..<20 {
            for pid in remaining {
                var status: Int32 = 0
                let waited = waitpid(pid, &status, WNOHANG)
                if waited == pid || (waited == -1 && errno == ECHILD) {
                    remaining.remove(pid)
                }
            }
            if remaining.isEmpty {
                return
            }
            usleep(10_000)
        }

        for pid in remaining {
            _ = kill(-pid, SIGKILL)
            _ = kill(pid, SIGKILL)
            var status: Int32 = 0
            _ = waitpid(pid, &status, 0)
        }
    }

    private func resolveWorkingDirectory(_ path: String) -> String {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
            return path
        }
        return FileManager.default.homeDirectoryForCurrentUser.path
    }

    private func buildEnvironment(for session: SessionItem, pidFilePath: String) -> [String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path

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

    private func applyAppearance(theme: AppTheme, fontSize: Int, to terminalView: LocalProcessTerminalView) {
        terminalView.font = AppTheme.terminalFont(size: fontSize, family: currentFontFamily)
        terminalView.nativeBackgroundColor = theme.terminalBackground
        terminalView.nativeForegroundColor = theme.terminalForeground
        terminalView.caretColor = theme.caretColor
        terminalView.selectedTextBackgroundColor = theme.selectionColor
        terminalView.installColors(theme.ansiColors)
        terminalView.needsDisplay = true
    }
}
