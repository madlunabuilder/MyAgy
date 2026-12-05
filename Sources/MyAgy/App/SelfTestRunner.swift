import AppKit
import Darwin
import Foundation
import SQLite3

enum SelfTestRunner {
    static func run() -> Int32 {
        let baseTemp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("myagy-selftest-\(UUID().uuidString)", isDirectory: true)
        let dataDir = baseTemp.appendingPathComponent("app-data", isDirectory: true)
        let agyDir = baseTemp.appendingPathComponent("agy-data", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: baseTemp)
        }

        do {
            try setupFixtures(agyDir: agyDir)
        } catch {
            fputs("FAIL: fixture setup error: \(error)\n", stderr)
            return 1
        }

        // 1. Test CLI Conversation Discovery (including WAL mode) & Reload Stability
        let store = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        store.load()

        guard store.selectedSessionId == nil else {
            fputs("FAIL: initial selectedSessionId must be nil\n", stderr)
            return 1
        }
        guard store.workspaceGroups.count == 1,
              store.workspaceGroups[0].name == "proj-alpha",
              store.workspaceGroups[0].sessions.count == 1,
              store.workspaceGroups[0].sessions[0].title == "Alpha 开发" else {
            fputs("FAIL: workspace group discovery mismatch\n", stderr)
            return 1
        }
        guard store.defaultWorkspaceSessions.count == 1,
              store.defaultWorkspaceSessions[0].id == "22222222-2222-2222-2222-222222222222",
              store.defaultWorkspaceSessions[0].title == "默认助手会话测试" else {
            fputs("FAIL: default workspace discovery mismatch\n", stderr)
            return 1
        }
        guard store.allSessions.count == 2 else {
            fputs("FAIL: expected 2 CLI sessions, got \(store.allSessions.count)\n", stderr)
            return 1
        }

        // Repeated reloads must never drop sessions
        _ = store.reloadFromCLI(force: false)
        _ = store.reloadFromCLI(force: true)
        guard store.workspaceGroups.first?.sessions.count == 1,
              store.defaultWorkspaceSessions.count == 1 else {
            fputs("FAIL: repeated reload dropped sessions\n", stderr)
            return 1
        }

        // Test moving session to Default Workspace and back
        store.toggleMoveToDefaultWorkspace(id: "11111111-1111-1111-1111-111111111111")
        guard store.workspaceGroups.flatMap(\.sessions).isEmpty,
              store.defaultWorkspaceSessions.count == 2 else {
            fputs("FAIL: move to default workspace failed\n", stderr)
            return 1
        }
        store.toggleMoveToDefaultWorkspace(id: "11111111-1111-1111-1111-111111111111")
        guard store.workspaceGroups.first?.sessions.count == 1,
              store.defaultWorkspaceSessions.count == 1 else {
            fputs("FAIL: restore from default workspace failed\n", stderr)
            return 1
        }

        // 2. Test Theme Switching, Font Size, Preset Mode, Collapse Persistence & Rename
        for themeId in ThemeID.allCases {
            store.setTheme(themeId)
            guard store.currentTheme.id == themeId else {
                fputs("FAIL: theme switch failed for \(themeId)\n", stderr)
                return 1
            }
        }
        guard let legacyDecoded = try? JSONDecoder().decode(ThemeID.self, from: Data("\"Tokyo Night\"".utf8)),
              legacyDecoded == .claudeCode else {
            fputs("FAIL: legacy ThemeID decode fallback mismatch\n", stderr)
            return 1
        }
        store.setTheme(.claudeCode)
        store.adjustFontSize(2)
        store.setUIFontFamily("Menlo")
        store.adjustUIFontSize(2)
        store.setTerminalFontFamily("Menlo")
        store.setCollapsedWorkspacePaths(["/tmp/proj-alpha"])
        store.setCollapsedArchiveFolderIds(["folder-1"])
        store.setDefaultCardCollapsed(true)
        store.setArchiveCardCollapsed(false)
        store.renameSession(id: "22222222-2222-2222-2222-222222222222", newTitle: "自定义默认名称")
        store.togglePin(id: "22222222-2222-2222-2222-222222222222")

        let reloaded = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        reloaded.load()
        guard reloaded.currentTheme.id == .claudeCode,
              reloaded.terminalFontSize == 15,
              reloaded.collapsedWorkspacePaths == ["/tmp/proj-alpha"],
              reloaded.collapsedArchiveFolderIds == ["folder-1"],
              reloaded.isDefaultCardCollapsed == true,
              reloaded.isArchiveCardCollapsed == false,
              reloaded.defaultWorkspaceSessions.first?.title == "自定义默认名称",
              reloaded.defaultWorkspaceSessions.first?.isPinned == true else {
            fputs("FAIL: preferences persistence mismatch\n", stderr)
            return 1
        }
        guard reloaded.uiFontFamily == "Menlo",
              reloaded.uiFontSize == 15,
              reloaded.terminalFontFamily == "Menlo" else {
            fputs("FAIL: font preferences persistence mismatch\n", stderr)
            return 1
        }
        reloaded.adjustUIFontSize(10)
        guard reloaded.uiFontSize == 16 else {
            fputs("FAIL: uiFontSize upper bound clamp mismatch: got \(reloaded.uiFontSize)\n", stderr)
            return 1
        }
        guard AppTheme.terminalFont(size: 13, family: "Menlo").familyName == "Menlo" else {
            fputs("FAIL: terminalFont Menlo resolution mismatch\n", stderr)
            return 1
        }
        let fallbackFont = AppTheme.terminalFont(size: 13, family: "NoSuchFont-XYZ")
        guard fallbackFont.pointSize == 13 else {
            fputs("FAIL: terminalFont fallback mismatch\n", stderr)
            return 1
        }
        guard FontCatalog.uiChoices().first?.id == "",
              FontCatalog.terminalChoices().contains(where: { $0.id == FontCatalog.systemMonoId }) else {
            fputs("FAIL: FontCatalog default choices mismatch\n", stderr)
            return 1
        }

        // 3. Test TokenMetricsStore across scopes
        let metrics = TokenMetricsStore(agyDirectoryOverride: agyDir.path)
        let snapCur = metrics.computeSnapshotSync(
            scope: .currentSession,
            preferredSessionId: "11111111-1111-1111-1111-111111111111",
            preferredSessionTitle: "Alpha 开发"
        )
        guard snapCur.sessionTitle == "Alpha 开发",
              snapCur.inputTokens == 1300,
              snapCur.cacheReadTokens == 2000,
              snapCur.outputTokens == 150,
              snapCur.totalCostUSD > 0,
              !snapCur.modelBreakdown.isEmpty else {
            fputs("FAIL: currentSession token metrics mismatch: \(snapCur)\n", stderr)
            return 1
        }

        let snapToday = metrics.computeSnapshotSync(scope: .today)
        guard snapToday.inputTokens == 1200,
              snapToday.cacheReadTokens == 3000,
              snapToday.outputTokens == 200,
              snapToday.conversationCount == 2 else {
            fputs("FAIL: today token metrics mismatch: \(snapToday)\n", stderr)
            return 1
        }

        let snapAll = metrics.computeSnapshotSync(scope: .allTime)
        guard snapAll.inputTokens == 1500,
              snapAll.cacheReadTokens == 3000,
              snapAll.outputTokens == 250,
              snapAll.totalTokens == 4750,
              snapAll.dailySeries.count == 12 else {
            fputs("FAIL: allTime token metrics mismatch: \(snapAll)\n", stderr)
            return 1
        }

        // Incremental transcript append + fractional-second ISO date check
        let fracFmt = ISO8601DateFormatter()
        fracFmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoFracNow = fracFmt.string(from: Date())
        let log1Path = agyDir.appendingPathComponent("brain/11111111-1111-1111-1111-111111111111/.system_generated/logs/transcript.jsonl")
        let appendedLine = "{\"step_index\":2,\"source\":\"MODEL\",\"model\":\"gemini-4-carbon-high\",\"status\":\"DONE\",\"created_at\":\"\(isoFracNow)\",\"input_tokens\":100,\"cache_read_tokens\":0,\"output_tokens\":10}\n"
        do {
            let fh = try FileHandle(forWritingTo: log1Path)
            defer { try? fh.close() }
            try fh.seekToEnd()
            if let appendData = appendedLine.data(using: .utf8) {
                try fh.write(contentsOf: appendData)
            }
        } catch {
            fputs("FAIL: incremental append error: \(error)\n", stderr)
            return 1
        }

        let snapIncremental = metrics.computeSnapshotSync(
            scope: .currentSession,
            preferredSessionId: "11111111-1111-1111-1111-111111111111",
            preferredSessionTitle: "Alpha 开发"
        )
        guard snapIncremental.inputTokens == 1400,
              snapIncremental.outputTokens == 160 else {
            fputs("FAIL: incremental token metrics mismatch: \(snapIncremental)\n", stderr)
            return 1
        }

        // 4. Test Real PTY Spawn & Hibernate Process Reaping
        _ = NSApplication.shared
        setenv("MYAGY_TEST_CMD", "/bin/sleep 10", 1)
        defer { unsetenv("MYAGY_TEST_CMD") }

        let manager = TerminalSessionManager()
        manager.updateAppearance(
            theme: reloaded.currentTheme,
            fontSize: reloaded.terminalFontSize,
            presetMode: reloaded.presetMode
        )
        let targetSession = reloaded.defaultWorkspaceSessions[0]
        _ = manager.startOrGetTerminal(for: targetSession)

