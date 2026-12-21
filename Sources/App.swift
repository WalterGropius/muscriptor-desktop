import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Theme {
    static let bg = Color(hex: 0x0B0C10)
    static let surface = Color(hex: 0x121319)
    static let surface2 = Color(hex: 0x16171F)
    static let line = Color.white.opacity(0.07)
    static let lineStrong = Color.white.opacity(0.13)
    static let content = Color(hex: 0xEDECF0)
    static let muted = Color(hex: 0xAAACB9)
    static let faint = Color(hex: 0x5A5C68)
    static let accent = Color(hex: 0xFF5B7A)
    static let accent2 = Color(hex: 0xFF8A5C)
    static let ok = Color(hex: 0x4AD295)
    static let red = Color(hex: 0xFF5577)
    static let gradient = LinearGradient(colors: [accent, accent2], startPoint: .leading, endPoint: .trailing)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        DockProgress.shared.update(fraction: nil, remaining: 0)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    // Files dropped on the Dock icon or opened with "Open With".
    func application(_ application: NSApplication, open urls: [URL]) {
        NotificationCenter.default.post(name: .openFiles, object: urls)
    }
}

extension Notification.Name { static let openFiles = Notification.Name("MuScriptorOpenFiles") }

@main
struct MuScriptorDeskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var settings: Settings
    @StateObject private var queue: QueueRunner
    @StateObject private var setup: SetupModel
    @StateObject private var playback = MidiPlayback()

    init() {
        if let i = CommandLine.arguments.firstIndex(of: "--render-icon"), i + 1 < CommandLine.arguments.count {
            renderIcon(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            exit(0)
        }
        let s = Settings()
        _settings = StateObject(wrappedValue: s)
        _queue = StateObject(wrappedValue: QueueRunner(settings: s))
        _setup = StateObject(wrappedValue: SetupModel(settings: s))
    }

    var body: some Scene {
        Window("MuScriptor", id: "main") {
            MainView()
                .environmentObject(settings)
                .environmentObject(queue)
                .environmentObject(playback)
                .environmentObject(setup)
                .frame(minWidth: 1000, minHeight: 640)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Songs…") { openPanel(queue: queue) }.keyboardShortcut("o")
            }
        }
    }
}

func openPanel(queue: QueueRunner) {
    let p = NSOpenPanel()
    p.allowsMultipleSelection = true
    p.canChooseDirectories = true
    p.allowedContentTypes = [.audio, .movie, .folder, .midi]
    if p.runModal() == .OK { queue.add(urls: p.urls) }
}

// MARK: - Main layout

struct MainView: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var queue: QueueRunner
    @EnvironmentObject var playback: MidiPlayback
    @EnvironmentObject var setup: SetupModel
    @State private var showSettings = true
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            Header(showSettings: $showSettings)
            Divider().overlay(Theme.line)
            HStack(spacing: 0) {
                if setup.showing {
                    SetupView()
                } else {
                    QueuePane()
                        .frame(width: 330)
                    Divider().overlay(Theme.line)
                    PreviewPane()
                }
                if showSettings {
                    Divider().overlay(Theme.line)
                    SettingsPane()
                        .frame(width: 290)
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .background(
            ZStack {
                Theme.bg
                RadialGradient(colors: [Theme.accent.opacity(0.10), .clear], center: UnitPoint(x: 0.88, y: -0.08),
                               startRadius: 0, endRadius: 600)
            }
            .ignoresSafeArea()
        )
        .foregroundColor(Theme.content)
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            loadURLs(providers, done: accept)
            return true
        }
        .overlay(dropping ? DropOverlay() : nil)
        .onReceive(NotificationCenter.default.publisher(for: .openFiles)) { n in
            if let urls = n.object as? [URL] { accept(urls) }
        }
        .onChange(of: queue.selection) { id in
            if let j = queue.jobs.first(where: { $0.id == id }), j.state == .done || j.state == .skipped {
                playback.open(j.output)
            }
        }
    }

    private func accept(_ urls: [URL]) {
        let midis = urls.filter { ["mid", "midi"].contains($0.pathExtension.lowercased()) }
        if let m = midis.first {
            playback.open(m)
            setup.showing = false  // the preview works without any setup
        }
        queue.add(urls: urls.filter { !midis.contains($0) })
    }
}

