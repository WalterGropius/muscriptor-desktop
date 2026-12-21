import XCTest
@testable import MuScriptorCore

final class SetupTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("muscriptor tests \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func write(_ text: String, to path: String, mode: Int = 0o644) throws -> URL {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url
    }

    // Finding a runtime -------------------------------------------------------

    func testInterpreterOfScript() {
        func python(_ s: String) -> String? { MuscriptorInstall.interpreter(ofScriptStartingWith: s)?.path }
        XCTAssertEqual(python("#!/Users/me/.local/share/uv/tools/muscriptor/bin/python\nimport sys"),
                       "/Users/me/.local/share/uv/tools/muscriptor/bin/python")
        XCTAssertEqual(python("#!/opt/homebrew/bin/python3.12\nimport sys"), "/opt/homebrew/bin/python3.12")
        // What uv and pip write when the path contains a space, as in "Application Support".
        XCTAssertEqual(python("#!/bin/sh\n'''exec' '/Users/me/Library/Application Support/M/bin/python' \"$0\" \"$@\"\n' '''"),
                       "/Users/me/Library/Application Support/M/bin/python")
        XCTAssertEqual(python("#!/bin/sh\n'''exec' \"/Users/a b/bin/python\" \"$0\" \"$@\"\n' '''"), "/Users/a b/bin/python")
        XCTAssertEqual(python("#!/bin/sh\n'''exec' /very/long/bin/python \"$0\" \"$@\"\n' '''"), "/very/long/bin/python")
        XCTAssertNil(python("#!/usr/bin/env bash\necho hi"))
        XCTAssertNil(python("\u{7F}ELF"))
        XCTAssertNil(python(""))
    }

    func testInstallIsOnlyUsableWithItsInterpreter() throws {
        let python = try write("", to: "bin/python", mode: 0o755)
        let script = try write("#!/bin/sh\n'''exec' '\(python.path)' \"$0\" \"$@\"\n", to: "bin/muscriptor", mode: 0o755)
        XCTAssertEqual(MuscriptorInstall(path: script.path)?.python?.path, python.path)
        try FileManager.default.removeItem(at: python)
        XCTAssertNil(MuscriptorInstall(path: script.path))
        XCTAssertNil(MuscriptorInstall(path: dir.path), "a folder is not a runtime")
        XCTAssertNil(MuscriptorInstall(path: dir.appendingPathComponent("nope").path))
        XCTAssertNil(MuscriptorInstall(path: try write("#!/bin/sh\n", to: "notExecutable").path))
    }

    func testManagedRuntimeStaysInItsFolder() {
        let r = ManagedRuntime(root: dir)
        let env = r.environment(base: ["PYTHONPATH": "/x", "VIRTUAL_ENV": "/y", "HOME": "/home/me"])
        XCTAssertNil(env["PYTHONPATH"])
        XCTAssertNil(env["VIRTUAL_ENV"])
        XCTAssertEqual(env["HOME"], "/home/me")
        for key in ["UV_TOOL_DIR", "UV_TOOL_BIN_DIR", "UV_PYTHON_INSTALL_DIR", "UV_CACHE_DIR"] {
            XCTAssertTrue(env[key]?.hasPrefix(dir.path) == true, key)
        }
        XCTAssertTrue(r.muscriptor.path.hasPrefix(env["UV_TOOL_BIN_DIR"]!))
    }

    // Finding weights and logins ----------------------------------------------

    func testHubCacheLocation() {
        let home = URL(fileURLWithPath: "/Users/me")
        XCTAssertEqual(HubCache(environment: [:], home: home).hub.path, "/Users/me/.cache/huggingface/hub")
        XCTAssertEqual(HubCache(environment: [:], home: home).tokenFile.path, "/Users/me/.cache/huggingface/token")
        XCTAssertEqual(HubCache(environment: ["HF_HOME": "/big/hf"], home: home).hub.path, "/big/hf/hub")
        XCTAssertEqual(HubCache(environment: ["HF_HOME": "/big/hf", "HF_HUB_CACHE": "/c"], home: home).hub.path, "/c")
        XCTAssertEqual(HubCache(environment: ["XDG_CACHE_HOME": "/x"], home: home).hub.path, "/x/huggingface/hub")
    }

    func testWeightsCountOnlyWhenComplete() throws {
        let cache = HubCache(environment: ["HF_HOME": dir.path])
        XCTAssertFalse(cache.hasWeights(.small))
        let model = "hub/models--MuScriptor--muscriptor-small"
        _ = try write("{}", to: "\(model)/snapshots/abc/config.json")
        _ = try write("partial", to: "\(model)/blobs/123.incomplete")
        XCTAssertFalse(cache.hasWeights(.small))
        let link = dir.appendingPathComponent("\(model)/snapshots/abc/model.safetensors")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../../blobs/123")
        XCTAssertFalse(cache.hasWeights(.small), "link without its file")
        _ = try write("weights", to: "\(model)/blobs/123")
        XCTAssertTrue(cache.hasWeights(.small))
        XCTAssertFalse(cache.hasWeights(.medium))
    }

    func testExistingLogin() throws {
        let cache = HubCache(environment: ["HF_HOME": dir.path])
        XCTAssertNil(cache.loginToken)
        _ = try write("\n", to: "token")
        XCTAssertNil(cache.loginToken)
        _ = try write("hf_example\n", to: "token")
        XCTAssertEqual(cache.loginToken, "hf_example")
    }

    #if canImport(Security)
    func testTokenStoreRoundTrip() throws {
        let store = TokenStore(service: "MuScriptor tests \(UUID().uuidString)")
        defer { store.delete() }
        XCTAssertFalse(store.exists)
        XCTAssertNil(store.read())
        try store.save("first")
        try store.save("second")
        XCTAssertTrue(store.exists)
        XCTAssertEqual(store.read(), "second")
        store.delete()
        XCTAssertFalse(store.exists)
    }
    #endif

    // Reading other programs' output -------------------------------------------

    func testUvProgress() {
        var p = UvProgress()
        XCTAssertNil(p.fraction)
        XCTAssertTrue(p.read("Downloading cpython-3.12.13-macos-aarch64-none (download) (16.0MiB)"))
        XCTAssertEqual(p.detail, "Downloading Python (17 MB)")
        XCTAssertNil(p.fraction)
        XCTAssertTrue(p.read(" Downloaded cpython-3.12.13-macos-aarch64-none (download)"))
        XCTAssertTrue(p.read("Resolved 58 packages in 961ms"))
        XCTAssertTrue(p.read("Downloading torch (64.0MiB)"))
        XCTAssertTrue(p.read("Downloading numpy (16.0MiB)"))
        XCTAssertEqual(p.detail, "Downloading torch (67 MB)")
        XCTAssertTrue(p.read(" Downloaded torch"))
        XCTAssertEqual(p.detail, "Downloading numpy (17 MB)")
        XCTAssertEqual(p.fraction!, 80.0 / 96, accuracy: 1e-9)
        XCTAssertTrue(p.read(" Downloaded numpy"))
        XCTAssertTrue(p.read("Prepared 58 packages in 6.49s"))
        XCTAssertEqual(p.detail, "Installing packages…")
        XCTAssertEqual(p.fraction!, 1, accuracy: 1e-9)
        XCTAssertFalse(p.read(" + torch==2.16.0"))
        XCTAssertFalse(p.read("warning: something about Downloading"))
        XCTAssertFalse(p.read(""))
    }

    func testDownloadEvents() {
        XCTAssertEqual(DownloadEvent(line: #"@@{"event": "progress", "done": 5465642136, "total": 5465642136}"#),
                       .progress(5_465_642_136, 5_465_642_136))
        XCTAssertEqual(DownloadEvent(line: #"@@{"event": "finished"}"#), .finished)
        XCTAssertEqual(DownloadEvent(line: #"@@{"event": "failed", "kind": "disk", "message": "full"}"#), .failed(.disk, "full"))
        XCTAssertEqual(DownloadEvent(line: #"@@{"event": "failed", "kind": "new", "message": "?"}"#), .failed(.other, "?"))
        XCTAssertNil(DownloadEvent(line: "Warning: You are sending unauthenticated requests to the HF Hub."))
        XCTAssertNil(DownloadEvent(line: "@@garbage"))
    }

    func testClassifiesOutput() {
        func kind(_ s: String) -> SetupFailure.Kind { SetupFailure.classify(output: s).kind }
        XCTAssertEqual(kind("Loading model…\nError: cannot download 'MuScriptor/muscriptor-small' from HuggingFace: the MuScriptor "
            + "model weights are gated and require a (free) HuggingFace account."), .license)
        XCTAssertEqual(kind("error: Failed to write to the cache\n  Caused by: No space left on device (os error 28)"), .disk)
        XCTAssertEqual(kind("error: Request failed after 3 retries\n  Caused by: client error (Connect)\n  Caused by: dns error"), .offline)
        let other = SetupFailure.classify(output: "one\ntwo\nthree\nfour\nfive")
        XCTAssertEqual(other.kind, .other)
        XCTAssertEqual(other.message, "two\nthree\nfour\nfive")
        XCTAssertFalse(SetupFailure.classify(output: "").message.isEmpty)
    }

    func testFailuresFromErrors() {
        XCTAssertEqual(SetupFailure.from(URLError(.notConnectedToInternet)).kind, .offline)
        XCTAssertEqual(SetupFailure.from(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))).kind, .disk)
        XCTAssertEqual(SetupFailure.from(SetupFailure(.badToken)).kind, .badToken)
        XCTAssertTrue(SetupFailure(.license, model: .large).message.contains("Large"))
    }

    func testDiskSpace() throws {
        let nested = dir.appendingPathComponent("not/there/yet")
        XCTAssertNoThrow(try DiskSpace.require(1, at: nested))
        XCTAssertThrowsError(try DiskSpace.require(.max, at: nested)) { XCTAssertEqual(($0 as? SetupFailure)?.kind, .disk) }
    }

    func testFormatBytes() {
        XCTAssertEqual(ModelSize.allCases.map { formatBytes($0.bytes) }, ["412 MB", "1.2 GB", "5.5 GB"])
        XCTAssertEqual(SetupProgress.bytes(206_000_000, of: 412_000_000), SetupProgress(fraction: 0.5, detail: "206 MB of 412 MB"))
        XCTAssertNil(SetupProgress.bytes(5, of: 0).fraction)
    }

    // Running programs ---------------------------------------------------------

    func testCommandReportsLinesAndStatus() async throws {
        let lines = Locked<[String]>([])
        let status = try await Command(URL(fileURLWithPath: "/bin/sh"), ["-c", "printf 'a\\rb\\n\\nc'; echo $X >&2; exit 3"],
                                       environment: ["X": "ü"]).run { l in lines.update { $0.append(l) } }
        XCTAssertEqual(status, 3)
        XCTAssertEqual(lines.value, ["a", "b", "cü"])
    }

    func testCancellingEndsTheCommand() async throws {
        let began = Date()
        let task = Task { try await Command(URL(fileURLWithPath: "/bin/sleep"), ["30"]).run() }
        try await Task.sleep(nanoseconds: 200_000_000)
        task.cancel()
        let status = try? await task.value
        XCTAssertNotEqual(status, 0)
        XCTAssertLessThan(Date().timeIntervalSince(began), 3, "needed SIGKILL")
    }

    func testMissingProgramThrows() async {
        do {
            _ = try await Command(dir.appendingPathComponent("nope"), []).run()
            XCTFail("should have thrown")
        } catch {}
    }
}

/// The real thing, over the network: MUSCRIPTOR_NETWORK_TESTS=1 swift test --filter NetworkTests
final class NetworkTests: XCTestCase {
    /// A few hundred kilobytes, public, with the same file names as the MuScriptor models.
    private let tinyRepo = "hf-internal-testing/tiny-random-LlamaForCausalLM"

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MUSCRIPTOR_NETWORK_TESTS"] == "1")
    }

    private func failure(_ body: () async throws -> Void) async -> SetupFailure.Kind? {
        do { try await body(); return nil } catch { return (error as? SetupFailure)?.kind }
    }

    func testHuggingFaceQuestions() async throws {
        let api = HubAPI()
        let badToken = "hf_" + String(repeating: "0", count: 34)
        let badName = await failure { _ = try await api.userName(token: badToken) }
        XCTAssertEqual(badName, .badToken)
        let access = try await api.access(to: .small, token: nil)
        XCTAssertEqual(access, .signedOut)
        let offline = await failure { _ = try await HubAPI(endpoint: URL(string: "http://127.0.0.1:9")!).userName(token: badToken) }
        XCTAssertEqual(offline, .offline)
    }

    func testRejectsATamperedUv() async throws {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/uv")
        let release = UvRelease(url: UvRelease.current.url, sha256: String(repeating: "0", count: 64))
        let kind = await failure { try await release.download(to: target) }
        XCTAssertEqual(kind, .other)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testInstallsRuntimeAndDownloadsModel() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Application Support \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = ManagedRuntime(root: root.appendingPathComponent("MuScriptor"))

        var installer = RuntimeInstaller(runtime: runtime)
        #if !os(macOS)
        installer.baseEnvironment["UV_TORCH_BACKEND"] = "cpu"  // Linux would get gigabytes of CUDA
        #endif

        let seen = Locked<[SetupProgress]>([])
        try await installer.install { p in seen.update { $0.append(p) } }
        let install = try XCTUnwrap(MuscriptorInstall(path: runtime.muscriptor.path))
        let python = try XCTUnwrap(install.python)
        XCTAssertTrue(python.path.hasPrefix(root.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: runtime.cache.path))
        XCTAssertTrue(seen.value.contains { $0.detail.hasPrefix("Downloading torch") }, "\(seen.value)")
        XCTAssertEqual(seen.value.compactMap(\.fraction).max() ?? 0, 1, accuracy: 1e-9)
        let size = try await folderSize(runtime.root)
        print("Installed runtime takes \(formatBytes(size))")
        XCTAssertLessThan(size, RuntimeInstaller.neededBytes)

        // Installing on top of it (Retry, Reinstall) works too.
        try await installer.install { _ in }

        // Downloading, with everything but the gate.
        var env = ProcessInfo.processInfo.environment
        env["HF_HOME"] = root.appendingPathComponent("hf").path
        env["HF_TOKEN"] = nil
        let progress = Locked<[SetupProgress]>([])
        try await ModelDownloader(python: python, environment: env, repoOverride: tinyRepo)
            .download(.small, token: nil) { p in progress.update { $0.append(p) } }
        XCTAssertFalse(progress.value.isEmpty)
        let folder = HubCache(environment: env).hub.appendingPathComponent("models--" + tinyRepo.replacingOccurrences(of: "/", with: "--"))
        let revisions = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("snapshots").path)
        XCTAssertEqual(revisions.count, 1)

        // The gate, as someone without a login or with a broken one meets it.
        let gated = ModelDownloader(python: python, environment: env)
        let noToken = await failure { try await gated.download(.small, token: nil) { _ in } }
        XCTAssertEqual(noToken, .signedOut)
        let badToken = await failure { try await gated.download(.small, token: "hf_" + String(repeating: "0", count: 34)) { _ in } }
        XCTAssertEqual(badToken, .badToken)

        env["HF_ENDPOINT"] = "http://127.0.0.1:9"
        let offline = await failure { try await ModelDownloader(python: python, environment: env).download(.small, token: nil) { _ in } }
        XCTAssertEqual(offline, .offline)
        env["HF_ENDPOINT"] = nil

        // Cancelling leaves no partial file behind.
        env["HF_HOME"] = root.appendingPathComponent("hf-cancel").path
        let big = ModelDownloader(python: python, environment: env, repoOverride: "openai-community/gpt2-large")
        let started = expectation(description: "download under way")
        started.assertForOverFulfill = false
        let task = Task { try await big.download(.small, token: nil) { _ in started.fulfill() } }
        await fulfillment(of: [started], timeout: 60)
        let cancelled = Date()
        task.cancel()
        do {
            try await task.value
            XCTFail("3 GB can't be through already")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        print("Cancelling took \(Date().timeIntervalSince(cancelled)) s")
        let blobs = HubCache(environment: env).hub.appendingPathComponent("models--openai-community--gpt2-large/blobs")
        let left = try FileManager.default.contentsOfDirectory(atPath: blobs.path).filter { $0.hasSuffix(".incomplete") }
        XCTAssertEqual(left, [])
    }

    private func folderSize(_ url: URL) async throws -> Int64 {
        let out = Locked("")
        _ = try await Command(URL(fileURLWithPath: "/usr/bin/env"), ["du", "-sk", url.path]).run { l in out.update { $0 = l } }
        return (Int64(out.value.prefix { $0.isNumber }) ?? 0) * 1024
    }
}
