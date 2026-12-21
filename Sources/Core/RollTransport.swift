import Foundation

// The preview's playhead and scroll position as pure functions of time. Everything the piano
// roll draws is read from here, so rendering a frame never has to change any state.
//
// Times are seconds on the host clock (any epoch), positions are seconds into the song.

/// A playhead that runs on the host clock and is only nudged by the MIDI player.
///
/// `AVMIDIPlayer.currentPosition` advances in uneven, buffer-sized steps. Drawing it directly
/// makes the playhead hop, so it is used as a reference to correct drift against instead.
struct PlayheadClock {
    /// Drift up to this is left alone.
    static let tolerance = 0.05
    /// Drift from here on (the Mac slept, audio stalled) is corrected at once.
    static let snapThreshold = 0.5
    /// Smaller drift is worked off by running this much faster or slower, never by jumping.
    static let correctionRate = 0.25
    /// Player readings per drift check.
    static let window = 6

    let duration: Double
    private(set) var running = false
    private var anchorTime = 0.0
    private var anchorPosition = 0.0
    private var correction = 0.0
    private var drifts: [Double] = []

    init(duration: Double) { self.duration = max(0, duration) }

    func position(at time: Double) -> Double {
        guard running else { return anchorPosition }
        // A frame can carry a timestamp from just before the anchor.
        let elapsed = max(0, time - anchorTime)
        let ramp = abs(correction) / Self.correctionRate
        let applied = ramp > 0 ? correction * min(1, elapsed / ramp) : 0
        return clamp(anchorPosition + elapsed + applied)
    }

    mutating func start(from position: Double, at time: Double) {
        anchor(position, at: time)
        running = true
    }

    mutating func stop(at position: Double) {
        anchor(position, at: 0)
        running = false
    }

    /// Feed in the player's own position now and then.
    mutating func sync(playerPosition: Double, at time: Double) {
        guard running else { return }
        drifts.append(playerPosition - position(at: time))
        guard drifts.count >= Self.window else { return }
        // Between steps the reported position lags behind the audio but never leads it, so the
        // largest reading is the honest one. Averaging would mistake the steps for drift.
        let drift = drifts.max()!
        drifts = []
        guard abs(drift) > Self.tolerance else { return }
        let here = position(at: time)
        if abs(drift) >= Self.snapThreshold {
            anchor(here + drift, at: time)
        } else {
            anchor(here, at: time)
            correction = drift
        }
    }

    private mutating func anchor(_ position: Double, at time: Double) {
        anchorPosition = clamp(position)
        anchorTime = time
        correction = 0
        drifts = []
    }

    private func clamp(_ p: Double) -> Double { max(0, min(p, duration)) }
}

/// Playhead plus the visible part of the song.
struct RollTransport {
    /// While following, the playhead sits this far into the view and the notes scroll past it.
    static let followFraction = 0.3
    /// How long the view takes to glide to the playhead when it starts out somewhere else.
    static let glideTime = 0.6
    /// The player needs a moment to report "playing" after it was started.
    static let settleTime = 0.4
    private static let endSlack = 0.05

    /// Seconds visible, as set by the zoom slider.
    var zoom: Double
    let songDuration: Double
    private var clock: PlayheadClock
    private var view: Scroll = .resting(0)
    private var settledAt = 0.0

    private enum Scroll {
        /// Stays put: paused, or the user is dragging.
        case resting(Double)
        /// Stays put until the playhead reaches `followFraction`, then scrolls with it.
        case holding(Double)
        /// Closes the distance `offset` to the followed position, then scrolls with the playhead.
        case gliding(offset: Double, since: Double)
    }

    init(songDuration: Double = 0, playerDuration: Double = 0, zoom: Double) {
        self.songDuration = songDuration
        self.zoom = zoom
        clock = PlayheadClock(duration: max(songDuration, playerDuration))
    }

    // Reading ----------------------------------------------------------------

    var playing: Bool { clock.running }
    var span: Double { min(zoom, max(songDuration, 1)) }

    func position(at time: Double) -> Double { clock.position(at: time) }

    func atEnd(at time: Double) -> Bool { position(at: time) >= clock.duration - Self.endSlack }

    func windowStart(at time: Double) -> Double {
        switch view {
        case .resting(let start):
            return clampStart(start)
        case .holding(let start):
            return clampStart(max(start, followed(at: time)))
        case .gliding(let offset, let since):
            let x = max(0, min(1, (time - since) / Self.glideTime))
            let remaining = 1 - x * x * (3 - 2 * x)
            return clampStart(followed(at: time) + offset * remaining)
        }
    }

    // Changing ---------------------------------------------------------------

    mutating func play(from position: Double, at time: Double) {
        let start = windowStart(at: time)
        clock.start(from: position, at: time)
        settledAt = time + Self.settleTime
        follow(from: start, at: time)
    }

    mutating func pause(at time: Double) {
        let start = windowStart(at: time)
        clock.stop(at: clock.position(at: time))
        view = .resting(start)
    }

    /// Move the playhead without playing. The view stays where it is.
    mutating func moveTo(_ position: Double, at time: Double) {
        let start = windowStart(at: time)
        clock.stop(at: position)
        view = .resting(start)
    }

    mutating func pan(to start: Double) { view = .resting(clampStart(start)) }

    mutating func endPan(at time: Double) {
        if playing { follow(from: windowStart(at: time), at: time) }
    }

    /// Compare notes with the player. Returns true if it turns out to have stopped by itself.
    mutating func sync(playerPosition: Double, playerIsPlaying: Bool, at time: Double) -> Bool {
        guard playing else { return false }
        if playerIsPlaying {
            clock.sync(playerPosition: playerPosition, at: time)
            return false
        }
        guard time >= settledAt else { return false }
        let ended = playerPosition >= clock.duration - Self.endSlack
        pause(at: time)
        if ended { clock.stop(at: clock.duration) }
        return true
    }

    // ------------------------------------------------------------------------

    private mutating func follow(from start: Double, at time: Double) {
        let now = position(at: time)
        let target = followed(at: time)
        if now >= start, target <= start {
            view = .holding(start)
        } else {
            view = .gliding(offset: start - target, since: time)
        }
    }

    private func followed(at time: Double) -> Double {
        clampStart(position(at: time) - Self.followFraction * span)
    }

    private func clampStart(_ s: Double) -> Double { max(0, min(s, max(0, songDuration - span))) }
}
