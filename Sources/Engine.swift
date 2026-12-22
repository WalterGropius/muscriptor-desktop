import AppKit
import Foundation
import SwiftUI

// MARK: - Settings (map 1:1 onto `muscriptor transcribe` flags)

final class Settings: ObservableObject {
    private let d = UserDefaults.standard

    @Published var muscriptorPath: String { didSet { d.set(muscriptorPath, forKey: "muscriptorPath") } }
    @Published var outputMode: Int { didSet { d.set(outputMode, forKey: "outputMode") } }  // 0 = next to source, 1 = folder
    @Published var outputFolder: String { didSet { d.set(outputFolder, forKey: "outputFolder") } }
    @Published var skipExisting: Bool { didSet { d.set(skipExisting, forKey: "skipExisting") } }

    @Published var model: String { didSet { d.set(model, forKey: "model") } }
    @Published var device: String { didSet { d.set(device, forKey: "device") } }
    @Published var instruments: Set<String> { didSet { d.set(Array(instruments), forKey: "instruments") } }

    @Published var detectTempo: String { didSet { d.set(detectTempo, forKey: "detectTempo") } }
    @Published var bpmOverride: String { didSet { d.set(bpmOverride, forKey: "bpmOverride") } }
    @Published var beatScale: Double { didSet { d.set(beatScale, forKey: "beatScale") } }
    @Published var quantize: Bool { didSet { d.set(quantize, forKey: "quantize") } }
    @Published var grid: Int { didSet { d.set(grid, forKey: "grid") } }  // 0 = auto
    @Published var quantizeStrength: Double { didSet { d.set(quantizeStrength, forKey: "quantizeStrength") } }
    @Published var fillGaps: Double { didSet { d.set(fillGaps, forKey: "fillGaps") } }
    @Published var trimLeadingBars: Bool { didSet { d.set(trimLeadingBars, forKey: "trimLeadingBars") } }

    @Published var sampling: Bool { didSet { d.set(sampling, forKey: "sampling") } }
    @Published var temperature: Double { didSet { d.set(temperature, forKey: "temperature") } }
    @Published var beamSize: Int { didSet { d.set(beamSize, forKey: "beamSize") } }
    @Published var cfgCoef: Double { didSet { d.set(cfgCoef, forKey: "cfgCoef") } }

    /// The runtime the app installed, or else where `uv tool install muscriptor` (or Homebrew/pip)
    /// usually puts the CLI.
    static var defaultMuscriptor: String {
        let home = NSHomeDirectory()
        let candidates = [ManagedRuntime.standard.muscriptor.path, "\(home)/.local/bin/muscriptor",
                          "/opt/homebrew/bin/muscriptor", "/usr/local/bin/muscriptor"]
        return candidates.first { MuscriptorInstall(path: $0) != nil } ?? candidates[0]
    }

    init() {
        d.register(defaults: [
            "muscriptorPath": Settings.defaultMuscriptor,
            "outputMode": 1,
            "outputFolder": NSHomeDirectory() + "/Music/MuScriptor",
            "skipExisting": true,
            "model": "medium", "device": "auto", "instruments": [String](),
            "detectTempo": "best-effort", "bpmOverride": "", "beatScale": 1.0,
            "quantize": false, "grid": 0, "quantizeStrength": 1.0, "fillGaps": 0.0, "trimLeadingBars": false,
            "sampling": false, "temperature": 1.0, "beamSize": 1, "cfgCoef": 1.0,
        ])
        muscriptorPath = d.string(forKey: "muscriptorPath")!
        outputMode = d.integer(forKey: "outputMode")
        outputFolder = d.string(forKey: "outputFolder")!
        skipExisting = d.bool(forKey: "skipExisting")
        model = d.string(forKey: "model")!
        device = d.string(forKey: "device")!
        instruments = Set(d.stringArray(forKey: "instruments") ?? [])
        detectTempo = d.string(forKey: "detectTempo")!
        bpmOverride = d.string(forKey: "bpmOverride")!
        beatScale = d.double(forKey: "beatScale")
        quantize = d.bool(forKey: "quantize")
        grid = d.integer(forKey: "grid")
        quantizeStrength = d.double(forKey: "quantizeStrength")
        fillGaps = d.double(forKey: "fillGaps")
        trimLeadingBars = d.bool(forKey: "trimLeadingBars")
        sampling = d.bool(forKey: "sampling")
        temperature = d.double(forKey: "temperature")
        beamSize = d.integer(forKey: "beamSize")
        cfgCoef = d.double(forKey: "cfgCoef")
    }