func loadURLs(_ providers: [NSItemProvider], done: @escaping ([URL]) -> Void) {
    var urls: [URL] = []
    let g = DispatchGroup()
    let lock = NSLock()
    for p in providers {
        g.enter()
        _ = p.loadObject(ofClass: URL.self) { u, _ in
            if let u { lock.lock(); urls.append(u); lock.unlock() }
            g.leave()
        }
    }
    g.notify(queue: .main) { done(urls) }
}

struct DropOverlay: View {
    @State private var pulse = false
    var body: some View {
        ZStack {
            Theme.bg.opacity(0.75)
            VStack(spacing: 12) {
                Image(systemName: "waveform.badge.plus").font(.system(size: 44, weight: .light))
                    .foregroundStyle(Theme.gradient)
                Text("Drop to transcribe").font(.system(size: 30, design: .serif))
                Text("Audio files and folders join the queue · .mid files open in the preview")
                    .font(.system(size: 12)).foregroundColor(Theme.muted)
            }
            .padding(48)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.accent.opacity(pulse ? 1 : 0.3), lineWidth: 1))
            .shadow(color: Theme.accent.opacity(pulse ? 0.5 : 0.15), radius: pulse ? 40 : 14)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear { withAnimation(.easeInOut(duration: 0.85).repeatForever()) { pulse = true } }
    }
}

// MARK: - Header

struct Header: View {
    @EnvironmentObject var queue: QueueRunner
    @Binding var showSettings: Bool

    var body: some View {
        HStack(spacing: 14) {
            LogoMark().frame(width: 26, height: 26)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("MuScriptor").font(.system(size: 24, design: .serif))
                Text("desktop").font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundColor(Theme.faint)
            }
            Spacer()
            if queue.running, let f = queue.batchFraction {
                HStack(spacing: 8) {
                    ProgressBar(value: f).frame(width: 140, height: 5)
                    Text("\(Int(f * 100))%").font(.system(size: 11, design: .monospaced)).foregroundColor(Theme.muted)
                }
            }
            PillButton(title: "Add", icon: "plus") { openPanel(queue: queue) }
            if queue.running {
                PillButton(title: "Pause after this song", icon: "pause.fill") { queue.pause() }
            } else {
                PillButton(title: "Start", icon: "play.fill", primary: true) { queue.start() }
                    .disabled(!queue.jobs.contains { $0.state == .queued })
            }
            Button { withAnimation(.easeOut(duration: 0.2)) { showSettings.toggle() } } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 14))
                    .foregroundColor(showSettings ? Theme.accent : Theme.muted)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
        .padding(.leading, 80)  // traffic lights
        .padding(.trailing, 16)
        .frame(height: 52)
    }
}

struct LogoMark: View {
    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 512
            var wave = Path()
            wave.move(to: CGPoint(x: 36 * s, y: 300 * s))
            wave.addCurve(to: CGPoint(x: 95 * s, y: 262 * s), control1: CGPoint(x: 62 * s, y: 300 * s), control2: CGPoint(x: 72 * s, y: 262 * s))
            wave.addCurve(to: CGPoint(x: 150 * s, y: 345 * s), control1: CGPoint(x: 119 * s, y: 262 * s), control2: CGPoint(x: 128 * s, y: 345 * s))
            wave.addCurve(to: CGPoint(x: 205 * s, y: 180 * s), control1: CGPoint(x: 176 * s, y: 345 * s), control2: CGPoint(x: 184 * s, y: 180 * s))
            wave.addCurve(to: CGPoint(x: 248 * s, y: 332 * s), control1: CGPoint(x: 227 * s, y: 180 * s), control2: CGPoint(x: 233 * s, y: 332 * s))
            wave.addCurve(to: CGPoint(x: 308 * s, y: 288 * s), control1: CGPoint(x: 274 * s, y: 332 * s), control2: CGPoint(x: 284 * s, y: 288 * s))
            wave.addLine(to: CGPoint(x: 345 * s, y: 288 * s))
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Theme.accent, Theme.accent2]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
            ctx.stroke(wave, with: shading, style: StrokeStyle(lineWidth: 34 * s, lineCap: .round, lineJoin: .round))
            ctx.stroke(Path { $0.move(to: CGPoint(x: 356 * s, y: 96 * s)); $0.addLine(to: CGPoint(x: 356 * s, y: 372 * s)) },
                       with: .color(Theme.content), style: StrokeStyle(lineWidth: 30 * s, lineCap: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: 250 * s, y: 330 * s, width: 120 * s, height: 96 * s)), with: .color(Theme.content))
        }
    }
}

