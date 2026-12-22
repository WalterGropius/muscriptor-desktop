import XCTest
@testable import MuScriptorCore

/// A player like AVMIDIPlayer: starts late and reports its position in steps.
private struct SteppedPlayer {
    var startedAt = 0.0
    var from = 0.0
    var latency = 0.0
    var step = 0.0
    var rate = 1.0

    func audible(at t: Double) -> Double { from + max(0, t - startedAt - latency) * rate }
    func reported(at t: Double) -> Double {
        let p = audible(at: t) - from
        return from + (step > 0 ? (p / step).rounded(.down) * step : p)
    }
}

final class RollTransportTests: XCTestCase {
    private let frame = 1.0 / 120

    /// Plays for `seconds` and returns (time, position, windowStart) per frame.
    private func run(_ r: inout RollTransport, _ player: SteppedPlayer, from t0: Double, seconds: Double)
        -> [(t: Double, pos: Double, start: Double)] {
        var out: [(t: Double, pos: Double, start: Double)] = []
        for i in 0..<Int(seconds / frame) {
            let t = t0 + Double(i) * frame
            if i % 6 == 0 { _ = r.sync(playerPosition: player.reported(at: t), playerIsPlaying: true, at: t) }
            out.append((t, r.position(at: t), r.windowStart(at: t)))
        }
        return out
    }

    private func assertSmooth(_ frames: [(t: Double, pos: Double, start: Double)], line: UInt = #line) {
        for (a, b) in zip(frames, frames.dropFirst()) {
            let speed = (b.pos - a.pos) / (b.t - a.t)
            XCTAssertGreaterThanOrEqual(speed, 0.7, "playhead slowed or went back at \(b.t)", line: line)
            XCTAssertLessThanOrEqual(speed, 1.3, "playhead jumped at \(b.t)", line: line)
        }
    }

    func testPlayheadIsPerfectlyEvenDespiteSteppedPlayer() {
        // Steps larger than the 50 ms tolerance must not be taken for drift either.
        for step in [0.0, 0.0116, 0.0232, 0.0929] {
            var r = RollTransport(songDuration: 300, playerDuration: 300, zoom: 30)
            r.play(from: 0, at: 1000)
            let frames = run(&r, SteppedPlayer(startedAt: 1000, step: step), from: 1000, seconds: 20)
            for f in frames { XCTAssertEqual(f.pos, f.t - 1000, accuracy: 1e-6, "step \(step)") }
        }
    }

    func testLateAudioStartIsWorkedOffSmoothly() {
        var r = RollTransport(songDuration: 300, playerDuration: 300, zoom: 30)
        let player = SteppedPlayer(startedAt: 50, latency: 0.18, step: 0.0232)
        r.play(from: 0, at: 50)
        let frames = run(&r, player, from: 50, seconds: 10)
        assertSmooth(frames)
        for f in frames where f.t > 53 {
            XCTAssertEqual(f.pos, player.audible(at: f.t), accuracy: 0.075)
        }
    }

    func testStaysInSyncWithAPlayerOnAnotherClock() {
        var r = RollTransport(songDuration: 700, playerDuration: 700, zoom: 30)
        let player = SteppedPlayer(startedAt: 0, step: 0.0232, rate: 1.001)
        r.play(from: 0, at: 0)
        let frames = run(&r, player, from: 0, seconds: 600)
        assertSmooth(frames)
        for f in frames { XCTAssertEqual(f.pos, player.audible(at: f.t), accuracy: 0.08) }
    }

    func testLargeGapSnaps() {
        var r = RollTransport(songDuration: 300, playerDuration: 300, zoom: 30)
        r.play(from: 0, at: 0)
        // Host clock ran on for a minute while the audio stood still.
        for i in 0..<PlayheadClock.window {
            _ = r.sync(playerPosition: 2, playerIsPlaying: true, at: 60 + Double(i) * 0.001)
        }
        XCTAssertEqual(r.position(at: 60.005), 2, accuracy: 0.02)
    }

    func testFrameStampedBeforePlayDoesNotRunBackwards() {
        var r = RollTransport(songDuration: 300, playerDuration: 300, zoom: 30)
        r.play(from: 12, at: 100)
        XCTAssertEqual(r.position(at: 99.99), 12)
    }

    // The view ---------------------------------------------------------------

    func testViewHoldsThenScrollsWithThePlayheadFixed() {
        var r = RollTransport(songDuration: 300, playerDuration: 300, zoom: 10)
        r.play(from: 0, at: 0)
        let frames = run(&r, SteppedPlayer(step: 0.0232), from: 0, seconds: 60)
        for f in frames {
            XCTAssertEqual(f.start, max(0, f.pos - 3), accuracy: 1e-6)
        }
    }

