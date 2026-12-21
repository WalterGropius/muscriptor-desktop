import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// A `muscriptor` command, wherever it came from.
struct MuscriptorInstall: Equatable {
    let executable: URL
    /// The interpreter it runs on, which has `huggingface_hub` too. Nil if that can't be told.
    let python: URL?

    /// Nil if there is nothing usable at `path`. Doesn't run anything, so it's cheap enough for launch.
    init?(path: String) {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        executable = url
        python = Self.interpreter(ofScript: url)
        // Python was removed or replaced under the script (a Homebrew upgrade, for example).
        if let python, !FileManager.default.isExecutableFile(atPath: python.path) { return nil }
    }

    private static func interpreter(ofScript url: URL) -> URL? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 2048) else { return nil }
        return interpreter(ofScriptStartingWith: String(decoding: head, as: UTF8.self))
    }

    static func interpreter(ofScriptStartingWith head: String) -> URL? {
        let lines = head.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first, first.hasPrefix("#!") else { return nil }
        let direct = first.dropFirst(2).trimmingCharacters(in: .whitespaces)
        if direct.hasPrefix("/"), (direct as NSString).lastPathComponent.hasPrefix("python") {
            return URL(fileURLWithPath: direct)
        }
        // A path with spaces or a very long one doesn't fit a #! line; installers then write
        //   #!/bin/sh
        //   '''exec' '/path to/python' "$0" "$@"
        guard lines.count > 1, lines[1].hasPrefix("'''exec' ") else { return nil }
        let rest = lines[1].dropFirst("'''exec' ".count)
        guard let quote = rest.first else { return nil }
        let path = quote == "'" || quote == "\"" ? rest.dropFirst().prefix { $0 != quote } : rest.prefix { $0 != " " }
        return path.hasPrefix("/") ? URL(fileURLWithPath: String(path)) : nil
    }
}

/// The runtime the app installs for itself. Everything lives below one folder; nothing on the
/// user's PATH, no Homebrew and no system Python are involved or touched.
struct ManagedRuntime {
    let root: URL

    static let standard = ManagedRuntime(
        root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MuScriptor"))

    var uv: URL { root.appendingPathComponent("uv/\(UvRelease.version)/uv") }
    var muscriptor: URL { root.appendingPathComponent("bin/muscriptor") }
    var cache: URL { root.appendingPathComponent("cache") }

    /// The app reads the CLI's progress output, so it only takes versions known to print it that way.
    static let requirement = "muscriptor>=0.4.0,<0.5"
    /// Newest Python that MuScriptor's dependencies support on Intel Macs as well.
    static let python = "3.12"

    var installArguments: [String] { ["tool", "install", "--force", "--reinstall", "--python", Self.python, Self.requirement] }

    func environment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        for key in ["PYTHONHOME", "PYTHONPATH", "VIRTUAL_ENV", "CONDA_PREFIX"] { env[key] = nil }
        env["UV_TOOL_DIR"] = root.appendingPathComponent("tools").path
        env["UV_TOOL_BIN_DIR"] = root.appendingPathComponent("bin").path
        env["UV_PYTHON_INSTALL_DIR"] = root.appendingPathComponent("python").path
        env["UV_CACHE_DIR"] = cache.path
        env["UV_PYTHON_PREFERENCE"] = "only-managed"
        env["NO_COLOR"] = "1"
        return env
    }
}

/// The uv build the app downloads, from its official PyPI wheels. Pinned by checksum.
struct UvRelease {
    static let version = "0.13.13"
    let url: URL
    let sha256: String

    static let current: UvRelease = {
        #if os(macOS) && arch(arm64)
        return UvRelease("03/31/eaf2a50ef5d8a1f82ba4f3563735f38f080ff3fdf34760e27a1df5d8a409", "macosx_11_0_arm64",
                         "c2fb77e3002ee32e993f964a0f5edb2df289bf4e20ca0cc4f0b82e0668910c02")
        #elseif os(macOS)
        return UvRelease("78/83/c6b88cc34991debf977ef01787a00545eb7c3fc0cdbc173488e544aef401", "macosx_10_12_x86_64",
                         "ee224b944845c4ce7cb87e89e46fd6df93f18535809166150ebf605a03ed1a1c")
        #else  // for the tests
        return UvRelease("98/42/8826fee580a06e9f8dff54ea832cd742f802f1d0e8e8472b3326b2b487ef",
                         "manylinux2014_x86_64.manylinux_2_17_x86_64",
                         "282acd989aab172885143c209d8ecf3b5cce1d38a8756f243567853039f26dde")
        #endif
    }()

    init(url: URL, sha256: String) { self.url = url; self.sha256 = sha256 }

    private init(_ path: String, _ platform: String, _ sha256: String) {
        self.init(url: URL(string: "https://files.pythonhosted.org/packages/\(path)/uv-\(Self.version)-py3-none-\(platform).whl")!,
                  sha256: sha256)
    }