struct PillButton: View {
    let title: String
    let icon: String
    var primary = false
    let action: () -> Void
    @Environment(\.isEnabled) var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 10, weight: .bold))
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(primary ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Theme.surface2)))
            .overlay(Capsule().stroke(primary ? .clear : Theme.lineStrong))
            .foregroundColor(primary ? .white : Theme.content)
            .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
    }
}

struct ProgressBar: View {
    var value: Double
    var color: AnyShapeStyle = AnyShapeStyle(Theme.gradient)
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(color).frame(width: max(g.size.height, g.size.width * CGFloat(min(max(value, 0), 1))))
                    .animation(.easeOut(duration: 0.4), value: value)
            }
        }
    }
}

// MARK: - Queue

struct QueuePane: View {
    @EnvironmentObject var queue: QueueRunner
    @EnvironmentObject var playback: MidiPlayback

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("QUEUE").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(Theme.faint)
                Spacer()
                let done = queue.jobs.filter { $0.state == .done }.count
                if !queue.jobs.isEmpty {
                    Text("\(done) done · \(queue.remaining) left").font(.system(size: 11)).foregroundColor(Theme.muted)
                    Button("Clear finished") { queue.clearFinished() }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundColor(Theme.accent)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)

            if queue.jobs.isEmpty {
                EmptyQueue()
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(queue.jobs) { job in
                            JobRow(job: job, selected: queue.selection == job.id)
                                .onTapGesture {
                                    queue.selection = job.id
                                    if job.state == .done || job.state == .skipped { playback.open(job.output) }
                                }
                        }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 12)
                }
            }
            BatchFooter()
        }
    }
}

struct EmptyQueue: View {
    @EnvironmentObject var queue: QueueRunner
    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "square.and.arrow.down").font(.system(size: 30, weight: .light)).foregroundColor(Theme.faint)
            Text("Drop songs here").font(.system(size: 26, design: .serif))
            Text("Files or whole folders — mp3, wav, flac, m4a…\nThey'll be transcribed one after another.")
                .multilineTextAlignment(.center).font(.system(size: 12)).foregroundColor(Theme.muted)
            PillButton(title: "Choose files", icon: "folder") { openPanel(queue: queue) }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
        )
        .padding(12)
    }
}

struct BatchFooter: View {
    @EnvironmentObject var queue: QueueRunner
    var body: some View {
        let pending = queue.jobs.filter { $0.state == .queued || $0.state == .loading || $0.state == .transcribing }
        let doneJobs = queue.jobs.filter { $0.state == .done && $0.started != nil && $0.finished != nil }
        let avg = doneJobs.isEmpty ? 180.0 : doneJobs.map { $0.finished!.timeIntervalSince($0.started!) }.reduce(0, +) / Double(doneJobs.count)
        if !pending.isEmpty {
            HStack {
                Image(systemName: queue.running ? "clock" : "pause.circle").foregroundColor(Theme.faint)
                Text(queue.running ? "About \(fmtDuration(avg * Double(pending.count))) for \(pending.count) song\(pending.count == 1 ? "" : "s")"
                                   : "\(pending.count) waiting — press Start")
                    .font(.system(size: 11)).foregroundColor(Theme.muted)
                Spacer()
            }
            .padding(.horizontal, 16).frame(height: 36)
            .background(Theme.surface)
        }
    }
}