    func resetTweaks() {
        model = "medium"; device = "auto"; instruments = []
        detectTempo = "best-effort"; bpmOverride = ""; beatScale = 1
        quantize = false; grid = 0; quantizeStrength = 1; fillGaps = 0; trimLeadingBars = false
        sampling = false; temperature = 1; beamSize = 1; cfgCoef = 1
    }

    func outputURL(for source: URL) -> URL {
        let name = source.deletingPathExtension().lastPathComponent + ".mid"
        if outputMode == 0 { return source.deletingLastPathComponent().appendingPathComponent(name) }
        return URL(fileURLWithPath: (outputFolder as NSString).expandingTildeInPath).appendingPathComponent(name)
    }

    func arguments(input: URL, output: URL) -> [String] {
        var a = ["transcribe", input.path, "-o", output.path, "--model", model, "--device", device]
        if !instruments.isEmpty {
            a += ["--instruments", Instruments.all.filter { instruments.contains($0) }.joined(separator: ",")]
        }
        a += ["--detect-tempo", detectTempo]
        if let bpm = Double(bpmOverride.trimmingCharacters(in: .whitespaces)), bpm >= 20, bpm <= 400 {
            a += ["--bpm", String(bpm)]
        }
        if beatScale != 1 { a += ["--beat-scale", String(beatScale)] }
        if quantize {
            a.append("--quantize")
            if grid > 0 { a += ["--grid", String(grid)] }
            if quantizeStrength < 1 { a += ["--quantize-strength", String(format: "%.2f", quantizeStrength)] }
        }
        if fillGaps > 0 { a += ["--fill-gaps", String(format: "%.2f", fillGaps)] }
        if trimLeadingBars { a.append("--trim-leading-bars") }
        if sampling { a += ["--sampling", "--temperature", String(format: "%.2f", temperature)] }
        if beamSize > 1 { a += ["--beam-size", String(beamSize)] }
        if cfgCoef != 1 { a += ["--cfg-coef", String(format: "%.2f", cfgCoef)] }
        return a
    }
}

enum Instruments {
    static let all = [
        "acoustic_piano", "electric_piano", "chromatic_percussion", "organ", "acoustic_guitar",
        "clean_electric_guitar", "distorted_electric_guitar", "acoustic_bass", "electric_bass", "violin",
        "viola", "cello", "contrabass", "orchestral_harp", "timpani", "string_ensemble", "synth_strings",
        "voice", "orchestra_hit", "trumpet", "trombone", "tuba", "french_horn", "brass_section",
        "soprano_and_alto_sax", "tenor_sax", "baritone_sax", "oboe", "english_horn", "bassoon",
        "clarinet", "flutes", "synth_lead", "synth_pad", "drums",
    ]

    static func pretty(_ s: String) -> String { s.replacingOccurrences(of: "_", with: " ").capitalized }

    /// Same palette as the website: golden-angle hue per canonical instrument index, hsl(h, 70%, 55%).
    static func color(_ name: String) -> Color {
        let key = name.lowercased().replacingOccurrences(of: " ", with: "_")
        let idx = all.firstIndex(of: key) ?? (abs(key.hashValue) % 40)
        let hue = (Double(idx) * 137.50776405).truncatingRemainder(dividingBy: 360) / 360
        // HSL(70%, 55%) -> HSB
        let l = 0.55, s = 0.70
        let v = l + s * min(l, 1 - l)
        return Color(hue: hue, saturation: 2 * (1 - l / v), brightness: v)
    }
}

// MARK: - Jobs

enum JobState: Equatable {
    case queued, loading, transcribing, done, failed(String), skipped, cancelled
}

final class Job: ObservableObject, Identifiable {
    let id = UUID()
    let input: URL
    @Published var output: URL
    @Published var state: JobState = .queued
    @Published var chunksDone = 0
    @Published var chunksTotal = 0
    @Published var audioSeconds: Double = 0
    @Published var started: Date?
    @Published var finished: Date?
    var log: [String] = []

    init(input: URL, output: URL) { self.input = input; self.output = output }

    var name: String { input.deletingPathExtension().lastPathComponent }

    var fraction: Double {
        switch state {
        case .done, .skipped: return 1
        case .transcribing: return chunksTotal > 0 ? min(1, Double(chunksDone) / Double(chunksTotal)) * 0.97 + 0.02 : 0.02
        case .loading: return 0.01
        default: return 0
        }
    }

    var isFinished: Bool {
        switch state { case .done, .failed, .skipped, .cancelled: return true; default: return false }
    }