    func download(to destination: URL, session: URLSession = .shared) async throws {
        let fm = FileManager.default
        let folder = destination.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        let (file, response) = try await session.download(from: url)
        defer { try? fm.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw SetupFailure(.other, detail: "Downloading uv failed with status \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        guard try await Self.checksum(of: file) == sha256 else {
            throw SetupFailure(.other, detail: "The downloaded uv doesn't match its checksum, so it wasn't installed. Try again.")
        }

        // A wheel is a zip file. Unpack next to the destination and move, so a half-written uv never counts.
        let unpacked = folder.appendingPathComponent("unpack-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: unpacked) }
        let status = try await Command(URL(fileURLWithPath: "/usr/bin/env"),
                                       ["unzip", "-q", "-j", file.path, "uv-\(Self.version).data/scripts/uv", "-d", unpacked.path]).run()
        try Task.checkCancellation()
        guard status == 0 else { throw SetupFailure(.other, detail: "Couldn't unpack uv (unzip exited with \(status)).") }
        let binary = unpacked.appendingPathComponent("uv")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: binary, to: destination)
    }

    static func checksum(of file: URL) async throws -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        #else
        let out = Locked("")
        _ = try await Command(URL(fileURLWithPath: "/usr/bin/env"), ["sha256sum", file.path]).run { line in out.update { $0 = line } }
        return String(out.value.prefix(64))
        #endif
    }
}

/// Turns uv's output into progress. It announces each larger download with its size, and its end.
struct UvProgress {
    private var sizes: [String: Double] = [:]
    private var finished: Set<String> = []
    private(set) var detail = "Starting…"

    /// Returns true if the line changed anything.
    mutating func read(_ line: String) -> Bool {
        let words = line.split(separator: " ").map(String.init)
        guard let verb = words.first else { return false }
        switch verb {
        case "Downloading" where words.count >= 3:
            sizes[words[1]] = Self.megabytes(words.last!) ?? 1
        case "Downloaded" where words.count >= 2:
            finished.insert(words[1])
        case "Resolved", "Prepared", "Installed":
            detail = verb == "Resolved" ? "Downloading packages…" : "Installing packages…"
            return true
        default:
            return false
        }
        if let (name, size) = sizes.filter({ !finished.contains($0.key) }).max(by: { $0.value < $1.value }) {
            let label = name.hasPrefix("cpython-") ? "Python" : name
            detail = "Downloading \(label) (\(Int(size.rounded())) MB)"
        }
        return true
    }

    /// Share of the announced downloads that is done. Nil while there is nothing to go by.
    var fraction: Double? {
        let total = sizes.values.reduce(0, +)
        guard total > 0, !finished.isEmpty else { return nil }
        return sizes.filter { finished.contains($0.key) }.values.reduce(0, +) / total
    }

    /// "(212.7MiB)" -> 223
    private static func megabytes(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        for (unit, factor) in [("KiB", 1.024e-3), ("MiB", 1.048576), ("GiB", 1073.741824)] where t.hasSuffix(unit) {
            return Double(t.dropLast(3)).map { $0 * factor }
        }
        return nil
    }
}

struct RuntimeInstaller {
    var runtime = ManagedRuntime.standard
    var release = UvRelease.current
    var baseEnvironment = ProcessInfo.processInfo.environment

    /// Room for uv, Python, PyTorch and the rest, unpacked, with some air.
    static let neededBytes: Int64 = 3_000_000_000

    /// Safe to call again after a failure or on top of an existing install.
    func install(progress: @escaping @Sendable (SetupProgress) -> Void) async throws {
        do {
            try DiskSpace.require(Self.neededBytes, at: runtime.root)
            if !FileManager.default.isExecutableFile(atPath: runtime.uv.path) {
                progress(SetupProgress(fraction: nil, detail: "Downloading uv (15 MB)"))
                try await release.download(to: runtime.uv)
            }

            progress(SetupProgress(fraction: nil, detail: "Looking up packages…"))
            let state = Locked((uv: UvProgress(), log: [String]()))
            let status = try await Command(runtime.uv, runtime.installArguments,
                                           environment: runtime.environment(base: baseEnvironment)).run { line in
                state.update {
                    $0.log = $0.log.suffix(30) + [line]
                    if $0.uv.read(line) { progress(SetupProgress(fraction: $0.uv.fraction, detail: $0.uv.detail)) }
                }
            }
            try Task.checkCancellation()
            guard status == 0 else { throw SetupFailure.classify(output: state.value.log.joined(separator: "\n")) }

            progress(SetupProgress(fraction: nil, detail: "Checking that it runs…"))
            try await verify()
            try? FileManager.default.removeItem(at: runtime.cache)
        } catch let error where !(error is CancellationError) {
            try Task.checkCancellation()  // a cancelled download reports a URLError
            throw SetupFailure.from(error)
        }
    }

    private func verify() async throws {
        let log = Locked<[String]>([])
        let status = try await Command(runtime.muscriptor, ["--help"], environment: runtime.environment(base: baseEnvironment))
            .run { line in log.update { $0 = $0.suffix(20) + [line] } }
        try Task.checkCancellation()
        guard status == 0, MuscriptorInstall(path: runtime.muscriptor.path)?.python != nil else {
            // Or the next launch would take it for a working one.
            try? FileManager.default.removeItem(at: runtime.muscriptor)
            throw SetupFailure(.other, detail: "MuScriptor was installed but doesn't start:\n" + log.value.suffix(4).joined(separator: "\n"))
        }
    }
}