func fmtDuration(_ s: TimeInterval) -> String {
    let s = Int(s.rounded())
    if s >= 3600 { return "\(s / 3600)h \(s % 3600 / 60)m" }
    if s >= 60 { return "\(s / 60)m \(String(format: "%02d", s % 60))s" }
    return "\(s)s"
}

struct JobRow: View {
    @ObservedObject var job: Job
    @EnvironmentObject var queue: QueueRunner
    let selected: Bool
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                statusIcon.frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Text(subtitle).font(.system(size: 10.5, design: .monospaced)).foregroundColor(subtitleColor).lineLimit(2)
                }
                Spacer(minLength: 4)
                if hover || selected { actions }
            }
            if job.state == .loading || job.state == .transcribing {
                ProgressBar(value: job.fraction).frame(height: 4).padding(.leading, 28)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(selected ? Theme.surface2 : hover ? Theme.surface : .clear)
        )
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Theme.accent.opacity(0.35) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .contextMenu {
            Button("Show in Finder") { reveal() }
            if case .failed = job.state { Button("Retry") { queue.retry(job) } }
            if job.state == .done || job.state == .cancelled { Button("Transcribe again") { try? FileManager.default.removeItem(at: job.output); queue.retry(job) } }
            Button("Remove from queue") { queue.remove(job) }
        }
    }

    @ViewBuilder var statusIcon: some View {
        switch job.state {
        case .queued: Image(systemName: "circle.dotted").foregroundColor(Theme.faint)
        case .loading, .transcribing: ProgressView().controlSize(.small).scaleEffect(0.7)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundColor(Theme.ok)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(Theme.red)
        case .skipped: Image(systemName: "arrow.uturn.right.circle").foregroundColor(Theme.muted)
        case .cancelled: Image(systemName: "xmark.circle").foregroundColor(Theme.faint)
        }
    }

    var subtitle: String {
        switch job.state {
        case .queued: return "Waiting"
        case .loading: return "Loading model…"
        case .transcribing:
            var s = job.chunksTotal > 0 ? "\(job.chunksDone)/\(job.chunksTotal) chunks" : "Transcribing…"
            if let eta = job.eta { s += " · \(fmtDuration(eta)) left" }
            return s
        case .done:
            if let a = job.started, let b = job.finished { return "Done in \(fmtDuration(b.timeIntervalSince(a)))" }
            return "Done"
        case .failed(let m): return m.split(separator: "\n").last.map(String.init) ?? m
        case .skipped: return "Already had a MIDI — skipped"
        case .cancelled: return "Cancelled"
        }
    }

    var subtitleColor: Color {
        if case .failed = job.state { return Theme.red }
        return Theme.faint
    }

    @ViewBuilder var actions: some View {
        HStack(spacing: 2) {
            if job.state == .done || job.state == .skipped {
                iconButton("folder", "Show in Finder") { reveal() }
            }
            if case .failed = job.state { iconButton("arrow.clockwise", "Retry") { queue.retry(job) } }
            if !job.isFinished {
                iconButton("xmark", "Cancel") { queue.cancel(job) }
            } else {
                iconButton("trash", "Remove from queue") { queue.remove(job) }
            }
        }
    }

    func iconButton(_ name: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 11)).foregroundColor(Theme.muted).frame(width: 22, height: 22)
        }
        .buttonStyle(.plain).help(help)
    }

    func reveal() {
        let u = FileManager.default.fileExists(atPath: job.output.path) ? job.output : job.input
        NSWorkspace.shared.activateFileViewerSelecting([u])
    }
}

// MARK: - Preview

