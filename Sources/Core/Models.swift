import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The model sizes MuScriptor comes in.
enum ModelSize: String, CaseIterable, Identifiable {
    case small, medium, large

    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var repo: String { "MuScriptor/muscriptor-\(rawValue)" }
    var page: URL { URL(string: "https://huggingface.co/\(repo)")! }

    var parameters: String {
        switch self { case .small: return "103M"; case .medium: return "307M"; case .large: return "1.4B" }
    }

    /// Size of the weights on Hugging Face.
    var bytes: Int64 {
        switch self { case .small: return 411_888_600; case .medium: return 1_228_144_472; case .large: return 5_465_642_136 }
    }

    var blurb: String {
        switch self {
        case .small: return "Fastest, fine without a GPU"
        case .medium: return "Good balance, the default"
        case .large: return "Most accurate, slowest"
        }
    }
}

/// The Hugging Face cache, shared by the app, the CLI and the official web UI.
struct HubCache {
    let hub: URL
    /// Where `hf auth login` leaves its token.
    let tokenFile: URL

    init(environment env: [String: String] = ProcessInfo.processInfo.environment,
         home: URL = URL(fileURLWithPath: NSHomeDirectory())) {
        func path(_ key: String) -> URL? {
            guard let v = env[key], !v.isEmpty else { return nil }
            return URL(fileURLWithPath: (v as NSString).expandingTildeInPath)
        }
        let cache = path("XDG_CACHE_HOME") ?? home.appendingPathComponent(".cache")
        let root = path("HF_HOME") ?? cache.appendingPathComponent("huggingface")
        hub = path("HF_HUB_CACHE") ?? root.appendingPathComponent("hub")
        tokenFile = path("HF_TOKEN_PATH") ?? root.appendingPathComponent("token")
    }

    func hasWeights(_ model: ModelSize) -> Bool {
        let snapshots = hub.appendingPathComponent("models--" + model.repo.replacingOccurrences(of: "/", with: "--"))
            .appendingPathComponent("snapshots")
        let revisions = (try? FileManager.default.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: nil)) ?? []
        // Snapshot entries are symlinks that only appear once the download is complete.
        return revisions.contains {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("model.safetensors").path)
        }
    }

    /// The token of an existing `hf auth login`, if there is one.
    var loginToken: String? {
        guard let s = try? String(contentsOf: tokenFile, encoding: .utf8) else { return nil }
        let token = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }
}

enum ModelAccess: Equatable { case granted, licenseNeeded, signedOut }

/// The two questions setup asks Hugging Face directly.
struct HubAPI {
    var endpoint = URL(string: "https://huggingface.co")!
    var session = URLSession.shared

    /// Name of the account a token belongs to. Throws `.badToken` if Hugging Face rejects it.
    func userName(token: String) async throws -> String {
        let (data, status) = try await get("api/whoami-v2", method: "GET", token: token)
        guard status != 401 && status != 403 else { throw SetupFailure(.badToken) }
        guard status == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = json["name"] as? String else {
            throw SetupFailure(.other, detail: "Hugging Face answered with status \(status).")
        }
        return name
    }

    func access(to model: ModelSize, token: String?) async throws -> ModelAccess {
        let (_, status) = try await get("\(model.repo)/resolve/main/config.json", method: "HEAD", token: token)
        switch status {
        case 200..<400: return .granted
        case 401: return .signedOut
        case 403: return .licenseNeeded
        default: throw SetupFailure(.other, detail: "Hugging Face answered with status \(status).")
        }
    }

    private func get(_ path: String, method: String, token: String?) async throws -> (Data, Int) {
        var r = URLRequest(url: endpoint.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        r.httpMethod = method
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await session.data(for: r)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            throw SetupFailure.from(error)
        }
    }
}

/// Downloads weights with the `huggingface_hub` that MuScriptor itself uses, so they land in the
/// cache exactly where it will look for them.
struct ModelDownloader {
    let python: URL
    var environment = ProcessInfo.processInfo.environment
    var repoOverride: String?  // tests use a public repository

