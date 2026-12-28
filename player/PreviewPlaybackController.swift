//
//  PreviewPlaybackController.swift
//  player
//

import AVFoundation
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

    /// The deck shows the cue points on a waveform of the whole track.
    override var waveformCoversWholeFile: Bool { true }

    /// Decoded length of the loaded track, falling back to its metadata while loading.
    var fileDuration: TimeInterval {
        // `currentFullBuffer` isn't observed; `waveformData` arrives just after it and is.
        if waveformData != nil, let buffer = currentFullBuffer {
            return Double(buffer.frameLength) / buffer.format.sampleRate
        }
        return currentTrack?.duration ?? 0
    }

    // MARK: - Init

    init(audioEngine: AudioEngineManager) {
        super.init(audioEngine: audioEngine, outputChannel: .right)
    }

    // MARK: - Loading / Unloading

    /// Loads `track` into the preview player and begins playback from the start.
    func load(_ track: Track) {
        playTrack(track)
    }

    /// Loads `track` without playing it, replacing the current one. Does nothing if
    /// `track` is already in the preview player.
    func loadPaused(_ track: Track) {
        guard currentTrack?.id != track.id else { return }
        // playTrack() carries the old track's playing state over, so clear it first.
        reset()
        playTrack(track, startPlayback: false)
    }

    /// Seeks to `time` measured from the start of the file rather than from cue-in.
    func seek(toTrackTime time: TimeInterval) {
        seek(to: time - (trackTime - currentTime))
    }

    /// Plays the loaded track from `time`, measured from the start of the file.
    func play(fromTrackTime time: TimeInterval) {
        seek(toTrackTime: time)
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
