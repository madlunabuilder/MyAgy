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
        let candidates = [
            "\(cachedHomePath)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        return candidates.first(where: { fileManager.isExecutableFile(atPath: $0) })
    }

    static func augmentedEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base
        let localBin = "\(cachedHomePath)/.local/bin"
        let currentPath = env["PATH"] ?? ""
        if currentPath.isEmpty {
            env["PATH"] = "\(localBin):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        } else if !currentPath.split(separator: ":").contains(Substring(localBin)) {
            env["PATH"] = "\(localBin):\(currentPath)"
        }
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