struct PreviewPane: View {
    @EnvironmentObject var playback: MidiPlayback
    @EnvironmentObject var queue: QueueRunner

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let song = playback.song, let url = playback.url {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(url.deletingPathExtension().lastPathComponent).font(.system(size: 22, design: .serif)).lineLimit(1)
                        Text("\(song.notes.count) notes · \(song.tracks.count) instruments · \(fmtClock(song.duration))")
                            .font(.system(size: 11, design: .monospaced)).foregroundColor(Theme.faint)
                    }
                    Spacer()
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                        Image(systemName: "folder").foregroundColor(Theme.muted)
                    }.buttonStyle(.plain).help("Show in Finder")
                    Button { NSWorkspace.shared.open(url) } label: {
                        Image(systemName: "arrow.up.forward.app").foregroundColor(Theme.muted)
                    }.buttonStyle(.plain).help("Open in default MIDI app")
                }
                .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 10)

                Legend(tracks: song.tracks).padding(.horizontal, 18).padding(.bottom, 10)

                PianoRoll(song: song, playback: playback)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                    .padding(.horizontal, 14)

                Transport(duration: song.duration)
                    .padding(.horizontal, 18).padding(.vertical, 12)
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "pianokeys").font(.system(size: 34, weight: .ultraLight)).foregroundColor(Theme.faint)
                    Text(playback.error ?? "Preview").font(.system(size: 24, design: .serif)).foregroundColor(Theme.muted)
                    Text("Select a finished song, or drop any .mid file here")
                        .font(.system(size: 12)).foregroundColor(Theme.faint)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

func fmtClock(_ t: Double) -> String {
    let s = Int(max(0, t))
    return String(format: "%d:%02d", s / 60, s % 60)
}

struct Legend: View {
    let tracks: [RollTrack]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tracks) { t in
                    HStack(spacing: 6) {
                        Circle().fill(t.color).frame(width: 8, height: 8).shadow(color: t.color, radius: 4)
                        Text(Instruments.pretty(t.name)).font(.system(size: 11, weight: .medium))
                        Text("\(t.noteCount)").font(.system(size: 10, design: .monospaced)).foregroundColor(Theme.faint)
                    }
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(Capsule().fill(Theme.surface))
                    .overlay(Capsule().stroke(Theme.line))
                }
            }
        }
    }
}

struct Transport: View {
    @EnvironmentObject var playback: MidiPlayback
    let duration: Double

    var body: some View {
        HStack(spacing: 14) {
            Button { playback.toggle() } label: {
                Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 14)).foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Theme.gradient))
                    .shadow(color: Theme.accent.opacity(0.5), radius: 10)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            Button { playback.stop() } label: {
                Image(systemName: "backward.end.fill").font(.system(size: 12)).foregroundColor(Theme.muted)
            }.buttonStyle(.plain)

            TimelineView(.periodic(from: .now, by: 0.25)) { frame in
                let now = playback.position(at: frame.date)
                HStack(spacing: 10) {
                    Text(fmtClock(now)).font(.system(size: 11, design: .monospaced)).foregroundColor(Theme.muted)
                    Scrubber(value: duration > 0 ? now / duration : 0) { playback.seek($0 * duration) }
                        .frame(height: 14)
                    Text(fmtClock(duration)).font(.system(size: 11, design: .monospaced)).foregroundColor(Theme.faint)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "minus.magnifyingglass").font(.system(size: 11)).foregroundColor(Theme.faint)
                Slider(value: Binding(get: { -playback.zoom }, set: { playback.zoom = -$0 }), in: -max(30, duration)...(-5))
                    .frame(width: 110).controlSize(.small).tint(Theme.accent)
                Image(systemName: "plus.magnifyingglass").font(.system(size: 11)).foregroundColor(Theme.faint)
            }
        }
    }
}

struct Scrubber: View {
    var value: Double
    var onSeek: (Double) -> Void
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08)).frame(height: 4)
                Capsule().fill(Theme.gradient).frame(width: g.size.width * CGFloat(min(max(value, 0), 1)), height: 4)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { onSeek(Double(max(0, min(1, $0.location.x / g.size.width)))) })
        }
    }
}

// MARK: - Settings

