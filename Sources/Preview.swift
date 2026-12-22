import AVFoundation
import AudioToolbox
import SwiftUI

// MARK: - MIDI file -> notes

struct RollNote {
    let pitch: Int
    let start: Double
    let end: Double
    let track: Int
}

struct RollTrack: Identifiable {
    let id: Int
    let name: String
    var noteCount: Int
    var color: Color { Instruments.color(name) }
}

struct MidiSong {
    var notes: [RollNote] = []
    var tracks: [RollTrack] = []
    var duration: Double = 0
    var lowPitch = 36
    var highPitch = 84

    static func load(_ url: URL) -> MidiSong? {
        var seqOpt: MusicSequence?
        guard NewMusicSequence(&seqOpt) == noErr, let seq = seqOpt else { return nil }
        defer { DisposeMusicSequence(seq) }
        guard MusicSequenceFileLoad(seq, url as CFURL, .midiType, []) == noErr else { return nil }

        var song = MidiSong()
        var count: UInt32 = 0
        MusicSequenceGetTrackCount(seq, &count)
        for t in 0..<count {
            var trackOpt: MusicTrack?
            MusicSequenceGetIndTrack(seq, t, &trackOpt)
            guard let track = trackOpt else { continue }
            var itOpt: MusicEventIterator?
            NewMusicEventIterator(track, &itOpt)
            guard let it = itOpt else { continue }
            defer { DisposeMusicEventIterator(it) }

            var name = "Track \(t + 1)"
            var notes = 0
            var has: DarwinBoolean = false
            MusicEventIteratorHasCurrentEvent(it, &has)
            while has.boolValue {
                var ts: MusicTimeStamp = 0
                var type: MusicEventType = 0
                var data: UnsafeRawPointer?
                var size: UInt32 = 0
                MusicEventIteratorGetEventInfo(it, &ts, &type, &data, &size)
                if type == kMusicEventType_MIDINoteMessage, let data {
                    let m = data.load(as: MIDINoteMessage.self)
                    var s: Float64 = 0, e: Float64 = 0
                    MusicSequenceGetSecondsForBeats(seq, ts, &s)
                    MusicSequenceGetSecondsForBeats(seq, ts + MusicTimeStamp(m.duration), &e)
                    song.notes.append(RollNote(pitch: Int(m.note), start: s, end: max(e, s + 0.03), track: Int(t)))
                    notes += 1
                } else if type == kMusicEventType_Meta, let data, size >= 8 {
                    let metaType = data.load(as: UInt8.self)
                    let len = Int(data.load(fromByteOffset: 4, as: UInt32.self))
                    if metaType == 0x03, len > 0, len < 200, Int(size) >= 8 + len {
                        let bytes = UnsafeBufferPointer(start: data.advanced(by: 8).assumingMemoryBound(to: UInt8.self), count: len)
                        if let s = String(bytes: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespaces), !s.isEmpty {
                            name = s
                        }
                    }
                }
                MusicEventIteratorNextEvent(it)
                MusicEventIteratorHasCurrentEvent(it, &has)
            }
            if notes > 0 { song.tracks.append(RollTrack(id: Int(t), name: name, noteCount: notes)) }
        }
        song.notes.sort { $0.start < $1.start }
        song.duration = song.notes.map(\.end).max() ?? 0
        if let lo = song.notes.map(\.pitch).min(), let hi = song.notes.map(\.pitch).max() {
            song.lowPitch = max(0, lo - 2)
            song.highPitch = min(127, max(hi + 2, song.lowPitch + 24))
        }
        return song
    }
}

// MARK: - Playback

final class MidiPlayback: ObservableObject {
    @Published var song: MidiSong?
    @Published var url: URL?
    @Published private(set) var playing = false
    @Published var error: String?
    /// Seconds visible in the piano roll.
    @Published var zoom: Double = 30 { didSet { transport.zoom = zoom } }
    /// Playhead and scroll position. Not published: while playing, the views read it every frame.
    private var transport = RollTransport(zoom: 30)
    private var player: AVMIDIPlayer?
    private var sync: Timer?

