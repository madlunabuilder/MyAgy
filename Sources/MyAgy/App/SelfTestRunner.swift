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
        // Default calendar must always resolve in Asia/Shanghai regardless of system timezone (e.g. America/Los_Angeles)
        guard let fixedUTCDate = ISO8601DateFormatter().date(from: "2026-12-18T01:30:00Z"),
              WelcomeGreetingFormatter.greetingPrefix(for: fixedUTCDate) == "早上好",
              WelcomeGreetingFormatter.headline(accountName: "rook", isPrivate: false, date: fixedUTCDate) == "早上好，rook",
              WelcomeGreetingFormatter.promptSubtitle(for: fixedUTCDate) == "今天想推进点什么？" else {
            fputs("FAIL: WelcomeGreetingFormatter default Shanghai timezone mismatch\n", stderr)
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
        // Default LunarDateFormatter.parts(for:) must be fixed to Asia/Shanghai (UTC+8) regardless of system timezone
        let shanghaiParts = LunarDateFormatter.parts(for: fixedUTCDate)
        guard LunarDateFormatter.shanghaiTimeZone.secondsFromGMT(for: fixedUTCDate) == 8 * 3600,
              shanghaiParts.date == "2026-12-18",
              shanghaiParts.weekday == "周五",
              shanghaiParts.time == "09:30",
              !shanghaiParts.lunar.isEmpty else {
            fputs("FAIL: LunarDateFormatter default Shanghai timezone mismatch: \(shanghaiParts)\n", stderr)
            return 1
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

        // 9. Test agy-statusline (Model · Mode │ CTX% · Cache% │ 5h │ Weekly, no progress bar, IPC writes, effort dedup, settings JSON)
        if let statuslineScript = locateStatuslineScript() {
            let slCacheDir = baseTemp.appendingPathComponent("sl-cache", isDirectory: true)
            let slAgyDir = baseTemp.appendingPathComponent("sl-agy", isDirectory: true)
            try? FileManager.default.createDirectory(at: slCacheDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: slAgyDir, withIntermediateDirectories: true)

            let payload1 = """
            {
              "agent_state": "working",
              "cycle_mode": "auto",
              "conversation_id": "selftest-conv-01",
              "conversation_title": "测试标题",
              "model": { "id": "claude-opus-4-6", "display_name": "Claude Opus 4.6", "effort": "high" },
              "context_window": {
                "used_percentage": 31.2,
                "context_window_size": 200000,
                "current_usage": {
                  "input_tokens": 1000,
                  "cache_read_input_tokens": 9000,
                  "cache_creation_input_tokens": 0,
                  "output_tokens": 100
                }
              },
              "quota": {
                "claude_5h": { "remaining_fraction": 0.75, "reset_in_seconds": 7200 },
                "claude_weekly": { "remaining_fraction": 0.88, "reset_in_seconds": 345600 }
              },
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
                  plain1.contains("Claude Opus 4.6 (High) · auto"),
                  plain1.contains("CTX 31.2% · 缓存 90.0%"),
                  plain1.contains("5h 75.0%(2h0m) │ 周余 88.0%(4d0h) │ — tok/s"),
                  !plain1.contains("5h:") else {
                fputs("FAIL: embedded statusline output mismatch: '\(plain1)'\n", stderr)
                return 1
            }

            let convStateURL = slCacheDir.appendingPathComponent("conv_state/selftest-conv-01.json")
            let liveStateURL = slCacheDir.appendingPathComponent("live_state.json")
            guard let convData = try? Data(contentsOf: convStateURL),
                  let convJSON = try? JSONSerialization.jsonObject(with: convData) as? [String: Any],
                  (convJSON["agent_state"] as? String) == "working",
                  (convJSON["cycle_mode"] as? String) == "auto",
                  abs(((convJSON["cache_hit_pct"] as? NSNumber)?.doubleValue ?? -1) - 90.0) < 0.05,
                  let liveData = try? Data(contentsOf: liveStateURL),
                  let liveJSON = try? JSONSerialization.jsonObject(with: liveData) as? [String: Any],
                  (liveJSON["agent_state"] as? String) == "working",
                  (liveJSON["model_effort"] as? String) == "High",
                  (liveJSON["cycle_mode"] as? String) == "auto" else {
                fputs("FAIL: embedded statusline did not write conv_state / live_state correctly\n", stderr)
                return 1
            }

            // Dedup + plan mode: Gemini 4 Neon (High) + effort=high must NOT produce duplicate (High)
            let payloadDedup = """
            {
              "agent_state": "idle",
              "cycle_mode": "plan",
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
            guard plainDedup.contains("Gemini 4 Neon (High) · plan"),
                  plainDedup.contains("CTX 68.5% · 缓存 —"),
                  plainDedup.contains("5h — │ 周余 — │ — tok/s"),
                  highOccurrences == 1 else {
                fputs("FAIL: statusline dedup/plan output mismatch: '\(plainDedup)'\n", stderr)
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
                  plainNoEffort.contains("default"),
                  plainXHigh.contains("Claude Opus 4.6 (XHigh)") else {
                fputs("FAIL: statusline empty-effort/non-embedded/xhigh mismatch: '\(plainNoEffort)' / '\(plainXHigh)'\n", stderr)
                return 1
            }

            // Verify TerminalSessionManager builds valid MYAGY_SETTINGS_JSON with bundled statusLine
            if let customSettingsStr = TerminalSessionManager.buildAgySettingsJSON(
                presetMode: "custom",
                agyColorScheme: "dark",
                statuslineScriptPath: "/Applications/My Agy/Contents/Resources/agy-statusline"
            ),
               let customData = customSettingsStr.data(using: .utf8),
               let customObj = try? JSONSerialization.jsonObject(with: customData) as? [String: Any],
               (customObj["altScreenMode"] as? String) == "always",
               (customObj["colorScheme"] as? String) == "dark",
               let slObj = customObj["statusLine"] as? [String: Any],
               (slObj["type"] as? String) == "command",
               (slObj["command"] as? String) == "'/Applications/My Agy/Contents/Resources/agy-statusline'",
               (slObj["enabled"] as? Bool) == true,
               (slObj["stack_with_default"] as? Bool) == false,
               let defaultSettingsStr = TerminalSessionManager.buildAgySettingsJSON(
                   presetMode: "default",
                   agyColorScheme: "dark",
                   statuslineScriptPath: statuslineScript
               ),
               let defaultData = defaultSettingsStr.data(using: .utf8),
               let defaultObj = try? JSONSerialization.jsonObject(with: defaultData) as? [String: Any],
               defaultObj["altScreenMode"] == nil,
               defaultObj["statusLine"] is [String: Any] {
                // OK
            } else {
                fputs("FAIL: TerminalSessionManager.buildAgySettingsJSON statusLine payload invalid\n", stderr)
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

        // 12. Module #1 Kernel Regression Suite (Pending Hijack, Async SharedOverrides, Privacy Rollback, pbtxt & Sort)
        if runModule1KernelSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 13. Module #2 Sidebar Off-Screen Integration Suite (Zero Side-Effect shouldSelectItem, Selection Sync, Collapsed Refresh)
        if runModule2SidebarSelfTests() != 0 {
            return 1
        }

        // 14. Module #3 Token Metrics Suite (Top-Level JSON Scanner, Int.min, Historical Eviction, Epoch Protection)
        if runModule3TokenMetricsSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 15. Module #4 Workspace & Process Lifecycle Suite (Exit->Restart, PID Isolation, Pending ID Resolution, Layout)
        if runModule4WorkspaceSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 16. Module #5 Toolbox Reliability Suite (Todo Generation/Corrupt/Clear, Pomodoro Re-arm/Progress, FX Cancel/Dot)
        if runModule5ToolboxSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 17. Modules #6 & #7 Terminal & Statusline Suite (DEC 2026 16ms Cap, ESC Sanitization, RFC3339Nano, Multi-Tab Cache)
        if runModule6And7TerminalAndStatuslineSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 18. Module #8 Native Services Suite (SubprocessRunner Pipe Safety, AccountService Symlink/Log Invalidation, Guard & Monitor)
        if runModule8SystemServicesSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 19. Exited UX (Plan A + A1), Per-Session Model Isolation, and Window Frame Persistence Suite
        if runExitedModelAndWindowSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 20. Workspace Bulk Archive, Archive Folder Unarchive & Non-Auto-Expand Suite
        if runWorkspaceArchiveSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 21. Settings Window, Dynamic FontCatalog, BottomStatusBar Slots/Hysteresis & Terminal Width Suite
        if runSettingsFontsStatusBarAndWidthSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 22. Empty Workspace Ghost Prevention & Background Task WAITING Status Suite
        if runEmptyWorkspaceAndWaitingStatusSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 23. Hidden Built-in Terminal Scroller & Header Sidebar Toggle Suite
        if runScrollerHiddenAndSidebarToggleSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 24. Side-by-Side Split Mode (Strategy A, Lazy Pane Lifecycle, Focus & Reparenting) Suite
        if runSplitModeSelfTests() != 0 {
            return 1
        }

        // 25. Rounded Three-Column Card Alignment & Chinese Stats Units Suite
        if runRoundedCardAlignmentAndChineseStatsSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 26. Sidebar Pinned Section (Pinned Sessions + Pinned Workspaces + Adaptive Height) Suite
        if runSidebarPinnedSectionSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 27. Terminal File Links (Single-Click In-App Preview & Right-Click Reveal) Suite
        if runTerminalFileLinkAndPreviewSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 28. Custom Display Name (Avatar Inline Edit, Persistence & Welcome Greeting) Suite
        if runCustomDisplayNameSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        // 29. Cloud Sessions (Remote Agents, Project Grouping, Persistence, Launch Env & Sidebar Card) Suite
        if runCloudSessionsSelfTests(baseTemp: baseTemp) != 0 {
            return 1
        }

        print("SELF_TEST_PASSED")
        return 0
    }

    private static func runModule1KernelSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default
        let m1AgyDir = baseTemp.appendingPathComponent("m1-agy", isDirectory: true)
        let m1DataDir = baseTemp.appendingPathComponent("m1-data", isDirectory: true)
        let wsA = "/tmp/m1-ws-a"
        let wsB = "/tmp/m1-ws-b"
        let c1 = "aaaaaaaa-1111-1111-1111-111111111111"
        let cOldPin = "bbbbbbbb-2222-2222-2222-222222222222"
        let cOtherWs = "cccccccc-3333-3333-3333-333333333333"

        do {
            try fm.createDirectory(at: m1AgyDir, withIntermediateDirectories: true)
            let dbPath = m1AgyDir.appendingPathComponent("conversation_summaries.db").path
            var db: OpaquePointer?
            guard sqlite3_open(dbPath, &db) == SQLITE_OK, let db else {
                fputs("FAIL: 12 setup open db failed\n", stderr)
                return 1
            }
            let fmt = ISO8601DateFormatter()
            let nowStr = fmt.string(from: Date())
            let old30dStr = fmt.string(from: Date().addingTimeInterval(-86400 * 30))
            let old1dStr = fmt.string(from: Date().addingTimeInterval(-86400))
            let sql = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY,
                title TEXT NOT NULL DEFAULT '',
                preview TEXT NOT NULL DEFAULT '',
                step_count INTEGER NOT NULL DEFAULT 0,
                last_modified_time DATETIME NOT NULL,
                workspace_uris TEXT NOT NULL,
                project_id TEXT NOT NULL DEFAULT '',
                parent_conversation_id TEXT NOT NULL DEFAULT '',
                nesting_depth INTEGER NOT NULL DEFAULT 0,
                killed NUMERIC NOT NULL DEFAULT false,
                app_data_dir TEXT NOT NULL DEFAULT ''
            );
            INSERT INTO conversation_summaries VALUES
            ('\(cOldPin)', 'Old Pinned', 'Old', 2, '\(old30dStr)', '["file://\(wsA)"]', 'p', '', 0, 0, 'antigravity-cli'),
            ('\(cOtherWs)', 'Other WS', 'Other', 2, '\(old1dStr)', '["file://\(wsB)"]', 'p', '', 0, 0, 'antigravity-cli');
            """
            if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
                sqlite3_close(db)
                fputs("FAIL: 12 setup create table failed\n", stderr)
                return 1
            }

            // 12a. Double pending session in same workspace: adopting P1->C1 must prevent P2 from hijacking C1
            let store = SessionStore(dataDirectoryOverride: m1DataDir.path, agyDirectoryOverride: m1AgyDir.path)
            store.load()
            let p1 = store.createNewAgySession(workspacePath: wsA, title: "Pending 1")
            let p2 = store.createNewAgySession(workspacePath: wsA, title: "Pending 2")
            store.togglePin(id: p2.id)

            // Pending session move to default workspace & back
            store.toggleMoveToDefaultWorkspace(id: p1.id)
            guard store.defaultWorkspaceSessions.contains(where: { $0.id == p1.id }) else {
                sqlite3_close(db)
                fputs("FAIL: 12a pending session toggleMoveToDefaultWorkspace failed\n", stderr)
                return 1
            }
            store.toggleMoveToDefaultWorkspace(id: p1.id)
            guard !store.defaultWorkspaceSessions.contains(where: { $0.id == p1.id }) else {
                sqlite3_close(db)
                fputs("FAIL: 12a pending session restore from default failed\n", stderr)
                return 1
            }

            // Simulate C1 appearing in SQLite
            let insertC1 = "INSERT INTO conversation_summaries VALUES ('\(c1)', 'M1 新会话', 'M1', 1, '\(nowStr)', '[\"file://\(wsA)\"]', 'p', '', 0, 0, 'antigravity-cli');"
            _ = sqlite3_exec(db, insertC1, nil, nil, nil)
            sqlite3_close(db)

            _ = store.reloadFromCLI(force: true)
            guard store.adoptPendingSession(pendingId: p1.id, conversationId: c1),
                  store.heuristicConversationId(forPending: p2.id, excluding: []) == nil else {
                fputs("FAIL: 12a sibling pending session hijacked already-adopted conversation\n", stderr)
                return 1
            }

            // removePendingSession must clean pinnedIds
            store.removePendingSession(id: p2.id)
            guard !store.allSessions.contains(where: { $0.id == p2.id }) else {
                fputs("FAIL: 12a removePendingSession did not remove p2\n", stderr)
                return 1
            }

            // Verify TerminalSessionManager.rekeySession refuses to overwrite a live .running target
            let rekeyMgr = TerminalSessionManager()
            defer { rekeyMgr.terminateAll() }
            let s1 = SessionItem(id: "rekey-src", agyConversationId: nil, title: "S1", workspacePath: nil, originalWorkspacePath: nil, isWorkspaceOverridden: false, isPinned: false, stepCount: 0, lastModifiedAt: Date(), relativeTimeText: "刚刚")
            let s2 = SessionItem(id: "rekey-dst", agyConversationId: nil, title: "S2", workspacePath: nil, originalWorkspacePath: nil, isWorkspaceOverridden: false, isPinned: false, stepCount: 0, lastModifiedAt: Date(), relativeTimeText: "刚刚")
            _ = rekeyMgr.startOrGetTerminal(for: s1)
            _ = rekeyMgr.startOrGetTerminal(for: s2)
            guard rekeyMgr.rekeySession(from: "rekey-src", to: "rekey-dst") == false,
                  rekeyMgr.runtimeState(for: "rekey-src") == .running,
                  rekeyMgr.runtimeState(for: "rekey-dst") == .running else {
                fputs("FAIL: 12a rekeySession overwrote live running target\n", stderr)
                return 1
            }

            // 12b. Production async persistence mode: clearing custom title & restoring workspace must apply immediately in memory
            let asyncDir = baseTemp.appendingPathComponent("m1-async-data", isDirectory: true)
            let asyncStore = SessionStore(
                dataDirectoryOverride: asyncDir.path,
                agyDirectoryOverride: m1AgyDir.path,
                useAsyncPersistence: true
            )
            asyncStore.load()
            asyncStore.renameSession(id: c1, newTitle: "异步临时名")
            guard asyncStore.session(withId: c1)?.title == "异步临时名" else {
                fputs("FAIL: 12b async rename did not apply immediately\n", stderr)
                return 1
            }
            asyncStore.renameSession(id: c1, newTitle: "")
            guard asyncStore.session(withId: c1)?.title == "M1 新会话" else {
                fputs("FAIL: 12b async clear custom title reverted to stale shared override\n", stderr)
                return 1
            }
            asyncStore.toggleMoveToDefaultWorkspace(id: c1)
            guard asyncStore.defaultWorkspaceSessions.contains(where: { $0.id == c1 }) else {
                fputs("FAIL: 12b async move to default failed\n", stderr)
                return 1
            }
            asyncStore.toggleMoveToDefaultWorkspace(id: c1)
            guard !asyncStore.defaultWorkspaceSessions.contains(where: { $0.id == c1 }),
                  asyncStore.session(withId: c1)?.workspacePath == wsA else {
                fputs("FAIL: 12b async restore from default reverted to stale shared override\n", stderr)
                return 1
            }
            asyncStore.flushPendingWrites()
            let asyncReloaded = SessionStore(dataDirectoryOverride: asyncDir.path, agyDirectoryOverride: m1AgyDir.path)
            asyncReloaded.load()
            guard asyncReloaded.session(withId: c1)?.title == "M1 新会话",
                  asyncReloaded.session(withId: c1)?.workspacePath == wsA else {
                fputs("FAIL: 12b flushed async state mismatch after reload\n", stderr)
                return 1
            }

            // 12c. Privacy-preserving deletion rollback (both single session and workspace delete)
            let rbDir = baseTemp.appendingPathComponent("m1-rollback-data", isDirectory: true)
            let rbStore = SessionStore(dataDirectoryOverride: rbDir.path, agyDirectoryOverride: m1AgyDir.path)
            rbStore.load()
            rbStore.toggleSessionPrivacy(id: c1)
            rbStore.markDeleted(id: c1)
            guard !rbStore.isSessionExplicitlyPrivate(c1) else {
                fputs("FAIL: 12c markDeleted should clear active privacy flag while deleted\n", stderr)
                return 1
            }
            rbStore.unmarkDeleted(id: c1)
            guard rbStore.isSessionExplicitlyPrivate(c1),
                  let restoredC1 = rbStore.session(withId: c1),
                  rbStore.isSessionPrivate(restoredC1) else {
                fputs("FAIL: 12c unmarkDeleted failed to restore session privacy flag\n", stderr)
                return 1
            }
            // Workspace privacy rollback on workspace deletion failure
            rbStore.toggleSessionPrivacy(id: c1) // make explicit off, rely on workspace privacy
            rbStore.toggleWorkspacePrivacy(path: wsA)
            _ = rbStore.handleWorkspaceDeleted(path: wsA)
            guard !rbStore.isWorkspaceExplicitlyPrivate(wsA) else {
                fputs("FAIL: 12c handleWorkspaceDeleted should clear workspace privacy while deleted\n", stderr)
                return 1
            }
            rbStore.unmarkDeleted(ids: [c1])
            let searchAfterRollback = SidebarSessionQuery.filter(
                workspaceGroups: rbStore.workspaceGroups,
                defaultSessions: rbStore.defaultWorkspaceSessions,
                archiveFolders: rbStore.archiveFolderGroups,
                unfiledArchivedSessions: rbStore.unfiledArchivedSessions,
                filter: .all,
                searchQuery: "M1 新会话",
                privacyState: rbStore.privacyState,
                activityProvider: { _ in .hibernated }
            )
            guard rbStore.isWorkspaceExplicitlyPrivate(wsA),
                  searchAfterRollback.isEmpty else {
                fputs("FAIL: 12c workspace delete rollback leaked private workspace\n", stderr)
                return 1
            }
            rbStore.markDeleted(id: c1)
            rbStore.confirmDeleted(ids: [c1])
            rbStore.unmarkDeleted(ids: [c1])
            guard !rbStore.isSessionExplicitlyPrivate(c1) else {
                fputs("FAIL: 12c confirmDeleted did not clear rollback snapshot\n", stderr)
                return 1
            }

            // 12d. pbtxt octal/hex/boundary parser + corrupt preferences backup + pinned old session workspace sort
            let pbtxtSample = "subtitle:\"wrong\"\ntitle: \"\\344\\270\\255\\346\\226\\207\\n\\346\\265\\213\\350\\257\\225\""
            guard AgyDataService.parseProtobufTextTitle(pbtxtSample) == "中文\n测试",
                  AgyDataService.parseProtobufTextTitle("title:\"\\x41\\x42\"") == "AB" else {
                fputs("FAIL: 12d parseProtobufTextTitle octal/hex/boundary mismatch\n", stderr)
                return 1
            }

            let corruptDir = baseTemp.appendingPathComponent("m1-corrupt-data", isDirectory: true)
            try fm.createDirectory(at: corruptDir, withIntermediateDirectories: true)
            try "{not valid json".write(to: corruptDir.appendingPathComponent("preferences.json"), atomically: true, encoding: .utf8)
            let corruptStore = SessionStore(dataDirectoryOverride: corruptDir.path, agyDirectoryOverride: m1AgyDir.path)
            corruptStore.load()
            let corruptFiles = (try? fm.contentsOfDirectory(atPath: corruptDir.path)) ?? []
            guard corruptFiles.contains(where: { $0.hasPrefix("preferences.json.corrupt.") }) else {
                fputs("FAIL: 12d corrupt preferences.json was not backed up\n", stderr)
                return 1
            }

            // Pinning 30-day-old session in wsA must NOT demote wsA (which has fresh c1) behind wsB (1 day old)
            corruptStore.togglePin(id: cOldPin)
            guard corruptStore.workspaceGroups.first?.path == wsA else {
                fputs("FAIL: 12d pinned old session demoted active workspace group\n", stderr)
                return 1
            }
        } catch {
            fputs("FAIL: 12 unexpected error: \(error)\n", stderr)
            return 1
        }
        return 0
    }

    private final class TestSidebarDelegate: SidebarViewControllerDelegate {
        var selectedIds: [String] = []
        var committedCustomNames: [String] = []
        var cancelledCustomNameCount: Int = 0
        func sidebarDidSelectSession(_ id: String) { selectedIds.append(id) }
        func sidebarDidRequestNewSession(workspacePath: String?) {}
        func sidebarDidRequestAddWorkspace() {}
        func sidebarDidRequestRemoveWorkspace(_ path: String) {}
        func sidebarDidRequestRenameWorkspace(_ path: String) {}
        func sidebarDidRequestHibernateWorkspace(_ path: String) {}
        func sidebarDidRequestArchiveWorkspace(_ path: String) {}
        func sidebarDidRequestDeleteWorkspace(_ path: String) {}
        func sidebarDidRequestOpenWorkspaceInFinder(_ path: String) {}
        func sidebarDidRequestRenameSession(_ id: String) {}
        func sidebarDidRequestTogglePin(_ id: String) {}
        func sidebarDidRequestToggleWorkspacePin(_ path: String) {}
        func sidebarDidRequestHibernateSession(_ id: String) {}
        func sidebarDidRequestRestartSession(_ id: String) {}
        func sidebarDidRequestDeleteSession(_ id: String) {}
        func sidebarDidRequestArchiveSession(_ id: String, folderId: String?) {}
        func sidebarDidRequestUnarchiveSession(_ id: String) {}
        func sidebarDidRequestCreateArchiveFolder(assigningSessionId: String?) {}
        func sidebarDidRequestUnarchiveFolder(_ folderId: String) {}
        func sidebarDidRequestRenameArchiveFolder(_ folderId: String) {}
        func sidebarDidRequestDeleteArchiveFolder(_ folderId: String) {}
        func sidebarDidChangeCollapsedWorkspaces(_ paths: Set<String>) {}
        func sidebarDidChangeCollapsedArchiveFolders(_ folderIds: Set<String>) {}
        func sidebarDidChangePinnedCardCollapsed(_ collapsed: Bool) {}
        func sidebarDidChangeArchiveCardCollapsed(_ collapsed: Bool) {}
        func sidebarDidRequestToggleInspector(_ tab: RightInspectorTab) {}
        func sidebarDidRequestOpenSettings() {}
        func sidebarDidRequestRefreshSessions() {}
        func sidebarDidToggleGlobalPrivacy() {}
        func sidebarDidCommitCustomDisplayName(_ rawName: String) { committedCustomNames.append(rawName) }
        func sidebarDidCancelEditingDisplayName() { cancelledCustomNameCount += 1 }
        func sidebarDidToggleWorkspacePrivacy(_ path: String) {}
        func sidebarDidToggleArchiveFolderPrivacy(_ folderId: String) {}
        func sidebarDidToggleSessionPrivacy(_ id: String) {}
        func sidebarDidDismissSearch() {}
        func sidebarDidRequestNewCloudSession(projectName: String?, newProject: Bool) {}
        func sidebarDidRequestOpenCloudAgentView() {}
        func sidebarDidRequestAddCloudProject() {}
        func sidebarDidRequestRenameCloudProject(_ projectName: String) {}
        func sidebarDidRequestRemoveCloudProject(_ projectKey: String) {}
        func sidebarDidRequestHibernateCloudProject(_ projectKey: String) {}
        func sidebarDidToggleCloudProjectPrivacy(_ projectKey: String) {}
        func sidebarDidRequestCopyCloudConversationId(_ sessionId: String) {}
        func sidebarDidRequestBindCloudConversationId(_ sessionId: String) {}
        func sidebarDidRequestRemoveCloudSession(_ sessionId: String) {}
        func sidebarDidChangeCollapsedCloudProjects(_ keys: Set<String>) {}
        func sidebarDidChangeCloudCardCollapsed(_ collapsed: Bool) {}
    }

    private static func runModule2SidebarSelfTests() -> Int32 {
        let sidebar = SidebarViewController()
        let mockDelegate = TestSidebarDelegate()
        sidebar.delegate = mockDelegate

        // Must not crash when restoreExpansionState is called before viewDidLoad()
        sidebar.restoreExpansionState(
            collapsedWorkspaces: [],
            collapsedArchiveFolders: [],
            archiveCardCollapsed: false
        )

        let rootView = sidebar.view
        rootView.frame = NSRect(x: 0, y: 0, width: 270, height: 700)
        rootView.layoutSubtreeIfNeeded()

        guard sidebar.framedCardCountForTesting == 5 else {
            fputs("FAIL: sidebar must have 5 framed cards (actions/pinned/cloud/workspaces/archive), got \(sidebar.framedCardCountForTesting)\n", stderr)
            return 1
        }

        let now = Date()
        let ws1 = "/tmp/sb-ws-1"
        let ws2 = "/tmp/sb-ws-2"
        let s1 = SessionItem(id: "sb-1", agyConversationId: "sb-1", title: "Alpha 一号", workspacePath: ws1, originalWorkspacePath: ws1, isWorkspaceOverridden: false, isPinned: false, stepCount: 1, lastModifiedAt: now, relativeTimeText: "刚刚")
        let s2 = SessionItem(id: "sb-2", agyConversationId: "sb-2", title: "Beta 二号", workspacePath: ws2, originalWorkspacePath: ws2, isWorkspaceOverridden: false, isPinned: false, stepCount: 1, lastModifiedAt: now.addingTimeInterval(-60), relativeTimeText: "1分钟前")
        let sDef = SessionItem(id: "sb-def", agyConversationId: "sb-def", title: "初始默认标题", workspacePath: nil, originalWorkspacePath: nil, isWorkspaceOverridden: false, isPinned: false, stepCount: 1, lastModifiedAt: now, relativeTimeText: "刚刚")
        let sArc = SessionItem(id: "sb-arc", agyConversationId: "sb-arc", title: "归档项", workspacePath: nil, originalWorkspacePath: nil, isWorkspaceOverridden: false, isPinned: false, stepCount: 1, lastModifiedAt: now, relativeTimeText: "刚刚", isArchived: true)
        var folder = ArchiveFolder(id: "sb-folder-1", name: "初始归档夹", createdAt: 1)

        let groups = [
            WorkspaceGroup(path: ws1, name: "sb-ws-1", displayPath: ws1, sessions: [s1]),
            WorkspaceGroup(path: ws2, name: "sb-ws-2", displayPath: ws2, sessions: [s2]),
        ]
        sidebar.reloadSessions(
            workspaceGroups: groups,
            defaultSessions: [sDef],
            archiveFolders: [ArchiveFolderGroup(folder: folder, sessions: [sArc])],
            unfiledArchivedSessions: [],
            selectedSessionId: "sb-1",
            privacyState: PrivacyState(),
            activityProvider: { _ in .ready }
        )
        rootView.layoutSubtreeIfNeeded()

        // 13a. shouldSelectItem must be side-effect-free on group headers and archive folders
        let wsOutline = sidebar.workspaceOutlineViewForTesting
        let arcOutline = sidebar.archiveOutlineViewForTesting
        guard let wsHeaderItem = wsOutline.item(atRow: 0),
              let arcHeaderItem = arcOutline.item(atRow: 0),
              wsOutline.delegate?.outlineView?(wsOutline, shouldSelectItem: wsHeaderItem) == false,
              arcOutline.delegate?.outlineView?(arcOutline, shouldSelectItem: arcHeaderItem) == false,
              sidebar.collapsedWorkspacePathsForTesting.isEmpty,
              sidebar.collapsedArchiveFolderIdsForTesting.isEmpty else {
            fputs("FAIL: 13a shouldSelectItem had side effects or allowed selecting header\n", stderr)
            return 1
        }

        // 13b. User row selection & Search-Enter must keep selectedSessionId in sync
        var s2Row = -1
        for r in 0..<wsOutline.numberOfRows {
            if let item = wsOutline.item(atRow: r) as? SessionOutlineItem, item.session.id == "sb-2" {
                s2Row = r
                break
            }
        }
        guard s2Row >= 0 else {
            fputs("FAIL: 13b could not locate sb-2 row in workspace outline\n", stderr)
            return 1
        }
        wsOutline.selectRowIndexes(IndexSet(integer: s2Row), byExtendingSelection: false)
        guard sidebar.selectedSessionIdForTesting == "sb-2",
              mockDelegate.selectedIds.last == "sb-2" else {
            fputs("FAIL: 13b user click did not update sidebar selectedSessionId\n", stderr)
            return 1
        }
        sidebar.selectSessionIfNeeded("sb-1")
        guard sidebar.selectedSessionIdForTesting == "sb-1" else {
            fputs("FAIL: 13b selectSessionIfNeeded failed after user click\n", stderr)
            return 1
        }

        sidebar.applySearchQueryForTesting("Beta", flushImmediately: true)
        guard sidebar.submitSearchEnterForTesting(),
              sidebar.selectedSessionIdForTesting == "sb-2",
              wsOutline.selectedRow == 0 else {
            fputs("FAIL: 13b Search-Enter did not update selectedSessionId and highlight row\n", stderr)
            return 1
        }
        sidebar.applySearchQueryForTesting("", flushImmediately: true)

        // 13c. Collapsed Default & Archive cards must refresh stale titles & folder names on expand (and handle empty->non-empty safely)
        sidebar.setArchiveCollapsedForTesting(true)

        // Update archive folder name while collapsed, then expand and verify refresh
        sidebar.reloadSessions(
            workspaceGroups: groups,
            defaultSessions: [],
            archiveFolders: [ArchiveFolderGroup(folder: folder, sessions: [sArc])],
            unfiledArchivedSessions: [],
            selectedSessionId: "sb-1",
            privacyState: PrivacyState(),
            activityProvider: { _ in .ready }
        )
        folder.name = "重命名后文件夹"
        sidebar.reloadSessions(
            workspaceGroups: groups,
            defaultSessions: [sDef],
            archiveFolders: [ArchiveFolderGroup(folder: folder, sessions: [sArc])],
            unfiledArchivedSessions: [],
            selectedSessionId: "sb-1",
            privacyState: PrivacyState(),
            activityProvider: { _ in .ready }
        )

        sidebar.setArchiveCollapsedForTesting(false)
        rootView.layoutSubtreeIfNeeded()

        let arcCell = arcOutline.view(atColumn: 0, row: 0, makeIfNecessary: true) as? ArchiveFolderCellView
        guard arcCell?.displayedTitleForTesting == "🗂 重命名后文件夹" else {
            fputs("FAIL: 13c expanded collapsed archive card did not display updated content: arc=\(String(describing: arcCell?.displayedTitleForTesting))\n", stderr)
            return 1
        }
        return 0
    }

    private static func runModule3TokenMetricsSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default

        // 14a. Top-level JSON string scanner resists nested objects, arrays, and escaped strings
        let srcKey = Array("source".utf8)
        let createdKey = Array("created_at".utf8)
        let nestedLine = Data("{\"nested\":{\"source\":\"MODEL\"},\"source\":\"USER_EXPLICIT\"}".utf8)
        let escapedLine = Data("{\"payload\":\"fake } { \\\"source\\\":\\\"MODEL\\\"\",\"source\":\"USER\"}".utf8)
        let sameValLine = Data("{\"other\":\"source\",\"source\":\"MODEL\"}".utf8)
        let arrayLine = Data("{\"arr\":[{\"created_at\":\"1999-01-01T00:00:00Z\"}],\"created_at\":\"2026-04-12T10:00:00Z\"}".utf8)

        guard extractTopLevelJSONString(from: nestedLine[...], keyBytes: srcKey) == "USER_EXPLICIT",
              extractTopLevelJSONString(from: escapedLine[...], keyBytes: srcKey) == "USER",
              extractTopLevelJSONString(from: sameValLine[...], keyBytes: srcKey) == "MODEL",
              extractTopLevelJSONString(from: arrayLine[...], keyBytes: createdKey) == "2026-04-12T10:00:00Z" else {
            fputs("FAIL: 14a extractTopLevelJSONString did not isolate top-level keys accurately\n", stderr)
            return 1
        }

        // 14b. formatCommaNumber handles Int.min without overflow
        guard formatCommaNumber(Int.min) == "-9,223,372,036,854,775,808",
              formatCommaNumber(1_234_567) == "1,234,567",
              formatCommaNumber(-42) == "-42" else {
            fputs("FAIL: 14b formatCommaNumber Int.min or formatting mismatch\n", stderr)
            return 1
        }

        // 14c. Historical transcript raw steps eviction + today transcript retention
        let m3Dir = baseTemp.appendingPathComponent("m3-agy", isDirectory: true)
        let histLogDir = m3Dir.appendingPathComponent("brain/hist-conv-01/.system_generated/logs", isDirectory: true)
        let todayLogDir = m3Dir.appendingPathComponent("brain/today-conv-02/.system_generated/logs", isDirectory: true)
        do {
            try fm.createDirectory(at: histLogDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: todayLogDir, withIntermediateDirectories: true)

            let histFile = histLogDir.appendingPathComponent("transcript.jsonl")
            let histLine = "{\"step_index\":0,\"source\":\"MODEL\",\"model\":\"gemini-4-carbon-high\",\"status\":\"DONE\",\"created_at\":\"2025-01-01T00:00:00Z\",\"input_tokens\":500,\"cache_read_tokens\":0,\"output_tokens\":80}\n"
            try histLine.write(to: histFile, atomically: true, encoding: .utf8)
            let oldDate = Date().addingTimeInterval(-86400.0 * 3.0)
            try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: histFile.path)

            let isoNow = midnightSafeTodayISO8601()
            let todayFile = todayLogDir.appendingPathComponent("transcript.jsonl")
            let todayLine = "{\"step_index\":0,\"source\":\"MODEL\",\"model\":\"gemini-4-carbon-high\",\"status\":\"DONE\",\"created_at\":\"\(isoNow)\",\"input_tokens\":900,\"cache_read_tokens\":100,\"output_tokens\":120}\n"
            try todayLine.write(to: todayFile, atomically: true, encoding: .utf8)
        } catch {
            fputs("FAIL: 14c setup failed: \(error)\n", stderr)
            return 1
        }

        let metrics = TokenMetricsStore(agyDirectoryOverride: m3Dir.path)
        let allSnap = metrics.computeSnapshotSync(scope: .allTime)
        guard allSnap.inputTokens == 1400,
              allSnap.outputTokens == 200,
              metrics.cachedStepCountForTesting(convId: "hist-conv-01") == 0,
              metrics.cachedStepCountForTesting(convId: "today-conv-02") == 1 else {
            fputs("FAIL: 14c historical eviction or today retention failed: input=\(allSnap.inputTokens) histSteps=\(String(describing: metrics.cachedStepCountForTesting(convId: "hist-conv-01"))) todaySteps=\(String(describing: metrics.cachedStepCountForTesting(convId: "today-conv-02")))\n", stderr)
            return 1
        }

        // 14d. Async refresh epoch protection prevents stale session snapshot overwrite on fast switch
        metrics.scope = .currentSession
        metrics.selectedSessionId = "hist-conv-01"
        metrics.selectedSessionTitle = "Hist Session"
        metrics.refresh(force: true)

        // Immediately switch to today-conv-02 before flight #1 completes on main
        metrics.selectedSessionId = "today-conv-02"
        metrics.selectedSessionTitle = "Today Session"
        var secondCompleted = false
        metrics.refresh(force: true) {
            secondCompleted = true
        }

        let deadline = Date().addingTimeInterval(3.0)
        while !secondCompleted && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        guard secondCompleted,
              metrics.snapshot.sessionTitle == "Today Session",
              metrics.snapshot.inputTokens == 900 else {
            fputs("FAIL: 14d session-switch epoch protection failed: done=\(secondCompleted) title=\(metrics.snapshot.sessionTitle) input=\(metrics.snapshot.inputTokens)\n", stderr)
            return 1
        }

        // 14e. RightInspectorViewController lazy NSHostingView mount/teardown + inactive token cache eviction
        let inspectorState = RightInspectorState()
        let inspectorVC = RightInspectorViewController(state: inspectorState, metricsStore: metrics)
        _ = inspectorVC.view
        guard !inspectorVC.hasMountedHostingViewForTesting else {
            fputs("FAIL: 14e inspector hosting view must not mount eagerly on viewDidLoad\n", stderr)
            return 1
        }
        inspectorVC.setDrawerVisible(true)
        guard inspectorVC.hasMountedHostingViewForTesting, inspectorState.isVisible else {
            fputs("FAIL: 14e inspector hosting view failed to mount on open\n", stderr)
            return 1
        }
        inspectorVC.setDrawerVisible(false)
        guard !inspectorVC.hasMountedHostingViewForTesting, !inspectorState.isVisible else {
            fputs("FAIL: 14e inspector hosting view failed to teardown on collapse\n", stderr)
            return 1
        }

        metrics.evictInactiveCaches()
        guard metrics.cachedStepCountForTesting(convId: "hist-conv-01") == nil,
              metrics.cachedStepCountForTesting(convId: "today-conv-02") == 1 else {
            fputs("FAIL: 14e evictInactiveCaches should drop historical entry and retain today entry\n", stderr)
            return 1
        }
        return 0
    }

    private static func runModule4WorkspaceSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default

        // 15a & 15b. Real PTY exit 7 -> .exited(7) -> restartSession -> .running + PID file isolation across fast hibernate/re-wake
        let prevTestCmd = ProcessInfo.processInfo.environment["MYAGY_TEST_CMD"]
        defer {
            if let prevTestCmd {
                setenv("MYAGY_TEST_CMD", prevTestCmd, 1)
            } else {
                unsetenv("MYAGY_TEST_CMD")
            }
        }

        setenv("MYAGY_TEST_CMD", "exit 7", 1)
        let manager = TerminalSessionManager()
        let testSession = SessionItem(
            id: "m4-exit-test",
            agyConversationId: nil,
            title: "M4 Exit Test",
            workspacePath: "/tmp",
            originalWorkspacePath: "/tmp",
            isWorkspaceOverridden: false,
            isPinned: false,
            stepCount: 0,
            lastModifiedAt: Date(),
            relativeTimeText: "刚刚",
            isArchived: false
        )
        _ = manager.startOrGetTerminal(for: testSession)
        let exitDeadline = Date().addingTimeInterval(3.0)
        while manager.runtimeState(for: testSession.id) != .exited(7) && Date() < exitDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        let actualExitState = manager.runtimeState(for: testSession.id)
        guard actualExitState == .exited(7) else {
            manager.terminateAll()
            fputs("FAIL: 15a PTY exit 7 did not transition to .exited(7), got \(actualExitState)\n", stderr)
            return 1
        }

        setenv("MYAGY_TEST_CMD", "sleep 30", 1)
        _ = manager.restartSession(session: testSession)
        let pidFile1 = manager.pidFilePath(for: testSession.id)
        let pid1Deadline = Date().addingTimeInterval(3.0)
        while !fm.fileExists(atPath: pidFile1) && Date() < pid1Deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        guard manager.runtimeState(for: testSession.id) == .running,
              fm.fileExists(atPath: pidFile1) else {
            manager.terminateAll()
            fputs("FAIL: 15a restartSession did not return to .running with PID file\n", stderr)
            return 1
        }

        // Fast hibernate + immediate re-wake must use a fresh token-scoped PID file that survives old async reap
        manager.hibernateSession(id: testSession.id)
        _ = manager.startOrGetTerminal(for: testSession)
        let pidFile2 = manager.pidFilePath(for: testSession.id)
        let pid2Deadline = Date().addingTimeInterval(3.0)
        while !fm.fileExists(atPath: pidFile2) && Date() < pid2Deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        // Wait past the old async reaper's 150ms+50ms cleanup window
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        guard pidFile1 != pidFile2,
              fm.fileExists(atPath: pidFile2),
              !fm.fileExists(atPath: pidFile1) else {
            manager.terminateAll()
            fputs("FAIL: 15b PID file isolation failed: pidFile1=\(pidFile1) exists1=\(fm.fileExists(atPath: pidFile1)) pidFile2=\(pidFile2) exists2=\(fm.fileExists(atPath: pidFile2))\n", stderr)
            return 1
        }
        manager.terminateAll()

        // 15c. SessionStore.resolveLatestSessionId tracks pending -> adopted conversation ID
        let m4AgyDir = baseTemp.appendingPathComponent("m4-agy", isDirectory: true)
        let m4DataDir = baseTemp.appendingPathComponent("m4-data", isDirectory: true)
        do {
            try setupFixtures(agyDir: m4AgyDir)
            try fm.createDirectory(at: m4DataDir, withIntermediateDirectories: true)
        } catch {
            fputs("FAIL: 15c setup failed: \(error)\n", stderr)
            return 1
        }
        let store = SessionStore(
            dataDirectoryOverride: m4DataDir.path,
            agyDirectoryOverride: m4AgyDir.path,
            useAsyncPersistence: false
        )
        store.reloadFromCLI(force: true)
        let pending = store.createNewAgySession(workspacePath: "/tmp/proj-alpha")
        guard store.adoptPendingSession(pendingId: pending.id, conversationId: "11111111-1111-1111-1111-111111111111"),
              store.resolveLatestSessionId(pending.id) == "11111111-1111-1111-1111-111111111111",
              store.resolveLatestSessionId("unmapped-id") == "unmapped-id" else {
            fputs("FAIL: 15c resolveLatestSessionId failed\n", stderr)
            return 1
        }

        // 15d. Off-screen WorkspaceTodoFloatingCardView layout & BottomStatusBarView Pomodoro spacing constraints
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        let card = WorkspaceTodoFloatingCardView(frame: .zero)
        card.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: host.topAnchor, constant: 10),
            card.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -10),
        ])
        let sampleTodos = (1...6).map { idx in
            TodoItem(title: "待办事项 #\(idx) 较长文本测试防裁切", workspacePath: "/tmp/proj-alpha")
        }
        card.render(items: sampleTodos, theme: ThemeID.claudeCode.theme)
        host.layoutSubtreeIfNeeded()
        let widths = card.arrangedRowWidthsForTesting
        guard !card.hasAmbiguousLayout,
              widths.count == 6,
              widths.allSatisfy({ abs($0 - 204.0) < 0.5 }) else {
            fputs("FAIL: 15d WorkspaceTodoFloatingCardView layout check failed: ambiguous=\(card.hasAmbiguousLayout) widths=\(widths)\n", stderr)
            return 1
        }

        let bar = BottomStatusBarView(frame: NSRect(x: 0, y: 0, width: 800, height: 24))
        guard !bar.isPomodoroSpacingActiveForTesting else {
            fputs("FAIL: 15d BottomStatusBarView pomodoro spacing should start inactive\n", stderr)
            return 1
        }
        let activePom = PomodoroStatusSnapshot(runState: .running, phase: .focus, remainingSeconds: 1200, completedFocusRounds: 0)
        bar.updatePomodoro(snapshot: activePom, suppressedByPanel: false)
        guard bar.isPomodoroSpacingActiveForTesting else {
            fputs("FAIL: 15d BottomStatusBarView pomodoro spacing should activate when capsule shown\n", stderr)
            return 1
        }
        bar.updatePomodoro(snapshot: activePom, suppressedByPanel: true)
        guard !bar.isPomodoroSpacingActiveForTesting else {
            fputs("FAIL: 15d BottomStatusBarView pomodoro spacing should deactivate when capsule suppressed\n", stderr)
            return 1
        }
        return 0
    }

    private static func runModule5ToolboxSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default

        // 16a. TodoStore corrupt backup, monotonic writeGeneration flush safety, and Default Workspace clearCompleted
        let corruptDir = baseTemp.appendingPathComponent("m5-todo-corrupt", isDirectory: true)
        do {
            try fm.createDirectory(at: corruptDir, withIntermediateDirectories: true)
            try "{not valid json".write(to: corruptDir.appendingPathComponent("todos.json"), atomically: true, encoding: .utf8)
        } catch {
            fputs("FAIL: 16a corrupt fixture write failed: \(error)\n", stderr)
            return 1
        }
        let corruptStore = TodoStore(storageDirectoryURL: corruptDir)
        corruptStore.ensureLoaded()
        let corruptEntries = (try? fm.contentsOfDirectory(atPath: corruptDir.path)) ?? []
        guard corruptStore.items.isEmpty,
              corruptEntries.contains(where: { $0.hasPrefix("todos.json.corrupt.") }) else {
            fputs("FAIL: 16a corrupt todos.json backup missing: entries=\(corruptEntries)\n", stderr)
            return 1
        }

        let todoDir = baseTemp.appendingPathComponent("m5-todo-gen", isDirectory: true)
        let todoStore = TodoStore(storageDirectoryURL: todoDir)
        let t1 = todoStore.add(title: "第一条待办", workspacePath: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let t2 = todoStore.add(title: "第二条待办", workspacePath: nil)
        todoStore.flushPendingWrites()

        let reloadedTodo = TodoStore(storageDirectoryURL: todoDir)
        reloadedTodo.ensureLoaded()
        guard let t1, let t2,
              reloadedTodo.items.count == 2,
              reloadedTodo.items.contains(where: { $0.id == t1.id }),
              reloadedTodo.items.contains(where: { $0.id == t2.id }) else {
            fputs("FAIL: 16a monotonic writeGeneration flush lost items: count=\(reloadedTodo.items.count)\n", stderr)
            return 1
        }

        todoStore.toggleComplete(id: t1.id)
        todoStore.activeFilter = .currentWorkspace
        todoStore.clearCompleted(currentWorkspacePath: nil)
        guard todoStore.items.count == 1,
              todoStore.items[0].id == t2.id else {
            fputs("FAIL: 16a clearCompleted in Default Workspace (.currentWorkspace + nil) did not clear completed global item\n", stderr)
            return 1
        }

        // 16b. PomodoroStore occluded early reconcile re-arms completion timer + mid-session config shorten keeps progress smooth
        let pom = PomodoroStore(
            config: PomodoroConfig(focusMinutes: 25, shortBreakMinutes: 5, longBreakMinutes: 15, soundEnabled: false),
            suppressSystemAlerts: true
        )
        let t0 = Date()
        pom.start(now: t0)
        pom.setWindowVisible(false, now: t0)
        pom.reconcile(now: t0.addingTimeInterval(15))
        guard pom.runState == .running,
              pom.hasArmedCompletionTimerForTesting else {
            pom.stopAllTimers()
            fputs("FAIL: 16b occluded early reconcile did not keep completion timer armed\n", stderr)
            return 1
        }
        pom.updateConfig(PomodoroConfig(focusMinutes: 5, shortBreakMinutes: 5, longBreakMinutes: 15, soundEnabled: false))
        guard pom.totalPhaseSeconds >= 1500,
              pom.progress >= 0.0 && pom.progress < 0.5 else {
            pom.stopAllTimers()
            fputs("FAIL: 16b mid-session config edit broke progress baseline: total=\(pom.totalPhaseSeconds) progress=\(pom.progress)\n", stderr)
            return 1
        }
        pom.stopAllTimers()

        // 16c. ExchangeRateStore cancelInFlight ignores late failure callback + lone "." clears opposite amount
        let fxDir = baseTemp.appendingPathComponent("m5-fx", isDirectory: true)
        var capturedCompletion: ((Result<ExchangeRateCache, Error>) -> Void)? = nil
        let fx = ExchangeRateStore(storageDirectoryURL: fxDir) { completion in
            capturedCompletion = completion
        }
        let seedCache = ExchangeRateCache(
            base: "CNY",
            rates: [
                "CNY": 1.0,
                "USD": 0.14,
                "JPY": 21.0,
                "AUD": 0.21,
                "EUR": 0.13,
                "HKD": 1.09,
                "TRY": 4.8,
                "ARS": 140.0,
            ],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            providerName: "SelfTest"
        )
        do {
            try fx.saveCacheSyncForTesting(seedCache)
        } catch {
            fputs("FAIL: 16c saveCacheSyncForTesting failed: \(error)\n", stderr)
            return 1
        }
        fx.ensureCacheLoaded()
        fx.refreshRates()
        guard fx.isLoading, capturedCompletion != nil else {
            fputs("FAIL: 16c refreshRates did not start loading\n", stderr)
            return 1
        }
        fx.cancelInFlight()
        capturedCompletion?(.failure(NSError(domain: "SelfTestFX", code: -999, userInfo: [NSLocalizedDescriptionKey: "late failure"])))
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        guard !fx.isLoading,
              fx.errorMessage == nil,
              fx.cache == seedCache else {
            fputs("FAIL: 16c cancelInFlight did not ignore late callback: loading=\(fx.isLoading) err=\(String(describing: fx.errorMessage))\n", stderr)
            return 1
        }

        fx.updateSourceAmount("100")
        let nonEmptyTarget = !fx.targetAmountText.isEmpty
        fx.updateSourceAmount(".")
        let clearedTarget = fx.targetAmountText.isEmpty
        fx.updateTargetAmount("50")
        let nonEmptySource = !fx.sourceAmountText.isEmpty
        fx.updateTargetAmount(".")
        let clearedSource = fx.sourceAmountText.isEmpty
        guard nonEmptyTarget && clearedTarget && nonEmptySource && clearedSource else {
            fputs("FAIL: 16c lone dot did not clear opposite amount field\n", stderr)
            return 1
        }
        return 0
    }

    private static func runModule6And7TerminalAndStatuslineSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default

        // 17a. MyAgyTerminalView control-byte sanitization & DEC 2026 16ms hard-cap flush
        let sanitized = MyAgyTerminalView.shellEscapedPath("/tmp/evil\u{1B}[31m\u{07}file\0 name.txt")
        guard sanitized == "/tmp/evil\\[31mfile\\ name.txt",
              !sanitized.contains("\u{1B}"),
              !sanitized.contains("\u{07}"),
              !sanitized.contains("\0") else {
            fputs("FAIL: 17a shellEscapedPath failed to sanitize control bytes: '\(sanitized)'\n", stderr)
            return 1
        }

        let term = MyAgyTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let openChunk = Array("\u{1B}[?2026hhello".utf8)
        term.dataReceived(slice: openChunk[...])
        guard term.pendingByteCountForTesting == openChunk.count else {
            term.prepareForTermination()
            fputs("FAIL: 17a initial unclosed DEC 2026 chunk was not buffered\n", stderr)
            return 1
        }
        let trickle = Array("x".utf8)
        for _ in 0..<5 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.006))
            term.dataReceived(slice: trickle[...])
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        let firstLine = term.terminal.getLine(row: 0)?.translateToString(trimRight: true) ?? ""
        term.prepareForTermination()
        guard firstLine.contains("hello") else {
            fputs("FAIL: 17a unclosed DEC 2026 trickle prevented 16ms hard-cap flush: line0='\(firstLine)'\n", stderr)
            return 1
        }

        // 17b. bin/agy-statusline RFC3339Nano, single-pass step count, multi-tab speed_cache, MYAGY_DATA_DIR fallback
        if let statuslineScript = locateStatuslineScript() {
            let m7AgyDir = baseTemp.appendingPathComponent("m7-agy", isDirectory: true)
            let m7CacheDir = baseTemp.appendingPathComponent("m7-cache", isDirectory: true)
            let m7DataOnlyDir = baseTemp.appendingPathComponent("m7-data-only", isDirectory: true)
            let nanoLogDir = m7AgyDir.appendingPathComponent("brain/m7-nano-conv/.system_generated/logs", isDirectory: true)
            let otherLogDir = m7AgyDir.appendingPathComponent("brain/m7-other-conv/.system_generated/logs", isDirectory: true)
            do {
                try fm.createDirectory(at: nanoLogDir, withIntermediateDirectories: true)
                try fm.createDirectory(at: otherLogDir, withIntermediateDirectories: true)
                try fm.createDirectory(at: m7CacheDir, withIntermediateDirectories: true)
                try fm.createDirectory(at: m7DataOnlyDir, withIntermediateDirectories: true)

                let nanoTranscript = """
                {"step_index":0,"source":"MODEL","model":"gemini-4-neon-high","status":"DONE","created_at":"2026-12-05T10:00:00.123456789Z","output_tokens":120}
                {"step_index":1,"source":"TOOL_RESULT","status":"DONE","created_at":"2026-12-05T10:00:02.987654321Z"}
                """ + "\n"
                try nanoTranscript.write(to: nanoLogDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

                let otherTranscript = """
                {"step_index":0,"source":"MODEL","model":"gemini-4-carbon-high","status":"DONE","created_at":"2026-12-05T10:05:00.5Z","output_tokens":80}
                {"step_index":1,"source":"TOOL_RESULT","status":"DONE","created_at":"2026-12-05T10:05:02.5+0000"}
                """ + "\n"
                try otherTranscript.write(to: otherLogDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
            } catch {
                fputs("FAIL: 17b fixture setup failed: \(error)\n", stderr)
                return 1
            }

            let nanoPayload = """
            {
              "agent_state": "working",
              "conversation_id": "m7-nano-conv",
              "model": { "id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon", "effort": "high" },
              "context_window": { "used_percentage": 22.5, "context_window_size": 200000 },
              "quota": {
                "gemini_5h": { "remaining_fraction": 0.75, "reset_time": "2099-12-05T15:24:51.123456789Z" },
                "gemini_weekly": { "remaining_fraction": 0.90, "reset_time": "2099-12-12T15:24:51.5+0800" }
              },
              "terminal_width": 160
            }
            """
            guard let nanoOut = runStatuslineScript(
                scriptPath: statuslineScript,
                jsonInput: nanoPayload,
                embedded: true,
                cacheDir: m7CacheDir.path,
                agyDir: m7AgyDir.path,
                extraEnv: ["MYAGY_SESSION_ID": "pending-m7-test"]
            ) else {
                fputs("FAIL: 17b statusline execution failed on RFC3339Nano payload\n", stderr)
                return 1
            }
            let nanoPlain = stripANSI(nanoOut)
            let liveURL = m7CacheDir.appendingPathComponent("live_state.json")
            let convURL = m7CacheDir.appendingPathComponent("conv_state/m7-nano-conv.json")
            let pendingURL = m7CacheDir.appendingPathComponent("pending_map/pending-m7-test.json")
            guard !nanoPlain.contains("步"),
                  !nanoPlain.contains("5h:"),
                  nanoPlain.contains("5h 75.0%"),
                  nanoPlain.contains("tok/s"),
                  let liveData = try? Data(contentsOf: liveURL),
                  let liveObj = try? JSONSerialization.jsonObject(with: liveData) as? [String: Any],
                  (liveObj["tok_s"] as? NSNumber) != nil,
                  fm.fileExists(atPath: convURL.path),
                  fm.fileExists(atPath: pendingURL.path) else {
                fputs("FAIL: 17b RFC3339Nano or IPC write / no-step-count check failed: out='\(nanoPlain)'\n", stderr)
                return 1
            }

            let otherPayload = """
            {
              "agent_state": "idle",
              "conversation_id": "m7-other-conv",
              "model": { "id": "gemini-4-carbon-high", "display_name": "Gemini 4 Carbon" },
              "context_window": { "used_percentage": 10.0, "context_window_size": 200000 },
              "terminal_width": 160
            }
            """
            guard runStatuslineScript(
                scriptPath: statuslineScript,
                jsonInput: otherPayload,
                embedded: true,
                cacheDir: m7CacheDir.path,
                agyDir: m7AgyDir.path
            ) != nil else {
                fputs("FAIL: 17b second tab statusline run failed\n", stderr)
                return 1
            }
            let speedCacheURL = m7CacheDir.appendingPathComponent("speed_cache.json")
            guard let scData = try? Data(contentsOf: speedCacheURL),
                  let scObj = try? JSONSerialization.jsonObject(with: scData) as? [String: Any],
                  let convs = scObj["convs"] as? [String: Any],
                  convs["m7-nano-conv"] != nil,
                  convs["m7-other-conv"] != nil else {
                fputs("FAIL: 17b multi-tab speed_cache.json did not preserve both conversations\n", stderr)
                return 1
            }

            // MYAGY_DATA_DIR fallback when AGY_STATUSLINE_CACHE_DIR is unset
            guard runStatuslineScript(
                scriptPath: statuslineScript,
                jsonInput: otherPayload,
                embedded: true,
                cacheDir: "",
                agyDir: m7AgyDir.path,
                extraEnv: ["MYAGY_DATA_DIR": m7DataOnlyDir.path]
            ) != nil,
            fm.fileExists(atPath: m7DataOnlyDir.appendingPathComponent("live_state.json").path) else {
                fputs("FAIL: 17b statusline MYAGY_DATA_DIR fallback did not align with StatuslineIPCPolicy\n", stderr)
                return 1
            }
        }
        return 0
    }

    private static func runModule8SystemServicesSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default

        // 18a. SubprocessRunner handles timeout + pipe-inheriting background subshell safely and promptly
        let startUptime = ProcessInfo.processInfo.systemUptime
        let subOut: SubprocessRunner.Output
        do {
            subOut = try SubprocessRunner.run(
                executablePath: "/bin/sh",
                arguments: ["-c", "(sleep 5) & printf 'ok'; sleep 5"],
                mergeStderrIntoStdout: true,
                timeout: 0.2,
                gracePeriod: 0.1
            )
        } catch {
            fputs("FAIL: 18a SubprocessRunner failed to launch /bin/sh: \(error)\n", stderr)
            return 1
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - startUptime
        guard subOut.timedOut, elapsed < 2.0 else {
            fputs("FAIL: 18a SubprocessRunner timeout handling failed: timedOut=\(subOut.timedOut) elapsed=\(elapsed)\n", stderr)
            return 1
        }

        // 18b. AccountService symlink cli.log + in-place log/cli-*.log append cache invalidation
        let prevAgyDir = ProcessInfo.processInfo.environment["MYAGY_AGY_DIR"]
        defer {
            if let prevAgyDir {
                setenv("MYAGY_AGY_DIR", prevAgyDir, 1)
            } else {
                unsetenv("MYAGY_AGY_DIR")
            }
        }

        let m8AgyDir = baseTemp.appendingPathComponent("m8-agy", isDirectory: true)
        let m8LogDir = m8AgyDir.appendingPathComponent("log", isDirectory: true)
        let realLogURL = baseTemp.appendingPathComponent("m8-real-cli.log")
        let symlinkLogURL = m8AgyDir.appendingPathComponent("cli.log")
        do {
            try fm.createDirectory(at: m8LogDir, withIntermediateDirectories: true)
            try "2026-12-06T09:00:00Z INFO applyAuthResult: email=alice@example.com, ok=true\n"
                .write(to: realLogURL, atomically: true, encoding: .utf8)
            try fm.createSymbolicLink(at: symlinkLogURL, withDestinationURL: realLogURL)
        } catch {
            fputs("FAIL: 18b setup failed: \(error)\n", stderr)
            return 1
        }

        setenv("MYAGY_AGY_DIR", m8AgyDir.path, 1)
        let acc1 = AccountService.resolveAccountName()
        guard acc1 == "alice" else {
            fputs("FAIL: 18b initial symlink cli.log account mismatch: \(String(describing: acc1))\n", stderr)
            return 1
        }

        // Append logout directly to symlink target (symlink inode itself is unchanged)
        if let fh = FileHandle(forWritingAtPath: realLogURL.path) {
            _ = try? fh.seekToEnd()
            if let d = "2026-12-06T09:05:00Z INFO Logging out current user\n".data(using: .utf8) {
                try? fh.write(contentsOf: d)
            }
            try? fh.close()
        }
        let acc2 = AccountService.resolveAccountName()
        guard acc2 == "未登录" else {
            fputs("FAIL: 18b symlink target update did not invalidate AccountService cache: \(String(describing: acc2))\n", stderr)
            return 1
        }

        // Remove cli.log and test in-place append to existing log/cli-*.log (log/ dir mtime unchanged)
        try? fm.removeItem(at: symlinkLogURL)
        let rotatedLogURL = m8LogDir.appendingPathComponent("cli-2026-12-06.log")
        do {
            try "2026-12-06T10:00:00Z INFO applyAuthResult: email=carol@example.com, ok=true\n"
                .write(to: rotatedLogURL, atomically: true, encoding: .utf8)
        } catch {
            fputs("FAIL: 18b rotated log setup failed: \(error)\n", stderr)
            return 1
        }
        let acc3 = AccountService.resolveAccountName()
        guard acc3 == "carol" else {
            fputs("FAIL: 18b rotated log initial account mismatch: \(String(describing: acc3))\n", stderr)
            return 1
        }
        if let fh = FileHandle(forWritingAtPath: rotatedLogURL.path) {
            _ = try? fh.seekToEnd()
            if let d = "2026-12-06T10:01:00Z INFO applyAuthResult: email=dave@example.com, ok=true\n".data(using: .utf8) {
                try? fh.write(contentsOf: d)
            }
            try? fh.close()
        }
        let acc4 = AccountService.resolveAccountName()
        guard acc4 == "dave" else {
            fputs("FAIL: 18b in-place rotated log append did not invalidate AccountService cache: \(String(describing: acc4))\n", stderr)
            return 1
        }

        // 18c. WorkspaceFileService empty-path protection & SystemMonitorService smoke check
        guard WorkspaceFileService.isProtectedPath(""),
              WorkspaceFileService.isProtectedPath("   "),
              case .failure(.protectedPath) = WorkspaceFileService.deleteDirectory(at: "", useTrash: false) else {
            fputs("FAIL: 18c empty path must be rejected as protected\n", stderr)
            return 1
        }

        let monitor = SystemMonitorService()
        _ = monitor.sample()
        let snap2 = monitor.sample()
        guard snap2.memoryTotalBytes > 0, snap2.cpuUsagePercent != nil else {
            fputs("FAIL: 18c SystemMonitorService smoke check failed: \(snap2)\n", stderr)
            return 1
        }
        return 0
    }

    private static func runExitedModelAndWindowSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default
        let prevTestCmd = ProcessInfo.processInfo.environment["MYAGY_TEST_CMD"]
        defer {
            if let prevTestCmd {
                setenv("MYAGY_TEST_CMD", prevTestCmd, 1)
            } else {
                unsetenv("MYAGY_TEST_CMD")
            }
        }

        // 19a. Plan A normal exit (exit 0) -> auto-hibernate; abnormal exit (exit 7) -> .exited(7) + menu has both Restart & Hibernate + hibernate clears it
        let manager = TerminalSessionManager()
        defer { manager.terminateAll() }

        var cleanExitIds: [String] = []
        manager.onSessionExitedCleanly = { sid in
            cleanExitIds.append(sid)
        }

        let cleanSession = SessionItem(
            id: "m19-clean-exit",
            agyConversationId: "m19-clean-exit",
            title: "M19 Clean Exit",
            workspacePath: "/tmp",
            originalWorkspacePath: "/tmp",
            isWorkspaceOverridden: false,
            isPinned: false,
            stepCount: 1,
            lastModifiedAt: Date(),
            relativeTimeText: "刚刚",
            isArchived: false
        )
        setenv("MYAGY_TEST_CMD", "exit 0", 1)
        _ = manager.startOrGetTerminal(for: cleanSession)
        let cleanDeadline = Date().addingTimeInterval(3.0)
        while !cleanExitIds.contains(cleanSession.id) && Date() < cleanDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        guard cleanExitIds.contains(cleanSession.id),
              manager.runtimeState(for: cleanSession.id) == .hibernated,
              manager.activeTerminalView(for: cleanSession.id) == nil else {
            fputs("FAIL: 19a clean exit 0 did not auto-hibernate and release terminal view\n", stderr)
            return 1
        }

        let crashSession = SessionItem(
            id: "m19-crash-exit",
            agyConversationId: "m19-crash-exit",
            title: "M19 Crash Exit",
            workspacePath: "/tmp",
            originalWorkspacePath: "/tmp",
            isWorkspaceOverridden: false,
            isPinned: false,
            stepCount: 1,
            lastModifiedAt: Date(),
            relativeTimeText: "刚刚",
            isArchived: false
        )
        setenv("MYAGY_TEST_CMD", "exit 7", 1)
        _ = manager.startOrGetTerminal(for: crashSession)
        let crashDeadline = Date().addingTimeInterval(3.0)
        while manager.runtimeState(for: crashSession.id) != .exited(7) && Date() < crashDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        guard manager.runtimeState(for: crashSession.id) == .exited(7),
              manager.activeTerminalView(for: crashSession.id) != nil else {
            fputs("FAIL: 19a abnormal exit 7 did not preserve .exited(7) terminal view\n", stderr)
            return 1
        }

        let menuTarget = NSObject()
        let exitedMenu = NSMenu()
        SidebarContextMenuBuilder.buildSessionMenu(
            exitedMenu,
            session: crashSession,
            activity: .exited(7),
            archiveFolderGroups: [],
            privacyState: PrivacyState(),
            target: menuTarget,
            selector: #selector(NSObject.description)
        )
        let hibernateItem = exitedMenu.items.first(where: { $0.title == "休眠" })
        let restartItem = exitedMenu.items.first(where: { $0.title == "重新启动" })
        guard hibernateItem?.isEnabled == true, restartItem?.isEnabled == true else {
            fputs("FAIL: 19a exited context menu must enable both 休眠 and 重新启动\n", stderr)
            return 1
        }

        manager.hibernateSession(id: crashSession.id)
        guard manager.runtimeState(for: crashSession.id) == .hibernated,
              manager.activeTerminalView(for: crashSession.id) == nil else {
            fputs("FAIL: 19a hibernateSession on .exited(7) did not clear terminal view to .hibernated\n", stderr)
            return 1
        }

        // 19b. Per-session model isolation (statusline conv_state, transcript fallback, MYAGY_MODEL PTY env, TokenMetricsStore pending isolation)
        let m19Root = baseTemp.appendingPathComponent("m19-model", isDirectory: true)
        let m19DataDir = m19Root.appendingPathComponent("data", isDirectory: true)
        let m19AgyDir = m19Root.appendingPathComponent("agy", isDirectory: true)
        let m19CacheDir = m19Root.appendingPathComponent("cache", isDirectory: true)
        let convBLogsDir = m19AgyDir.appendingPathComponent("brain/conv-B/.system_generated/logs", isDirectory: true)
        let convALogsDir = m19AgyDir.appendingPathComponent("brain/conv-A/.system_generated/logs", isDirectory: true)
        do {
            try fm.createDirectory(at: m19DataDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: convBLogsDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: convALogsDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: m19CacheDir, withIntermediateDirectories: true)

            let settingsJSON = "{\"model\":\"Gemini 4 Neon (High)\"}\n"
            try settingsJSON.write(to: m19AgyDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)

            let isoNow = midnightSafeTodayISO8601()
            let convBTranscript = """
            {"step_index":0,"source":"MODEL","type":"PLANNER_RESPONSE","model":"gemini-4-carbon-high","status":"DONE","created_at":"\(isoNow)","input_tokens":500,"output_tokens":50}
            {"step_index":1,"source":"MODEL","type":"EXECUTOR_RESPONSE","model":"gemini-4-hydrogen","status":"DONE","created_at":"\(isoNow)","input_tokens":200,"output_tokens":20}
            """ + "\n"
            try convBTranscript.write(to: convBLogsDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

            let convATranscript = """
            {"step_index":0,"source":"MODEL","type":"PLANNER_RESPONSE","model":"gemini-4-neon-high","status":"DONE","created_at":"\(isoNow)","input_tokens":600,"output_tokens":60}
            """ + "\n"
            try convATranscript.write(to: convALogsDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
        } catch {
            fputs("FAIL: 19b fixture setup failed: \(error)\n", stderr)
            return 1
        }

        if let statuslineScript = locateStatuslineScript() {
            let payloadA = """
            {
              "agent_state": "idle",
              "conversation_id": "conv-A",
              "model": { "id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)" },
              "context_window": { "used_percentage": 18.0, "context_window_size": 200000 },
              "terminal_width": 140
            }
            """
            guard runStatuslineScript(
                scriptPath: statuslineScript,
                jsonInput: payloadA,
                embedded: true,
                cacheDir: m19CacheDir.path,
                agyDir: m19AgyDir.path
            ) != nil else {
                fputs("FAIL: 19b statusline run for conv-A failed\n", stderr)
                return 1
            }

            guard let stateA = SessionActivityReader.conversationState(
                conversationId: "conv-A",
                cacheDirectoryOverride: m19CacheDir.path
            ),
            stateA.modelId == "gemini-4-neon-high",
            stateA.modelName == "Gemini 4 Neon (High)" else {
                fputs("FAIL: 19b conv_state/conv-A.json did not persist model_id/model_name\n", stderr)
                return 1
            }
        }

        let m19Store = SessionStore(
            dataDirectoryOverride: m19DataDir.path,
            agyDirectoryOverride: m19AgyDir.path,
            useAsyncPersistence: false
        )
        m19Store.loadPreferencesOnly()

        let sessionA = SessionItem(
            id: "conv-A",
            agyConversationId: "conv-A",
            title: "Session A",
            workspacePath: "/tmp",
            originalWorkspacePath: "/tmp",
            isWorkspaceOverridden: false,
            isPinned: false,
            stepCount: 1,
            lastModifiedAt: Date(),
            relativeTimeText: "刚刚",
            isArchived: false
        )
        let sessionB = SessionItem(
            id: "conv-B",
            agyConversationId: "conv-B",
            title: "Session B",
            workspacePath: "/tmp",
            originalWorkspacePath: "/tmp",
            isWorkspaceOverridden: false,
            isPinned: false,
            stepCount: 2,
            lastModifiedAt: Date(),
            relativeTimeText: "刚刚",
            isArchived: false
        )

        let resolvedB = m19Store.resolveLaunchModel(for: sessionB, cacheDirectoryOverride: m19CacheDir.path)
        let resolvedA = m19Store.resolveLaunchModel(for: sessionA, cacheDirectoryOverride: m19CacheDir.path)
        guard resolvedB == "gemini-4-carbon-high", resolvedA == "gemini-4-neon-high" else {
            fputs("FAIL: 19b per-session model resolution mismatch: A=\(String(describing: resolvedA)) B=\(String(describing: resolvedB))\n", stderr)
            return 1
        }

        let outModelFile = m19Root.appendingPathComponent("captured_model.txt").path
        manager.modelProvider = { session in
            m19Store.resolveLaunchModel(for: session, cacheDirectoryOverride: m19CacheDir.path)
        }
        setenv("MYAGY_TEST_CMD", "printf '%s' \"$MYAGY_MODEL\" > '\(outModelFile)'; exit 0", 1)
        _ = manager.startOrGetTerminal(for: sessionB)
        let ptyModelDeadline = Date().addingTimeInterval(3.0)
        while (!fm.fileExists(atPath: outModelFile) || manager.runtimeState(for: sessionB.id) != .hibernated) && Date() < ptyModelDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        let capturedModel = (try? String(contentsOfFile: outModelFile, encoding: .utf8)) ?? ""
        guard capturedModel == "gemini-4-carbon-high" else {
            fputs("FAIL: 19b PTY did not receive isolated MYAGY_MODEL for conv-B: got '\(capturedModel)'\n", stderr)
            return 1
        }

        let metrics = TokenMetricsStore(
            agyDirectoryOverride: m19AgyDir.path,
            liveStatePathOverride: m19CacheDir.appendingPathComponent("live_state.json").path
        )
        let pendingSnap = metrics.computeSnapshotSync(
            scope: .currentSession,
            preferredSessionId: "pending-unmapped-m19",
            preferredSessionTitle: "新会话"
        )
        guard pendingSnap.activeModelName == "—", pendingSnap.totalTokens == 0 else {
            fputs("FAIL: 19b unmapped pending session leaked live_state model/tokens: model='\(pendingSnap.activeModelName)' tokens=\(pendingSnap.totalTokens)\n", stderr)
            return 1
        }

        // 19c. Window frame persistence round-trip & screen-bounds clamping
        let savedFrame = SavedWindowFrame(x: 140, y: 120, width: 1360, height: 840)
        m19Store.setMainWindowFrame(savedFrame)
        m19Store.flushPendingWrites()

        let m19StoreReloaded = SessionStore(
            dataDirectoryOverride: m19DataDir.path,
            agyDirectoryOverride: m19AgyDir.path,
            useAsyncPersistence: false
        )
        m19StoreReloaded.loadPreferencesOnly()
        guard m19StoreReloaded.mainWindowFrame == savedFrame else {
            fputs("FAIL: 19c SavedWindowFrame did not round-trip: got \(String(describing: m19StoreReloaded.mainWindowFrame))\n", stderr)
            return 1
        }

        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let clampedOversized = MainWindowController.clampedWindowFrame(
            SavedWindowFrame(x: 2000, y: -500, width: 2200, height: 1200),
            minSize: NSSize(width: 820, height: 520),
            availableScreens: [screen]
        )
        guard clampedOversized == screen else {
            fputs("FAIL: 19c oversized/off-screen frame not clamped properly: \(clampedOversized)\n", stderr)
            return 1
        }

        let clampedTooSmall = MainWindowController.clampedWindowFrame(
            SavedWindowFrame(x: 100, y: 100, width: 500, height: 400),
            minSize: NSSize(width: 820, height: 520),
            availableScreens: [screen]
        )
        guard clampedTooSmall.size == NSSize(width: 820, height: 520),
              clampedTooSmall.origin == NSPoint(x: 100, y: 100) else {
            fputs("FAIL: 19c undersized frame not clamped to minSize: \(clampedTooSmall)\n", stderr)
            return 1
        }

        return 0
    }

    private static func midnightSafeTodayISO8601() -> String {
        let now = Date()
        let startOfToday = Calendar.current.startOfDay(for: now)
        let safeDate = (now.timeIntervalSince(startOfToday) > 120.0)
            ? startOfToday.addingTimeInterval(60.0)
            : now
        return ISO8601DateFormatter().string(from: safeDate)
    }

    private static func locateStatuslineScript() -> String? {
        let fm = FileManager.default
        let cwdCandidate = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent("bin/agy-statusline").path
        if fm.isExecutableFile(atPath: cwdCandidate) || fm.fileExists(atPath: cwdCandidate) {
            return cwdCandidate
        }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("agy-statusline").path,
           fm.fileExists(atPath: bundled) {
            return bundled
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
        agyDir: String,
        extraEnv: [String: String] = [:]
    ) -> String? {
        var env = ProcessInfo.processInfo.environment
        env["MYAGY_EMBEDDED"] = embedded ? "1" : "0"
        if cacheDir.isEmpty {
            env.removeValue(forKey: "AGY_STATUSLINE_CACHE_DIR")
        } else {
            env["AGY_STATUSLINE_CACHE_DIR"] = cacheDir
        }
        if agyDir.isEmpty {
            env.removeValue(forKey: "MYAGY_AGY_DIR")
        } else {
            env["MYAGY_AGY_DIR"] = agyDir
        }
        env.removeValue(forKey: "MYAGY_DATA_DIR")
        for (k, v) in extraEnv {
            env[k] = v
        }

        guard let result = try? SubprocessRunner.run(
            executablePath: "/usr/bin/python3",
            arguments: [scriptPath],
            environment: env,
            stdinData: jsonInput.data(using: .utf8),
            mergeStderrIntoStdout: false,
            timeout: 5.0,
            gracePeriod: 0.5
        ),
        !result.timedOut,
        result.terminationStatus == 0 else {
            return nil
        }
        return String(data: result.stdoutData, encoding: .utf8)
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

        let isoNow = midnightSafeTodayISO8601()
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

    private static func runWorkspaceArchiveSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default
        let suiteDir = baseTemp.appendingPathComponent("ws-archive-suite", isDirectory: true)
        let dataDir = suiteDir.appendingPathComponent("app-data", isDirectory: true)
        let agyDir = suiteDir.appendingPathComponent("agy-data", isDirectory: true)

        let wsMultiURL = suiteDir.appendingPathComponent("proj-multi", isDirectory: true)
        let wsEmptyURL = suiteDir.appendingPathComponent("proj-empty", isDirectory: true)
        let wsVanishURL = suiteDir.appendingPathComponent("proj-vanish", isDirectory: true)
        let wsLiveAURL = suiteDir.appendingPathComponent("proj-live-a", isDirectory: true)
        let wsHiddenBURL = suiteDir.appendingPathComponent("proj-hidden-b", isDirectory: true)
        let wsSingleVanishURL = suiteDir.appendingPathComponent("proj-single-vanish", isDirectory: true)

        let cMulti1 = "a1000000-0000-0000-0000-000000000001"
        let cMulti2 = "a1000000-0000-0000-0000-000000000002"
        let cVanish1 = "a1000000-0000-0000-0000-000000000003"
        let cLiveA = "a1000000-0000-0000-0000-000000000004"
        let cHiddenB = "a1000000-0000-0000-0000-000000000005"
        let cDefault = "a1000000-0000-0000-0000-000000000006"
        let cSingleVanish = "a1000000-0000-0000-0000-000000000007"

        do {
            for dir in [agyDir, wsMultiURL, wsEmptyURL, wsVanishURL, wsLiveAURL, wsHiddenBURL, wsSingleVanishURL] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let dbPath = agyDir.appendingPathComponent("conversation_summaries.db").path
            var db: OpaquePointer?
            guard sqlite3_open(dbPath, &db) == SQLITE_OK, let db else {
                fputs("FAIL: 20 open db failed\n", stderr)
                return 1
            }
            let sql = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY,
                title TEXT NOT NULL DEFAULT '',
                preview TEXT NOT NULL DEFAULT '',
                step_count INTEGER NOT NULL DEFAULT 0,
                last_modified_time DATETIME NOT NULL,
                workspace_uris TEXT NOT NULL,
                project_id TEXT NOT NULL DEFAULT '',
                parent_conversation_id TEXT NOT NULL DEFAULT '',
                nesting_depth INTEGER NOT NULL DEFAULT 0,
                killed NUMERIC NOT NULL DEFAULT false,
                app_data_dir TEXT NOT NULL DEFAULT ''
            );
            INSERT INTO conversation_summaries VALUES
            ('\(cMulti1)', 'Multi 1', 'M1', 3, '2026-12-06 10:00:00+00:00', '["file://\(wsMultiURL.path)"]', 'p', '', 0, 0, 'antigravity-cli'),
            ('\(cMulti2)', 'Multi 2', 'M2', 4, '2026-12-06 09:00:00+00:00', '["file://\(wsMultiURL.path)"]', 'p', '', 0, 0, 'antigravity-cli'),
            ('\(cVanish1)', 'Vanish 1', 'V1', 2, '2026-12-06 08:00:00+00:00', '["file://\(wsVanishURL.path)"]', 'p', '', 0, 0, 'antigravity-cli'),
            ('\(cLiveA)', 'Live A', 'LA', 2, '2026-12-06 07:00:00+00:00', '["file://\(wsLiveAURL.path)"]', 'p', '', 0, 0, 'antigravity-cli'),
            ('\(cHiddenB)', 'Hidden B', 'HB', 2, '2026-12-06 06:00:00+00:00', '["file://\(wsHiddenBURL.path)"]', 'p', '', 0, 0, 'antigravity-cli'),
            ('\(cDefault)', 'Default One', 'D1', 2, '2026-12-06 05:00:00+00:00', '', 'outside-of-project', '', 0, 0, 'antigravity-cli'),
            ('\(cSingleVanish)', 'Single Vanish', 'SV', 2, '2026-12-06 04:00:00+00:00', '["file://\(wsSingleVanishURL.path)"]', 'p', '', 0, 0, 'antigravity-cli');
            """
            if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
                sqlite3_close(db)
                fputs("FAIL: 20 create table failed\n", stderr)
                return 1
            }
            sqlite3_close(db)
        } catch {
            fputs("FAIL: 20 fixture setup error: \(error)\n", stderr)
            return 1
        }

        // Legacy ArchiveFolder JSON without sourceWorkspacePath must decode with nil
        let legacyFolderJSON = #"{"id":"legacy-1","name":"旧文件夹","createdAt":100}"#
        guard let decodedLegacy = try? JSONDecoder().decode(ArchiveFolder.self, from: Data(legacyFolderJSON.utf8)),
              decodedLegacy.sourceWorkspacePath == nil else {
            fputs("FAIL: 20 legacy ArchiveFolder decode compatibility mismatch\n", stderr)
            return 1
        }

        let store = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        store.load()
        store.addCustomWorkspace(path: wsEmptyURL.path)
        store.setArchiveCardCollapsed(true)

        // Create a user virtual folder with the SAME name as proj-multi to verify it is NOT merged
        guard let sameNameVirtual = store.createArchiveFolder(name: "proj-multi"),
              sameNameVirtual.sourceWorkspacePath == nil else {
            fputs("FAIL: 20 create same-name virtual folder failed\n", stderr)
            return 1
        }

        // 20a. Bulk archive workspace (multi-session + privacy migration + empty workspace) & persistence
        store.toggleWorkspacePrivacy(path: wsMultiURL.path)
        guard store.isWorkspaceExplicitlyPrivate(wsMultiURL.path),
              let archivedMultiFolder = store.archiveWorkspace(path: wsMultiURL.path),
              archivedMultiFolder.id != sameNameVirtual.id,
              archivedMultiFolder.name == "proj-multi",
              archivedMultiFolder.sourceWorkspacePath == wsMultiURL.path,
              !store.workspaceGroups.contains(where: { $0.path == wsMultiURL.path }),
              !store.isWorkspaceExplicitlyPrivate(wsMultiURL.path),
              store.isArchiveFolderExplicitlyPrivate(archivedMultiFolder.id),
              store.archiveFolderGroups.first(where: { $0.folder.id == archivedMultiFolder.id })?.sessions.count == 2,
              store.archiveFolderGroups.first(where: { $0.folder.id == sameNameVirtual.id })?.sessions.isEmpty == true,
              store.isArchiveCardCollapsed == true else {
            fputs("FAIL: 20a bulk archive multi-session workspace or privacy migration mismatch\n", stderr)
            return 1
        }

        guard let archivedEmptyFolder = store.archiveWorkspace(path: wsEmptyURL.path),
              archivedEmptyFolder.sourceWorkspacePath == wsEmptyURL.path,
              !store.workspaceGroups.contains(where: { $0.path == wsEmptyURL.path }),
              store.archiveFolderGroups.first(where: { $0.folder.id == archivedEmptyFolder.id })?.sessions.isEmpty == true,
              store.isArchiveCardCollapsed == true else {
            fputs("FAIL: 20a bulk archive empty workspace mismatch\n", stderr)
            return 1
        }
        store.flushPendingWrites()

        // Verify sourceWorkspacePath & privacy persist across reload
        let reloaded = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        reloaded.load()
        guard reloaded.archiveFolders.first(where: { $0.id == archivedMultiFolder.id })?.sourceWorkspacePath == wsMultiURL.path,
              reloaded.archiveFolders.first(where: { $0.id == archivedEmptyFolder.id })?.sourceWorkspacePath == wsEmptyURL.path,
              reloaded.isArchiveFolderExplicitlyPrivate(archivedMultiFolder.id),
              reloaded.isArchiveCardCollapsed == true else {
            fputs("FAIL: 20a sourceWorkspacePath or archive privacy did not persist across reload\n", stderr)
            return 1
        }

        // 20b. Unarchive workspace folder when directory EXISTS -> restores workspace, sessions & privacy
        reloaded.unarchiveFolder(id: archivedMultiFolder.id)
        guard reloaded.workspaceGroups.contains(where: { $0.path == wsMultiURL.path && $0.sessions.count == 2 }),
              !reloaded.archiveFolders.contains(where: { $0.id == archivedMultiFolder.id }),
              reloaded.isWorkspaceExplicitlyPrivate(wsMultiURL.path),
              !reloaded.isArchiveFolderExplicitlyPrivate(archivedMultiFolder.id) else {
            fputs("FAIL: 20b unarchive existing workspace folder mismatch\n", stderr)
            return 1
        }

        // Unarchive empty workspace folder -> restores empty workspace
        reloaded.unarchiveFolder(id: archivedEmptyFolder.id)
        guard reloaded.workspaceGroups.contains(where: { $0.path == wsEmptyURL.path && $0.sessions.isEmpty }),
              !reloaded.archiveFolders.contains(where: { $0.id == archivedEmptyFolder.id }) else {
            fputs("FAIL: 20b unarchive empty workspace folder mismatch\n", stderr)
            return 1
        }

        // 20c. Unarchive workspace folder when directory has VANISHED on disk -> fallback to default workspace, NO ghost workspace
        guard let vanishFolder = reloaded.archiveWorkspace(path: wsVanishURL.path) else {
            fputs("FAIL: 20c archive wsVanish failed\n", stderr)
            return 1
        }
        try? fm.removeItem(at: wsVanishURL)
        reloaded.unarchiveFolder(id: vanishFolder.id)
        reloaded.flushPendingWrites()
        let reloadedAfterVanish = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        reloadedAfterVanish.load()
        guard !reloadedAfterVanish.workspaceGroups.contains(where: { $0.path == wsVanishURL.path }),
              reloadedAfterVanish.defaultWorkspaceSessions.contains(where: { $0.id == cVanish1 }),
              !reloadedAfterVanish.archiveFolders.contains(where: { $0.id == vanishFolder.id }) else {
            fputs("FAIL: 20c vanished workspace unarchive did not fallback cleanly to default workspace\n", stderr)
            return 1
        }

        // 20d. Unarchive user-created virtual folder with mixed sessions (live A + hidden/removed B + default)
        guard let mixedVirtual = reloadedAfterVanish.createArchiveFolder(name: "混合虚拟文件夹") else {
            fputs("FAIL: 20d create mixed virtual folder failed\n", stderr)
            return 1
        }
        reloadedAfterVanish.archiveSession(id: cLiveA, folderId: mixedVirtual.id)
        reloadedAfterVanish.archiveSession(id: cHiddenB, folderId: mixedVirtual.id)
        reloadedAfterVanish.archiveSession(id: cDefault, folderId: mixedVirtual.id)
        // Remove wsHiddenB from sidebar (hidden) so it is no longer an active workspace
        reloadedAfterVanish.removeCustomWorkspace(path: wsHiddenBURL.path)
        guard !reloadedAfterVanish.workspaceGroups.contains(where: { $0.path == wsHiddenBURL.path }),
              reloadedAfterVanish.isArchiveCardCollapsed == true else {
            fputs("FAIL: 20d pre-condition for hidden B or collapsed archive failed\n", stderr)
            return 1
        }

        reloadedAfterVanish.unarchiveFolder(id: mixedVirtual.id)
        guard reloadedAfterVanish.workspaceGroups.contains(where: { $0.path == wsLiveAURL.path && $0.sessions.contains(where: { $0.id == cLiveA }) }),
              !reloadedAfterVanish.workspaceGroups.contains(where: { $0.path == wsHiddenBURL.path }),
              reloadedAfterVanish.defaultWorkspaceSessions.contains(where: { $0.id == cHiddenB }),
              reloadedAfterVanish.defaultWorkspaceSessions.contains(where: { $0.id == cDefault }),
              !reloadedAfterVanish.archiveFolders.contains(where: { $0.id == mixedVirtual.id }) else {
            fputs("FAIL: 20d mixed virtual folder unarchive routing mismatch\n", stderr)
            return 1
        }

        // 20e. Single-session unarchive fallback when directory vanished on disk
        reloadedAfterVanish.archiveSession(id: cSingleVanish, folderId: nil)
        try? fm.removeItem(at: wsSingleVanishURL)
        reloadedAfterVanish.unarchiveSession(id: cSingleVanish)
        guard !reloadedAfterVanish.workspaceGroups.contains(where: { $0.path == wsSingleVanishURL.path }),
              reloadedAfterVanish.defaultWorkspaceSessions.contains(where: { $0.id == cSingleVanish }) else {
            fputs("FAIL: 20e single-session unarchive fallback mismatch\n", stderr)
            return 1
        }

        // 20f. handleWorkspaceRenamed syncs ArchiveFolder.sourceWorkspacePath
        guard let renamedTrackFolder = reloadedAfterVanish.archiveWorkspace(path: wsLiveAURL.path) else {
            fputs("FAIL: 20f archive wsLiveA failed\n", stderr)
            return 1
        }
        let wsLiveARenamedPath = suiteDir.appendingPathComponent("proj-live-a-v2", isDirectory: true).path
        reloadedAfterVanish.handleWorkspaceRenamed(from: wsLiveAURL.path, to: wsLiveARenamedPath)
        guard reloadedAfterVanish.archiveFolders.first(where: { $0.id == renamedTrackFolder.id })?.sourceWorkspacePath == wsLiveARenamedPath else {
            fputs("FAIL: 20f handleWorkspaceRenamed did not update ArchiveFolder.sourceWorkspacePath\n", stderr)
            return 1
        }

        return 0
    }

    private static func runSettingsFontsStatusBarAndWidthSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default
        let suiteDir = baseTemp.appendingPathComponent("suite21-settings-fonts-width", isDirectory: true)
        let agyDir = suiteDir.appendingPathComponent("agy", isDirectory: true)
        let dataDir = suiteDir.appendingPathComponent("data", isDirectory: true)
        try? fm.createDirectory(at: agyDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dataDir, withIntermediateDirectories: true)

        // 21a. FontCatalog dynamic scanning, monospace detection, missing placeholder & uiMonoDigit
        let savedUIFamily = AppFonts.uiFamily
        let savedUISize = AppFonts.uiSize
        defer {
            AppFonts.uiFamily = savedUIFamily
            AppFonts.uiSize = savedUISize
        }

        FontCatalog.refresh()
        let uiChoices = FontCatalog.uiChoices()
        guard uiChoices.first?.id == "",
              uiChoices.count > 15,
              !uiChoices.contains(where: { $0.id.hasPrefix(".") }) else {
            fputs("FAIL: 21a FontCatalog.uiChoices dynamic scan mismatch (count=\(uiChoices.count))\n", stderr)
            return 1
        }

        guard FontCatalog.isMonospacedFamily("Menlo") else {
            fputs("FAIL: 21a Menlo must be detected as monospaced\n", stderr)
            return 1
        }
        if FontCatalog.isInstalled(family: "Helvetica Neue") {
            guard !FontCatalog.isMonospacedFamily("Helvetica Neue") else {
                fputs("FAIL: 21a Helvetica Neue must not be detected as monospaced\n", stderr)
                return 1
            }
        }

        let monoTerminalChoices = FontCatalog.terminalChoices(includeAllFonts: false)
        let allTerminalChoices = FontCatalog.terminalChoices(includeAllFonts: true)
        guard monoTerminalChoices.contains(where: { $0.id == "" }),
              monoTerminalChoices.contains(where: { $0.id == FontCatalog.systemMonoId }),
              allTerminalChoices.count > monoTerminalChoices.count else {
            fputs("FAIL: 21a terminalChoices mono vs all mismatch (mono=\(monoTerminalChoices.count), all=\(allTerminalChoices.count))\n", stderr)
            return 1
        }

        let missingUIChoices = FontCatalog.uiChoices(selectedFamily: "NoSuchFont-Sync-XYZ")
        let missingTermChoices = FontCatalog.terminalChoices(selectedFamily: "NoSuchMono-Sync-XYZ")
        guard let missingUI = missingUIChoices.first(where: { $0.id == "NoSuchFont-Sync-XYZ" }),
              !missingUI.isInstalled,
              missingUI.label.contains("未安装"),
              let missingTerm = missingTermChoices.first(where: { $0.id == "NoSuchMono-Sync-XYZ" }),
              !missingTerm.isInstalled,
              missingTerm.label.contains("未安装") else {
            fputs("FAIL: 21a missing font placeholder mismatch\n", stderr)
            return 1
        }

        for family in ["", "Helvetica Neue", "Georgia", "Times New Roman"] {
            AppFonts.uiFamily = family
            AppFonts.uiSize = 13
            let monoDigitFont = AppFonts.uiMonoDigit(11, weight: .regular)
            guard AppFonts.hasMonospacedDigits(monoDigitFont) else {
                fputs("FAIL: 21a uiMonoDigit failed monospaced digit check for family='\(family)' resolved='\(monoDigitFont.fontName)'\n", stderr)
                return 1
            }
        }
        AppFonts.uiFamily = ""
        AppFonts.uiSize = 13

        // 21b. Terminal width preference persistence, legacy decode compatibility & TerminalLayoutCalculator
        let legacyPrefsJSON = """
        {
          "theme": "Claude Code",
          "presetMode": "custom",
          "terminalFontSize": 14
        }
        """
        let legacyPrefsURL = dataDir.appendingPathComponent("preferences.json")
        try? legacyPrefsJSON.data(using: .utf8)?.write(to: legacyPrefsURL)

        let widthStore = SessionStore(
            dataDirectoryOverride: dataDir.path,
            agyDirectoryOverride: agyDir.path,
            useAsyncPersistence: false
        )
        widthStore.loadPreferencesOnly()
        guard widthStore.terminalWidthMode == .full,
              widthStore.terminalCustomWidth == TerminalWidthMode.defaultCustomWidth,
              widthStore.effectiveTerminalMaxWidth == nil else {
            fputs("FAIL: 21b legacy preferences terminal width default mismatch\n", stderr)
            return 1
        }

        widthStore.setTerminalWidthMode(.medium)
        guard widthStore.effectiveTerminalMaxWidth == 960 else {
            fputs("FAIL: 21b medium terminal width expected 960\n", stderr)
            return 1
        }

        widthStore.setTerminalCustomWidth(300)
        guard widthStore.terminalWidthMode == .custom, widthStore.terminalCustomWidth == 640 else {
            fputs("FAIL: 21b lower clamp failed: \(widthStore.terminalCustomWidth)\n", stderr)
            return 1
        }
        widthStore.setTerminalCustomWidth(2000)
        guard widthStore.terminalCustomWidth == 1440 else {
            fputs("FAIL: 21b upper clamp failed: \(widthStore.terminalCustomWidth)\n", stderr)
            return 1
        }
        widthStore.setTerminalCustomWidth(1020)
        widthStore.flushPendingWrites()

        let widthStoreReloaded = SessionStore(
            dataDirectoryOverride: dataDir.path,
            agyDirectoryOverride: agyDir.path,
            useAsyncPersistence: false
        )
        widthStoreReloaded.loadPreferencesOnly()
        guard widthStoreReloaded.terminalWidthMode == .custom,
              widthStoreReloaded.terminalCustomWidth == 1020,
              widthStoreReloaded.effectiveTerminalMaxWidth == 1020 else {
            fputs("FAIL: 21b reloaded terminal width mismatch\n", stderr)
            return 1
        }

        widthStoreReloaded.setPresetMode("default")
        guard widthStoreReloaded.effectiveTerminalMaxWidth == nil else {
            fputs("FAIL: 21b default presetMode must revert terminal width to full\n", stderr)
            return 1
        }
        widthStoreReloaded.setPresetMode("custom")
        guard widthStoreReloaded.effectiveTerminalMaxWidth == 1020 else {
            fputs("FAIL: 21b switching back to custom presetMode must restore saved terminal width\n", stderr)
            return 1
        }

        let mono13 = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let centered = TerminalLayoutCalculator.computeHorizontalLayout(containerWidth: 1400, maxContentWidth: 960)
        let narrowFallback = TerminalLayoutCalculator.computeHorizontalLayout(containerWidth: 800, maxContentWidth: 960)
        let fullLayout = TerminalLayoutCalculator.computeHorizontalLayout(containerWidth: 1400, maxContentWidth: nil)
        let centeredFrame = TerminalLayoutCalculator.expectedTerminalFrame(
            containerBounds: NSRect(x: 0, y: 0, width: 1400, height: 700),
            font: mono13,
            backingScale: 2,
            maxContentWidth: 960
        )
        let colsFull = TerminalLayoutCalculator.estimatedColumns(containerWidth: 1400, maxContentWidth: nil, font: mono13)
        let colsMedium = TerminalLayoutCalculator.estimatedColumns(containerWidth: 1400, maxContentWidth: 960, font: mono13)
        guard centered.inset == 220, centered.width == 960,
              narrowFallback.inset == TerminalLayoutCalculator.horizontalPadding,
              narrowFallback.width == 800 - TerminalLayoutCalculator.horizontalPadding * 2,
              fullLayout.inset == TerminalLayoutCalculator.horizontalPadding,
              fullLayout.width == 1400 - TerminalLayoutCalculator.horizontalPadding * 2,
              centeredFrame.origin.x == 220, centeredFrame.width == 960,
              colsMedium >= 10, colsFull > colsMedium else {
            fputs("FAIL: 21b TerminalLayoutCalculator centered/narrow/cols mismatch\n", stderr)
            return 1
        }

        // 21c. BottomStatusBarView telemetry pills, CLI version parsing, regular weight, hysteresis & temperature debounce
        guard AccountService.normalizedCLIVersionNumber("\u{001B}[32m1.6.3\u{001B}[0m\n") == "1.6.3",
              AccountService.normalizedCLIVersionNumber("Warning: cache notice\nAntigravity CLI v1.6.3 (arm64)") == "1.6.3",
              AccountService.formatCompactCLIVersion("agy 1.6.3 (build 42)") == "v1.6.3" else {
            fputs("FAIL: 21c AccountService robust CLI version parsing failed\n", stderr)
            return 1
        }

        let statusBar = BottomStatusBarView(frame: NSRect(x: 0, y: 0, width: 920, height: 28))
        statusBar.updateCLIVersion("1.6.3")
        statusBar.layoutSubtreeIfNeeded()
        guard statusBar.areAllStatusFontsRegularForTesting,
              statusBar.areMetricsLabelsCenteredForTesting,
              statusBar.metricsSlotValuesForTesting.cli == "v1.6.3",
              statusBar.metricsPillLayoutValidForTesting else {
            fputs("FAIL: 21c BottomStatusBarView telemetry pills layout, centering or regular font check failed: cli=\(statusBar.metricsSlotValuesForTesting.cli)\n", stderr)
            return 1
        }

        let totalMem: UInt64 = 16 * 1_073_741_824
        let usedHalf: UInt64 = 8 * 1_073_741_824
        statusBar.applyMetricsSnapshotForTesting(SystemMetricsSnapshot(
            cpuUsagePercent: 12.0,
            memoryUsedBytes: usedHalf,
            memoryTotalBytes: totalMem,
            memoryUsagePercent: 50.0,
            temperatureCelsius: 55.0,
            temperatureSource: "SoC/CPU"
        ))
        let counts1 = statusBar.metricsSlotUpdateCountsForTesting

        // Only CPU changes: memory, temperature & CLI slots must NOT be rewritten
        statusBar.applyMetricsSnapshotForTesting(SystemMetricsSnapshot(
            cpuUsagePercent: 28.0,
            memoryUsedBytes: usedHalf,
            memoryTotalBytes: totalMem,
            memoryUsagePercent: 50.0,
            temperatureCelsius: 55.0,
            temperatureSource: "SoC/CPU"
        ))
        let counts2 = statusBar.metricsSlotUpdateCountsForTesting
        guard counts2.cpu == counts1.cpu + 1,
              counts2.memory == counts1.memory,
              counts2.temp == counts1.temp,
              counts2.cli == counts1.cli else {
            fputs("FAIL: 21c CPU-only update rewrote sibling slots: before=\(counts1) after=\(counts2)\n", stderr)
            return 1
        }

        // Hysteresis checks (CPU: 85/80, Memory: 90/85, Temp: 85/80)
        statusBar.applyMetricsSnapshotForTesting(SystemMetricsSnapshot(
            cpuUsagePercent: 86.0,
            memoryUsedBytes: UInt64(Double(totalMem) * 0.91),
            memoryTotalBytes: totalMem,
            memoryUsagePercent: 91.0,
            temperatureCelsius: 86.0,
            temperatureSource: "SoC/CPU"
        ))
        let warnHigh = statusBar.metricsSlotWarningStatesForTesting
        guard warnHigh.cpu && warnHigh.memory && warnHigh.temp else {
            fputs("FAIL: 21c high-load hysteresis did not enter warning: \(warnHigh)\n", stderr)
            return 1
        }

        // Inside deadband (CPU 82, Mem 87, Temp 82): must remain high
        statusBar.applyMetricsSnapshotForTesting(SystemMetricsSnapshot(
            cpuUsagePercent: 82.0,
            memoryUsedBytes: UInt64(Double(totalMem) * 0.87),
            memoryTotalBytes: totalMem,
            memoryUsagePercent: 87.0,
            temperatureCelsius: 82.0,
            temperatureSource: "SoC/CPU"
        ))
        let warnHold = statusBar.metricsSlotWarningStatesForTesting
        guard warnHold.cpu && warnHold.memory && warnHold.temp else {
            fputs("FAIL: 21c hysteresis failed to hold warning inside deadband: \(warnHold)\n", stderr)
            return 1
        }

        // Below exit thresholds (CPU 79, Mem 84, Temp 79): must clear warning
        statusBar.applyMetricsSnapshotForTesting(SystemMetricsSnapshot(
            cpuUsagePercent: 79.0,
            memoryUsedBytes: UInt64(Double(totalMem) * 0.84),
            memoryTotalBytes: totalMem,
            memoryUsagePercent: 84.0,
            temperatureCelsius: 79.0,
            temperatureSource: "SoC/CPU"
        ))
        let warnCleared = statusBar.metricsSlotWarningStatesForTesting
        guard !warnCleared.cpu && !warnCleared.memory && !warnCleared.temp else {
            fputs("FAIL: 21c hysteresis failed to exit warning below exit threshold: \(warnCleared)\n", stderr)
            return 1
        }

        // Temperature transient nil debounce: retain on 1st & 2nd nil, degrade on 3rd nil
        statusBar.applyMetricsSnapshotForTesting(SystemMetricsSnapshot(
            cpuUsagePercent: 20.0,
            memoryUsedBytes: usedHalf,
            memoryTotalBytes: totalMem,
            memoryUsagePercent: 50.0,
            temperatureCelsius: 62.0,
            temperatureSource: "SoC/CPU"
        ))
        guard statusBar.metricsSlotValuesForTesting.temp == "62°C" else {
            fputs("FAIL: 21c initial temp value mismatch\n", stderr)
            return 1
        }
        let nilTempSnap = SystemMetricsSnapshot(
            cpuUsagePercent: 20.0,
            memoryUsedBytes: usedHalf,
            memoryTotalBytes: totalMem,
            memoryUsagePercent: 50.0,
            temperatureCelsius: nil,
            temperatureSource: nil
        )
        statusBar.applyMetricsSnapshotForTesting(nilTempSnap)
        let tempAfterNil1 = statusBar.metricsSlotValuesForTesting.temp
        statusBar.applyMetricsSnapshotForTesting(nilTempSnap)
        let tempAfterNil2 = statusBar.metricsSlotValuesForTesting.temp
        statusBar.applyMetricsSnapshotForTesting(nilTempSnap)
        let tempAfterNil3 = statusBar.metricsSlotValuesForTesting.temp
        guard tempAfterNil1 == "62°C", tempAfterNil2 == "62°C", tempAfterNil3 == "--°C" else {
            fputs("FAIL: 21c temp debounce mismatch: nil1=\(tempAfterNil1), nil2=\(tempAfterNil2), nil3=\(tempAfterNil3)\n", stderr)
            return 1
        }

        // 21e. Single-cell symbol overflow prevention (e.g. ⌘ in LXGW WenKai Mono / PingFang SC) & status bar switches
        for candidateFamily in ["LXGW WenKai Mono GB", "LXGW WenKai Mono", "PingFang SC"] where FontCatalog.isInstalled(family: candidateFamily) {
            let termFont = AppTheme.terminalFont(size: 14, family: candidateFamily)
            let cmdWidth = NSAttributedString(string: "⌘", attributes: [.font: termFont]).size().width
            guard cmdWidth > 0 && cmdWidth < 10.5 else {
                fputs("FAIL: 21e overflowing single-cell symbol ⌘ not patched for \(candidateFamily): width=\(cmdWidth)\n", stderr)
                return 1
            }
        }

        guard widthStore.statusBarDisplayConfig == StatusBarDisplayConfig(showCPU: true, showMemory: true, showTemperature: true, showCLIVersion: true) else {
            fputs("FAIL: 21e legacy preferences must default all status bar switches to true\n", stderr)
            return 1
        }
        widthStore.setShowStatusBarCPU(false)
        widthStore.setShowStatusBarTemperature(false)
        widthStore.flushPendingWrites()

        let cfgReloaded = SessionStore(
            dataDirectoryOverride: dataDir.path,
            agyDirectoryOverride: agyDir.path,
            useAsyncPersistence: false
        )
        cfgReloaded.loadPreferencesOnly()
        guard cfgReloaded.statusBarDisplayConfig == StatusBarDisplayConfig(showCPU: false, showMemory: true, showTemperature: false, showCLIVersion: true) else {
            fputs("FAIL: 21e status bar display config persistence mismatch: \(cfgReloaded.statusBarDisplayConfig)\n", stderr)
            return 1
        }

        statusBar.updateDisplayConfig(cfgReloaded.statusBarDisplayConfig)
        statusBar.layoutSubtreeIfNeeded()
        guard statusBar.visibleMetricsPillCountForTesting == 2,
              statusBar.metricsPillLayoutValidForTesting else {
            fputs("FAIL: 21e partial status bar pills layout invalid: count=\(statusBar.visibleMetricsPillCountForTesting)\n", stderr)
            return 1
        }

        statusBar.updateDisplayConfig(StatusBarDisplayConfig(showCPU: false, showMemory: false, showTemperature: false, showCLIVersion: false))
        statusBar.layoutSubtreeIfNeeded()
        guard statusBar.visibleMetricsPillCountForTesting == 0,
              statusBar.metricsPillLayoutValidForTesting,
              !statusBar.isMetricsTimerActiveForTesting else {
            fputs("FAIL: 21e all-hidden status bar must have 0 visible pills and stopped metrics timer\n", stderr)
            return 1
        }

        // 21f. CLIUpdateChecker semver/JSON parsing & BottomStatusBarView update pill placement before CLI pill
        let manifestSample = Data(#"{"version":"1.7.0","url":"https://example.com/cli.tar.gz"}"#.utf8)
        let catalogSample = Data(#"{"latest":{"cli":{"version":"1.6.10"}}}"#.utf8)
        guard CLIUpdateChecker.parseManifestVersion(manifestSample) == "1.7.0",
              CLIUpdateChecker.parseReleasesCatalogVersion(catalogSample) == "1.6.10",
              CLIUpdateChecker.isVersion("1.6.10", newerThan: "1.6.4"),
              CLIUpdateChecker.isVersion("1.7.0", newerThan: "1.7.0-beta.1"),
              CLIUpdateChecker.isVersion("2.0.0", newerThan: "1.99.9"),
              !CLIUpdateChecker.isVersion("1.6.4", newerThan: "1.6.4"),
              !CLIUpdateChecker.isVersion("1.5.30", newerThan: "1.6.4") else {
            fputs("FAIL: 21f CLIUpdateChecker parsing or semver comparison failed\n", stderr)
            return 1
        }

        let updateBar = BottomStatusBarView(frame: NSRect(x: 0, y: 0, width: 960, height: 28))
        updateBar.updateCLIVersion("1.6.4")
        updateBar.layoutSubtreeIfNeeded()
        guard !updateBar.cliUpdateStateForTesting.isVisible else {
            fputs("FAIL: 21f update pill must be hidden before remote check\n", stderr)
            return 1
        }

        // Same or older version must NOT trigger reminder
        updateBar.updateAvailableCLIVersion("1.6.4")
        updateBar.layoutSubtreeIfNeeded()
        guard !updateBar.cliUpdateStateForTesting.isVisible else {
            fputs("FAIL: 21f update pill must stay hidden when remote == local\n", stderr)
            return 1
        }

        // Newer version must appear directly before CLI pill with regular font & valid layout
        updateBar.updateAvailableCLIVersion("1.7.0")
        updateBar.layoutSubtreeIfNeeded()
        let updateState = updateBar.cliUpdateStateForTesting
        guard updateState.isVisible,
              updateState.text == "可更新 v1.7.0",
              updateState.isBeforeCLIPill,
              updateBar.visibleMetricsPillCountForTesting == 5,
              updateBar.metricsPillLayoutValidForTesting,
              updateBar.areAllStatusFontsRegularForTesting,
              updateBar.areMetricsLabelsCenteredForTesting else {
            fputs("FAIL: 21f CLI update pill rendering/placement check failed: \(updateState)\n", stderr)
            return 1
        }

        // Upgrading local CLI to >= remote must auto-clear the update reminder
        updateBar.updateCLIVersion("1.7.0")
        updateBar.layoutSubtreeIfNeeded()
        guard !updateBar.cliUpdateStateForTesting.isVisible,
              updateBar.visibleMetricsPillCountForTesting == 4,
              updateBar.metricsPillLayoutValidForTesting else {
            fputs("FAIL: 21f CLI update pill did not auto-clear after local version caught up\n", stderr)
            return 1
        }

        // Re-enable update and verify turning off showCLIVersion hides both pills cleanly
        updateBar.updateAvailableCLIVersion("1.8.0")
        updateBar.updateDisplayConfig(StatusBarDisplayConfig(showCPU: true, showMemory: true, showTemperature: true, showCLIVersion: false))
        updateBar.layoutSubtreeIfNeeded()
        guard !updateBar.cliUpdateStateForTesting.isVisible,
              updateBar.visibleMetricsPillCountForTesting == 3,
              updateBar.metricsPillLayoutValidForTesting else {
            fputs("FAIL: 21f hiding CLI version must also hide CLI update reminder pill\n", stderr)
            return 1
        }

        // 21d. SettingsWindowController lifecycle (open, switch tabs, close destroys view tree, preserves toolbox state)
        let settingsToolbox = ToolboxContainer(
            storageDirectoryURL: dataDir,
            pomodoroConfigProvider: { PomodoroConfig() },
            onPomodoroConfigChanged: { _ in }
        )
        defer { settingsToolbox.flushAndStopForTermination() }

        let settingsState = SettingsState()
        settingsState.toolbox = settingsToolbox
        let settingsWin = SettingsWindowController(state: settingsState)
        var didFireClosed = false
        settingsWin.onWindowClosed = { didFireClosed = true }

        guard !settingsWin.isOpen, !settingsWin.hasMountedHostingViewForTesting else {
            fputs("FAIL: 21d SettingsWindowController must start closed with no hosting view\n", stderr)
            return 1
        }

        settingsWin.open(category: .appearance, activateWindow: false)
        guard settingsWin.isOpen,
              settingsWin.hasMountedHostingViewForTesting,
              settingsState.selectedCategory == .appearance else {
            fputs("FAIL: 21d SettingsWindowController open(.appearance) failed\n", stderr)
            return 1
        }

        settingsWin.open(category: .terminal, activateWindow: false)
        guard settingsState.selectedCategory == .terminal else {
            fputs("FAIL: 21d SettingsWindowController switch to .terminal failed\n", stderr)
            return 1
        }

        settingsWin.open(category: .toolbox, toolboxTab: .pomodoro, activateWindow: false)
        settingsToolbox.pomodoroStore.toggleStartPause()
        guard settingsState.selectedCategory == .toolbox,
              settingsState.activeToolboxTab == .pomodoro,
              settingsToolbox.pomodoroStoreIfLoaded?.currentSnapshot.isActiveSession == true else {
            fputs("FAIL: 21d SettingsWindowController toolbox/pomodoro start failed\n", stderr)
            return 1
        }

        settingsWin.closeSettings()
        guard !settingsWin.isOpen,
              !settingsWin.hasMountedHostingViewForTesting,
              didFireClosed,
              settingsToolbox.pomodoroStoreIfLoaded?.currentSnapshot.isActiveSession == true else {
            fputs("FAIL: 21d SettingsWindowController close must destroy view tree while keeping pomodoro alive\n", stderr)
            return 1
        }

        // Re-opening without explicit category must remember last category (.toolbox)
        settingsWin.open(category: nil, toolboxTab: nil, activateWindow: false)
        guard settingsWin.isOpen,
              settingsWin.hasMountedHostingViewForTesting,
              settingsState.selectedCategory == .toolbox else {
            fputs("FAIL: 21d SettingsWindowController reopen did not remember last category\n", stderr)
            return 1
        }
        settingsWin.closeSettings()

        return 0
    }

    private static func runEmptyWorkspaceAndWaitingStatusSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default
        let agyDir = baseTemp.appendingPathComponent("s22-agy", isDirectory: true)
        let dataDir = baseTemp.appendingPathComponent("s22-data", isDirectory: true)
        let cacheDir = baseTemp.appendingPathComponent("s22-cache", isDirectory: true)
        let wsTrustedExisting = baseTemp.appendingPathComponent("s22-ws-trusted-existing", isDirectory: true)
        let wsTrustedMissing = baseTemp.appendingPathComponent("s22-ws-trusted-missing", isDirectory: true)
        let wsDeleteSole = baseTemp.appendingPathComponent("s22-ws-delete-sole", isDirectory: true)
        let wsArchiveSole = baseTemp.appendingPathComponent("s22-ws-archive-sole", isDirectory: true)
        let wsWaitDb = baseTemp.appendingPathComponent("s22-ws-wait-db", isDirectory: true)
        let wsCustomExisting = baseTemp.appendingPathComponent("s22-ws-custom-existing", isDirectory: true)
        let wsCustomMissing = baseTemp.appendingPathComponent("s22-ws-custom-missing", isDirectory: true)

        let cDeleteSole = "22000001-1111-1111-1111-111111111111"
        let cArchiveSole = "22000002-1111-1111-1111-111111111111"
        let cWaitTrue = "22000003-1111-1111-1111-111111111111"
        let cWaitFalse = "22000004-1111-1111-1111-111111111111"

        do {
            for dir in [agyDir, dataDir, cacheDir, wsTrustedExisting, wsDeleteSole, wsArchiveSole, wsWaitDb, wsCustomExisting] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            // settings.json with trustedWorkspaces pointing to 0-session dirs (one exists, one missing)
            let settingsObj: [String: Any] = [
                "trustedWorkspaces": [wsTrustedExisting.path, wsTrustedMissing.path]
            ]
            let settingsData = try JSONSerialization.data(withJSONObject: settingsObj, options: [.prettyPrinted])
            try settingsData.write(to: agyDir.appendingPathComponent("settings.json"))

            let dbPath = agyDir.appendingPathComponent("conversation_summaries.db").path
            var db: OpaquePointer?
            guard sqlite3_open(dbPath, &db) == SQLITE_OK, let db else {
                fputs("FAIL: 22 open db failed\n", stderr)
                return 1
            }
            let sql = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE conversation_summaries (
                conversation_id TEXT PRIMARY KEY,
                title TEXT NOT NULL DEFAULT '',
                preview TEXT NOT NULL DEFAULT '',
                step_count INTEGER NOT NULL DEFAULT 0,
                last_modified_time DATETIME NOT NULL,
                workspace_uris TEXT NOT NULL,
                project_id TEXT NOT NULL DEFAULT '',
                parent_conversation_id TEXT NOT NULL DEFAULT '',
                nesting_depth INTEGER NOT NULL DEFAULT 0,
                killed NUMERIC NOT NULL DEFAULT false,
                app_data_dir TEXT NOT NULL DEFAULT '',
                not_fully_idle NUMERIC NOT NULL DEFAULT false
            );
            INSERT INTO conversation_summaries VALUES
            ('\(cDeleteSole)', 'Delete Sole', 'DS', 2, '2026-12-18 10:00:00+00:00', '["file://\(wsDeleteSole.path)"]', 'p', '', 0, 0, 'antigravity-cli', 0),
            ('\(cArchiveSole)', 'Archive Sole', 'AS', 2, '2026-12-18 09:00:00+00:00', '["file://\(wsArchiveSole.path)"]', 'p', '', 0, 0, 'antigravity-cli', 0),
            ('\(cWaitTrue)', 'Wait True', 'WT', 4, '2026-12-18 08:00:00+00:00', '["file://\(wsWaitDb.path)"]', 'p', '', 0, 0, 'antigravity-cli', 1),
            ('\(cWaitFalse)', 'Wait False', 'WF', 4, '2026-12-18 07:00:00+00:00', '["file://\(wsWaitDb.path)"]', 'p', '', 0, 0, 'antigravity-cli', 0);
            """
            if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
                sqlite3_close(db)
                fputs("FAIL: 22 create table failed\n", stderr)
                return 1
            }
            sqlite3_close(db)
        } catch {
            fputs("FAIL: 22 fixture setup error: \(error)\n", stderr)
            return 1
        }

        // 22a. Empty workspace ghost prevention
        let store = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        store.load()

        // trustedWorkspaces with 0 sessions must NOT appear
        guard !store.workspaceGroups.contains(where: { $0.path == wsTrustedExisting.path }),
              !store.workspaceGroups.contains(where: { $0.path == wsTrustedMissing.path }) else {
            fputs("FAIL: 22a trustedWorkspaces 0-session dirs should not appear in workspaceGroups\n", stderr)
            return 1
        }

        // Verify 22c right away: SQLite not_fully_idle column mapped to SessionItem.isWaitingForBackgroundTask
        guard let waitTrueSession = store.session(withId: cWaitTrue),
              let waitFalseSession = store.session(withId: cWaitFalse),
              waitTrueSession.isWaitingForBackgroundTask == true,
              waitFalseSession.isWaitingForBackgroundTask == false else {
            fputs("FAIL: 22c SQLite not_fully_idle mapping mismatch\n", stderr)
            return 1
        }

        // Creating a new session in wsDeleteSole + deleting both sessions must NOT leave an empty workspace
        let pendingNew = store.createNewAgySession(workspacePath: wsDeleteSole.path)
        store.removePendingSession(id: pendingNew.id)
        store.markDeleted(id: cDeleteSole)
        guard !store.workspaceGroups.contains(where: { $0.path == wsDeleteSole.path }) else {
            fputs("FAIL: 22a deleting all sessions in workspace should remove empty workspace\n", stderr)
            return 1
        }

        // Archiving the sole session of wsArchiveSole must NOT leave a 0-session empty workspace
        store.archiveSession(id: cArchiveSole, folderId: nil)
        guard !store.workspaceGroups.contains(where: { $0.path == wsArchiveSole.path }) else {
            fputs("FAIL: 22a archiving sole session should not leave empty workspace\n", stderr)
            return 1
        }

        // Explicitly adding an existing empty directory DOES appear; non-existent dir does NOT
        store.addCustomWorkspace(path: wsCustomExisting.path)
        store.addCustomWorkspace(path: wsCustomMissing.path)
        guard store.workspaceGroups.contains(where: { $0.path == wsCustomExisting.path }),
              !store.workspaceGroups.contains(where: { $0.path == wsCustomMissing.path }) else {
            fputs("FAIL: 22a addCustomWorkspace existing/missing filtering mismatch\n", stderr)
            return 1
        }

        // Reloading from disk preserves the clean state (no resurrected ghost workspaces)
        let reloadedStore = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        reloadedStore.load()
        guard !reloadedStore.workspaceGroups.contains(where: { $0.path == wsTrustedExisting.path }),
              !reloadedStore.workspaceGroups.contains(where: { $0.path == wsTrustedMissing.path }),
              !reloadedStore.workspaceGroups.contains(where: { $0.path == wsDeleteSole.path }),
              !reloadedStore.workspaceGroups.contains(where: { $0.path == wsArchiveSole.path }),
              reloadedStore.workspaceGroups.contains(where: { $0.path == wsCustomExisting.path }),
              !reloadedStore.workspaceGroups.contains(where: { $0.path == wsCustomMissing.path }) else {
            fputs("FAIL: 22a reloaded SessionStore resurrected empty ghost workspace\n", stderr)
            return 1
        }

        // 22b. WorkspaceSessionStatusFormatter WAITING resolution
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let freshTs = now.timeIntervalSince1970 - 5.0
        let midTs = now.timeIntervalSince1970 - 300.0
        let staleTs = now.timeIntervalSince1970 - 30_000.0

        let bWaitingDirect = WorkspaceSessionStatusFormatter.resolve(
            runtimeState: .running,
            rawAgentState: "waiting",
            agentStateUpdatedAt: freshTs,
            isWaitingForBackgroundTask: false,
            now: now
        )
        let bWaitingFromDB = WorkspaceSessionStatusFormatter.resolve(
            runtimeState: .running,
            rawAgentState: "idle",
            agentStateUpdatedAt: freshTs,
            isWaitingForBackgroundTask: true,
            now: now
        )
        let bWorkingWins = WorkspaceSessionStatusFormatter.resolve(
            runtimeState: .running,
            rawAgentState: "working",
            agentStateUpdatedAt: freshTs,
            isWaitingForBackgroundTask: true,
            now: now
        )
        let bWaitingFromDBStale = WorkspaceSessionStatusFormatter.resolve(
            runtimeState: .running,
            rawAgentState: "idle",
            agentStateUpdatedAt: staleTs,
            isWaitingForBackgroundTask: true,
            now: now
        )
        let bWaitingLong = WorkspaceSessionStatusFormatter.resolve(
            runtimeState: .running,
            rawAgentState: "waiting",
            agentStateUpdatedAt: midTs,
            isWaitingForBackgroundTask: false,
            now: now
        )
        let bHibernated = WorkspaceSessionStatusFormatter.resolve(
            runtimeState: .hibernated,
            rawAgentState: "waiting",
            agentStateUpdatedAt: freshTs,
            isWaitingForBackgroundTask: true,
            now: now
        )
        guard bWaitingDirect?.kind == .waiting,
              bWaitingDirect?.displayText == "◷ WAITING",
              bWaitingFromDB?.kind == .waiting,
              bWorkingWins?.kind == .working,
              bWaitingFromDBStale?.kind == .waiting,
              bWaitingLong?.kind == .waiting,
              bHibernated == nil else {
            fputs("FAIL: 22b WorkspaceSessionStatusFormatter WAITING resolution mismatch\n", stderr)
            return 1
        }

        // 22d. bin/agy-statusline background task detection
        if let statuslineScript = locateStatuslineScript() {
            let convRunning = "22000010-aaaa-bbbb-cccc-111111111111"
            let convDone = "22000011-aaaa-bbbb-cccc-111111111111"
            let convMentionOnly = "22000012-aaaa-bbbb-cccc-111111111111"
            let convPayloadFlag = "22000013-aaaa-bbbb-cccc-111111111111"

            let writeTranscript: (String, [String]) throws -> Void = { cid, lines in
                let logDir = agyDir
                    .appendingPathComponent("brain", isDirectory: true)
                    .appendingPathComponent(cid, isDirectory: true)
                    .appendingPathComponent(".system_generated", isDirectory: true)
                    .appendingPathComponent("logs", isDirectory: true)
                try fm.createDirectory(at: logDir, withIntermediateDirectories: true)
                let body = lines.joined(separator: "\n") + "\n"
                try body.write(to: logDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
            }

            let isoFormatter = ISO8601DateFormatter()
            isoFormatter.formatOptions = [.withInternetDateTime]
            let nowIso = isoFormatter.string(from: Date())
            do {
                // Case 1: GENERIC background task started, then PLANNER_RESPONSE DONE -> waiting
                try writeTranscript(convRunning, [
                    #"{"step":1,"source":"MODEL","type":"GENERIC","status":"RUNNING","timestamp":"\#(nowIso)","content":"Tool is running as a background task with task id: \#(convRunning)/task-1"}"#,
                    #"{"step":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","timestamp":"\#(nowIso)","content":"Started script, waiting..."}"#
                ])
                // Case 2: Task started then SYSTEM_MESSAGE finished -> idle
                try writeTranscript(convDone, [
                    #"{"step":1,"source":"MODEL","type":"GENERIC","status":"RUNNING","timestamp":"\#(nowIso)","content":"Tool is running as a background task with task id: \#(convDone)/task-2"}"#,
                    #"{"step":2,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","timestamp":"\#(nowIso)","content":"sender=\#(convDone)/task-2 Task id \"\#(convDone)/task-2\" finished with result: ok"}"#,
                    #"{"step":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","timestamp":"\#(nowIso)","content":"Done!"}"#
                ])
                // Case 3: Only PLANNER_RESPONSE mentions the phrase (no GENERIC step) -> stays idle
                try writeTranscript(convMentionOnly, [
                    #"{"step":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","timestamp":"\#(nowIso)","content":"Example: Tool is running as a background task with task id: fake/task-3"}"#
                ])
            } catch {
                fputs("FAIL: 22d failed to write transcript fixtures: \(error)\n", stderr)
                return 1
            }

            let makePayload: (String, String) -> String = { cid, extra in
                let suffix = extra.isEmpty ? "" : ", \(extra)"
                return #"{"conversation_id":"\#(cid)","agent_state":"idle","model":{"id":"gemini-3-pro","display_name":"Gemini 3 Pro","effort":"high"},"context_window":{"used_percentage":12.0,"context_window_size":200000},"terminal_width":160\#(suffix)}"#
            }

            let readConvState: (String) -> String? = { cid in
                let path = cacheDir.appendingPathComponent("conv_state", isDirectory: true).appendingPathComponent("\(cid).json")
                guard let data = try? Data(contentsOf: path),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return nil
                }
                return obj["agent_state"] as? String
            }

            guard let outRunning = runStatuslineScript(
                scriptPath: statuslineScript,
                jsonInput: makePayload(convRunning, ""),
                embedded: false,
                cacheDir: cacheDir.path,
                agyDir: agyDir.path
            ),
            let _ = runStatuslineScript(
                scriptPath: statuslineScript,
                jsonInput: makePayload(convDone, ""),
                embedded: true,
                cacheDir: cacheDir.path,
                agyDir: agyDir.path
            ),
            let _ = runStatuslineScript(
                scriptPath: statuslineScript,
                jsonInput: makePayload(convMentionOnly, ""),
                embedded: true,
                cacheDir: cacheDir.path,
                agyDir: agyDir.path
            ),
            let _ = runStatuslineScript(
                scriptPath: statuslineScript,
                jsonInput: makePayload(convPayloadFlag, #""not_fully_idle":true"#),
                embedded: true,
                cacheDir: cacheDir.path,
                agyDir: agyDir.path
            ) else {
                fputs("FAIL: 22d failed to run bin/agy-statusline\n", stderr)
                return 1
            }

            let plainRunning = stripANSI(outRunning)
            let stateRunning = readConvState(convRunning)
            let stateDone = readConvState(convDone)
            let stateMention = readConvState(convMentionOnly)
            let statePayload = readConvState(convPayloadFlag)

            guard plainRunning.contains("◷ WAITING"),
                  stateRunning == "waiting",
                  stateDone == "idle",
                  stateMention == "idle",
                  statePayload == "waiting" else {
                fputs("FAIL: 22d statusline waiting detection mismatch: plain='\(plainRunning)', running=\(stateRunning ?? "nil"), done=\(stateDone ?? "nil"), mention=\(stateMention ?? "nil"), payload=\(statePayload ?? "nil")\n", stderr)
                return 1
            }
        } else {
            fputs("FAIL: 22d could not locate bin/agy-statusline\n", stderr)
            return 1
        }

        // 22e. SidebarSessionQuery includes .waiting in .active filter and orders generating < waiting < ready
        let sGen = SessionItem(
            id: "s22-gen", agyConversationId: "s22-gen", title: "Gen",
            workspacePath: wsWaitDb.path, originalWorkspacePath: wsWaitDb.path,
            isWorkspaceOverridden: false, isPinned: false, stepCount: 1,
            lastModifiedAt: now.addingTimeInterval(-30), relativeTimeText: "1m"
        )
        let sWait = SessionItem(
            id: "s22-wait", agyConversationId: "s22-wait", title: "Wait",
            workspacePath: wsWaitDb.path, originalWorkspacePath: wsWaitDb.path,
            isWorkspaceOverridden: false, isPinned: false, stepCount: 1,
            lastModifiedAt: now.addingTimeInterval(-20), relativeTimeText: "1m",
            isWaitingForBackgroundTask: true
        )
        let sReady = SessionItem(
            id: "s22-ready", agyConversationId: "s22-ready", title: "Ready",
            workspacePath: wsWaitDb.path, originalWorkspacePath: wsWaitDb.path,
            isWorkspaceOverridden: false, isPinned: false, stepCount: 1,
            lastModifiedAt: now.addingTimeInterval(-10), relativeTimeText: "1m"
        )
        let sHib = SessionItem(
            id: "s22-hib", agyConversationId: "s22-hib", title: "Hib",
            workspacePath: wsWaitDb.path, originalWorkspacePath: wsWaitDb.path,
            isWorkspaceOverridden: false, isPinned: false, stepCount: 1,
            lastModifiedAt: now, relativeTimeText: "1m"
        )
        let grp = WorkspaceGroup(
            path: wsWaitDb.path,
            name: "s22-ws-wait-db",
            displayPath: wsWaitDb.path,
            sessions: [sHib, sReady, sWait, sGen]
        )
        let actProvider: (String) -> SessionActivity = { sid in
            switch sid {
            case "s22-gen": return .generating
            case "s22-wait": return .waiting
            case "s22-ready": return .ready
            default: return .hibernated
            }
        }
        let emptyPrivacy = PrivacyState(
            isGlobalPrivacyEnabled: false,
            privateWorkspacePaths: [],
            privateArchiveFolderIds: [],
            privateSessionIds: [],
            archiveAssignments: [:]
        )
        let activeRes = SidebarSessionQuery.filter(
            workspaceGroups: [grp],
            defaultSessions: [],
            archiveFolders: [],
            unfiledArchivedSessions: [],
            filter: .active,
            searchQuery: "",
            privacyState: emptyPrivacy,
            activityProvider: actProvider
        )
        let genRes = SidebarSessionQuery.filter(
            workspaceGroups: [grp],
            defaultSessions: [],
            archiveFolders: [],
            unfiledArchivedSessions: [],
            filter: .generating,
            searchQuery: "",
            privacyState: emptyPrivacy,
            activityProvider: actProvider
        )
        guard activeRes.map(\.session.id) == ["s22-gen", "s22-wait", "s22-ready"],
              genRes.map(\.session.id) == ["s22-gen"] else {
            fputs("FAIL: 22e SidebarSessionQuery waiting ordering mismatch: active=\(activeRes.map(\.session.id)), gen=\(genRes.map(\.session.id))\n", stderr)
            return 1
        }

        return 0
    }

    private static func runScrollerHiddenAndSidebarToggleSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default
        let agyDir = baseTemp.appendingPathComponent("s23-agy", isDirectory: true)
        let dataDir = baseTemp.appendingPathComponent("s23-data", isDirectory: true)
        do {
            try fm.createDirectory(at: agyDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        } catch {
            fputs("FAIL: 23 dir setup error: \(error)\n", stderr)
            return 1
        }

        // 23a. MyAgyTerminalView must hide SwiftTerm's built-in NSScroller and reclaim reserved width
        let term = MyAgyTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        let scrollers = term.subviews.compactMap { $0 as? NSScroller }
        guard !scrollers.isEmpty,
              !term.hasVisibleBuiltInScrollerForTesting,
              scrollers.allSatisfy({ $0.isHidden && $0.alphaValue == 0 }) else {
            fputs("FAIL: 23a built-in terminal NSScroller should be hidden with alpha 0\n", stderr)
            return 1
        }
        // Verify getEffectiveWidth does not subtract NSScroller width when hidden
        let expectedWidth = term.getOptimalFrameSize().width
        let scrollerWidth = NSScroller.scrollerWidth(for: .regular, scrollerStyle: term.scrollerStyle)
        guard expectedWidth > 0, expectedWidth <= 800.0 + 0.5, scrollerWidth > 0 else {
            fputs("FAIL: 23a unexpected optimal terminal width: \(expectedWidth)\n", stderr)
            return 1
        }

        // 23b. Workspace header sidebar toggle button state, tooltips & optical divider visibility
        let wsVC = TerminalWorkspaceViewController()
        wsVC.loadView()
        wsVC.viewDidLoad()
        wsVC.showSession(
            nil,
            terminalView: nil,
            runtimeState: .hibernated,
            allMountedViews: [],
            totalDiscoveredCount: 0
        )
        guard !wsVC.isSidebarCollapsedForTesting,
              wsVC.sidebarToggleTooltipForTesting == "隐藏侧边栏 (⌘B)",
              wsVC.isHeaderLeadingDividerHiddenForTesting else {
            fputs("FAIL: 23b initial workspace header sidebar toggle / divider state mismatch\n", stderr)
            return 1
        }

        let sampleSession = SessionItem(
            id: "s23-session",
            agyConversationId: "s23-session",
            title: "设计验证会话",
            workspacePath: nil,
            originalWorkspacePath: nil,
            isWorkspaceOverridden: false,
            isPinned: false,
            stepCount: 1,
            lastModifiedAt: Date(),
            relativeTimeText: "刚刚"
        )
        wsVC.showSession(
            sampleSession,
            terminalView: nil,
            runtimeState: .hibernated,
            allMountedViews: [],
            totalDiscoveredCount: 1
        )
        wsVC.setSidebarCollapsed(true)
        guard wsVC.isSidebarCollapsedForTesting,
              wsVC.sidebarToggleTooltipForTesting == "显示侧边栏 (⌘B)",
              !wsVC.isHeaderLeadingDividerHiddenForTesting else {
            fputs("FAIL: 23b collapsed sidebar toggle / active session divider state mismatch\n", stderr)
            return 1
        }

        wsVC.setSidebarCollapsed(false)
        guard !wsVC.isSidebarCollapsedForTesting,
              wsVC.sidebarToggleTooltipForTesting == "隐藏侧边栏 (⌘B)" else {
            fputs("FAIL: 23b re-expanded sidebar toggle state mismatch\n", stderr)
            return 1
        }

        // 23c. Legacy preferences compatibility & sidebarCollapsed persistence
        let legacyJSON = #"{"theme":"claudeCode","terminalFontSize":13}"#
        guard let decodedLegacy = try? JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8)),
              decodedLegacy.sidebarCollapsed == false else {
            fputs("FAIL: 23c legacy UserPreferences decode should default sidebarCollapsed to false\n", stderr)
            return 1
        }

        let store = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        store.load()
        guard store.isSidebarCollapsed == false else {
            fputs("FAIL: 23c fresh store should default isSidebarCollapsed to false\n", stderr)
            return 1
        }
        store.setSidebarCollapsed(true)
        store.flushPendingWrites()

        let reloaded = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        reloaded.load()
        guard reloaded.isSidebarCollapsed == true else {
            fputs("FAIL: 23c reloaded store did not persist sidebarCollapsed=true\n", stderr)
            return 1
        }
        reloaded.setSidebarCollapsed(false)
        reloaded.flushPendingWrites()

        let reloadedAgain = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        reloadedAgain.load()
        guard reloadedAgain.isSidebarCollapsed == false else {
            fputs("FAIL: 23c reloaded store did not persist sidebarCollapsed=false\n", stderr)
            return 1
        }

        return 0
    }

    private static func runSplitModeSelfTests() -> Int32 {
        let now = Date()
        let mkSession: (String, String, Date, Bool) -> SessionItem = { id, title, date, archived in
            SessionItem(
                id: id,
                agyConversationId: id,
                title: title,
                workspacePath: "/tmp/ws-split",
                originalWorkspacePath: "/tmp/ws-split",
                isWorkspaceOverridden: false,
                isPinned: false,
                stepCount: 2,
                lastModifiedAt: date,
                relativeTimeText: "1m",
                isArchived: archived
            )
        }

        let sPrimary = mkSession("sp-primary", "主屏会话", now, false)
        let sReady = mkSession("sp-ready", "就绪会话", now.addingTimeInterval(-10), false)
        let sWaiting = mkSession("sp-waiting", "等待任务会话", now.addingTimeInterval(-20), false)
        let sGenerating = mkSession("sp-gen", "生成中会话", now.addingTimeInterval(-30), false)
        let sHibernated = mkSession("sp-hib", "休眠会话", now.addingTimeInterval(-5), false)
        let sArchived = mkSession("sp-arc", "归档会话", now.addingTimeInterval(-1), true)
        let sPrivate = mkSession("sp-priv", "隐私会话", now.addingTimeInterval(-2), false)
        let all = [sPrimary, sReady, sWaiting, sGenerating, sHibernated, sArchived, sPrivate]

        let activities: [String: SessionActivity] = [
            "sp-primary": .ready,
            "sp-ready": .ready,
            "sp-waiting": .waiting,
            "sp-gen": .generating,
            "sp-hib": .hibernated,
            "sp-arc": .ready,
            "sp-priv": .generating,
        ]
        let actProvider: (String) -> SessionActivity = { activities[$0] ?? .hibernated }

        let openPrivacy = PrivacyState(
            isGlobalPrivacyEnabled: false,
            privateWorkspacePaths: [],
            privateArchiveFolderIds: [],
            privateSessionIds: ["sp-priv"],
            archiveAssignments: [:]
        )
        let strictPrivacy = PrivacyState(
            isGlobalPrivacyEnabled: true,
            privateWorkspacePaths: [],
            privateArchiveFolderIds: [],
            privateSessionIds: ["sp-priv"],
            archiveAssignments: [:]
        )

        // 24a. Strategy A: picks highest-priority live session (generating < waiting < ready), respects global privacy & archive
        let pickWithGen = SplitSessionSelectionPolicy.defaultSecondarySessionId(
            excluding: sPrimary.id,
            allSessions: all,
            runningSessionIds: ["sp-primary", "sp-ready", "sp-waiting", "sp-gen", "sp-arc", "sp-priv"],
            privacyState: strictPrivacy,
            activityProvider: actProvider
        )
        let pickWaitOverReady = SplitSessionSelectionPolicy.defaultSecondarySessionId(
            excluding: sPrimary.id,
            allSessions: all,
            runningSessionIds: ["sp-primary", "sp-ready", "sp-waiting", "sp-arc", "sp-priv"],
            privacyState: strictPrivacy,
            activityProvider: actProvider
        )
        let pickNoneWhenOnlyPrimaryLive = SplitSessionSelectionPolicy.defaultSecondarySessionId(
            excluding: sPrimary.id,
            allSessions: all,
            runningSessionIds: ["sp-primary", "sp-arc", "sp-priv"],
            privacyState: strictPrivacy,
            activityProvider: actProvider
        )
        guard pickWithGen == "sp-gen",
              pickWaitOverReady == "sp-waiting",
              pickNoneWhenOnlyPrimaryLive == nil else {
            fputs("FAIL: 24a Strategy A defaultSecondarySessionId mismatch: gen=\(pickWithGen ?? "nil"), wait=\(pickWaitOverReady ?? "nil"), none=\(pickNoneWhenOnlyPrimaryLive ?? "nil")\n", stderr)
            return 1
        }

        // Quick pick candidates exclude primary, archived, and private under global privacy
        let quickStrict = SplitSessionSelectionPolicy.quickPickCandidates(
            excluding: sPrimary.id,
            allSessions: all,
            privacyState: strictPrivacy,
            activityProvider: actProvider,
            maxCount: 5
        )
        let quickOpen = SplitSessionSelectionPolicy.quickPickCandidates(
            excluding: sPrimary.id,
            allSessions: all,
            privacyState: openPrivacy,
            activityProvider: actProvider,
            maxCount: 5
        )
        guard quickStrict.map(\.sessionId) == ["sp-gen", "sp-waiting", "sp-ready", "sp-hib"],
              quickStrict.allSatisfy({ $0.title == SessionStore.privacyMask }),
              quickOpen.map(\.sessionId) == ["sp-gen", "sp-waiting", "sp-ready", "sp-hib"],
              quickOpen.first?.title == "生成中会话",
              !quickOpen.contains(where: { $0.sessionId == "sp-priv" || $0.sessionId == "sp-primary" || $0.sessionId == "sp-arc" }) else {
            fputs("FAIL: 24a quickPickCandidates filtering/privacy mismatch\n", stderr)
            return 1
        }

        // 24b. TerminalWorkspaceViewController lazy split pane, Quick Launcher, dual terminal display, swap & teardown
        let wsVC = TerminalWorkspaceViewController()
        wsVC.loadView()
        wsVC.viewDidLoad()
        wsVC.view.frame = NSRect(x: 0, y: 0, width: 1000, height: 640)
        wsVC.view.layoutSubtreeIfNeeded()

        guard !wsVC.isSplitModeForTesting,
              !wsVC.hasSecondaryPaneAllocatedForTesting,
              !wsVC.isPrimaryFocusAccentVisibleForTesting,
              wsVC.splitToggleTooltipForTesting == "开启左右分屏" else {
            fputs("FAIL: 24b initial single-pane state should not allocate secondary pane\n", stderr)
            return 1
        }

        wsVC.setSplitMode(true, activePane: .secondary)
        guard wsVC.isSplitModeForTesting,
              wsVC.hasSecondaryPaneAllocatedForTesting,
              wsVC.splitToggleTooltipForTesting == "退出左右分屏",
              !wsVC.isPrimaryFocusAccentVisibleForTesting,
              wsVC.isSecondaryFocusAccentVisibleForTesting else {
            fputs("FAIL: 24b enabling split mode did not allocate secondary pane / focus accent\n", stderr)
            return 1
        }

        let termA = MyAgyTerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 580))
        let termB = MyAgyTerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 580))
        let termC = MyAgyTerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 580))

        // First render secondary=nil -> Quick Launcher should be visible with candidates
        let pModelA = WorkspacePaneRenderModel(
            session: sPrimary,
            terminalView: termA,
            runtimeState: .running,
            totalDiscoveredCount: all.count,
            isPrivate: false,
            statusBadge: nil
        )
        let sModelEmpty = WorkspacePaneRenderModel(
            session: nil,
            terminalView: nil,
            runtimeState: .hibernated,
            totalDiscoveredCount: all.count,
            isPrivate: false,
            statusBadge: nil
        )
        wsVC.showSplitPanes(
            primary: pModelA,
            secondary: sModelEmpty,
            allMountedViews: [termA, termB, termC],
            quickLauncherCandidates: quickStrict,
            primaryWorkspacePath: sPrimary.workspacePath,
            primaryWorkspaceDisplayName: "ws-split",
            focusSlot: .secondary
        )
        guard !termA.isHidden,
              termB.isHidden,
              termC.isHidden,
              wsVC.isSecondaryQuickLauncherVisibleForTesting,
              wsVC.secondaryQuickLauncherCandidateIdsForTesting == ["sp-gen", "sp-waiting", "sp-ready", "sp-hib"] else {
            fputs("FAIL: 24b empty secondary pane did not render Quick Launcher cleanly\n", stderr)
            return 1
        }

        // Now render both panes with live terminals simultaneously
        let sModelB = WorkspacePaneRenderModel(
            session: sReady,
            terminalView: termB,
            runtimeState: .running,
            totalDiscoveredCount: all.count,
            isPrivate: false,
            statusBadge: nil
        )
        wsVC.showSplitPanes(
            primary: pModelA,
            secondary: sModelB,
            allMountedViews: [termA, termB, termC],
            quickLauncherCandidates: [],
            primaryWorkspacePath: nil,
            primaryWorkspaceDisplayName: nil,
            focusSlot: .secondary
        )
        guard !termA.isHidden,
              !termB.isHidden,
              termC.isHidden,
              !wsVC.isSecondaryQuickLauncherVisibleForTesting,
              termA.superview != nil,
              termB.superview != nil,
              termA.superview !== termB.superview,
              wsVC.primaryDisplayedTitleForTesting == "主屏会话",
              wsVC.secondaryDisplayedTitleForTesting == "就绪会话" else {
            fputs("FAIL: 24b dual terminal mount mismatch\n", stderr)
            return 1
        }

        // Swap panes: reparents termB -> primary and termA -> secondary without hiding either
        wsVC.showSplitPanes(
            primary: sModelB,
            secondary: pModelA,
            allMountedViews: [termA, termB, termC],
            quickLauncherCandidates: [],
            primaryWorkspacePath: nil,
            primaryWorkspaceDisplayName: nil,
            focusSlot: .primary
        )
        wsVC.setActivePane(.primary)
        guard !termA.isHidden,
              !termB.isHidden,
              termA.superview != nil,
              termB.superview != nil,
              termA.superview !== termB.superview,
              wsVC.isPrimaryFocusAccentVisibleForTesting,
              !wsVC.isSecondaryFocusAccentVisibleForTesting,
              wsVC.primaryDisplayedTitleForTesting == "就绪会话",
              wsVC.secondaryDisplayedTitleForTesting == "主屏会话" else {
            fputs("FAIL: 24b swap panes reparenting / focus accent mismatch\n", stderr)
            return 1
        }

        // Exit split mode: tears down secondary pane, detaches & hides secondary terminal cleanly
        wsVC.setSplitMode(false)
        guard !wsVC.isSplitModeForTesting,
              !wsVC.hasSecondaryPaneAllocatedForTesting,
              !wsVC.isPrimaryFocusAccentVisibleForTesting,
              !wsVC.isPrimaryFocusBorderVisibleForTesting,
              wsVC.splitToggleTooltipForTesting == "开启左右分屏",
              termA.isHidden,
              termA.superview == nil,
              !termB.isHidden,
              termB.superview != nil else {
            fputs("FAIL: 24b exit split teardown did not cleanly release secondary pane\n", stderr)
            return 1
        }

        // 24c. Split mode default left focus, red outer focus border overlay, and Tab focus-switch key policy
        wsVC.setSplitMode(true)
        guard wsVC.isSplitModeForTesting,
              wsVC.activePane == .primary,
              wsVC.isPrimaryFocusBorderVisibleForTesting,
              !wsVC.isSecondaryFocusBorderVisibleForTesting,
              wsVC.primaryFocusBorderWidthForTesting >= 2.0 else {
            fputs("FAIL: 24c split mode default left focus / red outer border check failed\n", stderr)
            return 1
        }
        let toggled1 = wsVC.toggleActivePane()
        guard toggled1 == .secondary,
              !wsVC.isPrimaryFocusBorderVisibleForTesting,
              wsVC.isSecondaryFocusBorderVisibleForTesting else {
            fputs("FAIL: 24c toggleActivePane primary->secondary did not move focus border\n", stderr)
            return 1
        }
        let toggled2 = wsVC.toggleActivePane()
        guard toggled2 == .primary,
              wsVC.isPrimaryFocusBorderVisibleForTesting,
              !wsVC.isSecondaryFocusBorderVisibleForTesting else {
            fputs("FAIL: 24c toggleActivePane secondary->primary did not restore focus border\n", stderr)
            return 1
        }
        guard SplitPaneFocusKeyPolicy.shouldToggleSplitPaneFocus(
                isSplitMode: true,
                keyCode: SplitPaneFocusKeyPolicy.tabKeyCode,
                modifierFlags: [],
                isEditingTextInput: false,
                hasMarkedText: false
              ),
              !SplitPaneFocusKeyPolicy.shouldToggleSplitPaneFocus(
                isSplitMode: false,
                keyCode: SplitPaneFocusKeyPolicy.tabKeyCode,
                modifierFlags: [],
                isEditingTextInput: false,
                hasMarkedText: false
              ),
              !SplitPaneFocusKeyPolicy.shouldToggleSplitPaneFocus(
                isSplitMode: true,
                keyCode: SplitPaneFocusKeyPolicy.tabKeyCode,
                modifierFlags: [.shift],
                isEditingTextInput: false,
                hasMarkedText: false
              ),
              !SplitPaneFocusKeyPolicy.shouldToggleSplitPaneFocus(
                isSplitMode: true,
                keyCode: SplitPaneFocusKeyPolicy.tabKeyCode,
                modifierFlags: [.command],
                isEditingTextInput: false,
                hasMarkedText: false
              ),
              !SplitPaneFocusKeyPolicy.shouldToggleSplitPaneFocus(
                isSplitMode: true,
                keyCode: SplitPaneFocusKeyPolicy.tabKeyCode,
                modifierFlags: [],
                isEditingTextInput: true,
                hasMarkedText: false
              ),
              !SplitPaneFocusKeyPolicy.shouldToggleSplitPaneFocus(
                isSplitMode: true,
                keyCode: SplitPaneFocusKeyPolicy.tabKeyCode,
                modifierFlags: [],
                isEditingTextInput: false,
                hasMarkedText: true
              ) else {
            fputs("FAIL: 24c SplitPaneFocusKeyPolicy Tab / Shift+Tab / IME checks failed\n", stderr)
            return 1
        }
        wsVC.setSplitMode(false)

        return 0
    }

    private static func runRoundedCardAlignmentAndChineseStatsSelfTests(baseTemp: URL) -> Int32 {
        // 25a. Chinese token counting, rates, month-day & CNY currency conventions
        guard formatCompactTokens(0) == "0",
              formatCompactTokens(850) == "850",
              formatCompactTokens(9_999) == "9,999",
              formatCompactTokens(10_000) == "1万",
              formatCompactTokens(12_500) == "1.25万",
              formatCompactTokens(64_000) == "6.4万",
              formatCompactTokens(200_000) == "20万",
              formatCompactTokens(1_254_000) == "125.4万",
              formatCompactTokens(99_999_999) == "1亿",
              formatCompactTokens(125_400_000) == "1.25亿",
              formatCompactTokens(1_250_000_000) == "12.5亿",
              formatCompactTokens(-12_500) == "-1.25万" else {
            fputs("FAIL: 25a formatCompactTokens Chinese 万/亿 formatting mismatch\n", stderr)
            return 1
        }

        guard formatChineseTokenString("64k") == "6.4万",
              formatChineseTokenString("200k") == "20万",
              formatChineseTokenString("1.0M") == "100万",
              formatChineseTokenString("1.25M") == "125万",
              formatChineseTokenString("850") == "850",
              formatChineseTokenString("") == "" else {
            fputs("FAIL: 25a formatChineseTokenString mismatch\n", stderr)
            return 1
        }

        guard formatChineseRate(85.2) == "85.2 Token/秒",
              formatChineseRate(85.2, compact: true) == "85 词/秒",
              formatChineseRate(12_500) == "1.25万 Token/秒",
              formatChineseRate(12_500, compact: true) == "1.25万/秒",
              formatChineseMonthDay("12-20") == "12月20日",
              formatChineseMonthDay("01-05") == "1月5日",
              formatCNY(0) == "¥0.00",
              formatCNY(10.0) == "¥72.50",
              formatCNY(2000.0) == "¥1.45万" else {
            fputs("FAIL: 25a Chinese rate / date / CNY formatting mismatch\n", stderr)
            return 1
        }

        // 25b. Three-column rounded card geometry & top/bottom alignment
        let wsVC = TerminalWorkspaceViewController()
        wsVC.loadView()
        wsVC.viewDidLoad()
        let defInsets = wsVC.workspaceCardInsetsForTesting
        guard wsVC.primaryPaneCornerRadiusForTesting == 8,
              defInsets.top == 10,
              defInsets.bottom == 10,
              defInsets.left == 0,
              defInsets.right == 10 else {
            fputs("FAIL: 25b default workspace card insets or corner radius mismatch\n", stderr)
            return 1
        }

        wsVC.setSidebarCollapsed(true)
        let collapsedInsets = wsVC.workspaceCardInsetsForTesting
        wsVC.setInspectorVisible(true)
        let bothOpenInsets = wsVC.workspaceCardInsetsForTesting
        wsVC.setSidebarCollapsed(false)
        let rightOpenInsets = wsVC.workspaceCardInsetsForTesting
        guard collapsedInsets.left == 10 && collapsedInsets.right == 10,
              bothOpenInsets.left == 10 && bothOpenInsets.right == 0,
              rightOpenInsets.left == 0 && rightOpenInsets.right == 0 else {
            fputs("FAIL: 25b dynamic workspace card gutter insets mismatch\n", stderr)
            return 1
        }

        let s25Agy = baseTemp.appendingPathComponent("s25-agy", isDirectory: true)
        try? FileManager.default.createDirectory(at: s25Agy, withIntermediateDirectories: true)
        let inspectorVC = RightInspectorViewController(
            state: RightInspectorState(),
            metricsStore: TokenMetricsStore(agyDirectoryOverride: s25Agy.path)
        )
        inspectorVC.loadView()
        inspectorVC.viewDidLoad()
        let rightInsets = inspectorVC.cardFrameInsetsForTesting
        guard inspectorVC.cardCornerRadiusForTesting == 8,
              rightInsets.top == 10,
              rightInsets.bottom == 10,
              rightInsets.left == 10,
              rightInsets.right == 10 else {
            fputs("FAIL: 25b RightInspectorViewController card alignment mismatch\n", stderr)
            return 1
        }

        return 0
    }

    private static func runSidebarPinnedSectionSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default
        let agyDir = baseTemp.appendingPathComponent("s26-agy", isDirectory: true)
        let dataDir = baseTemp.appendingPathComponent("s26-data", isDirectory: true)
        let wsPinURL = baseTemp.appendingPathComponent("s26-ws-pin", isDirectory: true)
        let wsPinRenamedURL = baseTemp.appendingPathComponent("s26-ws-pin-renamed", isDirectory: true)
        let wsNormalURL = baseTemp.appendingPathComponent("s26-ws-normal", isDirectory: true)
        do {
            for dir in [agyDir, dataDir, wsPinURL, wsNormalURL] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        } catch {
            fputs("FAIL: 26 dir setup error: \(error)\n", stderr)
            return 1
        }

        // 26a. Legacy UserPreferences decode & workspace pinning persistence + rename/archive sync
        let legacyJSON = #"{"theme":"claudeCode","pinnedIds":["s1"]}"#
        guard let decoded = try? JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8)),
              decoded.pinnedWorkspacePaths.isEmpty,
              decoded.pinnedCardCollapsed == false else {
            fputs("FAIL: 26a legacy UserPreferences decode mismatch for pinnedWorkspacePaths / pinnedCardCollapsed\n", stderr)
            return 1
        }

        let store = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        store.load()
        store.addCustomWorkspace(path: wsPinURL.path)
        store.addCustomWorkspace(path: wsNormalURL.path)

        store.toggleWorkspacePin(path: wsPinURL.path)
        store.setPinnedCardCollapsed(true)
        store.flushPendingWrites()

        guard store.isWorkspacePinned(wsPinURL.path),
              store.workspaceGroups.first(where: { $0.path == wsPinURL.path })?.isPinned == true,
              store.workspaceGroups.first(where: { $0.path == wsNormalURL.path })?.isPinned == false else {
            fputs("FAIL: 26a workspace pin toggle did not update WorkspaceGroup.isPinned\n", stderr)
            return 1
        }

        let reloaded = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        reloaded.load()
        guard reloaded.isWorkspacePinned(wsPinURL.path),
              reloaded.isPinnedCardCollapsed == true else {
            fputs("FAIL: 26a workspace pin or pinnedCardCollapsed did not persist across reload\n", stderr)
            return 1
        }

        // Rename migrates workspace pin cleanly
        try? fm.createDirectory(at: wsPinRenamedURL, withIntermediateDirectories: true)
        reloaded.handleWorkspaceRenamed(from: wsPinURL.path, to: wsPinRenamedURL.path)
        guard !reloaded.isWorkspacePinned(wsPinURL.path),
              reloaded.isWorkspacePinned(wsPinRenamedURL.path) else {
            fputs("FAIL: 26a handleWorkspaceRenamed did not migrate workspace pin\n", stderr)
            return 1
        }

        // Archive removes workspace pin cleanly
        _ = reloaded.archiveWorkspace(path: wsPinRenamedURL.path)
        guard !reloaded.isWorkspacePinned(wsPinRenamedURL.path) else {
            fputs("FAIL: 26a archiveWorkspace should clear workspace pin\n", stderr)
            return 1
        }

        // 26b. SidebarViewController Pinned Card rendering, workspace dedup, adaptive height & context menu
        let sidebar = SidebarViewController()
        let delegate = TestSidebarDelegate()
        sidebar.delegate = delegate
        let rootView = sidebar.view
        rootView.frame = NSRect(x: 0, y: 0, width: 270, height: 700)
        rootView.layoutSubtreeIfNeeded()

        let now = Date()
        let sPinInPinWs = SessionItem(
            id: "s26-pin-in-pin-ws", agyConversationId: "s26-pin-in-pin-ws", title: "双置顶会话",
            workspacePath: wsPinURL.path, originalWorkspacePath: wsPinURL.path,
            isWorkspaceOverridden: false, isPinned: true, stepCount: 2,
            lastModifiedAt: now, relativeTimeText: "刚刚"
        )
        let sNormalInPinWs = SessionItem(
            id: "s26-normal-in-pin-ws", agyConversationId: "s26-normal-in-pin-ws", title: "置顶区内普通会话",
            workspacePath: wsPinURL.path, originalWorkspacePath: wsPinURL.path,
            isWorkspaceOverridden: false, isPinned: false, stepCount: 1,
            lastModifiedAt: now.addingTimeInterval(-30), relativeTimeText: "1m"
        )
        let sNormal = SessionItem(
            id: "s26-normal", agyConversationId: "s26-normal", title: "普通工作区会话",
            workspacePath: wsNormalURL.path, originalWorkspacePath: wsNormalURL.path,
            isWorkspaceOverridden: false, isPinned: false, stepCount: 1,
            lastModifiedAt: now.addingTimeInterval(-60), relativeTimeText: "1m"
        )
        let sDefPin = SessionItem(
            id: "s26-def-pin", agyConversationId: "s26-def-pin", title: "置顶默认会话",
            workspacePath: nil, originalWorkspacePath: nil,
            isWorkspaceOverridden: false, isPinned: true, stepCount: 1,
            lastModifiedAt: now.addingTimeInterval(-10), relativeTimeText: "刚刚"
        )

        let unpinnedWs = WorkspaceGroup(
            path: wsNormalURL.path, name: "normal-ws", displayPath: wsNormalURL.path,
            sessions: [sNormal], isPinned: false
        )
        let pinnedWs = WorkspaceGroup(
            path: wsPinURL.path, name: "pinned-ws", displayPath: wsPinURL.path,
            sessions: [sPinInPinWs, sNormalInPinWs], isPinned: true
        )

        // Initially 0 pinned items -> compact 31pt card
        sidebar.reloadSessions(
            workspaceGroups: [unpinnedWs],
            defaultSessions: [],
            archiveFolders: [],
            unfiledArchivedSessions: [],
            selectedSessionId: nil,
            privacyState: PrivacyState(),
            activityProvider: { _ in .hibernated }
        )
        guard sidebar.pinnedOutlineViewForTesting.numberOfRows == 0,
              sidebar.pinnedCardHeightForTesting == 31 else {
            fputs("FAIL: 26b empty pinned card should stay compact 31pt with 0 rows\n", stderr)
            return 1
        }

        // Load pinned sessions (from workspace + default) AND pinned workspace simultaneously
        sidebar.reloadSessions(
            workspaceGroups: [pinnedWs, unpinnedWs],
            defaultSessions: [sDefPin],
            archiveFolders: [],
            unfiledArchivedSessions: [],
            selectedSessionId: sDefPin.id,
            privacyState: PrivacyState(),
            activityProvider: { _ in .ready }
        )
        // Pinned outline should contain: 2 root pinned sessions + 1 expanded pinned workspace + its 2 child sessions = 5 rows
        // Workspaces outline should contain ONLY unpinnedWs (1 group + 1 child = 2 rows), no duplication of pinnedWs!
        guard sidebar.pinnedOutlineViewForTesting.numberOfRows == 5,
              sidebar.workspaceOutlineViewForTesting.numberOfRows == 2,
              sidebar.pinnedCardHeightForTesting > 64 else {
            fputs("FAIL: 26b populated pinned section row count or height mismatch: pinnedRows=\(sidebar.pinnedOutlineViewForTesting.numberOfRows), wsRows=\(sidebar.workspaceOutlineViewForTesting.numberOfRows), height=\(sidebar.pinnedCardHeightForTesting)\n", stderr)
            return 1
        }

        // Collapsing Pinned Card shrinks cleanly back to 31pt
        sidebar.setPinnedCollapsedForTesting(true)
        guard sidebar.isPinnedCardCollapsedForTesting,
              sidebar.pinnedCardHeightForTesting == 31 else {
            fputs("FAIL: 26b collapsing pinned card should shrink height to 31pt\n", stderr)
            return 1
        }
        sidebar.setPinnedCollapsedForTesting(false)
        guard !sidebar.isPinnedCardCollapsedForTesting,
              sidebar.pinnedCardHeightForTesting > 64 else {
            fputs("FAIL: 26b expanding pinned card should restore content height\n", stderr)
            return 1
        }

        // Context menu shows 置顶 / 取消置顶 and 休眠 with proper enable state
        let menuUnpinned = NSMenu()
        SidebarContextMenuBuilder.buildWorkspaceMenu(
            menuUnpinned, group: unpinnedWs, privacyState: PrivacyState(),
            canHibernate: false, target: sidebar, selector: #selector(NSObject.description)
        )
        let menuPinned = NSMenu()
        SidebarContextMenuBuilder.buildWorkspaceMenu(
            menuPinned, group: pinnedWs, privacyState: PrivacyState(),
            canHibernate: true, target: sidebar, selector: #selector(NSObject.description)
        )
        let hibernateDisabledItem = menuUnpinned.items.first(where: { $0.title == "休眠" })
        let hibernateEnabledItem = menuPinned.items.first(where: { $0.title == "休眠" })
        let hibernateActionMatches: Bool
        if let box = hibernateEnabledItem?.representedObject as? SidebarMenuActionBox,
           case .hibernateWorkspace(let actionPath) = box.action {
            hibernateActionMatches = (actionPath == pinnedWs.path)
        } else {
            hibernateActionMatches = false
        }
        guard menuUnpinned.items.contains(where: { $0.title == "置顶" }),
              menuPinned.items.contains(where: { $0.title == "取消置顶" }),
              hibernateDisabledItem != nil,
              hibernateDisabledItem?.isEnabled == false,
              hibernateEnabledItem != nil,
              hibernateEnabledItem?.isEnabled == true,
              hibernateActionMatches else {
            fputs("FAIL: 26b workspace context menu missing 置顶 / 取消置顶 / 休眠 items or enable state mismatch\n", stderr)
            return 1
        }

        // Workspace hibernate targeting: selects only non-archived, non-hibernated sessions in target workspace
        let hibWs = AgyDataService.normalizeWorkspacePath(pinnedWs.path) ?? pinnedWs.path
        let otherWs = AgyDataService.normalizeWorkspacePath(unpinnedWs.path) ?? unpinnedWs.path
        let wsSessions: [SessionItem] = [
            SessionItem(id: "ws-run-1", agyConversationId: "ws-run-1", title: "Run 1", workspacePath: hibWs, originalWorkspacePath: hibWs, isWorkspaceOverridden: false, isPinned: true, stepCount: 1, lastModifiedAt: now, relativeTimeText: "刚刚", isArchived: false),
            SessionItem(id: "ws-exit-2", agyConversationId: "ws-exit-2", title: "Exit 2", workspacePath: hibWs, originalWorkspacePath: hibWs, isWorkspaceOverridden: false, isPinned: false, stepCount: 1, lastModifiedAt: now, relativeTimeText: "刚刚", isArchived: false),
            SessionItem(id: "ws-hib-3", agyConversationId: "ws-hib-3", title: "Hib 3", workspacePath: hibWs, originalWorkspacePath: hibWs, isWorkspaceOverridden: false, isPinned: false, stepCount: 1, lastModifiedAt: now, relativeTimeText: "刚刚", isArchived: false),
            SessionItem(id: "ws-arc-4", agyConversationId: "ws-arc-4", title: "Arc 4", workspacePath: hibWs, originalWorkspacePath: hibWs, isWorkspaceOverridden: false, isPinned: false, stepCount: 1, lastModifiedAt: now, relativeTimeText: "刚刚", isArchived: true),
            SessionItem(id: "other-run-5", agyConversationId: "other-run-5", title: "Other 5", workspacePath: otherWs, originalWorkspacePath: otherWs, isWorkspaceOverridden: false, isPinned: false, stepCount: 1, lastModifiedAt: now, relativeTimeText: "刚刚", isArchived: false),
        ]
        let wsHibTargets = SidebarContextMenuBuilder.hibernatableWorkspaceSessionIds(
            in: wsSessions,
            workspacePath: hibWs,
            runtimeStateProvider: { id in
                switch id {
                case "ws-run-1", "ws-arc-4", "other-run-5": return .running
                case "ws-exit-2": return .exited(1)
                default: return .hibernated
                }
            }
        )
        let hibGroupActive = WorkspaceGroup(path: hibWs, name: "hib-ws", displayPath: hibWs, sessions: [wsSessions[0], wsSessions[2]], isPinned: true)
        let hibGroupIdle = WorkspaceGroup(path: hibWs, name: "hib-ws", displayPath: hibWs, sessions: [wsSessions[2]], isPinned: true)
        guard wsHibTargets == ["ws-run-1", "ws-exit-2"],
              SidebarContextMenuBuilder.canHibernateWorkspace(hibGroupActive, activityProvider: { $0 == "ws-run-1" ? .ready : .hibernated }),
              !SidebarContextMenuBuilder.canHibernateWorkspace(hibGroupIdle, activityProvider: { _ in .hibernated }) else {
            fputs("FAIL: 26b workspace hibernate session filtering mismatch: targets=\(wsHibTargets)\n", stderr)
            return 1
        }

        return 0
    }

    private static func runTerminalFileLinkAndPreviewSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default
        let rootDir = baseTemp.appendingPathComponent("s27-files", isDirectory: true)
        let subDir = rootDir.appendingPathComponent("中文 目录", isDirectory: true)
        let swiftFile = subDir.appendingPathComponent("demo.swift")
        let mdFile = rootDir.appendingPathComponent("notes.md")
        let binFile = rootDir.appendingPathComponent("blob.bin")
        let missingFile = subDir.appendingPathComponent("missing.txt")

        do {
            try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
            let sampleCode = "line 1\n// line 2 comment\nlet answer = 42\nprint(answer)\nline 5"
            try sampleCode.write(to: swiftFile, atomically: true, encoding: .utf8)
            try "# Heading\nBody text\n".write(to: mdFile, atomically: true, encoding: .utf8)
            try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02, 0x03]).write(to: binFile)
        } catch {
            fputs("FAIL: 27 fixture setup error: \(error)\n", stderr)
            return 1
        }

        // 27a. TerminalFileLinkResolver across file://, percent-encoded CJK, #L10-L20, :line:col, relative & external URLs
        let encodedURLStr = swiftFile.absoluteString + "#L2-L3"
        let rawUTF8URLStr = "file://\(swiftFile.path)#L4"
        let colonPath = "\(swiftFile.path):3:5"
        let relativePath = "notes.md:2"

        guard case .localFile(let tEncoded) = TerminalFileLinkResolver.resolve(rawLink: encodedURLStr),
              tEncoded.fileURL.path == swiftFile.standardizedFileURL.path,
              tEncoded.lineRange == 2...3,
              tEncoded.lineBadgeText == "L2-L3",
              tEncoded.exists,
              !tEncoded.isDirectory else {
            fputs("FAIL: 27a encoded file:// URL with #L2-L3 mismatch\n", stderr)
            return 1
        }

        guard case .localFile(let tRawUTF8) = TerminalFileLinkResolver.resolve(rawLink: rawUTF8URLStr),
              tRawUTF8.fileURL.path == swiftFile.standardizedFileURL.path,
              tRawUTF8.lineRange == 4...4,
              tRawUTF8.lineBadgeText == "L4" else {
            fputs("FAIL: 27a raw UTF-8 file:// URL with #L4 mismatch\n", stderr)
            return 1
        }

        guard case .localFile(let tColon) = TerminalFileLinkResolver.resolve(rawLink: colonPath),
              tColon.fileURL.path == swiftFile.standardizedFileURL.path,
              tColon.lineRange == 3...3 else {
            fputs("FAIL: 27a absolute path with :line:col mismatch\n", stderr)
            return 1
        }

        guard case .localFile(let tRel) = TerminalFileLinkResolver.resolve(rawLink: relativePath, workingDirectory: rootDir.path),
              tRel.fileURL.path == mdFile.standardizedFileURL.path,
              tRel.lineRange == 2...2 else {
            fputs("FAIL: 27a relative path resolution mismatch\n", stderr)
            return 1
        }

        guard case .localFile(let tDir) = TerminalFileLinkResolver.resolve(rawLink: subDir.path),
              tDir.isDirectory, tDir.exists else {
            fputs("FAIL: 27a directory path resolution mismatch\n", stderr)
            return 1
        }

        guard case .localFile(let tMissing) = TerminalFileLinkResolver.resolve(rawLink: missingFile.absoluteString),
              !tMissing.exists,
              TerminalFileLinkResolver.nearestExistingDirectory(for: tMissing.fileURL)?.path == subDir.standardizedFileURL.path else {
            fputs("FAIL: 27a missing file fallback parent directory mismatch\n", stderr)
            return 1
        }

        guard case .externalURL(let extURL) = TerminalFileLinkResolver.resolve(rawLink: "https://github.com/madlunabuilder/MyAgy"),
              extURL.host == "github.com",
              TerminalFileLinkResolver.resolve(rawLink: "not-a-real-file:12") == nil else {
            fputs("FAIL: 27a external URL or non-existent plain text rejection mismatch\n", stderr)
            return 1
        }

        // 27b. MyAgyTerminalView single-click mode, OSC 8 hit-test & requestOpenLink routing
        let term = MyAgyTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        term.sessionWorkingDirectory = rootDir.path
        guard term.linkHighlightMode == .hover,
              term.linkReporting == .implicit else {
            fputs("FAIL: 27b MyAgyTerminalView linkHighlightMode/linkReporting mismatch\n", stderr)
            return 1
        }

        let osc8Sequence = "\u{1B}[34;4m\u{1B}]8;;\(encodedURLStr)\u{1B}\\demo.swift\u{1B}]8;;\u{1B}\\\u{1B}[0m"
        term.feed(text: osc8Sequence)

        // Top-left cell (col 0, row 0) corresponds to y near frame.height - 2 in AppKit coordinates
        let hitTarget = term.localFileTarget(atPoint: CGPoint(x: 6, y: term.frame.height - 4))
        guard hitTarget?.fileURL.path == swiftFile.standardizedFileURL.path,
              hitTarget?.lineRange == 2...3 else {
            fputs("FAIL: 27b OSC 8 localFileTarget hit-test mismatch: \(String(describing: hitTarget))\n", stderr)
            return 1
        }

        var openedTarget: TerminalFileLinkTarget?
        term.onOpenLocalFile = { openedTarget = $0 }
        term.requestOpenLink(source: term, link: encodedURLStr, params: [:])
        guard openedTarget == tEncoded else {
            fputs("FAIL: 27b requestOpenLink did not route to onOpenLocalFile\n", stderr)
            return 1
        }

        // 27b-2. TerminalFileLinkResolver.openWithDefaultApp opens existing files/dirs via default app and falls back to Finder
        var openedURLs: [URL] = []
        var revealedTargets: [TerminalFileLinkTarget] = []
        let okFile = TerminalFileLinkResolver.openWithDefaultApp(
            tEncoded,
            urlOpener: { openedURLs.append($0); return true },
            finderRevealer: { t, _ in revealedTargets.append(t); return true }
        )
        let okDir = TerminalFileLinkResolver.openWithDefaultApp(
            tDir,
            urlOpener: { openedURLs.append($0); return true },
            finderRevealer: { t, _ in revealedTargets.append(t); return true }
        )
        let okFallbackOnOpenFail = TerminalFileLinkResolver.openWithDefaultApp(
            tEncoded,
            urlOpener: { _ in false },
            finderRevealer: { t, _ in revealedTargets.append(t); return true }
        )
        let okMissing = TerminalFileLinkResolver.openWithDefaultApp(
            tMissing,
            urlOpener: { openedURLs.append($0); return true },
            finderRevealer: { t, _ in revealedTargets.append(t); return true }
        )
        guard okFile, okDir, okFallbackOnOpenFail, okMissing,
              openedURLs == [swiftFile.standardizedFileURL, subDir.standardizedFileURL],
              revealedTargets == [tEncoded, tMissing] else {
            fputs("FAIL: 27b-2 openWithDefaultApp routing/fallback mismatch\n", stderr)
            return 1
        }

        // 27c. FilePreviewContentLoader & FilePreviewWindowController lifecycle
        let loadedText = FilePreviewContentLoader.load(target: tEncoded)
        let loadedBin = FilePreviewContentLoader.load(
            target: TerminalFileLinkTarget(fileURL: binFile, lineRange: nil, isDirectory: false, exists: true)
        )
        let loadedMissing = FilePreviewContentLoader.load(target: tMissing)
        guard loadedText.kind == .text(lineCount: 5, truncated: false),
              loadedBin.kind == .binary,
              loadedMissing.kind == .missing else {
            fputs("FAIL: 27c FilePreviewContentLoader classification mismatch\n", stderr)
            return 1
        }

        let previewWin = FilePreviewWindowController()
        var closedFired = false
        previewWin.onWindowClosed = { closedFired = true }

        guard !previewWin.isOpen, !previewWin.hasMountedContentForTesting else {
            fputs("FAIL: 27c FilePreviewWindowController must start closed with no content\n", stderr)
            return 1
        }

        previewWin.open(
            target: tEncoded,
            theme: ThemeID.claudeCode.theme,
            terminalFont: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            relativeTo: nil,
            activateWindow: false
        )
        guard previewWin.isOpen,
              previewWin.hasMountedContentForTesting,
              previewWin.previewKindForTesting == .text(lineCount: 5, truncated: false),
              previewWin.highlightedLineRangeForTesting == 2...3 else {
            fputs("FAIL: 27c FilePreviewWindowController open text preview mismatch\n", stderr)
            return 1
        }

        previewWin.closePreview()
        guard !previewWin.isOpen,
              !previewWin.hasMountedContentForTesting,
              closedFired else {
            fputs("FAIL: 27c FilePreviewWindowController close must tear down content and notify\n", stderr)
            return 1
        }

        return 0
    }

    private static func runCustomDisplayNameSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default
        let agyDir = baseTemp.appendingPathComponent("s28-agy", isDirectory: true)
        let dataDir = baseTemp.appendingPathComponent("s28-data", isDirectory: true)
        do {
            try fm.createDirectory(at: agyDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        } catch {
            fputs("FAIL: 28 dir setup error: \(error)\n", stderr)
            return 1
        }

        // 28a. Legacy UserPreferences decode & customDisplayName persistence + fallback
        let legacyJSON = #"{"theme":"claudeCode"}"#
        guard let decoded = try? JSONDecoder().decode(UserPreferences.self, from: Data(legacyJSON.utf8)),
              decoded.customDisplayName == nil else {
            fputs("FAIL: 28a legacy UserPreferences decode should default customDisplayName to nil\n", stderr)
            return 1
        }

        let store = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        store.load()
        guard store.customDisplayName == nil,
              store.effectiveDisplayName(fallbackAccountName: "bg_account") == "bg_account",
              store.effectiveDisplayName(fallbackAccountName: nil) == nil else {
            fputs("FAIL: 28a fallback to background account name mismatch\n", stderr)
            return 1
        }

        store.setCustomDisplayName("  月下客  ")
        store.flushPendingWrites()
        guard store.customDisplayName == "月下客",
              store.effectiveDisplayName(fallbackAccountName: "bg_account") == "月下客" else {
            fputs("FAIL: 28a customDisplayName override mismatch\n", stderr)
            return 1
        }

        let reloaded = SessionStore(dataDirectoryOverride: dataDir.path, agyDirectoryOverride: agyDir.path)
        reloaded.load()
        guard reloaded.customDisplayName == "月下客",
              reloaded.effectiveDisplayName(fallbackAccountName: "bg_account") == "月下客" else {
            fputs("FAIL: 28a customDisplayName did not persist across reload\n", stderr)
            return 1
        }

        // Welcome greeting uses customDisplayName when visible, hides under privacy mode
        let morningUTC = Date(timeIntervalSince1970: 1_766_019_600) // 09:00 Asia/Shanghai
        guard WelcomeGreetingFormatter.headline(accountName: reloaded.effectiveDisplayName(fallbackAccountName: "bg_account"), isPrivate: false, date: morningUTC) == "早上好，月下客",
              WelcomeGreetingFormatter.headline(accountName: reloaded.effectiveDisplayName(fallbackAccountName: "bg_account"), isPrivate: true, date: morningUTC) == "早上好" else {
            fputs("FAIL: 28a WelcomeGreetingFormatter did not reflect customDisplayName\n", stderr)
            return 1
        }

        // Clearing customDisplayName restores fallback to background account name
        reloaded.setCustomDisplayName("   ")
        reloaded.flushPendingWrites()
        guard reloaded.customDisplayName == nil,
              reloaded.effectiveDisplayName(fallbackAccountName: "bg_account") == "bg_account" else {
            fputs("FAIL: 28a clearing customDisplayName did not fallback to background account\n", stderr)
            return 1
        }

        // 28b. Sidebar avatar (zero hover/icon swap, single-click NSButton) + inline edit with confirm/cancel & Return/Esc
        let sidebar = SidebarViewController()
        let delegate = TestSidebarDelegate()
        sidebar.delegate = delegate
        let hostWindow = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 270, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        hostWindow.contentViewController = sidebar
        hostWindow.layoutIfNeeded()
        sidebar.updateAccount(name: "bg_account", customName: nil)
        guard sidebar.displayedAccountNameForTesting == "bg_account",
              sidebar.accountAvatarTooltipForTesting == "点击编辑显示名称",
              sidebar.accountAvatarHasZeroSubviewsForTesting,
              sidebar.accountAvatarHitTestReturnsSelfForTesting,
              !sidebar.isEditingAccountNameForTesting,
              !sidebar.accountNameConfirmButtonVisibleForTesting,
              !sidebar.accountNameCancelButtonVisibleForTesting,
              sidebar.accountPrivacyButtonVisibleForTesting else {
            fputs("FAIL: 28b initial sidebar avatar/name state mismatch\n", stderr)
            return 1
        }

        // Single click enters edit mode immediately, reveals confirm/cancel buttons, hides privacy button, focuses field
        sidebar.clickAccountAvatarForTesting()
        guard sidebar.isEditingAccountNameForTesting,
              sidebar.isTextInputFocused,
              sidebar.isAccountNameEditFieldFocusedForTesting,
              sidebar.accountNameConfirmButtonVisibleForTesting,
              sidebar.accountNameCancelButtonVisibleForTesting,
              !sidebar.accountPrivacyButtonVisibleForTesting,
              sidebar.accountAvatarTooltipForTesting == "点击编辑显示名称" else {
            fputs("FAIL: 28b single click on avatar did not activate & focus inline editor\n", stderr)
            return 1
        }

        // Pressing Return commits live field editor text and exits edit mode
        sidebar.setAccountNameEditTextForTesting("回车昵称")
        guard sidebar.sendReturnKeyToAccountNameEditForTesting(),
              !sidebar.isEditingAccountNameForTesting,
              delegate.committedCustomNames == ["回车昵称"],
              !sidebar.accountNameConfirmButtonVisibleForTesting,
              !sidebar.accountNameCancelButtonVisibleForTesting,
              sidebar.accountPrivacyButtonVisibleForTesting else {
            fputs("FAIL: 28b Return key did not commit live edited account name\n", stderr)
            return 1
        }

        // Clicking confirm (checkmark) button commits live text
        sidebar.clickAccountAvatarForTesting()
        sidebar.setAccountNameEditTextForTesting("按钮昵称")
        sidebar.clickAccountNameConfirmForTesting()
        guard !sidebar.isEditingAccountNameForTesting,
              delegate.committedCustomNames == ["回车昵称", "按钮昵称"],
              sidebar.accountPrivacyButtonVisibleForTesting else {
            fputs("FAIL: 28b confirm button did not commit edited account name\n", stderr)
            return 1
        }

        // Clicking cancel (xmark) button discards changes without committing
        sidebar.clickAccountAvatarForTesting()
        sidebar.setAccountNameEditTextForTesting("不应该保存")
        sidebar.clickAccountNameCancelForTesting()
        guard !sidebar.isEditingAccountNameForTesting,
              delegate.committedCustomNames == ["回车昵称", "按钮昵称"],
              delegate.cancelledCustomNameCount == 1,
              sidebar.accountPrivacyButtonVisibleForTesting else {
            fputs("FAIL: 28b cancel button should discard changes without committing\n", stderr)
            return 1
        }

        // Pressing Escape discards changes without committing
        sidebar.clickAccountAvatarForTesting()
        sidebar.setAccountNameEditTextForTesting("按Esc取消")
        guard sidebar.sendEscapeKeyToAccountNameEditForTesting(),
              !sidebar.isEditingAccountNameForTesting,
              delegate.committedCustomNames == ["回车昵称", "按钮昵称"],
              delegate.cancelledCustomNameCount == 2 else {
            fputs("FAIL: 28b Escape key should discard changes without committing\n", stderr)
            return 1
        }

        hostWindow.orderOut(nil)
        hostWindow.contentViewController = nil

        return 0
    }

    private static func runCloudSessionsSelfTests(baseTemp: URL) -> Int32 {
        let fm = FileManager.default
        let agyDir = baseTemp.appendingPathComponent("s29-agy", isDirectory: true)
        let dataDir = baseTemp.appendingPathComponent("s29-data", isDirectory: true)
        do {
            try fm.createDirectory(at: agyDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        } catch {
            fputs("FAIL: 29 fixture setup error: \(error)\n", stderr)
            return 1
        }

        let store = SessionStore(
            dataDirectoryOverride: dataDir.path,
            agyDirectoryOverride: agyDir.path
        )
        store.loadPreferencesOnly()

        // 29a. Cloud projects, sessions, launch env, statusline cloud-* ID binding & persistence
        let sDefault = store.createCloudSession(projectName: nil, launchMode: .session, title: "默认云任务")
        let sProj = store.createCloudSession(projectName: "Backend Cloud", launchMode: .session, title: "接口重构")
        let sNewProj = store.createCloudSession(projectName: nil, launchMode: .newProject, title: "新建项目任务")
        let sAgentView = store.ensureCloudAgentViewSession()

        guard sDefault.isCloud,
              sProj.isCloud,
              sProj.cloudProjectName == "Backend Cloud",
              sNewProj.cloudLaunchMode == .newProject,
              sAgentView.id == CloudSessionRecord.agentViewSessionId,
              sAgentView.cloudLaunchMode == .agentView,
              store.cloudProjectGroups.count == 2,
              store.cloudProjectGroups[0].isDefaultProject,
              store.cloudProjectGroups[1].name == "Backend Cloud",
              store.workspaceGroups.isEmpty,
              store.defaultWorkspaceSessions.isEmpty else {
            fputs("FAIL: 29a cloud session creation/grouping mismatch\n", stderr)
            return 1
        }

        // Verify TerminalSessionManager.cloudLaunchEnvironment across all launch modes
        let envDefault = TerminalSessionManager.cloudLaunchEnvironment(for: sDefault)
        let envProj = TerminalSessionManager.cloudLaunchEnvironment(for: sProj)
        let envNewProj = TerminalSessionManager.cloudLaunchEnvironment(for: sNewProj)
        let envAgentView = TerminalSessionManager.cloudLaunchEnvironment(for: sAgentView)
        let localSample = SessionItem(
            id: "local-1",
            agyConversationId: "local-1",
            title: "Local",
            workspacePath: "/tmp/local",
            originalWorkspacePath: "/tmp/local",
            isWorkspaceOverridden: false,
            isPinned: false,
            stepCount: 1,
            lastModifiedAt: Date(),
            relativeTimeText: "刚刚"
        )
        let envLocal = TerminalSessionManager.cloudLaunchEnvironment(for: localSample)
        guard envDefault == ["MYAGY_REMOTE_AGENT": "1"],
              envProj == ["MYAGY_REMOTE_AGENT": "1", "MYAGY_CLOUD_PROJECT": "Backend Cloud"],
              envNewProj == ["MYAGY_REMOTE_AGENT": "1", "MYAGY_CLOUD_NEW_PROJECT": "1"],
              envAgentView == ["MYAGY_REMOTE_AGENT": "1", "MYAGY_AGENTVIEW": "1"],
              envLocal.isEmpty else {
            fputs("FAIL: 29a cloudLaunchEnvironment mismatch\n", stderr)
            return 1
        }

        // Verify PendingSessionMapReader supports cloud-* IDs and bindCloudConversationId flips .newProject -> .session
        let mapDir = StatuslineIPCPolicy.resolveStatuslineCacheDirectory(dataDirectoryOverride: dataDir.path)
            .appendingPathComponent("pending_map", isDirectory: true)
        do {
            try fm.createDirectory(at: mapDir, withIntermediateDirectories: true)
            let mapJSON = #"{"conversation_id":"cloud-conv-xyz-123","model_id":"gemini-4-neon-high","model_name":"Gemini Neon"}"#
            try mapJSON.write(to: mapDir.appendingPathComponent("\(sNewProj.id).json"), atomically: true, encoding: .utf8)
        } catch {
            fputs("FAIL: 29a write cloud pending_map error: \(error)\n", stderr)
            return 1
        }
        guard let mappedEntry = PendingSessionMapReader.entry(forPendingId: sNewProj.id, cacheDirectoryOverride: dataDir.path),
              mappedEntry.conversationId == "cloud-conv-xyz-123",
              mappedEntry.modelId == "gemini-4-neon-high" else {
            fputs("FAIL: 29a PendingSessionMapReader did not read cloud-* entry\n", stderr)
            return 1
        }
        guard store.bindCloudConversationId(
            sessionId: sNewProj.id,
            conversationId: mappedEntry.conversationId,
            modelId: mappedEntry.modelId
        ) else {
            fputs("FAIL: 29a bindCloudConversationId returned false\n", stderr)
            return 1
        }
        guard let boundSession = store.session(withId: sNewProj.id),
              boundSession.agyConversationId == "cloud-conv-xyz-123",
              boundSession.cloudLaunchMode == .session,
              TerminalSessionManager.cloudLaunchEnvironment(for: boundSession) == ["MYAGY_REMOTE_AGENT": "1"] else {
            fputs("FAIL: 29a bound cloud session did not transition out of .newProject\n", stderr)
            return 1
        }

        // Pin, rename project, toggle cloud project privacy & persist across reload
        store.togglePin(id: sProj.id)
        store.renameSession(id: sDefault.id, newTitle: "云端热修")
        guard store.renameCloudProject(oldName: "Backend Cloud", newName: "API Cloud") else {
            fputs("FAIL: 29a renameCloudProject failed\n", stderr)
            return 1
        }
        store.toggleCloudProjectPrivacy(key: "API Cloud")
        store.setCloudCardCollapsed(true)
        store.setCollapsedCloudProjectKeys(["API Cloud"])

        let reloaded = SessionStore(
            dataDirectoryOverride: dataDir.path,
            agyDirectoryOverride: agyDir.path
        )
        reloaded.loadPreferencesOnly()
        guard reloaded.isCloudCardCollapsed,
              reloaded.collapsedCloudProjectKeys == ["API Cloud"],
              reloaded.isCloudProjectPrivate("API Cloud"),
              let reloadedProjSession = reloaded.session(withId: sProj.id),
              reloadedProjSession.cloudProjectName == "API Cloud",
              reloadedProjSession.isPinned,
              reloaded.isSessionPrivate(reloadedProjSession),
              reloaded.sessionInheritedPrivacyReason(reloadedProjSession) == .cloudProject,
              reloaded.session(withId: sDefault.id)?.title == "云端热修",
              reloaded.session(withId: sNewProj.id)?.agyConversationId == "cloud-conv-xyz-123" else {
            fputs("FAIL: 29a cloud preferences reload persistence mismatch\n", stderr)
            return 1
        }

        // 29b. SidebarSessionQuery includes non-private cloud sessions and strictly excludes private cloud projects from search
        let cloudSearchMatch = SidebarSessionQuery.filter(
            workspaceGroups: [],
            defaultSessions: [],
            archiveFolders: [],
            unfiledArchivedSessions: [],
            cloudProjectGroups: reloaded.cloudProjectGroups,
            filter: .all,
            searchQuery: "云端热修",
            privacyState: reloaded.privacyState,
            activityProvider: { _ in .ready }
        )
        let privateCloudSearch = SidebarSessionQuery.filter(
            workspaceGroups: [],
            defaultSessions: [],
            archiveFolders: [],
            unfiledArchivedSessions: [],
            cloudProjectGroups: reloaded.cloudProjectGroups,
            filter: .all,
            searchQuery: "接口重构",
            privacyState: reloaded.privacyState,
            activityProvider: { _ in .ready }
        )
        guard cloudSearchMatch.count == 1,
              cloudSearchMatch[0].session.id == sDefault.id,
              privateCloudSearch.isEmpty else {
            fputs("FAIL: 29b cloud search inclusion/privacy exclusion mismatch\n", stderr)
            return 1
        }

        // 29c. Cloud context menus & batch hibernate filtering
        let projGroup = reloaded.cloudProjectGroups.first(where: { $0.name == "API Cloud" })!
        let menuTarget = NSObject()
        let projMenu = NSMenu()
        SidebarContextMenuBuilder.buildCloudProjectMenu(
            projMenu,
            group: projGroup,
            privacyState: reloaded.privacyState,
            canHibernate: true,
            target: menuTarget,
            selector: #selector(NSObject.description)
        )
        let sessionMenu = NSMenu()
        SidebarContextMenuBuilder.buildSessionMenu(
            sessionMenu,
            session: reloaded.session(withId: sNewProj.id)!,
            activity: .ready,
            archiveFolderGroups: [],
            privacyState: reloaded.privacyState,
            target: menuTarget,
            selector: #selector(NSObject.description)
        )
        let hibCloudIds = SidebarContextMenuBuilder.hibernatableCloudProjectSessionIds(
            in: reloaded.allSessions,
            projectKey: CloudSessionRecord.defaultProjectKey,
            runtimeStateProvider: { id in id == sDefault.id ? .running : .hibernated }
        )
        guard projMenu.items.contains(where: { $0.title == "在此项目新建云端会话" }),
              projMenu.items.contains(where: { $0.title == "休眠" && $0.isEnabled }),
              projMenu.items.contains(where: { $0.title == "重命名项目…" }),
              sessionMenu.items.contains(where: { $0.title == "复制云端会话 ID" && $0.isEnabled }),
              sessionMenu.items.contains(where: { $0.title == "从列表移除…" }),
              !sessionMenu.items.contains(where: { $0.title == "删除…" }),
              hibCloudIds == [sDefault.id] else {
            fputs("FAIL: 29c cloud context menu or hibernate target mismatch\n", stderr)
            return 1
        }

        // 29d. Sidebar cloud card placement (below pinnedCard, above workspacesCard) & collapse height
        let sidebar = SidebarViewController()
        let delegate = TestSidebarDelegate()
        sidebar.delegate = delegate
        let rootView = sidebar.view
        rootView.frame = NSRect(x: 0, y: 0, width: 270, height: 760)
        rootView.layoutSubtreeIfNeeded()

        sidebar.reloadSessions(
            workspaceGroups: [],
            defaultSessions: [],
            archiveFolders: [],
            unfiledArchivedSessions: [],
            cloudProjects: reloaded.cloudProjectGroups,
            cloudAgentViewSession: sAgentView,
            selectedSessionId: sDefault.id,
            privacyState: reloaded.privacyState,
            activityProvider: { _ in .ready }
        )
        rootView.layoutSubtreeIfNeeded()

        // AppKit non-flipped y increases upwards: pinnedCard > cloudCard > workspacesCard
        guard sidebar.pinnedCardFrameForTesting.minY > sidebar.cloudCardFrameForTesting.minY,
              sidebar.cloudCardFrameForTesting.minY > sidebar.workspacesCardFrameForTesting.minY,
              sidebar.cloudCardHeightForTesting >= 64,
              sidebar.cloudOutlineViewForTesting.numberOfRows >= 3,
              sidebar.pinnedOutlineViewForTesting.numberOfRows == 1 else {
            fputs("FAIL: 29d sidebar cloud card placement/rows mismatch\n", stderr)
            return 1
        }

        sidebar.setCloudCollapsedForTesting(true)
        rootView.layoutSubtreeIfNeeded()
        guard sidebar.isCloudCardCollapsedForTesting,
              abs(sidebar.cloudCardHeightForTesting - 31) < 1 else {
            fputs("FAIL: 29d collapsing cloud card should shrink height to 31pt\n", stderr)
            return 1
        }

        // Remove cloud project cleans up project and child sessions
        let removedIds = reloaded.removeCloudProject(key: "API Cloud")
        guard removedIds == [sProj.id],
              reloaded.session(withId: sProj.id) == nil,
              !reloaded.cloudProjectGroups.contains(where: { $0.name == "API Cloud" }) else {
            fputs("FAIL: 29d removeCloudProject cleanup mismatch\n", stderr)
            return 1
        }

        return 0
    }
}