struct SettingsPane: View {
    @EnvironmentObject var s: Settings
    @EnvironmentObject var setup: SetupModel
    @State private var showInstruments = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section("Output") {
                    Picker("", selection: $s.outputMode) {
                        Text("Folder").tag(1)
                        Text("Next to song").tag(0)
                    }.pickerStyle(.segmented).labelsHidden()
                    if s.outputMode == 1 {
                        HStack {
                            Text((s.outputFolder as NSString).abbreviatingWithTildeInPath)
                                .font(.system(size: 11, design: .monospaced)).foregroundColor(Theme.muted)
                                .lineLimit(1).truncationMode(.head)
                            Spacer()
                            Button("Change") { chooseFolder() }.controlSize(.small)
                        }
                    }
                    Toggle("Skip songs that already have a MIDI", isOn: $s.skipExisting)
                }

                section("Model") {
                    Picker("Size", selection: $s.model) {
                        Text("Small").tag("small"); Text("Medium").tag("medium"); Text("Large").tag("large")
                    }.pickerStyle(.segmented)
                    modelStatus
                    Picker("Device", selection: $s.device) {
                        Text("Auto").tag("auto"); Text("Apple GPU").tag("mps"); Text("CPU").tag("cpu")
                    }
                }

                section("Instruments") {
                    Button { showInstruments.toggle() } label: {
                        HStack {
                            Text(s.instruments.isEmpty ? "Any instrument" : "\(s.instruments.count) allowed")
                            Spacer()
                            Image(systemName: "chevron.down").font(.system(size: 9))
                        }
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.surface2))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.lineStrong))
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showInstruments, arrowEdge: .leading) { InstrumentPicker() }
                    if !s.instruments.isEmpty {
                        FlowChips(items: Instruments.all.filter { s.instruments.contains($0) })
                    }
                    hint("Restrict what the model may write. Leave empty to let it decide.")
                }

                section("Timing") {
                    Picker("Detect tempo", selection: $s.detectTempo) {
                        Text("Best effort").tag("best-effort"); Text("Required").tag("true"); Text("Off").tag("false")
                    }
                    HStack {
                        Text("BPM override")
                        Spacer()
                        TextField("auto", text: $s.bpmOverride).frame(width: 60).multilineTextAlignment(.trailing)
                    }
                    Picker("Beat scale", selection: $s.beatScale) {
                        Text("½×").tag(0.5); Text("1×").tag(1.0); Text("2×").tag(2.0)
                    }.pickerStyle(.segmented)
                    Toggle("Quantize to grid", isOn: $s.quantize)
                    if s.quantize {
                        Picker("Grid", selection: $s.grid) {
                            Text("Auto").tag(0); Text("8ths").tag(2); Text("Triplets").tag(3)
                            Text("16ths").tag(4); Text("16th triplets").tag(6); Text("32nds").tag(8)
                        }
                        slider("Strength", $s.quantizeStrength, 0...1, "%.0f%%", scale: 100)
                    }
                    slider("Fill gaps (beats)", $s.fillGaps, 0...2, "%.2f")
                    Toggle("Trim empty leading bars", isOn: $s.trimLeadingBars)
                }

                section("Decoding") {
                    Toggle("Sampling (more varied)", isOn: $s.sampling)
                    if s.sampling { slider("Temperature", $s.temperature, 0.1...2, "%.2f") }
                    Stepper("Beam size: \(s.beamSize)", value: $s.beamSize, in: 1...8)
                    slider("Guidance (CFG)", $s.cfgCoef, 0.5...3, "%.2f")
                    hint("Defaults are greedy decoding, beam 1, CFG 1.0. Bigger beams are slower.")
                }

                section("Advanced") {
                    Text("muscriptor executable").font(.system(size: 11)).foregroundColor(Theme.muted)
                    TextField("path", text: $s.muscriptorPath).font(.system(size: 10, design: .monospaced))
                        .onChange(of: s.muscriptorPath) { _ in setup.pathChanged() }
                    if setup.runtime != .done { hint("There is no working muscriptor at this path.") }
                    Button("Open setup…") { setup.show() }.controlSize(.small)
                    Button("Reset tweaks to defaults") { s.resetTweaks() }.controlSize(.small)
                }
            }
            .padding(16)
        }
        .font(.system(size: 12))
        .background(Theme.surface.opacity(0.5))
    }

    @ViewBuilder var modelStatus: some View {
        if let m = ModelSize(rawValue: s.model), setup.step(m) != .done {
            HStack {
                if let p = setup.step(m).progress {
                    hint(p.fraction.map { "Downloading, \(Int($0 * 100))%" } ?? "Downloading…")
                } else {
                    hint("\(m.name) isn't downloaded yet.")
                }
                Spacer()
                Button("Get it…") { setup.show() }.controlSize(.small)
            }
        }
    }

    func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(Theme.faint)
            c()
        }
        .toggleStyle(.switch).controlSize(.small).tint(Theme.accent)
    }

    func hint(_ t: String) -> some View {
        Text(t).font(.system(size: 10.5)).foregroundColor(Theme.faint).fixedSize(horizontal: false, vertical: true)
    }

    func slider(_ label: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ fmt: String, scale: Double = 1) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(String(format: fmt, v.wrappedValue * scale)).font(.system(size: 11, design: .monospaced)).foregroundColor(Theme.muted)
            }
            Slider(value: v, in: r).controlSize(.mini)
        }
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        if p.runModal() == .OK, let u = p.url { s.outputFolder = u.path }
    }
}