        let pidFile = manager.pidFilePath(for: targetSession.id)
        var spawnedPid: pid_t = 0
        let spawnDeadline = Date().addingTimeInterval(3.0)
        while Date() < spawnDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if let raw = try? String(contentsOfFile: pidFile, encoding: .utf8),
               let parsed = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
               parsed > 1 {
                spawnedPid = parsed
                break
            }
        }

        guard spawnedPid > 1, kill(spawnedPid, 0) == 0 else {
            fputs("FAIL: PTY child process did not start or write pid file\n", stderr)
            manager.terminateAll()
            return 1
        }

        manager.rekeySession(from: targetSession.id, to: "rekeyed-test")
        guard manager.runtimeState(for: "rekeyed-test") == .running,
              manager.runtimeState(for: targetSession.id) == .hibernated else {
            fputs("FAIL: rekeySession did not transfer running state\n", stderr)
            manager.terminateAll()
            return 1
        }

        manager.hibernateSession(id: "rekeyed-test")
        let reapDeadline = Date().addingTimeInterval(2.0)
        var reaped = false
        while Date() < reapDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if !FileManager.default.fileExists(atPath: pidFile) && kill(spawnedPid, 0) != 0 {
                reaped = true
                break
            }
        }

        guard reaped else {
            fputs("FAIL: hibernated PTY child process was not cleanly reaped\n", stderr)
            manager.terminateAll()
            return 1
        }

        // 4b. Test Deleted Session Persistence & Unmark
        let delStore1 = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        delStore1.load()
        delStore1.markDeleted(id: "22222222-2222-2222-2222-222222222222")
        guard delStore1.defaultWorkspaceSessions.isEmpty else {
            fputs("FAIL: markDeleted did not remove session from defaultWorkspaceSessions\n", stderr)
            return 1
        }
        let delStore2 = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        delStore2.load()
        guard delStore2.defaultWorkspaceSessions.isEmpty else {
            fputs("FAIL: deleted session was not persisted across reload\n", stderr)
            return 1
        }
        delStore2.unmarkDeleted(id: "22222222-2222-2222-2222-222222222222")
        guard delStore2.defaultWorkspaceSessions.count == 1 else {
            fputs("FAIL: unmarkDeleted did not restore session\n", stderr)
            return 1
        }

        // 4d. Test Pending Session Adoption & Heuristic Safety
        let adoptStore = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        adoptStore.load()
        let pending = adoptStore.createNewAgySession(workspacePath: "/tmp/proj-alpha")
        adoptStore.renameSession(id: pending.id, newTitle: "我的新会话")
        adoptStore.togglePin(id: pending.id)
        let adopted = adoptStore.adoptPendingSession(
            pendingId: pending.id,
            conversationId: "11111111-1111-1111-1111-111111111111"
        )
        guard adopted,
              !adoptStore.allSessions.contains(where: { $0.id.hasPrefix("pending-") }),
              adoptStore.allSessions.count == 2,
              adoptStore.selectedSessionId == "11111111-1111-1111-1111-111111111111",
              adoptStore.session(withId: "11111111-1111-1111-1111-111111111111")?.title == "我的新会话",
              adoptStore.session(withId: "11111111-1111-1111-1111-111111111111")?.isPinned == true else {
            fputs("FAIL: pending session adoption mismatch\n", stderr)
            return 1
        }
        guard adoptStore.heuristicConversationId(forPending: "pending-not-exist", excluding: []) == nil else {
            fputs("FAIL: heuristicConversationId should return nil for unknown pending id\n", stderr)
            return 1
        }

        // 4e. Archive
        let archiveStore = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        archiveStore.load()
        let cid2 = "22222222-2222-2222-2222-222222222222"

        archiveStore.archiveSession(id: cid2, folderId: nil)
        guard archiveStore.defaultWorkspaceSessions.isEmpty,
              archiveStore.unfiledArchivedSessions.map(\.id) == [cid2],
              archiveStore.session(withId: cid2)?.isArchived == true,
              archiveStore.allSessions.count == 2 else {
            fputs("FAIL: archiveSession to unfiled mismatch\n", stderr)
            return 1
        }

        guard let folderA = archiveStore.createArchiveFolder(name: "  项目A  "),
              folderA.name == "项目A",
              archiveStore.createArchiveFolder(name: "   ") == nil else {
            fputs("FAIL: createArchiveFolder validation mismatch\n", stderr)
            return 1
        }

        archiveStore.archiveSession(id: cid2, folderId: folderA.id)
        guard archiveStore.unfiledArchivedSessions.isEmpty,
              archiveStore.archiveFolderGroups.count == 1,
              archiveStore.archiveFolderGroups[0].sessions.map(\.id) == [cid2] else {
            fputs("FAIL: archiveSession to folder mismatch\n", stderr)
            return 1
        }

        let archiveReloaded = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        archiveReloaded.load()
        guard archiveReloaded.archiveFolderGroups.count == 1,
              archiveReloaded.archiveFolderGroups[0].folder.id == folderA.id,
              archiveReloaded.archiveFolderGroups[0].folder.name == "项目A",
              archiveReloaded.archiveFolderGroups[0].sessions.map(\.id) == [cid2],
              archiveReloaded.unfiledArchivedSessions.isEmpty else {
            fputs("FAIL: archive folder and assignment did not persist across reload\n", stderr)
            return 1
        }

        archiveReloaded.renameArchiveFolder(id: folderA.id, name: "项目B")
        guard archiveReloaded.archiveFolderGroups.first?.folder.name == "项目B" else {
            fputs("FAIL: renameArchiveFolder did not update folder name\n", stderr)
            return 1
        }

        archiveReloaded.deleteArchiveFolder(id: folderA.id)
        guard archiveReloaded.archiveFolderGroups.isEmpty,
              archiveReloaded.unfiledArchivedSessions.map(\.id) == [cid2] else {
            fputs("FAIL: deleteArchiveFolder did not move sessions to unfiled\n", stderr)
            return 1
        }

        archiveReloaded.unarchiveSession(id: cid2)
        guard archiveReloaded.defaultWorkspaceSessions.count == 1,
              archiveReloaded.unfiledArchivedSessions.isEmpty,
              archiveReloaded.session(withId: cid2)?.isArchived == false else {
            fputs("FAIL: unarchiveSession did not restore session to defaultWorkspaceSessions\n", stderr)
            return 1
        }

        let pendingArc = archiveReloaded.createNewAgySession(workspacePath: nil)
        archiveReloaded.archiveSession(id: pendingArc.id, folderId: nil)
        let adoptedArc = archiveReloaded.adoptPendingSession(pendingId: pendingArc.id, conversationId: cid2)
        guard adoptedArc,
              archiveReloaded.session(withId: cid2)?.isArchived == true else {
            fputs("FAIL: adoptPendingSession did not migrate archive state\n", stderr)
            return 1
        }
        archiveReloaded.unarchiveSession(id: cid2)

        // 4f. Test Workspace Local Rename & Delete
        guard WorkspaceFileService.isProtectedPath("/"),
              WorkspaceFileService.isProtectedPath(NSHomeDirectory()),
              !WorkspaceFileService.isProtectedPath(baseTemp.appendingPathComponent("ws-orig").path) else {
            fputs("FAIL: WorkspaceFileService.isProtectedPath mismatch\n", stderr)
            return 1
        }
        for badName in ["", "   ", ".", "..", "a/b", "a:b"] {
            if case .success = WorkspaceFileService.validateNewFolderName(badName) {
                fputs("FAIL: validateNewFolderName should reject '\(badName)'\n", stderr)
                return 1
            }
        }

        let wsDataDir = baseTemp.appendingPathComponent("ws-app-data", isDirectory: true)
        let wsOrigURL = baseTemp.appendingPathComponent("ws-orig", isDirectory: true)
        let wsMarkerURL = wsOrigURL.appendingPathComponent("hello.txt")
        do {
            try FileManager.default.createDirectory(at: wsOrigURL, withIntermediateDirectories: true)
            try "ok".write(to: wsMarkerURL, atomically: true, encoding: .utf8)
        } catch {
            fputs("FAIL: could not create temp workspace folder: \(error)\n", stderr)
            return 1
        }

        let wsStore = SessionStore(dataDirectoryOverride: wsDataDir.path, agyDirectoryOverride: agyDir.path)
        wsStore.load()
        wsStore.addCustomWorkspace(path: wsOrigURL.path)
        let wsPending = wsStore.createNewAgySession(workspacePath: wsOrigURL.path)
        wsStore.setCollapsedWorkspacePaths([wsOrigURL.path])

        let renamedPath: String
        switch WorkspaceFileService.renameDirectory(at: wsOrigURL.path, toNewName: "ws-renamed") {
        case .success(let p):
            renamedPath = p
        case .failure(let err):
            fputs("FAIL: renameDirectory failed: \(err.localizedDescription)\n", stderr)
            return 1
        }
        wsStore.handleWorkspaceRenamed(from: wsOrigURL.path, to: renamedPath)

        guard !FileManager.default.fileExists(atPath: wsOrigURL.path),
              FileManager.default.fileExists(atPath: URL(fileURLWithPath: renamedPath).appendingPathComponent("hello.txt").path),
              wsStore.workspaceGroups.contains(where: { $0.path == renamedPath }),
              !wsStore.workspaceGroups.contains(where: { $0.path == wsOrigURL.path }),
              wsStore.session(withId: wsPending.id)?.workspacePath == renamedPath,
              wsStore.collapsedWorkspacePaths.contains(renamedPath),
              !wsStore.collapsedWorkspacePaths.contains(wsOrigURL.path) else {
            fputs("FAIL: workspace local rename state mismatch\n", stderr)
            return 1
        }

        // Rename back (checks no alias cycle)
        switch WorkspaceFileService.renameDirectory(at: renamedPath, toNewName: "ws-orig") {
        case .success(let backPath):
            wsStore.handleWorkspaceRenamed(from: renamedPath, to: backPath)
            guard backPath == wsOrigURL.path,
                  wsStore.workspaceGroups.contains(where: { $0.path == wsOrigURL.path }),
                  !wsStore.workspaceGroups.contains(where: { $0.path == renamedPath }) else {
                fputs("FAIL: workspace rename-back state mismatch\n", stderr)
                return 1
            }
        case .failure(let err):
            fputs("FAIL: renameDirectory back failed: \(err.localizedDescription)\n", stderr)
            return 1
        }

        // Delete local folder on disk (non-trash in sandboxed temp dir) + sync store
        switch WorkspaceFileService.deleteDirectory(at: wsOrigURL.path, useTrash: false) {
        case .success(let existed):
            guard existed else {
                fputs("FAIL: deleteDirectory should report existed=true\n", stderr)
                return 1
            }
        case .failure(let err):
            fputs("FAIL: deleteDirectory failed: \(err.localizedDescription)\n", stderr)
            return 1
        }
        let pendingCleaned = wsStore.handleWorkspaceDeleted(path: wsOrigURL.path)
        guard pendingCleaned.isEmpty,
              !FileManager.default.fileExists(atPath: wsOrigURL.path),
              !wsStore.workspaceGroups.contains(where: { $0.path == wsOrigURL.path }),
              !wsStore.allSessions.contains(where: { $0.id == wsPending.id }),
              !wsStore.defaultWorkspaceSessions.contains(where: { $0.id == wsPending.id }) else {
            fputs("FAIL: workspace delete state mismatch\n", stderr)
            return 1
        }

        // Test DB-backed alias & delete persistence across reload
        wsStore.handleWorkspaceRenamed(from: "/tmp/proj-alpha", to: "/tmp/proj-alpha-v2")
        let wsReloaded1 = SessionStore(dataDirectoryOverride: wsDataDir.path, agyDirectoryOverride: agyDir.path)
        wsReloaded1.load()
        guard wsReloaded1.workspaceGroups.contains(where: { $0.path == "/tmp/proj-alpha-v2" && $0.sessions.contains(where: { $0.id == "11111111-1111-1111-1111-111111111111" }) }),
              !wsReloaded1.workspaceGroups.contains(where: { $0.path == "/tmp/proj-alpha" }) else {
            fputs("FAIL: DB-backed workspace rename alias did not persist across reload\n", stderr)
            return 1
        }

        let dbCleaned = wsReloaded1.handleWorkspaceDeleted(path: "/tmp/proj-alpha-v2")
        let wsReloaded2 = SessionStore(dataDirectoryOverride: wsDataDir.path, agyDirectoryOverride: agyDir.path)
        wsReloaded2.load()
        guard dbCleaned.map(\.conversationId) == ["11111111-1111-1111-1111-111111111111"],
              !wsReloaded2.workspaceGroups.contains(where: { $0.path == "/tmp/proj-alpha-v2" || $0.path == "/tmp/proj-alpha" }),
              !wsReloaded2.allSessions.contains(where: { $0.id == "11111111-1111-1111-1111-111111111111" }),
              !wsReloaded2.defaultWorkspaceSessions.contains(where: { $0.id == "11111111-1111-1111-1111-111111111111" }) else {
            fputs("FAIL: DB-backed workspace delete did not delete sessions across reload\n", stderr)
            return 1
        }

        // 4g. Test CLI version formatting & welcome greeting
        guard AccountService.formatCLIVersionLabel("1.5.24") == "Antigravity CLI v1.5.24",
              AccountService.formatCLIVersionLabel("v1.5.24\n") == "Antigravity CLI v1.5.24",
              AccountService.formatCLIVersionLabel("agy 1.5.24") == "Antigravity CLI v1.5.24",
              AccountService.formatCLIVersionLabel(nil) == "Antigravity CLI 未检测到",
              AccountService.formatCompactCLIVersion("1.5.25") == "v1.5.25",
              AccountService.formatCompactCLIVersion("v1.5.25\n") == "v1.5.25",
              AccountService.formatCompactCLIVersion(nil) == "--" else {
            fputs("FAIL: AccountService CLI version formatting mismatch\n", stderr)
            return 1
        }
        var greetCal = Calendar(identifier: .gregorian)
        greetCal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let morningDate = greetCal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9, minute: 0))!
        let eveningDate = greetCal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 20, minute: 0))!
        let lateNightDate = greetCal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 2, minute: 0))!
        guard WelcomeGreetingFormatter.headline(accountName: "rook", isPrivate: false, date: morningDate, calendar: greetCal) == "早上好，rook",
              WelcomeGreetingFormatter.headline(accountName: "rook", isPrivate: true, date: morningDate, calendar: greetCal) == "早上好",
              WelcomeGreetingFormatter.headline(accountName: nil, isPrivate: false, date: eveningDate, calendar: greetCal) == "晚上好",
              WelcomeGreetingFormatter.greetingPrefix(for: lateNightDate, calendar: greetCal) == "夜深了" else {
            fputs("FAIL: WelcomeGreetingFormatter mismatch\n", stderr)
            return 1
        }

        // 4h. Test SystemMonitorService
        let sysMonitor = SystemMonitorService()
        let firstSample = sysMonitor.sample()
        Thread.sleep(forTimeInterval: 0.05)
        let secondSample = sysMonitor.sample()
        guard firstSample.cpuUsagePercent == nil,
              let cpuPct = secondSample.cpuUsagePercent,
              cpuPct >= 0.0 && cpuPct <= 100.0,
              secondSample.memoryTotalBytes > 0,
              secondSample.memoryUsedBytes > 0,
              secondSample.memoryUsedBytes <= secondSample.memoryTotalBytes,
              secondSample.memoryUsagePercent >= 0.0 && secondSample.memoryUsagePercent <= 100.0 else {
            fputs("FAIL: SystemMonitorService live sampling out of bounds\n", stderr)
            return 1
        }
        let sampleFormatted = SystemMonitorService.formatSummary(
            SystemMetricsSnapshot(
                cpuUsagePercent: 23.6,
                memoryUsedBytes: UInt64(5.2 * 1_073_741_824.0),
                memoryTotalBytes: UInt64(8 * 1_073_741_824),
                memoryUsagePercent: 65.0,
                temperatureCelsius: 54.4,
                temperatureSource: "SMC TC0P"
            )
        )
        let missingFormatted = SystemMonitorService.formatSummary(
            SystemMetricsSnapshot(
                cpuUsagePercent: nil,
                memoryUsedBytes: 0,
                memoryTotalBytes: 0,
                memoryUsagePercent: 0,
                temperatureCelsius: nil,
                temperatureSource: nil
            )
        )
        guard sampleFormatted == "CPU 24% | 内存 5.2/8GB | 54°C",
              missingFormatted == "CPU --% | 内存 -- | --°C" else {
            fputs("FAIL: SystemMonitorService.formatSummary mismatch: '\(sampleFormatted)' / '\(missingFormatted)'\n", stderr)
            return 1
        }

        // 4c. Test SessionItem.relativeText
        let fixedNow = Date(timeIntervalSince1970: 1_796_300_000)
        guard SessionItem.relativeText(for: fixedNow.addingTimeInterval(-10), now: fixedNow) == "刚刚",
              SessionItem.relativeText(for: fixedNow.addingTimeInterval(-120), now: fixedNow) == "2分钟前",
              SessionItem.relativeText(for: fixedNow.addingTimeInterval(-3 * 86400), now: fixedNow) == "3天前" else {
            fputs("FAIL: SessionItem.relativeText mismatch\n", stderr)
            return 1
        }

        // 5. Test LunarDateFormatter
        guard let shanghaiTZ = TimeZone(identifier: "Asia/Shanghai") else {
            fputs("FAIL: unable to load Asia/Shanghai timezone\n", stderr)
            return 1
        }
        var greg = Calendar(identifier: .gregorian)
        greg.timeZone = shanghaiTZ
        let lunarCases: [(Int, Int, Int, String)] = [
            (2026, 12, 3, "丙午年十月廿五"),
            (2025, 1, 29, "乙巳年正月初一"),
            (2025, 7, 25, "乙巳年闰六月初一"),
        ]
        for (y, m, d, expected) in lunarCases {
            var comps = DateComponents()
            comps.year = y
            comps.month = m
            comps.day = d
            comps.hour = 12
            comps.minute = 0
            comps.second = 0
            guard let date = greg.date(from: comps) else {
                fputs("FAIL: could not construct date \(y)-\(m)-\(d)\n", stderr)
                return 1
            }
            let actual = LunarDateFormatter.lunarString(for: date, timeZone: shanghaiTZ)
            guard actual == expected else {
                fputs("FAIL: lunar mismatch for \(y)-\(m)-\(d): expected \(expected), got \(actual)\n", stderr)
                return 1
            }
        }

        // 6. Test AccountService
        let prevAgyDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"]
        setenv("MYAGY_AGY_DIR", agyDir.path, 1)
        defer {
            if let prevAgyDir {
                setenv("MYAGY_AGY_DIR", prevAgyDir, 1)
            } else {
                unsetenv("MYAGY_AGY_DIR")
            }
        }
        let resolvedAccount = AccountService.resolveAccountName()
        guard resolvedAccount == "tester" else {
            fputs("FAIL: AccountService mismatch: expected tester, got \(String(describing: resolvedAccount))\n", stderr)
            return 1
        }

        // 6b. Test SessionActivityReader
        let convStateDir = agyDir.appendingPathComponent("conv_state", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: convStateDir, withIntermediateDirectories: true)
            let stateJSON = "{\"agent_state\":\"working\",\"updated_at\":\(Date().timeIntervalSince1970)}\n"
            try stateJSON.write(
                to: convStateDir.appendingPathComponent("11111111-1111-1111-1111-111111111111.json"),
                atomically: true,
                encoding: .utf8
            )
        } catch {
            fputs("FAIL: could not write conv_state fixture: \(error)\n", stderr)
            return 1
        }
        guard SessionActivityReader.agentState(conversationId: "11111111-1111-1111-1111-111111111111")?.state == "working" else {
            fputs("FAIL: SessionActivityReader did not read working state\n", stderr)
            return 1
        }

        // 6c. Test PendingSessionMapReader
        let pendingMapDir = agyDir.appendingPathComponent("pending_map", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: pendingMapDir, withIntermediateDirectories: true)
            let mapJSON = "{\"conversation_id\":\"conv-abc\",\"updated_at\":\(Date().timeIntervalSince1970)}\n"
            try mapJSON.write(
                to: pendingMapDir.appendingPathComponent("pending-test-1.json"),
                atomically: true,
                encoding: .utf8
            )
        } catch {
            fputs("FAIL: could not write pending_map fixture: \(error)\n", stderr)
            return 1
        }
        guard PendingSessionMapReader.conversationId(forPendingId: "pending-test-1") == "conv-abc" else {
            fputs("FAIL: PendingSessionMapReader mismatch\n", stderr)
            return 1
        }

        // 6d. Test Performance & Edge-Case Hardening
        guard formatCommaNumber(0) == "0",
              formatCommaNumber(999) == "999",
              formatCommaNumber(1000) == "1,000",
              formatCommaNumber(1_234_567) == "1,234,567",
              formatCommaNumber(-12_345) == "-12,345" else {
            fputs("FAIL: formatCommaNumber mismatch\n", stderr)
            return 1
        }
        guard WorkspaceFileService.isProtectedPath(NSHomeDirectory().lowercased() + "/desktop"),
              WorkspaceFileService.isProtectedPath("/SYSTEM") else {
            fputs("FAIL: case-insensitive isProtectedPath guard failed\n", stderr)
            return 1
        }

        // Parallel terminateAll() speed & clean reap across 3 live PTYs
        let multiManager = TerminalSessionManager()
        let fakeSessions: [SessionItem] = (1...3).map { idx in
            SessionItem(
                id: "multi-term-\(idx)",
                agyConversationId: nil,
                title: "Multi \(idx)",
                workspacePath: nil,
                originalWorkspacePath: nil,
                isWorkspaceOverridden: false,
                isPinned: false,
                stepCount: 0,
                lastModifiedAt: Date(),
                relativeTimeText: "刚刚"
            )
        }
        for s in fakeSessions {
            _ = multiManager.startOrGetTerminal(for: s)
        }
        var multiPids: [pid_t] = []
        let multiSpawnDeadline = Date().addingTimeInterval(3.0)
        while Date() < multiSpawnDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            let found: [pid_t] = fakeSessions.compactMap { s in
                let pf = multiManager.pidFilePath(for: s.id)
                guard let raw = try? String(contentsOfFile: pf, encoding: .utf8),
                      let parsed = pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                      parsed > 1 else {
                    return nil
                }
                return parsed
            }
            if found.count == fakeSessions.count {
                multiPids = found
                break
            }
        }
        guard multiPids.count == fakeSessions.count else {
            fputs("FAIL: multi PTY spawn timed out\n", stderr)
            multiManager.terminateAll()
            return 1
        }
        let terminateStart = Date()
        multiManager.terminateAll()
        let terminateElapsed = Date().timeIntervalSince(terminateStart)
        guard terminateElapsed < 0.5 else {
            fputs("FAIL: parallel terminateAll took too long: \(terminateElapsed)s\n", stderr)
            return 1
        }
        for pid in multiPids {
            guard kill(pid, 0) != 0 else {
                fputs("FAIL: terminateAll left live child pid \(pid)\n", stderr)
                return 1
            }
        }

        // 6e. Test Terminal Bottom-Alignment Layout & Synchronized-Output Detection
        let snappedTop1 = TerminalLayoutCalculator.computeTopPadding(containerHeight: 655, cellHeight: 16, backingScale: 2)
        guard abs(snappedTop1 - 15.0) < 0.01 else {
            fputs("FAIL: computeTopPadding(655, 16) expected 15.0, got \(snappedTop1)\n", stderr)
            return 1
        }
        let snappedTop2 = TerminalLayoutCalculator.computeTopPadding(containerHeight: 658, cellHeight: 16, backingScale: 2)
        guard abs(snappedTop2 - 2.0) < 0.01 else {
            fputs("FAIL: computeTopPadding(658, 16) expected 2.0, got \(snappedTop2)\n", stderr)
            return 1
        }
        let testTermFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let testCellH = TerminalLayoutCalculator.cellHeight(for: testTermFont, backingScale: 2)
        let expectedFrame = TerminalLayoutCalculator.expectedTerminalFrame(
            containerBounds: NSRect(x: 0, y: 0, width: 920, height: 655),
            font: testTermFont,
            backingScale: 2
        )
        let snappedRows = Int(expectedFrame.height / testCellH)
        guard expectedFrame.width == 920 - TerminalLayoutCalculator.horizontalPadding * 2,
              snappedRows >= 1,
              abs(expectedFrame.height - CGFloat(snappedRows) * testCellH) <= 0.5 else {
            fputs("FAIL: expectedTerminalFrame did not snap height to exact row multiple: \(expectedFrame), cellH=\(testCellH)\n", stderr)
            return 1
        }

        let plainBytes = Array("hello".utf8)
        let syncOpen = Array("\u{1B}[?2026hframe1".utf8)
        let syncClosed = Array("\u{1B}[?2026hframe1\u{1B}[?2026l".utf8)
        let syncReopened = Array("\u{1B}[?2026hframe1\u{1B}[?2026l\u{1B}[?2026hframe2".utf8)
        guard !MyAgyTerminalView.hasUnclosedSynchronizedUpdate(plainBytes),
              MyAgyTerminalView.hasUnclosedSynchronizedUpdate(syncOpen),
              !MyAgyTerminalView.hasUnclosedSynchronizedUpdate(syncClosed),
              MyAgyTerminalView.hasUnclosedSynchronizedUpdate(syncReopened) else {
            fputs("FAIL: hasUnclosedSynchronizedUpdate mismatch\n", stderr)
            return 1
        }

        let singleEscaped = MyAgyTerminalView.formatFilePathsForTerminal([
            URL(fileURLWithPath: "/Users/rook/AntiProgram/Cli Project/测试 (1).png"),
        ])
        let multiEscaped = MyAgyTerminalView.formatFilePathsForTerminal([
            URL(fileURLWithPath: "/tmp/a.txt"),
            URL(string: "https://example.com/ignored")!,
            URL(fileURLWithPath: "/tmp/my file$1.md"),
        ])
        guard singleEscaped == "/Users/rook/AntiProgram/Cli\\ Project/测试\\ \\(1\\).png",
              multiEscaped == "/tmp/a.txt /tmp/my\\ file\\$1.md",
              MyAgyTerminalView.formatFilePathsForTerminal([URL(string: "https://example.com")!]) == nil else {
            fputs("FAIL: formatFilePathsForTerminal mismatch: \(String(describing: singleEscaped)) / \(String(describing: multiEscaped))\n", stderr)
            return 1
        }

        // 7a. Test Toolbox Lazy Container & Preferences Persistence
        let toolboxDir = baseTemp.appendingPathComponent("toolbox-data", isDirectory: true)
        let lazyContainer = ToolboxContainer(
            storageDirectoryURL: toolboxDir,
            pomodoroConfigProvider: { PomodoroConfig() },
            onPomodoroConfigChanged: { _ in }
        )
        guard lazyContainer.todoStoreIfLoaded == nil,
              lazyContainer.pomodoroStoreIfLoaded == nil,
              lazyContainer.exchangeRateStoreIfLoaded == nil,
              lazyContainer.loadTodoStoreIfPersisted() == nil,
              lazyContainer.todoStoreIfLoaded == nil else {
            fputs("FAIL: ToolboxContainer must remain zero-cost lazy before user opens it\n", stderr)
            return 1
        }

        let prefStore1 = SessionStore(dataDirectoryOverride: toolboxDir.path, agyDirectoryOverride: agyDir.path)
        prefStore1.load()
        prefStore1.setTodoFloatingCardCollapsed(true)
        prefStore1.setPomodoroConfig(PomodoroConfig(focusMinutes: 30, shortBreakMinutes: 7, longBreakMinutes: 20, soundEnabled: false))
        prefStore1.flushPendingWrites()

        let prefStore2 = SessionStore(dataDirectoryOverride: toolboxDir.path, agyDirectoryOverride: agyDir.path)
        prefStore2.load()
        guard prefStore2.isTodoFloatingCardCollapsed == true,
              prefStore2.pomodoroConfig == PomodoroConfig(focusMinutes: 30, shortBreakMinutes: 7, longBreakMinutes: 20, soundEnabled: false) else {
            fputs("FAIL: toolbox preferences did not persist across SessionStore reload\n", stderr)
            return 1
        }

        // 7b. Test TodoStore (CRUD, pinning, filtering, persistence, workspace rename & delete downgrade)
        let todoStore1 = TodoStore(storageDirectoryURL: toolboxDir)
        let wsA = "/tmp/myagy-todo-ws-a"
        let wsARenamed = "/tmp/myagy-todo-ws-a-renamed"
        guard let tGlobal = todoStore1.add(title: "全局待办", workspacePath: nil),
              let tWs1 = todoStore1.add(title: "项目任务 1", workspacePath: wsA),
              let tWs2 = todoStore1.add(title: "项目任务 2", workspacePath: wsA),
              todoStore1.add(title: "   ", workspacePath: wsA) == nil else {
            fputs("FAIL: TodoStore add/validation mismatch\n", stderr)
            return 1
        }
        todoStore1.updateTitle(id: tWs1.id, newTitle: "项目任务 1（已编辑）")
        todoStore1.togglePin(id: tWs1.id)
        todoStore1.toggleComplete(id: tWs2.id)

        let wsIncomplete = todoStore1.incompleteItems(forWorkspace: wsA)
        guard wsIncomplete.count == 1,
              wsIncomplete[0].id == tWs1.id,
              wsIncomplete[0].title == "项目任务 1（已编辑）",
              wsIncomplete[0].isPinned == true else {
            fputs("FAIL: TodoStore workspace incomplete filtering/pinning mismatch\n", stderr)
            return 1
        }

        todoStore1.activeFilter = .global
        let globalFiltered = todoStore1.filteredItems(currentWorkspacePath: wsA)
        guard globalFiltered.incomplete.map(\.id) == [tGlobal.id],
              globalFiltered.completed.isEmpty else {
            fputs("FAIL: TodoStore global filter mismatch\n", stderr)
            return 1
        }
        todoStore1.activeFilter = .currentWorkspace
        let currentFiltered = todoStore1.filteredItems(currentWorkspacePath: wsA)
        guard currentFiltered.incomplete.map(\.id) == [tWs1.id],
              currentFiltered.completed.map(\.id) == [tWs2.id] else {
            fputs("FAIL: TodoStore currentWorkspace filter mismatch\n", stderr)
            return 1
        }

        todoStore1.flushPendingWrites()
        guard FileManager.default.fileExists(atPath: todoStore1.storageFileURL.path) else {
            fputs("FAIL: todos.json was not written on flushPendingWrites\n", stderr)
            return 1
        }

        let todoStore2 = TodoStore(storageDirectoryURL: toolboxDir)
        todoStore2.ensureLoaded()
        guard todoStore2.items.count == 3,
              todoStore2.incompleteItems(forWorkspace: wsA).first?.id == tWs1.id else {
            fputs("FAIL: TodoStore reload mismatch\n", stderr)
            return 1
        }

        // Workspace rename migrates path
        todoStore2.handleWorkspaceRenamed(from: wsA, to: wsARenamed)
        guard todoStore2.incompleteItems(forWorkspace: wsA).isEmpty,
              todoStore2.incompleteItems(forWorkspace: wsARenamed).map(\.id) == [tWs1.id] else {
            fputs("FAIL: TodoStore workspace rename migration mismatch\n", stderr)
            return 1
        }

        // Workspace delete downgrades Todos to Global without deleting them
        todoStore2.handleWorkspaceRemovedOrDeleted(path: wsARenamed)
        guard todoStore2.incompleteItems(forWorkspace: wsARenamed).isEmpty,
              todoStore2.items.count == 3,
              todoStore2.items.allSatisfy({ $0.workspacePath == nil }) else {
            fputs("FAIL: TodoStore workspace delete did not downgrade to global\n", stderr)
            return 1
        }

        todoStore2.delete(id: tGlobal.id)
        guard todoStore2.items.count == 2 else {
            fputs("FAIL: TodoStore delete failed\n", stderr)
            return 1
        }
        todoStore2.flushPendingWrites()

        // 7c. Test PomodoroStore (3 phases, 4-round longBreak, targetEndDate pause/resume/cancel & completion)
        let pomo = PomodoroStore(
            config: PomodoroConfig(focusMinutes: 25, shortBreakMinutes: 5, longBreakMinutes: 15, soundEnabled: false),
            suppressSystemAlerts: true
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        pomo.start(now: t0)
        guard pomo.runState == .running,
              pomo.phase == .focus,
              pomo.remainingSeconds == 25 * 60 else {
            fputs("FAIL: PomodoroStore initial start mismatch\n", stderr)
            return 1
        }
        pomo.reconcile(now: t0.addingTimeInterval(120))
        guard pomo.remainingSeconds == 23 * 60 else {
            fputs("FAIL: PomodoroStore timestamp reconcile mismatch: got \(pomo.remainingSeconds)\n", stderr)
            return 1
        }
        pomo.pause(now: t0.addingTimeInterval(125))
        guard pomo.runState == .paused,
              pomo.remainingSeconds == 25 * 60 - 125 else {
            fputs("FAIL: PomodoroStore pause mismatch\n", stderr)
            return 1
        }
        let tResume = t0.addingTimeInterval(600)
        pomo.start(now: tResume)
        guard pomo.runState == .running,
              pomo.remainingSeconds == 25 * 60 - 125 else {
            fputs("FAIL: PomodoroStore resume mismatch\n", stderr)
            return 1
        }
        // Expire focus round 1 -> shortBreak
        pomo.reconcile(now: tResume.addingTimeInterval(TimeInterval(25 * 60)))
        guard pomo.runState == .idle,
              pomo.phase == .shortBreak,
              pomo.completedFocusRounds == 1,
              pomo.remainingSeconds == 5 * 60 else {
            fputs("FAIL: PomodoroStore focus->shortBreak transition mismatch\n", stderr)
            return 1
        }
        // Advance through rounds 2, 3, 4 -> longBreak after 4th focus round
        pomo.skip() // shortBreak -> focus (round 2)
        guard pomo.phase == .focus else { fputs("FAIL: expected focus round 2\n", stderr); return 1 }
        pomo.skip() // round 2 -> shortBreak (completed=2)
        pomo.skip() // -> focus (round 3)
        pomo.skip() // round 3 -> shortBreak (completed=3)
        pomo.skip() // -> focus (round 4)
        pomo.skip() // round 4 -> longBreak (completed=4)
        guard pomo.phase == .longBreak,
              pomo.completedFocusRounds == 4,
              pomo.remainingSeconds == 15 * 60 else {
            fputs("FAIL: PomodoroStore 4th-round longBreak mismatch: phase=\(pomo.phase) rounds=\(pomo.completedFocusRounds)\n", stderr)
            return 1
        }
        pomo.start(now: t0)
        pomo.cancelSession()
        guard pomo.runState == .idle,
              pomo.phase == .focus,
              pomo.remainingSeconds == 25 * 60 else {
            fputs("FAIL: PomodoroStore cancelSession mismatch\n", stderr)
            return 1
        }

        // 7d. Test ExchangeRateService & ExchangeRateStore (8 currencies, dual providers, conversion, strict cache policy)
        let primaryJSON = """
        {
          "result": "success",
          "base_code": "CNY",
          "rates": {
            "CNY": 1.0,
            "USD": 0.14,
            "JPY": 21.0,
            "AUD": 0.21,
            "EUR": 0.128,
            "HKD": 1.09,
            "TRY": 4.85,
            "ARS": 140.0,
            "GBP": 0.11
          }
        }
        """
        guard let parsedPrimary = ExchangeRateService.parsePrimaryJSON(Data(primaryJSON.utf8)),
              parsedPrimary.rates.count == 8,
              parsedPrimary.rates["GBP"] == nil,
              parsedPrimary.rate(for: .usd) == 0.14,
              parsedPrimary.rate(for: .ars) == 140.0 else {
            fputs("FAIL: ExchangeRateService primary JSON parsing mismatch\n", stderr)
            return 1
        }

        let fallbackJSON = """
        {
          "date": "2026-12-04",
          "cny": {
            "usd": 0.14,
            "jpy": 21.0,
            "aud": 0.21,
            "eur": 0.128,
            "hkd": 1.09,
            "try": 4.85,
            "ars": 140.0
          }
        }
        """
        guard let parsedFallback = ExchangeRateService.parseFallbackJSON(Data(fallbackJSON.utf8)),
              parsedFallback.rates.count == 8,
              parsedFallback.rate(for: .tryLira) == 4.85,
              parsedFallback.rate(for: .cny) == 1.0 else {
            fputs("FAIL: ExchangeRateService fallback JSON parsing mismatch\n", stderr)
            return 1
        }

        guard let cnyToUsd = ExchangeRateService.convert(amount: 100, from: .cny, to: .usd, rates: parsedPrimary.rates),
              abs(cnyToUsd - 14.0) < 0.0001,
              let usdToJpy = ExchangeRateService.convert(amount: 10, from: .usd, to: .jpy, rates: parsedPrimary.rates),
              abs(usdToJpy - 1500.0) < 0.0001,
              let arsToCny = ExchangeRateService.convert(amount: 1400, from: .ars, to: .cny, rates: parsedPrimary.rates),
              abs(arsToCny - 10.0) < 0.0001 else {
            fputs("FAIL: ExchangeRateService conversion accuracy mismatch\n", stderr)
            return 1
        }

        // Strict cache policy: no cache -> auto-fetch once; existing cache -> 0ms load, NO fetch
        let fxDir = baseTemp.appendingPathComponent("fx-test", isDirectory: true)
        var fetchCalls = 0
        let fxStoreNoCache = ExchangeRateStore(storageDirectoryURL: fxDir) { completion in
            fetchCalls += 1
            completion(.success(parsedPrimary))
        }
        let didTriggerFirstFetch = fxStoreNoCache.onPanelOpened()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        guard didTriggerFirstFetch == true, fetchCalls == 1, fxStoreNoCache.cache != nil else {
            fputs("FAIL: ExchangeRateStore should auto-fetch once when no cache exists\n", stderr)
            return 1
        }

        // Persist cache synchronously and reopen with a fresh store -> must NOT fetch
        do {
            try fxStoreNoCache.saveCacheSyncForTesting(parsedPrimary)
        } catch {
            fputs("FAIL: ExchangeRateStore saveCacheSync failed: \(error)\n", stderr)
            return 1
        }
        var cachedFetchCalls = 0
        let fxStoreWithCache = ExchangeRateStore(storageDirectoryURL: fxDir) { completion in
            cachedFetchCalls += 1
            completion(.success(parsedPrimary))
        }
        let didTriggerSecondFetch = fxStoreWithCache.onPanelOpened()
        guard didTriggerSecondFetch == false,
              cachedFetchCalls == 0,
              fxStoreWithCache.cache?.rate(for: .usd) == 0.14 else {
            fputs("FAIL: ExchangeRateStore must NOT auto-fetch when fx_cache.json exists\n", stderr)
            return 1
        }
        fxStoreWithCache.updateSourceAmount("200")
        guard fxStoreWithCache.targetAmountText == "28" else {
            fputs("FAIL: ExchangeRateStore source->target conversion mismatch: got \(fxStoreWithCache.targetAmountText)\n", stderr)
            return 1
        }
        fxStoreWithCache.updateTargetAmount("14")
        guard fxStoreWithCache.sourceAmountText == "100" else {
            fputs("FAIL: ExchangeRateStore target->source conversion mismatch: got \(fxStoreWithCache.sourceAmountText)\n", stderr)
            return 1
        }

        // 8. Test Privacy Mode (Global / Workspace / Archive Folder / Session + Inheritance + Lifecycle Migration)
        let privacyDir = baseTemp.appendingPathComponent("privacy-data", isDirectory: true)
        let privStore = SessionStore(dataDirectoryOverride: privacyDir.path, agyDirectoryOverride: agyDir.path)
        privStore.load()

        let wsAlphaPath = "/tmp/proj-alpha"
        let wsBetaPath = "/tmp/proj-beta"
        privStore.addCustomWorkspace(path: wsBetaPath)
        let betaPending = privStore.createNewAgySession(workspacePath: wsBetaPath, title: "Beta 任务")
        let alphaSessionId = "11111111-1111-1111-1111-111111111111"
        let defaultSessionId = "22222222-2222-2222-2222-222222222222"

        guard SessionStore.privacyMask == "******",
              let alphaSession = privStore.session(withId: alphaSessionId),
              let defaultSession = privStore.session(withId: defaultSessionId),
              let betaSession = privStore.session(withId: betaPending.id),
              let privFolder = privStore.createArchiveFolder(name: "机密归档") else {
            fputs("FAIL: privacy test fixture setup failed\n", stderr)
            return 1
        }

        // 8a. Global privacy toggle & persistence
        guard !privStore.isGlobalPrivacyEnabled,
              !privStore.isAccountPrivate(),
              !privStore.isWorkspacePrivate(wsAlphaPath),
              !privStore.isArchiveFolderPrivate(privFolder.id),
              !privStore.isSessionPrivate(alphaSession),
              !privStore.isSessionPrivate(defaultSession) else {
            fputs("FAIL: privacy mode should default to off\n", stderr)
            return 1
        }

        privStore.toggleGlobalPrivacy()
        guard privStore.isGlobalPrivacyEnabled,
              privStore.isAccountPrivate(),
              privStore.isWorkspacePrivate(wsAlphaPath),
              privStore.isWorkspacePrivate(wsBetaPath),
              privStore.isArchiveFolderPrivate(privFolder.id),
              privStore.isSessionPrivate(alphaSession),
              privStore.isSessionPrivate(defaultSession),
              privStore.isSessionPrivate(betaSession) else {
            fputs("FAIL: global privacy did not mask all entities\n", stderr)
            return 1
        }
        privStore.flushPendingWrites()

        let privReloaded1 = SessionStore(dataDirectoryOverride: privacyDir.path, agyDirectoryOverride: agyDir.path)
        privReloaded1.load()
        guard privReloaded1.isGlobalPrivacyEnabled,
              privReloaded1.isAccountPrivate(),
              privReloaded1.isWorkspacePrivate(wsAlphaPath) else {
            fputs("FAIL: global privacy did not persist across reload\n", stderr)
            return 1
        }

        privStore.toggleGlobalPrivacy()
        guard !privStore.isGlobalPrivacyEnabled,
              !privStore.isAccountPrivate(),
              !privStore.isWorkspacePrivate(wsAlphaPath),
              !privStore.isSessionPrivate(alphaSession) else {
            fputs("FAIL: disabling global privacy did not restore visibility\n", stderr)
            return 1
        }

        // 8b. Three-layer independent stacking (local flags preserved across global on -> off)
        privStore.toggleWorkspacePrivacy(path: wsAlphaPath)
        privStore.toggleSessionPrivacy(id: defaultSessionId)
        guard privStore.isWorkspaceExplicitlyPrivate(wsAlphaPath),
              privStore.isSessionExplicitlyPrivate(defaultSessionId) else {
            fputs("FAIL: local privacy flags were not set\n", stderr)
            return 1
        }
        privStore.setGlobalPrivacyEnabled(true)
        guard privStore.isWorkspacePrivate(wsBetaPath),
              privStore.isSessionPrivate(betaSession) else {
            fputs("FAIL: global privacy should mask non-local items while enabled\n", stderr)
            return 1
        }
        privStore.setGlobalPrivacyEnabled(false)
        guard privStore.isWorkspaceExplicitlyPrivate(wsAlphaPath),
              privStore.isWorkspacePrivate(wsAlphaPath),
              privStore.isSessionExplicitlyPrivate(defaultSessionId),
              privStore.isSessionPrivate(defaultSession),
              !privStore.isWorkspacePrivate(wsBetaPath),
              !privStore.isSessionPrivate(betaSession) else {
            fputs("FAIL: local privacy flags did not survive global privacy on->off cycle\n", stderr)
            return 1
        }

        // 8c. Parent-child inheritance rules
        // Workspace privacy -> child session inherits .workspace; other workspace & sibling unaffected
        guard privStore.isSessionPrivate(alphaSession),
              privStore.sessionInheritedPrivacyReason(alphaSession) == .workspace,
              !privStore.isSessionExplicitlyPrivate(alphaSessionId),
              !privStore.isWorkspacePrivate(wsBetaPath),
              !privStore.isSessionPrivate(betaSession) else {
            fputs("FAIL: workspace privacy inheritance mismatch\n", stderr)
            return 1
        }

        // Single session privacy -> only that session is private; parent workspace & sibling in same workspace unaffected
        let betaPending2 = privStore.createNewAgySession(workspacePath: wsBetaPath, title: "Beta 公开任务")
        privStore.toggleSessionPrivacy(id: betaPending.id)
        guard let beta1Now = privStore.session(withId: betaPending.id),
              let beta2Now = privStore.session(withId: betaPending2.id),
              privStore.isSessionPrivate(beta1Now),
              privStore.sessionInheritedPrivacyReason(beta1Now) == nil,
              !privStore.isWorkspacePrivate(wsBetaPath),
              !privStore.isSessionPrivate(beta2Now) else {
            fputs("FAIL: single session privacy isolation mismatch\n", stderr)
            return 1
        }

        // Archive folder privacy -> folder + sessions inside inherit .archiveFolder; unfiled archived session unaffected
        let arcPendingInFolder = privStore.createNewAgySession(workspacePath: nil, title: "归档内会话")
        let arcPendingUnfiled = privStore.createNewAgySession(workspacePath: nil, title: "未分类归档会话")
        privStore.archiveSession(id: arcPendingInFolder.id, folderId: privFolder.id)
        privStore.archiveSession(id: arcPendingUnfiled.id, folderId: nil)
        privStore.toggleArchiveFolderPrivacy(folderId: privFolder.id)
        guard let inFolderItem = privStore.session(withId: arcPendingInFolder.id),
              let unfiledItem = privStore.session(withId: arcPendingUnfiled.id),
              privStore.isArchiveFolderPrivate(privFolder.id),
              privStore.isSessionPrivate(inFolderItem),
              privStore.sessionInheritedPrivacyReason(inFolderItem) == .archiveFolder,
              !privStore.isSessionPrivate(unfiledItem) else {
            fputs("FAIL: archive folder privacy inheritance mismatch\n", stderr)
            return 1
        }

        // 8d. Lifecycle migration & cleanup
        // 1) Delete private archive folder -> cleans privateArchiveFolderIds & unmasks moved session (unless explicitly private)
        privStore.deleteArchiveFolder(id: privFolder.id)
        guard !privStore.privateArchiveFolderIds.contains(privFolder.id),
              let unfiledAfterDelete = privStore.session(withId: arcPendingInFolder.id),
              !privStore.isSessionPrivate(unfiledAfterDelete) else {
            fputs("FAIL: deleteArchiveFolder did not clean archive folder privacy\n", stderr)
            return 1
        }

        // 2) Pending session marked private -> adopts real conversation ID -> privacy migrates
        let pendingForAdopt = privStore.createNewAgySession(workspacePath: wsBetaPath, title: "待绑定隐私会话")
        privStore.toggleSessionPrivacy(id: pendingForAdopt.id)
        privStore.toggleWorkspacePrivacy(path: wsAlphaPath) // turn off wsAlpha so alphaSession privacy is tested via explicit ID
        guard privStore.adoptPendingSession(pendingId: pendingForAdopt.id, conversationId: alphaSessionId),
              !privStore.isSessionExplicitlyPrivate(pendingForAdopt.id),
              privStore.isSessionExplicitlyPrivate(alphaSessionId),
              let adoptedAlpha = privStore.session(withId: alphaSessionId),
              privStore.isSessionPrivate(adoptedAlpha) else {
            fputs("FAIL: adoptPendingSession did not migrate session privacy\n", stderr)
            return 1
        }

        // 3) Workspace rename migrates privateWorkspacePaths & persists across reload
        privStore.toggleWorkspacePrivacy(path: wsAlphaPath)
        guard privStore.isWorkspaceExplicitlyPrivate(wsAlphaPath) else {
            fputs("FAIL: expected wsAlphaPath to be explicitly private before rename\n", stderr)
            return 1
        }
        let wsAlphaRenamed = "/tmp/proj-alpha-priv-renamed"
        privStore.handleWorkspaceRenamed(from: wsAlphaPath, to: wsAlphaRenamed)
        privStore.flushPendingWrites()
        let privReloaded2 = SessionStore(dataDirectoryOverride: privacyDir.path, agyDirectoryOverride: agyDir.path)
        privReloaded2.load()
        guard !privReloaded2.isWorkspaceExplicitlyPrivate(wsAlphaPath),
              privReloaded2.isWorkspaceExplicitlyPrivate(wsAlphaRenamed),
              privReloaded2.isWorkspacePrivate(wsAlphaRenamed),
              privReloaded2.isSessionExplicitlyPrivate(alphaSessionId) else {
            fputs("FAIL: workspace rename did not migrate and persist privateWorkspacePaths\n", stderr)
            return 1
        }

        // 4) Deleting session & removing workspace cleans privacy sets
        privReloaded2.markDeleted(id: alphaSessionId)
        privReloaded2.removeCustomWorkspace(path: wsAlphaRenamed)
        guard !privReloaded2.isSessionExplicitlyPrivate(alphaSessionId),
              !privReloaded2.isWorkspaceExplicitlyPrivate(wsAlphaRenamed) else {
            fputs("FAIL: markDeleted/removeCustomWorkspace did not clean privacy flags\n", stderr)
            return 1
        }

        // 9. Test agy-statusline (Ctx no-bar, embedded hides state but writes files, effort formatting & dedup)
        if let statuslineScript = locateStatuslineScript() {
            let slCacheDir = baseTemp.appendingPathComponent("sl-cache", isDirectory: true)
            let slAgyDir = baseTemp.appendingPathComponent("sl-agy", isDirectory: true)
            try? FileManager.default.createDirectory(at: slCacheDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: slAgyDir, withIntermediateDirectories: true)

            let payload1 = """
            {
              "agent_state": "working",
              "conversation_id": "selftest-conv-01",
              "conversation_title": "测试标题",
              "model": { "id": "claude-opus-4-6", "display_name": "Claude Opus 4.6", "effort": "high" },
              "context_window": { "used_percentage": 31.2, "context_window_size": 200000 },
              "terminal_width": 160
            }
            """
            guard let out1 = runStatuslineScript(
                scriptPath: statuslineScript,
                jsonInput: payload1,
                embedded: true,
                cacheDir: slCacheDir.path,
                agyDir: slAgyDir.path
            ) else {
                fputs("FAIL: failed to run bin/agy-statusline for case 1\n", stderr)
                return 1
            }
            let plain1 = stripANSI(out1)
            guard !plain1.contains("█"),
                  !plain1.contains("░"),
                  !plain1.contains("READY"),
                  !plain1.contains("WORKING"),
                  plain1.contains("Ctx 31.2%"),
                  plain1.contains("Claude Opus 4.6 (High)") else {
                fputs("FAIL: embedded statusline output mismatch: '\(plain1)'\n", stderr)
                return 1
            }

            let convStateURL = slCacheDir.appendingPathComponent("conv_state/selftest-conv-01.json")
            let liveStateURL = slCacheDir.appendingPathComponent("live_state.json")
            guard let convData = try? Data(contentsOf: convStateURL),
                  let convJSON = try? JSONSerialization.jsonObject(with: convData) as? [String: Any],
                  (convJSON["agent_state"] as? String) == "working",
                  let liveData = try? Data(contentsOf: liveStateURL),
                  let liveJSON = try? JSONSerialization.jsonObject(with: liveData) as? [String: Any],
                  (liveJSON["agent_state"] as? String) == "working",
                  (liveJSON["model_effort"] as? String) == "High" else {
                fputs("FAIL: embedded statusline did not write conv_state / live_state correctly\n", stderr)
                return 1
            }

            // Dedup: Gemini 4 Neon (High) + effort=high must NOT produce duplicate (High)
            let payloadDedup = """
            {
              "agent_state": "idle",
              "conversation_id": "selftest-conv-02",
              "model": { "id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)", "effort": "high" },
              "context_window": { "used_percentage": 68.5, "context_window_size": 200000 },
              "terminal_width": 160
            }
            """
            guard let outDedup = runStatuslineScript(
                scriptPath: statuslineScript,
                jsonInput: payloadDedup,
                embedded: true,
                cacheDir: slCacheDir.path,
                agyDir: slAgyDir.path
            ) else {
                fputs("FAIL: failed to run bin/agy-statusline for dedup case\n", stderr)
                return 1
            }
            let plainDedup = stripANSI(outDedup)
            let highOccurrences = plainDedup.components(separatedBy: "(High)").count - 1
            guard plainDedup.contains("Gemini 4 Neon (High)"),
                  highOccurrences == 1 else {
                fputs("FAIL: statusline duplicated effort suffix: '\(plainDedup)'\n", stderr)
                return 1
            }

            // Empty effort must not produce empty parentheses; reasoning_effort=extra_high -> (XHigh)
            let payloadNoEffort = """
            {
              "agent_state": "idle",
              "conversation_id": "selftest-conv-03",
              "model": { "id": "claude-sonnet-4-6", "display_name": "Claude Sonnet 4.6", "effort": "" },
              "context_window": { "used_percentage": 12.0, "context_window_size": 200000 },
              "terminal_width": 160
            }
            """
            let payloadXHigh = """
            {
              "agent_state": "idle",
              "conversation_id": "selftest-conv-04",
              "model": { "id": "claude-opus-4-6", "display_name": "Claude Opus 4.6", "reasoning_effort": "extra_high" },
              "context_window": { "used_percentage": 90.0, "context_window_size": 200000 },
              "terminal_width": 160
            }
            """
            guard let outNoEffort = runStatuslineScript(
                scriptPath: statuslineScript,
                jsonInput: payloadNoEffort,
                embedded: false,
                cacheDir: slCacheDir.path,
                agyDir: slAgyDir.path
            ),
                  let outXHigh = runStatuslineScript(
                      scriptPath: statuslineScript,
                      jsonInput: payloadXHigh,
                      embedded: true,
                      cacheDir: slCacheDir.path,
                      agyDir: slAgyDir.path
                  ) else {
                fputs("FAIL: failed to run bin/agy-statusline for empty/xhigh cases\n", stderr)
                return 1
            }
            let plainNoEffort = stripANSI(outNoEffort)
            let plainXHigh = stripANSI(outXHigh)
            guard !plainNoEffort.contains("()"),
                  !plainNoEffort.contains("█"),
                  !plainNoEffort.contains("░"),
                  plainNoEffort.contains("READY"),
                  plainXHigh.contains("Claude Opus 4.6 (XHigh)") else {
                fputs("FAIL: statusline empty-effort/non-embedded/xhigh mismatch: '\(plainNoEffort)' / '\(plainXHigh)'\n", stderr)
                return 1
            }
        } else {
            fputs("FAIL: could not locate bin/agy-statusline for self-test\n", stderr)
            return 1
        }

        // 10. Test WorkspaceSessionStatusFormatter mapping
        let nowDate = Date()
        let freshTs = nowDate.timeIntervalSince1970 - 5.0
        let staleTs = nowDate.timeIntervalSince1970 - 120.0
        guard WorkspaceSessionStatusFormatter.resolve(runtimeState: .running, rawAgentState: "idle", agentStateUpdatedAt: freshTs, now: nowDate)?.label == "READY",
              WorkspaceSessionStatusFormatter.resolve(runtimeState: .running, rawAgentState: "ready", agentStateUpdatedAt: freshTs, now: nowDate)?.label == "READY",
              WorkspaceSessionStatusFormatter.resolve(runtimeState: .running, rawAgentState: "working", agentStateUpdatedAt: freshTs, now: nowDate)?.label == "WORKING",
              WorkspaceSessionStatusFormatter.resolve(runtimeState: .running, rawAgentState: "thinking", agentStateUpdatedAt: freshTs, now: nowDate)?.label == "WORKING",
              WorkspaceSessionStatusFormatter.resolve(runtimeState: .running, rawAgentState: "tool_use", agentStateUpdatedAt: freshTs, now: nowDate)?.label == "TOOL",
              WorkspaceSessionStatusFormatter.resolve(runtimeState: .running, rawAgentState: "reviewing", agentStateUpdatedAt: freshTs, now: nowDate)?.label == "REVIEW",
              WorkspaceSessionStatusFormatter.resolve(runtimeState: .running, rawAgentState: "error", agentStateUpdatedAt: freshTs, now: nowDate)?.label == "ERROR",
              WorkspaceSessionStatusFormatter.resolve(runtimeState: .running, rawAgentState: "working", agentStateUpdatedAt: staleTs, now: nowDate)?.label == "READY",
              WorkspaceSessionStatusFormatter.resolve(runtimeState: .exited(1), rawAgentState: nil, agentStateUpdatedAt: nil, now: nowDate)?.label == "EXITED",
              WorkspaceSessionStatusFormatter.resolve(runtimeState: .hibernated, rawAgentState: "working", agentStateUpdatedAt: freshTs, now: nowDate) == nil else {
            fputs("FAIL: WorkspaceSessionStatusFormatter state mapping mismatch\n", stderr)
            return 1
        }

        // 11. Test SidebarSessionQuery (5-item filter, sorting, archive-inclusive search & strict privacy exclusion)
        let qNow = Date(timeIntervalSince1970: 1_800_000_000)
        let qWs1Path = "/tmp/ws-alpha"
        let qWs2Path = "/tmp/ws-secret"
        let qFolderId = "arc-folder-secret"

        let sGenOld = SessionItem(
            id: "q-gen",
            agyConversationId: "q-gen",
            title: "Alpha 推理任务",
            workspacePath: qWs1Path,
            originalWorkspacePath: qWs1Path,
            isWorkspaceOverridden: false,
            isPinned: false,
            stepCount: 3,
            lastModifiedAt: qNow.addingTimeInterval(-300),
            relativeTimeText: "5分钟前",
            isArchived: false
        )
        let sReadyNew = SessionItem(
            id: "q-ready",
            agyConversationId: "q-ready",
            title: "Secret 项目重构",
            workspacePath: qWs2Path,
            originalWorkspacePath: qWs2Path,
            isWorkspaceOverridden: false,
            isPinned: true,
            stepCount: 8,
            lastModifiedAt: qNow.addingTimeInterval(-60),
            relativeTimeText: "1分钟前",
            isArchived: false
        )
        let sDefPinned = SessionItem(
            id: "q-def-pin",
            agyConversationId: "q-def-pin",
            title: "默认 Alpha 备忘",
            workspacePath: nil,
            originalWorkspacePath: nil,
            isWorkspaceOverridden: false,
            isPinned: true,
            stepCount: 2,
            lastModifiedAt: qNow.addingTimeInterval(-86400 * 40),
            relativeTimeText: "40天前",
            isArchived: false
        )
        let sArcInFolder = SessionItem(
            id: "q-arc-folder",
            agyConversationId: "q-arc-folder",
            title: "归档 Alpha 方案",
            workspacePath: nil,
            originalWorkspacePath: nil,
            isWorkspaceOverridden: false,
            isPinned: false,
            stepCount: 5,
            lastModifiedAt: qNow.addingTimeInterval(-120),
            relativeTimeText: "2分钟前",
            isArchived: true
        )
        let sArcUnfiled = SessionItem(
            id: "q-arc-unfiled",
            agyConversationId: "q-arc-unfiled",
            title: "未分类 Alpha 记录",
            workspacePath: nil,
            originalWorkspacePath: nil,
            isWorkspaceOverridden: false,
            isPinned: true,
            stepCount: 1,
            lastModifiedAt: qNow.addingTimeInterval(-180),
            relativeTimeText: "3分钟前",
            isArchived: true
        )

        let qGroups = [
            WorkspaceGroup(path: qWs1Path, name: "ws-alpha", displayPath: qWs1Path, sessions: [sGenOld]),
            WorkspaceGroup(path: qWs2Path, name: "ws-secret", displayPath: qWs2Path, sessions: [sReadyNew]),
        ]
        let qDefaults = [sDefPinned]
        let qArcFolders = [
            ArchiveFolderGroup(
                folder: ArchiveFolder(id: qFolderId, name: "私密归档", createdAt: 1),
                sessions: [sArcInFolder]
            )
        ]
        let qArcUnfiled = [sArcUnfiled]
        let qActivities: [String: SessionActivity] = [
            "q-gen": .generating,
            "q-ready": .ready,
            "q-def-pin": .hibernated,
            "q-arc-folder": .hibernated,
            "q-arc-unfiled": .hibernated,
        ]
        let qActProvider: (String) -> SessionActivity = { qActivities[$0] ?? .hibernated }

        let emptyPriv = PrivacyState(
            isGlobalPrivacyEnabled: false,
            privateWorkspacePaths: [],
            privateArchiveFolderIds: [],
            privateSessionIds: [],
            archiveAssignments: [sArcInFolder.id: qFolderId]
        )

        // 11a. 5-item filter & sorting
        let resGen = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .generating,
            searchQuery: "",
            privacyState: emptyPriv,
            activityProvider: qActProvider
        )
        let resActive = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .active,
            searchQuery: "",
            privacyState: emptyPriv,
            activityProvider: qActProvider
        )
        let resPinned = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .pinned,
            searchQuery: "",
            privacyState: emptyPriv,
            activityProvider: qActProvider
        )
        let resRecent = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .recent,
            searchQuery: "",
            privacyState: emptyPriv,
            activityProvider: qActProvider
        )
        guard resGen.map(\.session.id) == ["q-gen"],
              resActive.map(\.session.id) == ["q-gen", "q-ready"],
              resPinned.map(\.session.id) == ["q-ready", "q-def-pin"],
              resRecent.map(\.session.id) == ["q-ready", "q-gen", "q-def-pin"],
              resRecent.last?.displaySourceLabel == "默认" else {
            fputs("FAIL: SidebarSessionQuery 5-item filter/sorting mismatch\n", stderr)
            return 1
        }

        // 11b. Archive-inclusive search (case-insensitive)
        let searchAllAlpha = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .all,
            searchQuery: "alpha",
            privacyState: emptyPriv,
            activityProvider: qActProvider
        )
        guard searchAllAlpha.map(\.session.id) == ["q-arc-folder", "q-arc-unfiled", "q-gen", "q-def-pin"],
              searchAllAlpha.first?.displaySourceLabel == "归档" else {
            fputs("FAIL: SidebarSessionQuery archive-inclusive search mismatch: \(searchAllAlpha.map(\.session.id))\n", stderr)
            return 1
        }

        // Workspace name search
        let searchWsName = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .all,
            searchQuery: "ws-secret",
            privacyState: emptyPriv,
            activityProvider: qActProvider
        )
        guard searchWsName.map(\.session.id) == ["q-ready"] else {
            fputs("FAIL: SidebarSessionQuery workspace name search mismatch\n", stderr)
            return 1
        }

        // Stacked filter + search
        let searchPinnedAlpha = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .pinned,
            searchQuery: "alpha",
            privacyState: emptyPriv,
            activityProvider: qActProvider
        )
        guard searchPinnedAlpha.map(\.session.id) == ["q-arc-unfiled", "q-def-pin"] else {
            fputs("FAIL: SidebarSessionQuery stacked filter+search mismatch: \(searchPinnedAlpha.map(\.session.id))\n", stderr)
            return 1
        }

        // 11c. Strict privacy exclusion in search (single session / workspace / archive folder / global)
        var privSingle = emptyPriv
        privSingle.privateSessionIds.insert("q-def-pin")
        let searchExclSingle = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .all,
            searchQuery: "alpha",
            privacyState: privSingle,
            activityProvider: qActProvider
        )
        guard !searchExclSingle.contains(where: { $0.session.id == "q-def-pin" }),
              searchExclSingle.count == 3 else {
            fputs("FAIL: search leaked single-session private item\n", stderr)
            return 1
        }

        var privWs = emptyPriv
        privWs.privateWorkspacePaths.insert(qWs1Path)
        let searchExclWs = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .all,
            searchQuery: "alpha",
            privacyState: privWs,
            activityProvider: qActProvider
        )
        guard !searchExclWs.contains(where: { $0.session.id == "q-gen" }),
              searchExclWs.count == 3 else {
            fputs("FAIL: search leaked private workspace session\n", stderr)
            return 1
        }
        // In non-search flat filter mode, private workspace session IS shown with masked source label
        let filterPrivateSource = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .generating,
            searchQuery: "",
            privacyState: privWs,
            activityProvider: qActProvider
        )
        guard filterPrivateSource.first?.displaySourceLabel == SessionStore.privacyMask else {
            fputs("FAIL: flat filter did not mask private workspace source label\n", stderr)
            return 1
        }

        var privArcFolder = emptyPriv
        privArcFolder.privateArchiveFolderIds.insert(qFolderId)
        let searchExclArcFolder = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .all,
            searchQuery: "alpha",
            privacyState: privArcFolder,
            activityProvider: qActProvider
        )
        guard !searchExclArcFolder.contains(where: { $0.session.id == "q-arc-folder" }),
              searchExclArcFolder.count == 3 else {
            fputs("FAIL: search leaked private archive folder session\n", stderr)
            return 1
        }

        var privGlobal = emptyPriv
        privGlobal.isGlobalPrivacyEnabled = true
        let searchExclGlobal = SidebarSessionQuery.filter(
            workspaceGroups: qGroups,
            defaultSessions: qDefaults,
            archiveFolders: qArcFolders,
            unfiledArchivedSessions: qArcUnfiled,
            filter: .all,
            searchQuery: "alpha",
            privacyState: privGlobal,
            activityProvider: qActProvider
        )
        guard searchExclGlobal.isEmpty else {
            fputs("FAIL: search must return empty when global privacy mode is enabled\n", stderr)
            return 1
        }

        print("SELF_TEST_PASSED")
        return 0
    }

    private static func locateStatuslineScript() -> String? {
        let fm = FileManager.default
        let cwdCandidate = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent("bin/agy-statusline").path
        if fm.isExecutableFile(atPath: cwdCandidate) || fm.fileExists(atPath: cwdCandidate) {
            return cwdCandidate
        }
        var cursor = Bundle.main.bundleURL
        for _ in 0..<6 {
            cursor.deleteLastPathComponent()
            let candidate = cursor.appendingPathComponent("bin/agy-statusline").path
            if fm.fileExists(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func runStatuslineScript(
        scriptPath: String,
        jsonInput: String,
        embedded: Bool,
        cacheDir: String,
        agyDir: String
    ) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [scriptPath]
        var env = ProcessInfo.processInfo.environment
        env["MYAGY_EMBEDDED"] = embedded ? "1" : "0"
        env["AGY_STATUSLINE_CACHE_DIR"] = cacheDir
        env["MYAGY_AGY_DIR"] = agyDir
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = Pipe()

        do {
            try proc.run()
        } catch {
            return nil
        }

        if let data = jsonInput.data(using: .utf8) {
            inPipe.fileHandleForWriting.write(data)
        }
        try? inPipe.fileHandleForWriting.close()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        return String(data: outData, encoding: .utf8)
    }

    private static func stripANSI(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\u{001B}\\[[0-9;]*m") else {
            return input
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
    }

    private static func setupFixtures(agyDir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: agyDir, withIntermediateDirectories: true)

        let dbPath = agyDir.appendingPathComponent("conversation_summaries.db").path
        var db: OpaquePointer?
        guard sqlite3_open(dbPath, &db) == SQLITE_OK, let db else {
            throw NSError(domain: "SelfTest", code: 1)
        }

        let createSQL = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT NOT NULL DEFAULT '',
            preview TEXT NOT NULL DEFAULT '',
            step_count INTEGER NOT NULL DEFAULT 0,
            last_modified_time DATETIME NOT NULL,
            workspace_uris TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT '',
            source TEXT NOT NULL DEFAULT '',
            project_id TEXT NOT NULL DEFAULT '',
            agent_name TEXT NOT NULL DEFAULT '',
            parent_conversation_id TEXT NOT NULL DEFAULT '',
            nesting_depth INTEGER NOT NULL DEFAULT 0,
            battle_id TEXT NOT NULL DEFAULT '',
            winning_conversation_id TEXT NOT NULL DEFAULT '',
            not_fully_idle NUMERIC NOT NULL DEFAULT false,
            killed NUMERIC NOT NULL DEFAULT false,
            last_user_input_time DATETIME NOT NULL,
            last_user_input_step_index INTEGER NOT NULL DEFAULT -1,
            app_data_dir TEXT NOT NULL DEFAULT '',
            raw_summary BLOB,
            group_id TEXT NOT NULL DEFAULT ''
        );
        INSERT INTO conversation_summaries (
            conversation_id, title, preview, step_count, last_modified_time,
            workspace_uris, project_id, parent_conversation_id, nesting_depth,
            killed, last_user_input_time, app_data_dir
        ) VALUES
        ('11111111-1111-1111-1111-111111111111', 'Alpha 开发', 'Alpha', 12, '2026-12-03 10:00:00+00:00', '["file:///tmp/proj-alpha"]', 'default-cli-project', '', 0, 0, '2026-12-03 10:00:00+00:00', 'antigravity-cli'),
        ('22222222-2222-2222-2222-222222222222', '', '<USER_REQUEST>\n默认助手会话测试\n</USER_REQUEST>', 5, '2026-12-03 09:00:00+00:00', '', 'outside-of-project', '', 0, 0, '2026-12-03 09:00:00+00:00', 'antigravity-cli'),
        ('33333333-3333-3333-3333-333333333333', 'Desktop App Only', 'Desktop', 20, '2026-12-03 08:00:00+00:00', '["file:///tmp/proj-desktop"]', 'proj-1', '', 0, 0, '2026-12-03 08:00:00+00:00', 'antigravity'),
        ('44444444-4444-4444-4444-444444444444', 'Subagent Hidden', 'Sub', 4, '2026-12-03 07:00:00+00:00', '["file:///tmp/proj-alpha"]', 'default-cli-project', '11111111-1111-1111-1111-111111111111', 1, 0, '2026-12-03 07:00:00+00:00', 'antigravity-cli');
        """
        if sqlite3_exec(db, createSQL, nil, nil, nil) != SQLITE_OK {
            sqlite3_close(db)
            throw NSError(domain: "SelfTest", code: 2)
        }
        sqlite3_close(db)

        let isoNow = ISO8601DateFormatter().string(from: Date())
        let logDir1 = agyDir.appendingPathComponent("brain/11111111-1111-1111-1111-111111111111/.system_generated/logs", isDirectory: true)
        let logDir2 = agyDir.appendingPathComponent("brain/22222222-2222-2222-2222-222222222222/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: logDir1, withIntermediateDirectories: true)
        try fm.createDirectory(at: logDir2, withIntermediateDirectories: true)

        let log1Content = """
        {"step_index":99,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"\(isoNow)","content":"fake \\"source\\":\\"MODEL\\" \\"input_tokens\\":999999"}
        {"step_index":0,"source":"MODEL","model":"gemini-4-carbon-high","status":"DONE","created_at":"2025-01-01T00:00:00Z","input_tokens":300,"cache_read_tokens":0,"output_tokens":50}
        {"step_index":1,"source":"MODEL","model":"gemini-4-carbon-high","status":"DONE","created_at":"\(isoNow)","input_tokens":1000,"cache_read_tokens":2000,"output_tokens":100}
        """ + "\n"
        try log1Content.write(to: logDir1.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let log2Content = """
        {"step_index":0,"source":"MODEL","model":"gemini-3.8-flash","status":"DONE","created_at":"\(isoNow)","input_tokens":200,"cache_read_tokens":1000,"output_tokens":100}
        """ + "\n"
        try log2Content.write(to: logDir2.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let cliLogContent = "2026-12-03T10:00:00Z INFO applyAuthResult: email=tester@example.com, ok=true\n"
        try cliLogContent.write(to: agyDir.appendingPathComponent("cli.log"), atomically: true, encoding: .utf8)
    }
}
