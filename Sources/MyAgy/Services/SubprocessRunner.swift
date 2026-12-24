import Darwin
import Foundation

/// Shared, thread-safe subprocess runner with bounded timeouts, SIGTERM->SIGKILL escalation,
/// and lock-protected pipe capture (preventing Swift `Data` race conditions if a grandchild inherits FDs).
enum SubprocessRunner {
    struct Output {
        let terminationStatus: Int32
        let stdoutData: Data
        let timedOut: Bool
    }

    static let cachedHomePath = FileManager.default.homeDirectoryForCurrentUser.path

    static func resolveAgyExecutablePath(fileManager: FileManager = .default) -> String? {
        var candidates = [
            "\(cachedHomePath)/.local/bin/agy",
            "\(cachedHomePath)/.antigravity/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "\(cachedHomePath)/.npm-global/bin/agy",
            "\(cachedHomePath)/.volta/bin/agy",
        ]
        if let envPath = ProcessInfo.processInfo.environment["PATH"], !envPath.isEmpty {
            for dir in envPath.split(separator: ":") where !dir.isEmpty {
                let candidate = "\(dir)/agy"
                if !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }
        return candidates.first(where: { fileManager.isExecutableFile(atPath: $0) })
    }

    static func augmentedEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base
        let preferredDirs = [
            "\(cachedHomePath)/.local/bin",
            "\(cachedHomePath)/.antigravity/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
        let existing = (env["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        var merged: [String] = []
        var seen: Set<String> = []
        for dir in preferredDirs + existing {
            if seen.insert(dir).inserted {
                merged.append(dir)
            }
        }
        if !seen.contains("/usr/bin") { merged.append("/usr/bin") }
        if !seen.contains("/bin") { merged.append("/bin") }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }

    static func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        stdinData: Data? = nil,
        mergeStderrIntoStdout: Bool = true,
        timeout: TimeInterval,
        gracePeriod: TimeInterval = 1.0
    ) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }

        let inPipe: Pipe? = (stdinData != nil) ? Pipe() : nil
        if let inPipe {
            process.standardInput = inPipe
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = mergeStderrIntoStdout ? outPipe : FileHandle.nullDevice

        let sem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            sem.signal()
        }

        do {
            try process.run()
        } catch {
            try? inPipe?.fileHandleForWriting.close()
            try? inPipe?.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            throw error
        }

        // Parent no longer writes to stdout/stderr pipe; closing write end lets EOF propagate cleanly.
        try? outPipe.fileHandleForWriting.close()
        try? inPipe?.fileHandleForReading.close()

        let box = LockedDataBox()
        let readGroup = DispatchGroup()
        let readHandle = outPipe.fileHandleForReading
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let captured = (try? readHandle.readToEnd()) ?? Data()
            box.set(captured)
            try? readHandle.close()
            readGroup.leave()
        }

        if let stdinData, let inPipe {
            if !stdinData.isEmpty {
                try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
            }
            try? inPipe.fileHandleForWriting.close()
        }

        let timedOut = (sem.wait(timeout: .now() + timeout) == .timedOut)
        if timedOut {
            process.terminate()
            if sem.wait(timeout: .now() + gracePeriod) == .timedOut, process.isRunning {
                _ = kill(process.processIdentifier, SIGKILL)
                _ = sem.wait(timeout: .now() + 0.5)
            }
        }

        let drainWait: TimeInterval = timedOut ? 0.15 : 0.5
        if readGroup.wait(timeout: .now() + drainWait) == .timedOut {
            // A pipe-inheriting grandchild is still holding stdout open: close our read FD so we don't leak or hang.
            try? readHandle.close()
        }

        return Output(
            terminationStatus: timedOut ? -1 : process.terminationStatus,
            stdoutData: box.snapshot(),
            timedOut: timedOut
        )
    }

    private final class LockedDataBox {
        private let lock = NSLock()
        private var data = Data()

        func set(_ newData: Data) {
            lock.lock()
            data = newData
            lock.unlock()
        }

        func snapshot() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }
}
