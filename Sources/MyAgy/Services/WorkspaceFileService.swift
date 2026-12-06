import Foundation

enum WorkspaceFileError: LocalizedError, Equatable {
    case protectedPath(String)
    case invalidName(String)
    case sourceNotFound(String)
    case notADirectory(String)
    case targetAlreadyExists(String)
    case fileSystemError(String)

    var errorDescription: String? {
        switch self {
        case .protectedPath(let path):
            return "受保护的系统或用户目录不允许直接修改或删除：\(SessionItem.abbreviatePath(path))"
        case .invalidName(let reason):
            return reason
        case .sourceNotFound(let path):
            return "本地文件夹不存在：\(SessionItem.abbreviatePath(path))"
        case .notADirectory(let path):
            return "目标路径不是文件夹：\(SessionItem.abbreviatePath(path))"
        case .targetAlreadyExists(let name):
            return "同目录下已存在名为「\(name)」的文件或文件夹。"
        case .fileSystemError(let msg):
            return msg
        }
    }
}

enum WorkspaceFileService {
    private static let protectedPathsLowercased: Set<String> = {
        let home = URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.path).standardizedFileURL.path
        let raw: [String] = [
            "/",
            home,
            home + "/Desktop",
            home + "/Documents",
            home + "/Downloads",
            home + "/Library",
            home + "/Applications",
            home + "/Movies",
            home + "/Music",
            home + "/Pictures",
            "/Applications",
            "/System",
            "/Users",
            "/Library",
            "/Volumes",
            "/tmp",
            "/private",
            "/private/tmp",
            "/var",
            "/private/var",
            "/bin",
            "/sbin",
            "/usr",
            "/etc",
            "/opt",
        ]
        return Set(raw.map { $0.lowercased() })
    }()

    static func isProtectedPath(_ rawPath: String) -> Bool {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let standardizedURL = URL(fileURLWithPath: trimmed).standardizedFileURL
        let standardized = standardizedURL.path.lowercased()
        if protectedPathsLowercased.contains(standardized) {
            return true
        }
        let resolved = standardizedURL.resolvingSymlinksInPath().path.lowercased()
        return protectedPathsLowercased.contains(resolved)
    }

    static func directoryExists(at path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    static func validateNewFolderName(_ rawName: String) -> Result<String, WorkspaceFileError> {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .failure(.invalidName("文件夹名称不能为空。"))
        }
        if trimmed == "." || trimmed == ".." {
            return .failure(.invalidName("文件夹名称不能为「.」或「..」。"))
        }
        if trimmed.contains("/") || trimmed.contains(":") || trimmed.contains("\0") {
            return .failure(.invalidName("文件夹名称不能包含「/」或「:」。"))
        }
        return .success(trimmed)
    }

    static func renameDirectory(at oldPath: String, toNewName rawName: String) -> Result<String, WorkspaceFileError> {
        guard !isProtectedPath(oldPath) else {
            return .failure(.protectedPath(oldPath))
        }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: oldPath, isDirectory: &isDir) else {
            return .failure(.sourceNotFound(oldPath))
        }
        guard isDir.boolValue else {
            return .failure(.notADirectory(oldPath))
        }

        let validName: String
        switch validateNewFolderName(rawName) {
        case .success(let name):
            validName = name
        case .failure(let err):
            return .failure(err)
        }

        let oldURL = URL(fileURLWithPath: oldPath).standardizedFileURL
        let newURL = oldURL.deletingLastPathComponent().appendingPathComponent(validName).standardizedFileURL

        if newURL.path == oldURL.path {
            return .success(AgyDataService.normalizeWorkspacePath(oldURL.path) ?? oldURL.path)
        }

        if isProtectedPath(newURL.path) {
            return .failure(.protectedPath(newURL.path))
        }

        let isCaseOnlyRename = (oldURL.path.lowercased() == newURL.path.lowercased())
        if !isCaseOnlyRename && fm.fileExists(atPath: newURL.path) {
            return .failure(.targetAlreadyExists(validName))
        }

        do {
            try fm.moveItem(at: oldURL, to: newURL)
            let normalized = AgyDataService.normalizeWorkspacePath(newURL.path) ?? newURL.path
            return .success(normalized)
        } catch {
            return .failure(.fileSystemError(error.localizedDescription))
        }
    }

    static func deleteDirectory(at path: String, useTrash: Bool = true) -> Result<Bool, WorkspaceFileError> {
        guard !isProtectedPath(path) else {
            return .failure(.protectedPath(path))
        }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else {
            return .success(false)
        }
        guard isDir.boolValue else {
            return .failure(.notADirectory(path))
        }

        let url = URL(fileURLWithPath: path).standardizedFileURL
        do {
            if useTrash {
                try fm.trashItem(at: url, resultingItemURL: nil)
            } else {
                try fm.removeItem(at: url)
            }
            return .success(true)
        } catch {
            return .failure(.fileSystemError(error.localizedDescription))
        }
    }
}
