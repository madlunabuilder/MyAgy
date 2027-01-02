import Foundation

enum SessionRuntimeState: Equatable {
    case hibernated
    case running
    case exited(Int32?)

    var label: String {
        switch self {
        case .hibernated:
            return "未打开"
        case .running:
            return "运行中"
        case .exited(let code):
            if let code {
                return "已结束(\(code))"
            }
            return "已结束"
        }
    }

    var symbol: String {
        switch self {
        case .hibernated:
            return "○"
        case .running:
            return "●"
        case .exited:
            return "◌"
        }
    }
}

enum SessionActivity: Equatable {
    case generating
    case waiting
    case ready
    case hibernated
    case exited(Int32?)

    var label: String {
        switch self {
        case .generating:
            return "生成中"
        case .waiting:
            return "等待任务中"
        case .ready:
            return "就绪 · 等待输入"
        case .hibernated:
            return "已休眠"
        case .exited(let code):
            if let code {
                return "已退出(\(code))"
            }
            return "已退出"
        }
    }
}

enum CloudLaunchMode: String, Codable, Equatable {
    case session
    case newProject
    case agentView
}

struct CloudSessionRecord: Codable, Equatable, Identifiable {
    static let defaultProjectKey = ""
    static let defaultProjectDisplayName = "默认云端项目"
    static let agentViewSessionId = "cloud-agentview"

    var id: String
    var title: String
    var projectName: String?
    var conversationId: String?
    var launchMode: CloudLaunchMode = .session
    var createdAt: Double
    var lastModifiedAt: Double

    var projectKey: String {
        Self.normalizeProjectName(projectName) ?? Self.defaultProjectKey
    }

    static func normalizeProjectName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    enum CodingKeys: String, CodingKey {
        case id, title, projectName, conversationId, launchMode, createdAt, lastModifiedAt
    }

    init(
        id: String,
        title: String,
        projectName: String? = nil,
        conversationId: String? = nil,
        launchMode: CloudLaunchMode = .session,
        createdAt: Double,
        lastModifiedAt: Double
    ) {
        self.id = id
        self.title = title
        self.projectName = Self.normalizeProjectName(projectName)
        let cleanCid = conversationId?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.conversationId = (cleanCid?.isEmpty == false) ? cleanCid : nil
        self.launchMode = launchMode
        self.createdAt = createdAt
        self.lastModifiedAt = lastModifiedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decode(String.self, forKey: .title)) ?? "云端会话"
        projectName = Self.normalizeProjectName(try? c.decodeIfPresent(String.self, forKey: .projectName))
        let rawCid = try? c.decodeIfPresent(String.self, forKey: .conversationId)
        let cleanCid = rawCid?.trimmingCharacters(in: .whitespacesAndNewlines)
        conversationId = (cleanCid?.isEmpty == false) ? cleanCid : nil
        launchMode = (try? c.decodeIfPresent(CloudLaunchMode.self, forKey: .launchMode)) ?? .session
        createdAt = (try? c.decode(Double.self, forKey: .createdAt)) ?? Date().timeIntervalSince1970
        lastModifiedAt = (try? c.decode(Double.self, forKey: .lastModifiedAt)) ?? createdAt
    }
}

struct CloudProjectGroup: Identifiable, Equatable {
    var key: String
    var name: String
    var projectName: String?
    var sessions: [SessionItem]

    var id: String { key }
    var isDefaultProject: Bool { projectName == nil }
}

struct SessionItem: Identifiable, Equatable {
    var id: String
    var agyConversationId: String?
    var title: String
    var workspacePath: String?
    var originalWorkspacePath: String?
    var isWorkspaceOverridden: Bool
    var isPinned: Bool
    var stepCount: Int
    var lastModifiedAt: Date
    var relativeTimeText: String
    var isArchived: Bool = false
    var isWaitingForBackgroundTask: Bool = false
    var isCloud: Bool = false
    var cloudProjectName: String? = nil
    var cloudLaunchMode: CloudLaunchMode? = nil

    private static let cachedHomePath = FileManager.default.homeDirectoryForCurrentUser.path
    private static let cachedHomePrefix = cachedHomePath + "/"

    var cloudProjectKey: String {
        CloudSessionRecord.normalizeProjectName(cloudProjectName) ?? CloudSessionRecord.defaultProjectKey
    }

    var effectiveWorkingDirectory: String {
        workspacePath ?? Self.cachedHomePath
    }

    var displayPath: String {
        if isCloud {
            if cloudLaunchMode == .agentView {
                return "☁️ 云端总览 · agy agentview --remote-agent"
            }
            if let project = CloudSessionRecord.normalizeProjectName(cloudProjectName) {
                if let cid = agyConversationId, !cid.isEmpty {
                    return "☁️ \(project) · \(cid.prefix(8))"
                }
                return "☁️ 云端项目 · \(project)"
            }
            if let cid = agyConversationId, !cid.isEmpty {
                return "☁️ 默认云端项目 · \(cid.prefix(8))"
            }
            return "☁️ 默认云端项目"
        }
        guard let workspacePath else {
            return "未绑定目录"
        }
        return Self.abbreviatePath(workspacePath)
    }

    static func abbreviatePath(_ path: String) -> String {
        if path == cachedHomePath {
            return "~"
        }
        if path.hasPrefix(cachedHomePrefix) {
            return "~" + path.dropFirst(cachedHomePath.count)
        }
        return path
    }

    private static let dateFormatterLock = NSLock()
    private static let shortMonthDayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "MM-dd"
        return df
    }()
    private static let fullDateTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df
    }()

    static func relativeText(for date: Date, now: Date = Date()) -> String {
        guard date.timeIntervalSince1970 > 0 else { return "" }
        let diff = now.timeIntervalSince(date)
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(Int(diff / 60))分钟前" }
        if diff < 86400 { return "\(Int(diff / 3600))小时前" }
        if diff < 86400 * 7 { return "\(Int(diff / 86400))天前" }
        dateFormatterLock.lock()
        defer { dateFormatterLock.unlock() }
        return shortMonthDayFormatter.string(from: date)
    }

    static func fullDateTimeText(for date: Date) -> String {
        guard date.timeIntervalSince1970 > 0 else { return "" }
        dateFormatterLock.lock()
        defer { dateFormatterLock.unlock() }
        return fullDateTimeFormatter.string(from: date)
    }
}

struct WorkspaceGroup: Identifiable, Equatable {
    var path: String
    var name: String
    var displayPath: String
    var sessions: [SessionItem]
    var isPinned: Bool = false

    var id: String { path }
}

struct ArchiveFolder: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var createdAt: Double
    var sourceWorkspacePath: String?

    enum CodingKeys: String, CodingKey {
        case id, name, createdAt, sourceWorkspacePath
    }

    init(id: String, name: String, createdAt: Double, sourceWorkspacePath: String? = nil) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.sourceWorkspacePath = sourceWorkspacePath.flatMap { AgyDataService.normalizeWorkspacePath($0) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        createdAt = try c.decode(Double.self, forKey: .createdAt)
        let rawSource = try? c.decodeIfPresent(String.self, forKey: .sourceWorkspacePath)
        sourceWorkspacePath = rawSource.flatMap { AgyDataService.normalizeWorkspacePath($0) }
    }
}

struct ArchiveFolderGroup: Equatable, Identifiable {
    var folder: ArchiveFolder
    var sessions: [SessionItem]

    var id: String { folder.id }
}
