import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct SetupProgress: Equatable {
    var fraction: Double?  // nil = can't tell
    var detail: String

    static func bytes(_ done: Int64, of total: Int64) -> SetupProgress {
        SetupProgress(fraction: total > 0 ? min(1, Double(done) / Double(total)) : nil,
                      detail: "\(formatBytes(done)) of \(formatBytes(total))")
    }
}

func formatBytes(_ n: Int64) -> String {
    n >= 1_000_000_000 ? String(format: "%.1f GB", Double(n) / 1e9) : "\(Int((Double(n) / 1e6).rounded())) MB"
}

/// What went wrong, in words for the person in front of the app.
struct SetupFailure: Error, Equatable {
    enum Kind: String {
        case signedOut, badToken, license, offline, disk, other
    }

    let kind: Kind
    var detail = ""
    var model: ModelSize?

    init(_ kind: Kind, detail: String = "", model: ModelSize? = nil) {
        self.kind = kind
        self.detail = detail
        self.model = model
    }

    var message: String {
        switch kind {
        case .signedOut: return "Hugging Face needs you to log in. Add your access token in the setup."
        case .badToken: return "Hugging Face doesn't accept this token. Check that you copied all of it, or create a new one."
        case .license:
            return "Your account has no access to the \(model.map { $0.name + " " } ?? "")model yet. Accept its license on Hugging Face. "
                + "If you already have, the token may lack permission: create one of type “Read”."
        case .offline: return "Can't reach the server. Check your internet connection."
        case .disk: return detail.isEmpty ? "There isn't enough free disk space." : detail
        case .other: return detail.isEmpty ? "Something went wrong." : detail
        }
    }

    static func from(_ error: Error) -> SetupFailure {
        if let e = error as? SetupFailure { return e }
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .timedOut,
                 .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
                return SetupFailure(.offline)
            default: break
            }
        }
        let e = error as NSError
        if e.domain == NSPOSIXErrorDomain, e.code == Int(ENOSPC) { return SetupFailure(.disk) }
        if e.domain == NSCocoaErrorDomain, e.code == CocoaError.fileWriteOutOfSpace.rawValue { return SetupFailure(.disk) }
        return SetupFailure(.other, detail: error.localizedDescription)
    }

    /// Makes sense of the output of `uv` and `muscriptor`.
    static func classify(output: String, model: ModelSize? = nil) -> SetupFailure {
        let s = output.lowercased()
        func has(_ needles: String...) -> Bool { needles.contains { s.contains($0) } }
        if has("no space left on device", "os error 28", "errno 28", "not enough free disk space") { return SetupFailure(.disk) }
        if has("gatedrepoerror", "weights are gated", "401 client error", "403 client error") {
            return SetupFailure(.license, model: model)
        }
        if has("dns error", "failed to lookup address", "nodename nor servname", "name resolution", "network is unreachable",
               "connection refused", "connecterror", "error sending request", "timed out", "localentrynotfounderror",
               "tcp connect error", "no route to host") {
            return SetupFailure(.offline)
        }
        let tail = output.split(separator: "\n").suffix(4).joined(separator: "\n")
        return SetupFailure(.other, detail: tail)
    }
}

enum DiskSpace {
    static func available(at url: URL) -> Int64? {
        var dir = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: dir.path), dir.path != "/" { dir.deleteLastPathComponent() }
        #if os(macOS)
        // Counts what macOS would free up by itself when asked to.
        let v = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let n = v?.volumeAvailableCapacityForImportantUsage, n > 0 { return n }
        #endif
        return ((try? FileManager.default.attributesOfFileSystem(forPath: dir.path))?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    static func require(_ bytes: Int64, at url: URL) throws {
        guard let free = available(at: url), free < bytes else { return }
        throw SetupFailure(.disk, detail: "Not enough disk space: this needs \(formatBytes(bytes)), \(formatBytes(free)) is free.")
    }
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ v: Value) { stored = v }
    var value: Value { lock.lock(); defer { lock.unlock() }; return stored }
    func update(_ f: (inout Value) -> Void) { lock.lock(); f(&stored); lock.unlock() }
}

/// Runs a program to its end, handing over its output line by line. Cancelling the task ends it.
struct Command {
    let executable: URL
    let arguments: [String]
    let environment: [String: String]

    init(_ executable: URL, _ arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }

    func run(onLine: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Int32 {
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        p.environment = environment
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe

        let handle = RunningProcess(p)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int32, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { try handle.start() } catch { done.resume(throwing: error); return }
                    var buffer = Data()
                    func flush() {
                        if let line = String(data: buffer, encoding: .utf8), !line.isEmpty { onLine(line) }
                        buffer = Data()
                    }
                    while true {
                        let data = pipe.fileHandleForReading.availableData
                        if data.isEmpty { break }
                        for byte in data { if byte == 0x0A || byte == 0x0D { flush() } else { buffer.append(byte) } }
                    }
                    flush()
                    p.waitUntilExit()
                    done.resume(returning: p.terminationStatus)
                }
            }
        } onCancel: {
            handle.stop()
        }
    }
}

private final class RunningProcess: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private var cancelled = false
    private var started = false

    init(_ p: Process) { process = p }

    func start() throws {
        lock.lock(); defer { lock.unlock() }
        if cancelled { throw CancellationError() }
        // Dispatch threads block signals and children inherit that; ours has to hear SIGTERM.
        var none = sigset_t(), previous = sigset_t()
        sigemptyset(&none)
        pthread_sigmask(SIG_SETMASK, &none, &previous)
        defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }
        try process.run()
        started = true
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        guard started, process.isRunning else { return }
        process.terminate()
        let p = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }
}