    var eta: TimeInterval? {
        guard state == .transcribing, let s = started, chunksDone > 1, chunksTotal > 0 else { return nil }
        let el = Date().timeIntervalSince(s)
        return el / Double(chunksDone) * Double(chunksTotal - chunksDone)
    }
}

// MARK: - Queue runner

final class QueueRunner: ObservableObject {
    @Published var jobs: [Job] = []
    @Published var running = false
    @Published var selection: Job.ID?
    let settings: Settings
    private var process: Process?
    private var current: Job?
    private var tick: Timer?

    static let audioExts: Set<String> = ["mp3", "wav", "flac", "m4a", "aac", "ogg", "aif", "aiff", "opus", "mp4", "mov", "webm"]

    init(settings: Settings) { self.settings = settings }

    // Adding files ----------------------------------------------------------

    func add(urls: [URL]) {
        var files: [URL] = []
        let fm = FileManager.default
        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let e = fm.enumerator(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                while let f = e?.nextObject() as? URL {
                    if Self.audioExts.contains(f.pathExtension.lowercased()) { files.append(f) }
                }
            } else if Self.audioExts.contains(u.pathExtension.lowercased()) {
                files.append(u)
            }
        }
        files.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let existing = Set(jobs.filter { !$0.isFinished }.map { $0.input })
        for f in files where !existing.contains(f) {
            let j = Job(input: f, output: settings.outputURL(for: f))
            if settings.skipExisting, isNonEmpty(j.output) { j.state = .skipped }
            jobs.append(j)
        }
        if selection == nil { selection = jobs.first?.id }
        updateDock()
    }

    private func isNonEmpty(_ u: URL) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int ?? 0
        return size > 0
    }

    // Control ----------------------------------------------------------------

    func start() {
        guard !running else { return }
        running = true
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.objectWillChange.send()  // refresh elapsed / ETA labels
        }
        next()
    }

    func pause() {
        // Finish the current song, then stop.
        running = false
    }

    func cancel(_ job: Job) {
        if job === current {
            job.state = .cancelled
            process?.terminate()
        } else if !job.isFinished {
            job.state = .cancelled
        }
        updateDock()
    }

    func retry(_ job: Job) {
        job.output = settings.outputURL(for: job.input)
        job.state = .queued; job.chunksDone = 0; job.chunksTotal = 0; job.started = nil; job.finished = nil; job.log = []
        updateDock()
        if !running { start() }
    }

    func remove(_ job: Job) {
        if job === current { cancel(job) }
        jobs.removeAll { $0 === job }
        updateDock()
    }

    func clearFinished() {
        jobs.removeAll { $0.isFinished && $0 !== current }
        updateDock()
    }

    // Running ----------------------------------------------------------------

    private func next() {
        guard running else { finishBatch(); return }
        guard let job = jobs.first(where: { $0.state == .queued }) else { finishBatch(); return }
        // Settings may have changed since the job was queued.
        job.output = settings.outputURL(for: job.input)
        if settings.skipExisting, isNonEmpty(job.output) { job.state = .skipped; next(); return }
        run(job)
    }

    private func finishBatch() {
        let wasRunning = running || current != nil
        running = false
        current = nil
        tick?.invalidate(); tick = nil
        updateDock()
        if wasRunning, jobs.contains(where: { $0.state == .done }) {
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    private func run(_ job: Job) {
        let exe = (settings.muscriptorPath as NSString).expandingTildeInPath
        guard FileManager.default.isExecutableFile(atPath: exe) else {
            job.state = .failed("MuScriptor isn't installed. Open the setup (Settings → Advanced).")
            running = false
            finishBatch()
            return
        }
        try? FileManager.default.createDirectory(at: job.output.deletingLastPathComponent(), withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = settings.arguments(input: job.input, output: job.output)
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["PATH"] = (env["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin"
        // Weights that aren't here yet get downloaded by the CLI, which needs the login for that.
        if let model = ModelSize(rawValue: settings.model), !HubCache().hasWeights(model), let token = TokenStore.standard.read() {
            env["HF_TOKEN"] = token
        }
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe

        var buffer = Data()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            buffer.append(data)
            while let nl = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                let lineData = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                    DispatchQueue.main.async { self?.handle(line: line, job: job) }
                }
            }
        }

        p.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self else { return }
                job.finished = Date()
                if job.state == .cancelled {
                    try? FileManager.default.removeItem(at: job.output)
                } else if proc.terminationStatus == 0 && self.isNonEmpty(job.output) {
                    job.state = .done
                    job.chunksDone = job.chunksTotal
                } else {
                    job.state = .failed(Self.explain(job.log, status: proc.terminationStatus))
                }
                self.current = nil
                self.process = nil
                self.updateDock()
                self.next()
            }
        }

        job.state = .loading
        job.started = Date()
        job.chunksDone = 0
        job.chunksTotal = 0
        current = job
        process = p
        do { try p.run() } catch {
            job.state = .failed(error.localizedDescription)
            current = nil; process = nil
            next()
        }
        updateDock()
    }

    private static func explain(_ log: [String], status: Int32) -> String {
        let failure = SetupFailure.classify(output: log.suffix(15).joined(separator: "\n"))
        switch failure.kind {
        case .signedOut, .badToken, .license: return "This model isn't downloaded yet. Get it in the setup (Settings → Model)."
        case .offline, .disk: return failure.message
        case .other: return log.isEmpty ? "Exited with code \(status)" : log.suffix(4).joined(separator: "\n")
        }
    }

    private static let chunkRe = try! NSRegularExpression(pattern: #"audio:\s*([\d.]+)s\s*→\s*(\d+)\s*chunk"#)

    private func handle(line: String, job: Job) {
        job.log.append(line)
        if job.log.count > 300 { job.log.removeFirst(100) }
        let ns = line as NSString
        if let m = Self.chunkRe.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
            job.audioSeconds = Double(ns.substring(with: m.range(at: 1))) ?? 0
            job.chunksTotal = Int(ns.substring(with: m.range(at: 2))) ?? 0
            if job.state == .loading { job.state = .transcribing }
        } else if line.contains("mel-spec") {
            if job.state == .loading { job.state = .transcribing }
            job.chunksDone += 1
        } else if line.hasPrefix("Transcribing") {
            if job.state == .loading { job.state = .transcribing }
        }
        updateDock()
    }

    // Dock -------------------------------------------------------------------

    var batchFraction: Double? {
        let active = jobs.filter { $0.state != .cancelled && $0.state != .skipped }
        guard active.contains(where: { !$0.isFinished }) else { return nil }
        let sum = active.reduce(0.0) { $0 + ($1.isFinished ? 1 : $1.fraction) }
        return sum / Double(active.count)
    }

    var remaining: Int { jobs.filter { !$0.isFinished }.count }

    func updateDock() {
        objectWillChange.send()
        DockProgress.shared.update(fraction: running || current != nil ? batchFraction : nil, remaining: remaining)
    }
}