struct InstrumentPicker: View {
    @EnvironmentObject var s: Settings
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Allowed instruments").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("Any") { s.instruments = [] }.controlSize(.small)
            }
            .padding(12)
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 4) {
                    ForEach(Instruments.all, id: \.self) { name in
                        let on = s.instruments.contains(name)
                        Button {
                            if on { s.instruments.remove(name) } else { s.instruments.insert(name) }
                        } label: {
                            HStack(spacing: 6) {
                                Circle().fill(Instruments.color(name)).frame(width: 7, height: 7)
                                Text(Instruments.pretty(name)).font(.system(size: 11)).lineLimit(1)
                                Spacer()
                                if on { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundColor(Theme.accent) }
                            }
                            .padding(.horizontal, 8).frame(height: 24)
                            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Theme.accent.opacity(0.13) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
            }
        }
        .frame(width: 380, height: 420)
    }
}

struct FlowChips: View {
    let items: [String]
    var body: some View {
        let rows = stride(from: 0, to: items.count, by: 2).map { Array(items[$0..<min($0 + 2, items.count)]) }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { n in
                        HStack(spacing: 4) {
                            Circle().fill(Instruments.color(n)).frame(width: 6, height: 6)
                            Text(Instruments.pretty(n)).font(.system(size: 10)).lineLimit(1)
                        }
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(Capsule().fill(Theme.surface2))
                    }
                }
            }
        }
    }
}

// MARK: - App icon (rendered at build time: MuScriptor --render-icon out.png)

@MainActor func renderIcon(to url: URL) {
    let icon = ZStack {
        RoundedRectangle(cornerRadius: 230, style: .continuous)
            .fill(LinearGradient(colors: [Color(hex: 0x1A1B24), Color(hex: 0x0B0C10)], startPoint: .top, endPoint: .bottom))
            .frame(width: 824, height: 824)
            .overlay(
                RoundedRectangle(cornerRadius: 230, style: .continuous)
                    .fill(RadialGradient(colors: [Theme.accent.opacity(0.35), .clear], center: UnitPoint(x: 0.85, y: 0.05),
                                         startRadius: 0, endRadius: 600))
            )
            .overlay(RoundedRectangle(cornerRadius: 230, style: .continuous).stroke(Color.white.opacity(0.10), lineWidth: 3))
            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
        LogoMark().frame(width: 640, height: 640).offset(x: -20, y: 10)
    }
    .frame(width: 1024, height: 1024)
    let r = ImageRenderer(content: icon)
    r.scale = 1
    if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
       let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: url)
    }
}