    init() {
        // Playhead and play state follow the user's actions; this corrects them against the player,
        // which also is what notices the end of the song.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.syncWithPlayer() }
        RunLoop.main.add(timer, forMode: .common)
        sync = timer
    }

    private static let soundBank: URL? = {
        let p = "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls"
        return FileManager.default.fileExists(atPath: p) ? URL(fileURLWithPath: p) : nil
    }()

    /// The clock everything here runs on. Matches the dates `TimelineView` hands out.
    private var now: Double { Date().timeIntervalSinceReferenceDate }

    func open(_ u: URL) {
        if u == url, song != nil { return }
        stop()
        url = u
        error = nil
        song = MidiSong.load(u)
        if song == nil { error = "Couldn't read this MIDI file." }
        player = try? AVMIDIPlayer(contentsOf: u, soundBankURL: Self.soundBank)
        player?.prepareToPlay()
        transport = RollTransport(songDuration: song?.duration ?? 0, playerDuration: player?.duration ?? 0, zoom: zoom)
    }

    // What to draw at a given moment ------------------------------------------

    func position(at date: Date) -> Double { transport.position(at: date.timeIntervalSinceReferenceDate) }
    func windowStart(at date: Date) -> Double { transport.windowStart(at: date.timeIntervalSinceReferenceDate) }
    var span: Double { transport.span }

    // Control -----------------------------------------------------------------

    func toggle() { playing ? pause() : play() }

    func play() {
        guard let p = player else { return }
        start(p, from: transport.atEnd(at: now) ? 0 : p.currentPosition)
    }

    private func start(_ p: AVMIDIPlayer, from position: Double) {
        p.currentPosition = position
        p.play(nil)
        transport.play(from: position, at: now)
        playing = true
    }

    func pause() {
        player?.stop()
        transport.pause(at: now)
        // Resume from exactly where the playhead stands.
        player?.currentPosition = transport.position(at: now)
        playing = false
    }

    func stop() {
        player?.stop()
        player?.currentPosition = 0
        transport.moveTo(0, at: now)
        playing = false
    }

    func seek(_ t: Double) {
        guard let p = player else { return }
        let target = max(0, min(t, p.duration))
        if playing {
            p.stop()
            start(p, from: target)
        } else {
            p.currentPosition = target
            transport.moveTo(target, at: now)
        }
        objectWillChange.send()
    }

    func pan(to start: Double) {
        objectWillChange.send()
        transport.pan(to: start)
    }

    func endPan() {
        objectWillChange.send()
        transport.endPan(at: now)
    }

    private func syncWithPlayer() {
        guard playing, let p = player else { return }
        if transport.sync(playerPosition: p.currentPosition, playerIsPlaying: p.isPlaying, at: now) {
            playing = false
        }
    }
}

// MARK: - Piano roll

struct PianoRoll: View {
    let song: MidiSong
    @ObservedObject var playback: MidiPlayback
    @State private var dragAnchor: Double?

    private let keyW: CGFloat = 34

