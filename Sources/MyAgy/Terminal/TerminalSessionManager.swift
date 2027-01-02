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
    var onSessionExitedCleanly: ((String) -> Void)?
    var onOpenLocalFile: ((TerminalFileLinkTarget) -> Void)?
    var onRevealFileInFinder: ((TerminalFileLinkTarget) -> Void)?
    var modelProvider: ((SessionItem) -> String?)?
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
        terminals[sessionId]?.pidFilePath
            ?? pidDirectoryURL.appendingPathComponent("\(sessionId).pid").path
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
    func startOrGetTerminal(
        for session: SessionItem,
        initialFrame: NSRect? = nil,
        launchModelOverride: String? = nil
    ) -> LocalProcessTerminalView {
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

        let resolvedFont = AppTheme.terminalFont(size: currentFontSize, family: currentFontFamily)
        let options = TerminalOptions(
            scrollback: 300,
            enableSixelReported: false,
            maximumOscBytes: 2 * 1024 * 1024
        )
        let terminalView = MyAgyTerminalView(frame: effectiveFrame, font: resolvedFont, options: options)
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        terminalView.disableFullRedrawOnAnyChanges = true
        #if canImport(MetalKit)
        terminalView.metalBufferingMode = .perRowPersistent
        #endif
        terminalView.processDelegate = self

        applyAppearance(
            theme: currentTheme,
            font: resolvedFont,
            applyFont: false,
            applyThemeColors: true,
            to: terminalView
        )

        let launchToken = UUID()
        let pidFile = pidDirectoryURL
            .appendingPathComponent("\(session.id)-\(launchToken.uuidString.prefix(8)).pid")
            .path
        try? FileManager.default.removeItem(atPath: pidFile)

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

        let launchModel = AgyDataService.sanitizeModelSpec(launchModelOverride ?? modelProvider?(session))
        let env = buildEnvironment(for: session, pidFilePath: pidFile, launchModel: launchModel)
        let launchScript = buildLaunchScript()
        let workingDir = resolveWorkingDirectory(session.effectiveWorkingDirectory)

        terminalView.sessionWorkingDirectory = workingDir
        terminalView.onOpenLocalFile = { [weak self] target in
            self?.onOpenLocalFile?(target)
        }
        terminalView.onRevealFileInFinder = { [weak self] target in
            self?.onRevealFileInFinder?(target)
        }

        if !session.isCloud && needsFallbackConversationImport(cid: session.agyConversationId) {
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
        guard let existing = terminals[id] else { return }
        let shouldTerminate: Bool
        if case .exited = existing.state {
            shouldTerminate = false
        } else {
            shouldTerminate = true
        }
        cleanupEntry(for: id, terminateProcess: shouldTerminate, asyncReap: shouldTerminate)
        onStateChange?(id, .hibernated)
    }

    @discardableResult
    func rekeySession(from oldId: String, to newId: String) -> Bool {
        guard oldId != newId else { return true }
        if let existingTarget = terminals[newId] {
            if case .exited = existingTarget.state {
                cleanupEntry(for: newId, terminateProcess: false, asyncReap: false)
            } else {
                return false
            }
        }
        guard var entry = terminals.removeValue(forKey: oldId) else {
            return false
        }
        entry.sessionId = newId
        terminals[newId] = entry
        return true
    }

    @discardableResult
    func restartSession(
        session: SessionItem,
        initialFrame: NSRect? = nil,
        launchModelOverride: String? = nil
    ) -> LocalProcessTerminalView {
        let shouldTerminate: Bool
        if case .exited = terminals[session.id]?.state {
            shouldTerminate = false
        } else {
            shouldTerminate = true
        }
        cleanupEntry(for: session.id, terminateProcess: shouldTerminate, asyncReap: shouldTerminate)
        onStateChange?(session.id, .hibernated)
        return startOrGetTerminal(for: session, initialFrame: initialFrame, launchModelOverride: launchModelOverride)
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
        let decoded = Self.decodeWaitStatus(exitCode)
        let handle = { [weak self] in
            guard let self, let sessionId = self.sessionId(for: source) else { return }
            if decoded == 0 {
                // Clean exit (/exit, /quit, Ctrl+D): release terminal & memory and transition directly to hibernated.
                self.cleanupEntry(for: sessionId, terminateProcess: false, asyncReap: false)
                self.onSessionExitedCleanly?(sessionId)
                self.onStateChange?(sessionId, .hibernated)
            } else {
                // Abnormal exit: keep mounted terminal view so the user can inspect/copy the error output.
                if let pidFile = self.terminals[sessionId]?.pidFilePath {
                    try? FileManager.default.removeItem(atPath: pidFile)
                }
                self.terminals[sessionId]?.state = .exited(decoded)
                self.onStateChange?(sessionId, .exited(decoded))
            }
        }
        if Thread.isMainThread {
            handle()
        } else {
            DispatchQueue.main.async(execute: handle)
        }
    }

    private static func decodeWaitStatus(_ raw: Int32?) -> Int32? {
        guard let raw else { return nil }
        let low7 = raw & 0x7F
        if low7 == 0 {
            return (raw >> 8) & 0xFF
        }
        if low7 != 0x7F {
            return 128 + low7
        }
        return raw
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
                malloc_zone_pressure_relief(nil, 0)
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

    private func buildEnvironment(
        for session: SessionItem,
        pidFilePath: String,
        launchModel: String?
    ) -> [String] {
        var env = ProcessInfo.processInfo.environment
        let home = Self.cachedHomePath

        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"

        let currentLang = env["LANG"] ?? ""
        if currentLang.isEmpty || !currentLang.uppercased().contains("UTF-8") {
            env["LANG"] = "zh_CN.UTF-8"
        }
        let currentLCType = env["LC_CTYPE"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if currentLCType.isEmpty || currentLCType == "C" || currentLCType == "POSIX" {
            env["LC_CTYPE"] = "UTF-8"
        }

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

        if let settingsJSON = Self.buildAgySettingsJSON(
            presetMode: currentPresetMode,
            agyColorScheme: currentTheme.agyColorScheme,
            statuslineScriptPath: Self.resolveStatuslineScriptPath()
        ) {
            env["MYAGY_SETTINGS_JSON"] = settingsJSON
        } else {
            env.removeValue(forKey: "MYAGY_SETTINGS_JSON")
        }

        if let convId = session.agyConversationId, !convId.isEmpty {
            env["MYAGY_CONV_ID"] = convId
        } else {
            env.removeValue(forKey: "MYAGY_CONV_ID")
        }

        if let launchModel, !launchModel.isEmpty {
            env["MYAGY_MODEL"] = launchModel
        } else {
            env.removeValue(forKey: "MYAGY_MODEL")
        }

        let cloudEnv = Self.cloudLaunchEnvironment(for: session)
        for key in ["MYAGY_REMOTE_AGENT", "MYAGY_CLOUD_PROJECT", "MYAGY_CLOUD_NEW_PROJECT", "MYAGY_AGENTVIEW"] {
            if let value = cloudEnv[key] {
                env[key] = value
            } else {
                env.removeValue(forKey: key)
            }
        }

        return env.map { "\($0.key)=\($0.value)" }
    }

    static func cloudLaunchEnvironment(for session: SessionItem) -> [String: String] {
        guard session.isCloud else { return [:] }
        var vars: [String: String] = ["MYAGY_REMOTE_AGENT": "1"]
        if session.cloudLaunchMode == .agentView {
            vars["MYAGY_AGENTVIEW"] = "1"
            return vars
        }
        if let project = CloudSessionRecord.normalizeProjectName(session.cloudProjectName) {
            vars["MYAGY_CLOUD_PROJECT"] = project
        } else if session.cloudLaunchMode == .newProject,
                  (session.agyConversationId?.isEmpty ?? true) {
            vars["MYAGY_CLOUD_NEW_PROJECT"] = "1"
        }
        return vars
    }

    static func resolveStatuslineScriptPath(
        resourceURL: URL? = Bundle.main.resourceURL,
        bundleURL: URL = Bundle.main.bundleURL,
        currentDirectoryPath: String = FileManager.default.currentDirectoryPath
    ) -> String? {
        let fm = FileManager.default
        if let bundled = resourceURL?.appendingPathComponent("agy-statusline").path,
           fm.fileExists(atPath: bundled) {
            return bundled
        }
        let cwdCandidate = URL(fileURLWithPath: currentDirectoryPath)
            .appendingPathComponent("bin/agy-statusline").path
        if fm.fileExists(atPath: cwdCandidate) {
            return cwdCandidate
        }
        var cursor = bundleURL
        for _ in 0..<6 {
            cursor.deleteLastPathComponent()
            let candidate = cursor.appendingPathComponent("bin/agy-statusline").path
            if fm.fileExists(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func shellQuotePath(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func buildAgySettingsJSON(
        presetMode: String,
        agyColorScheme: String,
        statuslineScriptPath: String?
    ) -> String? {
        var settings: [String: Any] = [:]
        if presetMode != "default" {
            settings["altScreenMode"] = "always"
            settings["colorScheme"] = agyColorScheme
        }
        if let scriptPath = statuslineScriptPath, !scriptPath.isEmpty {
            settings["statusLine"] = [
                "type": "command",
                "command": shellQuotePath(scriptPath),
                "enabled": true,
                "stack_with_default": false,
                "padding": 0
            ]
        }
        guard !settings.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json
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
        set --
        if [ "${MYAGY_AGENTVIEW:-0}" = "1" ]; then
          set -- agentview
          if [ "${MYAGY_REMOTE_AGENT:-0}" = "1" ]; then
            set -- "$@" --remote-agent
          fi
          exec agy "$@"
        fi
        if [ -n "${MYAGY_SETTINGS_JSON:-}" ]; then
          set -- "$@" --settings "$MYAGY_SETTINGS_JSON"
        fi
        if [ "${MYAGY_REMOTE_AGENT:-0}" = "1" ]; then
          set -- "$@" --remote-agent
          if [ -n "${MYAGY_CLOUD_PROJECT:-}" ]; then
            set -- "$@" --project "$MYAGY_CLOUD_PROJECT"
          elif [ "${MYAGY_CLOUD_NEW_PROJECT:-0}" = "1" ]; then
            set -- "$@" --new-project
          fi
        fi
        if [ -n "${MYAGY_MODEL:-}" ]; then
          set -- "$@" --model "$MYAGY_MODEL"
        fi
        if [ -n "${MYAGY_CONV_ID:-}" ]; then
          set -- "$@" --conversation "$MYAGY_CONV_ID"
        fi
        exec agy "$@"
        """
    }

    private struct FallbackImportPaths {
        let srcDBPath: String
        let dstDBPath: String
        let srcAnn: String
        let dstAnn: String
        let srcBrain: String
        let dstBrain: String
    }

    private func resolveFallbackImportPaths(cid: String?) -> FallbackImportPaths? {
        if let envDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"], !envDir.isEmpty {
            return nil
        }
        guard let rawCid = cid?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCid.isEmpty,
              !rawCid.contains("/"),
              !rawCid.contains("\\"),
              !rawCid.contains("..") else {
            return nil
        }
        let ideBase = Self.cachedHomePath + "/.gemini/antigravity"
        let cliBase = Self.cachedHomePath + "/.gemini/antigravity-cli"
        let srcDBPath = ideBase + "/conversations/\(rawCid).db"
        guard FileManager.default.fileExists(atPath: srcDBPath) else { return nil }
        return FallbackImportPaths(
            srcDBPath: srcDBPath,
            dstDBPath: cliBase + "/conversations/\(rawCid).db",
            srcAnn: ideBase + "/annotations/\(rawCid).pbtxt",
            dstAnn: cliBase + "/annotations/\(rawCid).pbtxt",
            srcBrain: ideBase + "/brain/\(rawCid)",
            dstBrain: cliBase + "/brain/\(rawCid)"
        )
    }

    private func needsFallbackConversationImport(cid: String?) -> Bool {
        guard let paths = resolveFallbackImportPaths(cid: cid) else { return false }
        let fm = FileManager.default
        if !fm.fileExists(atPath: paths.dstDBPath) { return true }
        if fm.fileExists(atPath: paths.srcAnn) && !fm.fileExists(atPath: paths.dstAnn) { return true }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: paths.srcBrain, isDirectory: &isDir), isDir.boolValue, !fm.fileExists(atPath: paths.dstBrain) {
            return true
        }
        return false
    }

    private func ensureFallbackConversationImported(cid: String?) {
        guard let paths = resolveFallbackImportPaths(cid: cid) else { return }
        let fm = FileManager.default

        if !fm.fileExists(atPath: paths.dstDBPath) {
            let dstDir = (paths.dstDBPath as NSString).deletingLastPathComponent
            try? fm.createDirectory(atPath: dstDir, withIntermediateDirectories: true)
            let tmpPath = paths.dstDBPath + ".tmp.\(getpid())"
            try? fm.removeItem(atPath: tmpPath)

            var srcDB: OpaquePointer?
            if sqlite3_open_v2(paths.srcDBPath, &srcDB, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) != SQLITE_OK {
                if let sdb = srcDB { sqlite3_close(sdb) }
                srcDB = nil
                let srcURI = URL(fileURLWithPath: paths.srcDBPath).absoluteString + "?immutable=1"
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
                try? fm.removeItem(atPath: paths.dstDBPath)
                do {
                    try fm.moveItem(atPath: tmpPath, toPath: paths.dstDBPath)
                } catch {
                    try? fm.removeItem(atPath: tmpPath)
                }
            } else {
                try? fm.removeItem(atPath: tmpPath)
                if (try? fm.copyItem(atPath: paths.srcDBPath, toPath: tmpPath)) != nil {
                    chmod(tmpPath, 0o600)
                    do {
                        try fm.moveItem(atPath: tmpPath, toPath: paths.dstDBPath)
                    } catch {
                        try? fm.removeItem(atPath: tmpPath)
                    }
                } else {
                    try? fm.removeItem(atPath: tmpPath)
                }
            }
        }

        if fm.fileExists(atPath: paths.srcAnn) && !fm.fileExists(atPath: paths.dstAnn) {
            try? fm.createDirectory(atPath: (paths.dstAnn as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? fm.copyItem(atPath: paths.srcAnn, toPath: paths.dstAnn)
        }

        var isDir: ObjCBool = false
        if fm.fileExists(atPath: paths.srcBrain, isDirectory: &isDir), isDir.boolValue, !fm.fileExists(atPath: paths.dstBrain) {
            try? fm.createDirectory(atPath: (paths.dstBrain as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? fm.copyItem(atPath: paths.srcBrain, toPath: paths.dstBrain)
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