// MARK: - Dock tile with a Chrome-style progress bar

final class DockProgress {
    static let shared = DockProgress()
    private let view = DockView()
    private var installed = false
    private var queue: (fraction: Double?, remaining: Int) = (nil, 0)
    private var setup: Double?

    func update(fraction: Double?, remaining: Int) {
        queue = (fraction, remaining)
        draw()
    }

    /// Progress of a runtime or model download. Shown while no songs are being transcribed.
    func update(setup fraction: Double?) {
        setup = fraction
        draw()
    }

    private func draw() {
        let tile = NSApp.dockTile
        if !installed { tile.contentView = view; installed = true }
        view.fraction = queue.fraction ?? setup
        tile.badgeLabel = (queue.fraction != nil && queue.remaining > 0) ? "\(queue.remaining)" : nil
        tile.display()
    }
}

final class DockView: NSView {
    var fraction: Double?

    override func draw(_ dirtyRect: NSRect) {
        (NSApp?.applicationIconImage ?? NSImage(named: NSImage.applicationIconName))?.draw(in: bounds)
        guard let f = fraction else { return }
        let h = bounds.height * 0.11
        let inset = bounds.width * 0.1
        let track = NSRect(x: inset, y: bounds.height * 0.1, width: bounds.width - inset * 2, height: h)
        let r = h / 2
        NSColor(white: 0, alpha: 0.75).setFill()
        NSBezierPath(roundedRect: track.insetBy(dx: -2, dy: -2), xRadius: r + 2, yRadius: r + 2).fill()
        NSColor(white: 1, alpha: 0.18).setFill()
        NSBezierPath(roundedRect: track, xRadius: r, yRadius: r).fill()
        var fill = track
        fill.size.width = max(h, track.width * CGFloat(min(max(f, 0), 1)))
        NSGradient(starting: NSColor(srgbRed: 1, green: 0.357, blue: 0.478, alpha: 1),
                   ending: NSColor(srgbRed: 1, green: 0.541, blue: 0.361, alpha: 1))?
            .draw(in: NSBezierPath(roundedRect: fill, xRadius: r, yRadius: r), angle: 0)
    }
}
