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
    @Published var playing = false
    @Published var error: String?
    private var player: AVMIDIPlayer?
    private var sync: Timer?

    init() {
        // The player is the source of truth for play state; keep the UI in step with it.
        sync = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self else { return }
            let p = self.player?.isPlaying ?? false
            if p != self.playing { self.playing = p }
        }
    }

    private static let soundBank: URL? = {
        let p = "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls"
        return FileManager.default.fileExists(atPath: p) ? URL(fileURLWithPath: p) : nil
    }()

    func open(_ u: URL) {
        if u == url, song != nil { return }
        stop()
        url = u
        error = nil
        song = MidiSong.load(u)
        if song == nil { error = "Couldn't read this MIDI file." }
        player = try? AVMIDIPlayer(contentsOf: u, soundBankURL: Self.soundBank)
        player?.prepareToPlay()
    }

    var currentTime: Double { player?.currentPosition ?? 0 }

    func toggle() { (player?.isPlaying ?? false) ? pause() : play() }

    func play() {
        guard let p = player else { return }
        if p.currentPosition >= p.duration - 0.05 { p.currentPosition = 0 }
        p.play(nil)
        playing = true
    }

    func pause() {
        player?.stop()
        playing = false
    }

    func stop() {
        player?.stop()
        player?.currentPosition = 0
        playing = false
    }

    func seek(_ t: Double) {
        guard let p = player else { return }
        let was = playing
        if was { p.stop() }
        p.currentPosition = max(0, min(t, p.duration))
        if was { play() }
        objectWillChange.send()
    }
}

// MARK: - Piano roll

struct PianoRoll: View {
    let song: MidiSong
    @ObservedObject var playback: MidiPlayback
    @Binding var zoom: Double  // seconds visible
    @State private var viewStart: Double = 0
    @State private var dragAnchor: Double?

    private let keyW: CGFloat = 34

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !playback.playing)) { _ in
            GeometryReader { geo in
                let now = playback.currentTime
                let span = min(zoom, max(song.duration, 1))
                let start = followedStart(now: now, span: span)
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
                                viewStart = clampStart(dragAnchor! - Double(g.translation.width / w) * span, span: span)
                            }
                        }
                        .onEnded { g in
                            if dragAnchor == nil {
                                let w = geo.size.width - keyW
                                let x = Double(max(0, g.location.x - keyW) / w)
                                playback.seek(start + x * span)
                                viewStart = start
                            }
                            dragAnchor = nil
                        }
                )
            }
        }
        .onChange(of: playback.url) { _ in viewStart = 0 }
    }

    private func clampStart(_ s: Double, span: Double) -> Double {
        max(0, min(s, max(0, song.duration - span)))
    }

    private func followedStart(now: Double, span: Double) -> Double {
        guard playback.playing, dragAnchor == nil else { return clampStart(viewStart, span: span) }
        // Keep the playhead in view: page along when it nears the right edge.
        var s = viewStart
        if now < s || now > s + span * 0.85 { s = now - span * 0.15 }
        s = clampStart(s, span: span)
        if s != viewStart { DispatchQueue.main.async { viewStart = s } }
        return s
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

        // Notes.
        let colors = Dictionary(uniqueKeysWithValues: song.tracks.map { ($0.id, $0.color) })
        let minW: CGFloat = 1.5
        for n in song.notes {
            if n.end < start { continue }
            if n.start > start + span { break }
            let nx = max(keyW, x(n.start))
            let nw = max(minW, x(n.end) - nx)
            let r = CGRect(x: nx, y: y(n.pitch) + 0.5, width: nw, height: max(1.5, rowH - 1))
            let active = n.start <= now && now < n.end && playback.playing
            let c = colors[n.track] ?? .white
            ctx.fill(Path(roundedRect: r, cornerRadius: min(2, rowH / 3)), with: .color(active ? .white : c.opacity(0.9)))
        }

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
