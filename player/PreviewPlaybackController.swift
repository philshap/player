//
//  PreviewPlaybackController.swift
//  player
//

@preconcurrency import AVFoundation
import Foundation
import Observation

/// Manages preview/cue playback on the right channel, allowing the DJ to
/// audition any track independently of the main playlist output.
///
/// Conceptually a single-track `PlaybackController` — no playlist, no prefetch,
/// no inter-track gap. Adds cue-point bypass (for setting/adjusting cue points
/// while auditioning) and `unload()` for clearing the loaded track.
@Observable
final class PreviewPlaybackController: PlaybackController {

    /// When true, ignores cue points and plays the full track.
    /// Useful for setting/adjusting cue points while auditioning.
    var bypassCuePoints: Bool = false {
        didSet {
            guard oldValue != bypassCuePoints, let track = currentTrack else { return }
            // Recompute duration so the UI seek bar reflects the new range.
            duration = effectiveDuration(for: track)
        }
    }

    override var shouldApplyCuePoints: Bool { !bypassCuePoints }

    // MARK: - Init

    init(audioEngine: AudioEngineManager) {
        super.init(audioEngine: audioEngine, outputChannel: .right)
    }

    // MARK: - Loading / Unloading

    /// Loads `track` into the preview player and begins playback from the start.
    func load(_ track: Track) {
        playTrack(track)
    }

    /// A fully decoded track, with the routing it was decoded for.
    struct DecodedTrack {
        let buffer: AVAudioPCMBuffer
        let outputChannel: AudioEngineManager.OutputChannel
    }

    /// Moves to `time` in `track`, measured from the start of the file. Never starts
    /// playback: a playing track keeps playing and a paused one stays paused. If `track`
    /// isn't in the preview player it is loaded paused, replacing the current one;
    /// passing `decoded` avoids the delay of reading the file.
    func cue(_ track: Track, at time: TimeInterval, decoded: DecodedTrack? = nil) {
        if currentTrack?.id != track.id {
            // playTrack() carries the old track's playing state over, so clear it first.
            reset()
            // The routing or the hardware's sample rate may have changed since decoding.
            let isUsable = decoded?.outputChannel == outputChannel
                && decoded?.buffer.format.sampleRate == audioEngine.playerFormat?.sampleRate
            playTrack(track, cachedBuffer: isUsable ? decoded?.buffer : nil, startPlayback: false)
        }
        seek(to: time - (trackTime - currentTime))
    }

    /// Plays `track` from `time`, measured from the start of the file.
    func audition(_ track: Track, from time: TimeInterval, decoded: DecodedTrack? = nil) {
        cue(track, at: time, decoded: decoded)
        resume()
    }

    /// Returns to the start when the track ends, so that Play works again: the player
    /// node has nothing left to play at the end.
    override func onTrackCompletion(generation: Int) {
        guard playbackGeneration == generation else { return }
        stop()
    }

    /// Stops playback and clears the loaded track and its buffer.
    func unload() {
        reset()
    }

}