    func testViewNeverJumps() {
        // Play from a click near the right edge, from a view panned past or before the playhead, and
        // up to the end of the song. No page turns: a frame may move the view by a sliver only.
        for (pan, from) in [(0.0, 9.5), (40.0, 5.0), (0.0, 80.0), (50.0, 55.0), (85.0, 92.0)] {
            var r = RollTransport(songDuration: 100, playerDuration: 100, zoom: 10)
            r.pan(to: pan)
            r.play(from: from, at: 0)
            XCTAssertEqual(r.windowStart(at: 0), pan, accuracy: 1e-9, "first frame must not move")
            let player = SteppedPlayer(from: from, step: 0.0232)
            let frames = run(&r, player, from: 0, seconds: min(20, 100 - from))
            let distance = abs(pan - from) + 10
            for (a, b) in zip(frames, frames.dropFirst()) {
                XCTAssertLessThan(abs(b.start - a.start), distance * 0.03, "pan \(pan) from \(from) at \(b.t)")
            }
            for f in frames where f.t > RollTransport.glideTime {
                XCTAssertGreaterThanOrEqual(f.pos, f.start)
                XCTAssertLessThanOrEqual(f.pos, f.start + r.span + 1e-6)
            }
        }
    }

    func testPausingAndResumingKeepsPlayheadAndView() {
        var r = RollTransport(songDuration: 100, playerDuration: 100, zoom: 10)
        r.play(from: 0, at: 0)
        _ = run(&r, SteppedPlayer(step: 0.0232), from: 0, seconds: 20)
        let (pos, start) = (r.position(at: 20), r.windowStart(at: 20))
        r.pause(at: 20)
        XCTAssertFalse(r.playing)
        XCTAssertEqual(r.position(at: 500), pos)
        XCTAssertEqual(r.windowStart(at: 500), start)
        r.play(from: r.position(at: 500), at: 500)
        XCTAssertEqual(r.position(at: 500), pos)
        XCTAssertEqual(r.windowStart(at: 500), start, accuracy: 1e-9)
    }

    func testDraggingWhilePlayingMovesOnlyTheView() {
        var r = RollTransport(songDuration: 100, playerDuration: 100, zoom: 10)
        r.play(from: 20, at: 0)
        r.pan(to: 60)
        XCTAssertEqual(r.windowStart(at: 2), 60)
        XCTAssertEqual(r.position(at: 2), 22, accuracy: 1e-9)
        r.endPan(at: 2)
        XCTAssertEqual(r.windowStart(at: 2), 60, accuracy: 1e-9)
        XCTAssertEqual(r.windowStart(at: 3), 20, accuracy: 1e-9)
    }

    func testPanIsClampedToTheSong() {
        var r = RollTransport(songDuration: 100, playerDuration: 100, zoom: 10)
        r.pan(to: -5)
        XCTAssertEqual(r.windowStart(at: 0), 0)
        r.pan(to: 500)
        XCTAssertEqual(r.windowStart(at: 0), 90)
        r.zoom = 400
        XCTAssertEqual(r.span, 100)
        XCTAssertEqual(r.windowStart(at: 0), 0)
    }

    // Play state --------------------------------------------------------------

    func testPlayerReportingStoppedRightAfterPlayIsIgnored() {
        var r = RollTransport(songDuration: 100, playerDuration: 100, zoom: 10)
        r.play(from: 0, at: 0)
        XCTAssertFalse(r.sync(playerPosition: 0, playerIsPlaying: false, at: 0.05))
        XCTAssertTrue(r.playing)
        XCTAssertTrue(r.sync(playerPosition: 7, playerIsPlaying: false, at: 7))
        XCTAssertFalse(r.playing)
        XCTAssertEqual(r.position(at: 9), 7, accuracy: 1e-9)
    }

    func testEndOfSongParksPlayheadAtTheEnd() {
        var r = RollTransport(songDuration: 100, playerDuration: 101, zoom: 10)
        r.play(from: 95, at: 0)
        XCTAssertTrue(r.sync(playerPosition: 101, playerIsPlaying: false, at: 5.9))
        XCTAssertEqual(r.position(at: 5.9), 101)
        XCTAssertTrue(r.atEnd(at: 5.9))
        XCTAssertEqual(r.windowStart(at: 5.9), 90, accuracy: 1e-9)
    }
}