    var body: some View {
        // No minimum interval: run at whatever rate the display does.
        TimelineView(.animation(paused: !playback.playing)) { frame in
            GeometryReader { geo in
                let now = playback.position(at: frame.date)
                let span = playback.span
                let start = playback.windowStart(at: frame.date)
                Canvas { ctx, size in
                    draw(ctx: ctx, size: size, start: start, span: span, now: now)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            let w = geo.size.width - keyW
                            if abs(g.translation.width) > 3 {
                                if dragAnchor == nil { dragAnchor = start }
                                playback.pan(to: dragAnchor! - Double(g.translation.width / w) * span)
                            }
                        }
                        .onEnded { g in
                            if dragAnchor == nil {
                                let w = geo.size.width - keyW
                                let x = Double(max(0, g.location.x - keyW) / w)
                                playback.seek(start + x * span)
                            } else {
                                playback.endPan()
                            }
                            dragAnchor = nil
                        }
                )
            }
        }
    }

    private func draw(ctx: GraphicsContext, size: CGSize, start: Double, span: Double, now: Double) {
        let lo = song.lowPitch, hi = song.highPitch
        let rows = CGFloat(hi - lo + 1)
        let rowH = size.height / rows
        let w = size.width - keyW
        func x(_ t: Double) -> CGFloat { keyW + CGFloat((t - start) / span) * w }
        func y(_ p: Int) -> CGFloat { CGFloat(hi - p) * rowH }

        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x0E0F14)))

        // Row stripes for black keys, octave lines on C.
        for p in lo...hi {
            let isBlack = [1, 3, 6, 8, 10].contains(p % 12)
            if isBlack {
                ctx.fill(Path(CGRect(x: keyW, y: y(p), width: w, height: rowH)), with: .color(Color(hex: 0x121319)))
            }
            if p % 12 == 0 {
                ctx.fill(Path(CGRect(x: keyW, y: y(p) + rowH - 0.5, width: w, height: 0.5)), with: .color(Color(hex: 0x22222A)))
            }
        }

        // Second grid.
        let step: Double = span > 120 ? 10 : span > 40 ? 5 : span > 12 ? 1 : 0.5
        var t = (start / step).rounded(.down) * step
        while t < start + span {
            let gx = x(t)
            if gx >= keyW {
                ctx.fill(Path(CGRect(x: gx, y: 0, width: 0.5, height: size.height)), with: .color(Color(hex: 0x1C1D24)))
            }
            t += step
        }

        // Notes, one path per track: a fill per note is too slow for 120 frames a second.
        let minW: CGFloat = 1.5
        var paths: [Int: Path] = [:]
        var sounding = Path()
        for n in song.notes {
            if n.end < start { continue }
            if n.start > start + span { break }
            let nx = max(keyW, x(n.start))
            let nw = max(minW, x(n.end) - nx)
            let r = CGRect(x: nx, y: y(n.pitch) + 0.5, width: nw, height: max(1.5, rowH - 1))
            let corner = min(2, rowH / 3)
            let shape = CGSize(width: corner, height: corner)
            if n.start <= now && now < n.end && playback.playing {
                sounding.addRoundedRect(in: r, cornerSize: shape)
            } else {
                paths[n.track, default: Path()].addRoundedRect(in: r, cornerSize: shape)
            }
        }
        for t in song.tracks {
            if let p = paths[t.id] { ctx.fill(p, with: .color(t.color.opacity(0.9))) }
        }
        ctx.fill(sounding, with: .color(.white))

        // Keyboard.
        for p in lo...hi {
            let isBlack = [1, 3, 6, 8, 10].contains(p % 12)
            let r = CGRect(x: 0, y: y(p), width: keyW - 2, height: rowH)
            ctx.fill(Path(r), with: .color(isBlack ? Color(hex: 0x23232B) : Color(hex: 0xCFD2DC)))
            if p % 12 == 0 && rowH >= 5 {
                ctx.draw(Text("C\(p / 12 - 1)").font(.system(size: min(9, rowH * 1.4), weight: .medium, design: .monospaced))
                    .foregroundColor(Color(hex: 0x5A5C68)), at: CGPoint(x: keyW - 5, y: y(p) + rowH / 2), anchor: .trailing)
            }
        }
        ctx.fill(Path(CGRect(x: keyW - 2, y: 0, width: 2, height: size.height)), with: .color(Color(hex: 0x0B0C10)))

        // Playhead.
        let px = x(now)
        if px >= keyW && px <= size.width {
            ctx.fill(Path(CGRect(x: px - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(Color(hex: 0xFF5577)))
            ctx.fill(Path(ellipseIn: CGRect(x: px - 4, y: -4, width: 8, height: 8)), with: .color(Color(hex: 0xFF5577)))
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}