    func download(_ model: ModelSize, token: String?, progress: @escaping @Sendable (SetupProgress) -> Void) async throws {
        try DiskSpace.require(model.bytes + 500_000_000, at: HubCache(environment: environment).hub)
        var env = environment
        // Through the environment rather than the arguments, which every process can read.
        if let token { env["HF_TOKEN"] = token }
        env["PYTHONUNBUFFERED"] = "1"

        let events = Locked<(finished: Bool, failure: SetupFailure?)>((false, nil))
        let log = Locked<[String]>([])
        let status = try await Command(python, ["-c", Self.script, repoOverride ?? model.repo], environment: env).run { line in
            switch DownloadEvent(line: line) {
            case .progress(let done, let total): progress(.bytes(done, of: total))
            case .finished: events.update { $0.finished = true }
            case .failed(let kind, let message):
                let kind = kind == .signedOut && token != nil ? .badToken : kind
                events.update { $0.failure = SetupFailure(kind, detail: message, model: model) }
            case nil: log.update { $0 = $0.suffix(20) + [line] }
            }
        }
        try Task.checkCancellation()
        if let failure = events.value.failure { throw failure }
        guard status == 0, events.value.finished else {
            throw SetupFailure.classify(output: log.value.joined(separator: "\n"), model: model)
        }
    }

    static let script = #"""
import errno, inspect, json, os, signal, sys, time

def say(**event):
    print("@@" + json.dumps(event), flush=True)

# Leave through the normal exits, so that huggingface_hub removes its partial file.
def stop(*_):
    raise KeyboardInterrupt
signal.signal(signal.SIGTERM, stop)

def kind_of(error):
    seen = []
    while error is not None and error not in seen:
        seen.append(error)
        error = error.__cause__ or error.__context__
    for e in seen:
        if isinstance(e, OSError) and e.errno == errno.ENOSPC:
            return "disk"
    for e in seen:
        status = getattr(getattr(e, "response", None), "status_code", None)
        if status in (401, 403):
            return {401: "signedOut", 403: "license"}[status]
    for e in seen:
        if type(e).__name__ in ("LocalEntryNotFoundError", "ConnectError", "ConnectionError", "ConnectTimeout",
                                "ReadTimeout", "ReadError", "RemoteProtocolError", "OfflineModeIsEnabled"):
            return "offline"
    return "other"

try:
    from huggingface_hub import hf_hub_download
    from tqdm.auto import tqdm

    # The hub may run several bars for one file (received and unpacked); the furthest one counts.
    best, last = 0, 0.0
    class Bar(tqdm):
        def __init__(self, *args, **kwargs):
            kwargs["disable"] = False
            kwargs["file"] = open(os.devnull, "w")
            super().__init__(*args, **kwargs)
        def update(self, n=1):
            global best, last
            result = super().update(n)
            now = time.monotonic()
            if self.total and self.n > best and now - last > 0.2:
                best, last = self.n, now
                say(event="progress", done=int(self.n), total=int(self.total))
            return result

    repo = sys.argv[1]
    hf_hub_download(repo, "config.json")
    extra = {"tqdm_class": Bar} if "tqdm_class" in inspect.signature(hf_hub_download).parameters else {}
    hf_hub_download(repo, "model.safetensors", **extra)
    say(event="finished")
except KeyboardInterrupt:
    sys.exit(130)
except Exception as e:
    say(event="failed", kind=kind_of(e), message=str(e).strip()[:600])
    sys.exit(1)
"""#
}

/// One line of the download script's output.
enum DownloadEvent: Equatable {
    case progress(Int64, Int64)
    case finished
    case failed(SetupFailure.Kind, String)

    init?(line: String) {
        guard line.hasPrefix("@@"),
              let json = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(2).utf8)) as? [String: Any]
        else { return nil }
        switch json["event"] as? String {
        case "progress":
            guard let done = (json["done"] as? NSNumber)?.int64Value, let total = (json["total"] as? NSNumber)?.int64Value
            else { return nil }
            self = .progress(done, total)
        case "finished":
            self = .finished
        case "failed":
            self = .failed(SetupFailure.Kind(rawValue: json["kind"] as? String ?? "") ?? .other, json["message"] as? String ?? "")
        default:
            return nil
        }
    }
}
