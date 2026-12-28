//
//  PlaybackController.swift
//  player
//
//  Shared single-track playback machinery. Buffer-based playback with
//  cue-point-aware slicing, async loading, position tracking, and seeking.
//
//  Subclassed by:
//    - PreviewPlaybackController — adds bypassCuePoints, unload.
//    - MainPlaybackController    — adds playlist, prefetch, gap, play counts.
//

@preconcurrency import AVFoundation
import Foundation
import Observation

/// Controls playback on a single player-node + mixer pair.
///
/// Each controller owns its own `AVAudioPlayerNode` and `AVAudioMixerNode`; the shared
/// `AudioEngineManager` provides the `AVAudioEngine` instance, buffer format, serial
/// dispatch queue, and configuration-change handling. All transport methods call
/// directly onto this controller's own nodes.
///
/// ### Reliability design
/// Each track is fully decoded into an `AVAudioPCMBuffer` (in the background) before
/// playback begins, eliminating disk I/O on the audio render thread. Seeking slices
/// the in-memory buffer (a memcpy, ~1–2 ms) rather than re-reading the file.
///
/// If the buffer isn't yet loaded when a seek arrives, the controller falls back to
/// loading synchronously on a background task before applying the seek.
@Observable
class PlaybackController {

    // MARK: - Dependencies

    @ObservationIgnored let audioEngine: AudioEngineManager

    /// Set by AppState when a library folder is opened.
    @ObservationIgnored var libraryFolderURL: URL?

    // MARK: - Audio Graph (owned)

    @ObservationIgnored let player = AVAudioPlayerNode()
    @ObservationIgnored let mixer  = AVAudioMixerNode()

    /// Pending seek work item — cancelled when a newer seek arrives so rapid
    /// seeks (e.g. slider dragging) skip stale positions instead of queuing.
    /// Must only be accessed from the main thread.
    @ObservationIgnored private var pendingSeek: DispatchWorkItem?

    /// Monotonically increasing counter used to correlate seek log events.
    @ObservationIgnored private var seekSerial: Int = 0

    /// True while the user is actively dragging a seek slider.
    /// Intermediate seeks use prepareSeek only; player.play() is deferred to endInteractiveSeek().
    @ObservationIgnored private(set) var isInteractiveSeeking = false
    @ObservationIgnored private var interactiveSeekWasPlaying = false

    // MARK: - Observable State

    // Writable at module-internal scope so subclasses in other files can update them
    // (e.g. PreviewPlaybackController recomputes `duration` when cue-point bypass toggles,
    // MainPlaybackController mutates state during playlist transitions).
    // External callers should treat these as read-only.
    var currentTrack: Track?
    var isPlaying:    Bool         = false
    var currentTime:  TimeInterval = 0
    var duration:     TimeInterval = 0

    /// Which output channel(s) newly loaded buffers will carry signal in.
    /// Changing this does not affect a currently-playing track until the next buffer loads.
    var outputChannel: AudioEngineManager.OutputChannel

    /// Output volume (0.0 ... 1.0) for this controller's mixer. Stored (not
    /// computed from `mixer`) so SwiftUI observes changes.
    var volume: Float = 1 {
        didSet { mixer.outputVolume = volume.clamped(to: 0...1) }
    }

    // MARK: - Internal Playback State

    /// Time offset (seconds) at which the currently scheduled slice begins.
    /// Used to convert the player node's accumulated sample time into
    /// a track-relative `currentTime`.
    @ObservationIgnored var seekTimeOffset: TimeInterval = 0

    @ObservationIgnored var positionTimer: Timer?

    /// Full decoded buffer for the current track — kept in memory so seeks can
    /// slice it without re-reading from disk or resolving bookmarks.
    @ObservationIgnored var currentFullBuffer: AVAudioPCMBuffer?

    /// The current track's cue points as of when it was loaded. Playback positions are
    /// relative to these, so editing the track must not change them mid-play; see
    /// `reloadCuePoints()`.
    @ObservationIgnored private var loadedCuePoints: (cueIn: TimeInterval?, cueOut: TimeInterval?)

    /// Cancellable background load task (initial load + slow-path seeks).
    @ObservationIgnored var loadTask: Task<Void, Never>?

    /// Incremented on every play/seek/stop so stale completion callbacks are discarded.
    @ObservationIgnored var playbackGeneration: Int = 0

    // MARK: - Waveform

    /// Peak-amplitude data for the currently loaded track, set asynchronously after the buffer loads.
    var waveformData: WaveformData?

    @ObservationIgnored private var waveformGeneration: Int = 0

    // MARK: - Init

    init(audioEngine: AudioEngineManager,
         outputChannel: AudioEngineManager.OutputChannel) {
        self.audioEngine   = audioEngine
        self.outputChannel = outputChannel
        audioEngine.attach(self, player: player, mixer: mixer)
    }

    deinit {
        loadTask?.cancel()
        positionTimer?.invalidate()
    }

    // MARK: - Overridable Hooks

    /// When `false`, cue points on tracks are ignored (plays the full file).
    /// PreviewPlaybackController overrides this via `bypassCuePoints`.
    var shouldApplyCuePoints: Bool { true }

    /// When `true`, `waveformData` spans the whole file rather than cue-in to cue-out.
    var waveformCoversWholeFile: Bool { false }

    /// Called on the main thread when a track's buffer has finished playing.
    /// The generation matches the generation at schedule time — subclasses should
    /// only act if `self.playbackGeneration == generation`.
    ///
    /// Default behavior: stop playback. Subclasses (MainPlaybackController) override
    /// to auto-advance the playlist.
    func onTrackCompletion(generation: Int) {
        guard playbackGeneration == generation else { return }
        isPlaying = false
        stopPositionTimer()
    }

    /// Called immediately before `playTrack` starts loading/scheduling a new track.
    /// Subclasses hook this to cancel pending work (prefetch, gap).
    func willStartTrack(_ track: Track, generation: Int) {}

    /// Called on the main thread immediately after a new track's slice has been
    /// scheduled on the player. Use this to kick off post-start work (prefetching).
    func didStartTrack(_ track: Track, generation: Int) {}

    // MARK: - Transport Controls

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    /// Call when a seek slider drag begins.
    /// Pauses the player immediately and suppresses all audio-node operations for
    /// intermediate drag events. endInteractiveSeek() applies the final position once.
    func beginInteractiveSeek() {
        guard !isInteractiveSeeking else { return }
        isInteractiveSeeking = true
        interactiveSeekWasPlaying = isPlaying
        if isPlaying {
            isPlaying = false
            stopPositionTimer()
            audioEngine.playerQueue.async { [player] in
                player.pause()
            }
        }
    }

    /// Call when a seek slider drag ends.
    /// Applies the final seek position with a single stop+schedule+(play if needed).
    func endInteractiveSeek() {
        guard isInteractiveSeeking else { return }
        isInteractiveSeeking = false
        guard let track = currentTrack else { return }
        commitSeek(to: currentTime, track: track, startPlayback: interactiveSeekWasPlaying)
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        stopPositionTimer()
        audioEngine.playerQueue.async { [player] in
            player.pause()
        }
    }

    func resume() {
        guard !isPlaying, currentTrack != nil else { return }
        // The engine may have stopped behind our back (system sleep, device
        // removal). play() on a stopped engine raises an uncatchable
        // NSException, so make sure it is running before dispatching.
        do {
            try audioEngine.ensureRunning()
        } catch {
            print("\(type(of: self)): engine start failed on resume — \(error.localizedDescription)")
            return
        }
        isPlaying = true
        startPositionTimer()
        audioEngine.playerQueue.async { [player, engine = audioEngine.engine] in
            // Re-check on the queue: the engine can stop again between the
            // ensureRunning() above and this block executing.
            guard engine.isRunning else { return }
            player.play()
        }
    }

    /// Stops playback and parks the buffer at position 0 so `resume()` works after.
    /// Retains `currentTrack` and `currentFullBuffer`.
    /// Subclasses can override to add extra cleanup (e.g. main clears playlist state).
    func stop() {
        loadTask?.cancel()
        loadTask = nil
        playbackGeneration += 1
        isPlaying = false
        currentTime = 0
        seekTimeOffset = 0
        stopPositionTimer()
        // Park the buffer at position 0 so resume() works after stop.
        // Falls back to a plain stop when no buffer is loaded yet.
        if let fullBuffer = currentFullBuffer, let track = currentTrack {
            parkAtZero(fullBuffer: fullBuffer, track: track)
        } else {
            stopPlayer()
        }
    }

    /// Fully clears current track and buffer. Base for `unload()` / main's `stop()`.
    func reset() {
        loadTask?.cancel()
        loadTask = nil
        playbackGeneration += 1
        stopPlayer()
        currentFullBuffer = nil
        isPlaying         = false
        currentTrack      = nil
        currentTime       = 0
        duration          = 0
        seekTimeOffset   = 0
        waveformData      = nil
        stopPositionTimer()
    }

    func seek(to time: TimeInterval) {
        guard let track = currentTrack else { return }

        seekSerial += 1

        let clamped = time.clamped(to: 0...duration)

        if isInteractiveSeeking {
            // During drag: the player is already paused by beginInteractiveSeek().
            // Just update the displayed position; endInteractiveSeek() will apply it once.
            currentTime = clamped
            return
        }

        let wasPlaying = isPlaying
        currentTime = clamped
        isPlaying   = false
        stopPositionTimer()
        commitSeek(to: clamped, track: track, startPlayback: wasPlaying)
    }

    /// Cancels any in-flight buffer load, bumps the generation, and schedules a new
    /// slice at `position`. Called by both `seek(to:)` and `endInteractiveSeek()`.
    private func commitSeek(to position: TimeInterval, track: Track, startPlayback: Bool) {
        loadTask?.cancel()
        loadTask = nil
        playbackGeneration += 1
        let gen = playbackGeneration

        willStartTrack(track, generation: gen)

        if let fullBuffer = currentFullBuffer {
            applySlice(from: fullBuffer, track: track, position: position,
                       generation: gen, startPlayback: startPlayback)
            return
        }

        // Slow path: buffer not yet loaded. Load in background, then seek.
        // Show the requested position meanwhile if resume() is called before it arrives.
        seekTimeOffset = position
        loadBuffer(for: track, generation: gen) { [weak self] buffer in
            guard let self else { return }
            self.currentFullBuffer = buffer
            if self.waveformData == nil { self.triggerWaveformAnalysis(buffer: buffer, track: track) }
            // Re-evaluate: honour a resume() that arrived while the buffer was loading.
            let shouldPlay = startPlayback || self.isPlaying
            self.applySlice(from: buffer, track: track, position: position,
                            generation: gen, startPlayback: shouldPlay)
        }
    }

    // MARK: - Playback Entry Points

    /// Starts (or prepares without starting) playback of `track`.
    /// If `cachedBuffer` is non-nil it is used directly (fast path for prefetched
    /// buffers); otherwise the buffer is loaded asynchronously on a background task.
    /// When `startPlayback` is false the track is loaded and parked at position 0 so
    /// that a subsequent `resume()` begins immediately without reloading.
    func playTrack(_ track: Track, cachedBuffer: AVAudioPCMBuffer? = nil, startPlayback: Bool = true) {
        loadTask?.cancel()
        loadTask = nil
        playbackGeneration += 1
        let gen = playbackGeneration

        seekTimeOffset = 0
        currentTrack    = track
        loadedCuePoints = (track.cuePointIn, track.cuePointOut)
        duration        = effectiveDuration(for: track)
        currentTime     = 0
        waveformData    = nil

        willStartTrack(track, generation: gen)

        if let cached = cachedBuffer {
            // Fast path: buffer already in memory — schedule synchronously.
            // Only clear the player node when we're not starting playback (avoids
            // an unnecessary stop/restart in the playing case).
            if !startPlayback { stopPlayer() }
            currentFullBuffer = cached
            triggerWaveformAnalysis(buffer: cached, track: track)
            applySlice(from: cached, track: track, position: 0, generation: gen, startPlayback: startPlayback)
            return
        }

        // Slow path: buffer must be loaded from disk.
        // Stop the player node and halt the position timer so the old track's
        // accumulated time doesn't advance against the new track's duration.
        // Clear the full-buffer cache first so seeks during async load cannot
        // reuse the previously loaded track's buffer.
        currentFullBuffer = nil
        
        // isPlaying is intentionally NOT cleared here — it captures whether the
        // user wants playback, so next/previousTrack() can read wasPlaying correctly
        // even when a second navigation arrives while the first track is still loading.
        stopPlayer()
        stopPositionTimer()

        loadBuffer(for: track, generation: gen) { [weak self] buffer in
            guard let self else { return }
            self.currentFullBuffer = buffer
            if self.waveformData == nil { self.triggerWaveformAnalysis(buffer: buffer, track: track) }
            // Re-evaluate: honour a resume() that arrived while we were loading.
            let shouldPlay = startPlayback || self.isPlaying
            self.applySlice(from: buffer, track: track, position: 0, generation: gen, startPlayback: shouldPlay)
        }
    }

    // MARK: - Cue Points

    /// Cue points to play `track` with: the loaded ones for the current track.
    private func cuePoints(for track: Track) -> (cueIn: TimeInterval?, cueOut: TimeInterval?) {
        track.id == currentTrack?.id ? loadedCuePoints : (track.cuePointIn, track.cuePointOut)
    }

    /// Current position measured from the start of the file rather than from cue-in.
    var trackTime: TimeInterval {
        currentTime + (shouldApplyCuePoints ? loadedCuePoints.cueIn ?? 0 : 0)
    }

    /// Adopts cue points edited while the track is loaded. Keeps the same place in the
    /// audio, or returns to cue-in if that place is no longer inside the cues.
    func reloadCuePoints() {
        guard let track = currentTrack else { return }
        let wasPlaying   = isPlaying
        let isAtStart    = !wasPlaying && currentTime == 0
        let previousTime = trackTime

        loadedCuePoints = (track.cuePointIn, track.cuePointOut)
        duration        = effectiveDuration(for: track)

        // Still loading: the new cue points are applied when the buffer arrives.
        guard let buffer = currentFullBuffer else { return }

        let position = previousTime - (loadedCuePoints.cueIn ?? 0)
        currentTime  = !isAtStart && position >= 0 && position < duration ? position : 0
        triggerWaveformAnalysis(buffer: buffer, track: track)
        isPlaying = false
        stopPositionTimer()
        commitSeek(to: currentTime, track: track, startPlayback: wasPlaying)
    }

    func effectiveDuration(for track: Track) -> TimeInterval {
        guard shouldApplyCuePoints else { return track.duration }
        let cues   = cuePoints(for: track)
        let cueIn  = cues.cueIn ?? 0
        let cueOut = cues.cueOut ?? track.duration
        return max(0, cueOut - cueIn)
    }

    func effectiveStartFrame(for track: Track, sampleRate: Double) -> AVAudioFramePosition {
        guard shouldApplyCuePoints else { return 0 }
        return cuePoints(for: track).cueIn.map { AVAudioFramePosition($0 * sampleRate) } ?? 0
    }

    func effectiveEndFrame(for track: Track, sampleRate: Double) -> AVAudioFramePosition? {
        guard shouldApplyCuePoints else { return nil }
        return cuePoints(for: track).cueOut.map { AVAudioFramePosition($0 * sampleRate) }
    }

    /// Slices `fullBuffer` to the playable range for `track` (cue-in..cue-out).
    /// Returns `nil` if the slice would be empty. Returns the full buffer unchanged
    /// when no cue points are configured or when cue points are bypassed.
    func sliceForCuePoints(_ fullBuffer: AVAudioPCMBuffer, track: Track, sampleRate: Double) -> AVAudioPCMBuffer? {
        let cueIn  = effectiveStartFrame(for: track, sampleRate: sampleRate)
        let cueOut = effectiveEndFrame(for: track, sampleRate: sampleRate)
        guard cueIn > 0 || cueOut != nil else { return fullBuffer }
        let end = cueOut ?? AVAudioFramePosition(fullBuffer.frameLength)
        let length = AVAudioFrameCount(end - cueIn)
        guard length > 0 else { return nil }
        return fullBuffer.sliced(fromFrame: cueIn, length: length)
    }

    // MARK: - Node Transport (own player)

    /// Stops the player node and cancels any pending seek. Does not mutate observable state.
    func stopPlayer() {
        pendingSeek?.cancel()
        pendingSeek = nil
        audioEngine.playerQueue.async { [player] in
            player.stop()
        }
    }

    /// Schedules a pre-sliced buffer for seek playback.
    ///
    /// Cancels any pending seek work item before dispatching the new one, so rapid
    /// seeks (e.g. slider dragging) skip stale positions instead of queuing up.
    /// The buffer must already be sliced to start at the desired frame — no disk I/O.
    func scheduleSeek(_ buffer: AVAudioPCMBuffer, completion: (() -> Void)? = nil) throws {
        pendingSeek?.cancel()
        seekSerial += 1
        try audioEngine.ensureRunning()
        var item: DispatchWorkItem!
        item = DispatchWorkItem { [player, engine = audioEngine.engine] in
            guard !item.isCancelled else {
                return
            }
            player.stop()
            Self.schedule(buffer, on: player, completion: completion)
            // A newer seek may have arrived while we were stopping. If so, skip play() —
            // the next item will stop() an idle player (fast) rather than a running one (slow).
            guard !item.isCancelled else {
                return
            }
            // Re-check on the queue: the engine can stop between the
            // ensureRunning() above and this block executing (e.g. system
            // sleep). play() would raise an uncatchable NSException.
            guard engine.isRunning else {
                return
            }
            player.play()
        }
        pendingSeek = item
        audioEngine.playerQueue.async(execute: item)
    }

    /// Schedules `buffer` on the player without starting playback.
    /// Call `resume()` afterwards to begin playing from the prepared position.
    ///
    /// Uses the same `pendingSeek` cancellation mechanism as `scheduleSeek`, so rapid
    /// paused-seek events cancel earlier items rather than piling up on the audio queue.
    /// Unlike `scheduleSeek` this does NOT call `player.play()`, which avoids the
    /// play→pause round-trip that can stall the serial player queue for render-cycle
    /// intervals (10–90 ms each) when many events arrive in quick succession.
    func prepareSeek(_ buffer: AVAudioPCMBuffer, completion: (() -> Void)? = nil) throws {
        pendingSeek?.cancel()
        seekSerial += 1
        try audioEngine.ensureRunning()
        var item: DispatchWorkItem!
        item = DispatchWorkItem { [player] in
            guard !item.isCancelled else {
                return
            }
            player.stop()
            Self.schedule(buffer, on: player, completion: completion)
        }
        pendingSeek = item
        audioEngine.playerQueue.async(execute: item)
    }

    // MARK: - Position / Sample-Rate Queries

    func playbackPosition() -> TimeInterval? {
        guard let nodeTime   = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else { return nil }
        return Double(playerTime.sampleTime) / playerTime.sampleRate
    }

    // MARK: - Configuration-Change / Sleep Hooks

    /// Saved across `handleEngineConfigurationChange` → `resumeAfterEngineRestart`
    /// so the engine manager can restore playing state after the engine starts.
    @ObservationIgnored private var wasPlayingBeforeConfigChange = false

    /// Called by `AudioEngineManager` when the system is about to sleep.
    /// Pauses playback and clears any saved auto-resume intent: playback
    /// intentionally stays paused after the machine wakes.
    func handleSystemWillSleep() {
        wasPlayingBeforeConfigChange = false
        pause()
    }

    /// Called by `AudioEngineManager` when the audio hardware configuration changes.
    /// Saves playing state, stops the player node (prevents any auto-resume on
    /// reconnect), and re-establishes graph connections with the new format.
    func handleEngineConfigurationChange() {
        wasPlayingBeforeConfigChange = isPlaying
        isPlaying = false
        // Bump generation so any in-flight buffer completion or prefetch task
        // captured against the pre-change generation is discarded as stale.
        playbackGeneration += 1
        stopPlayer()
        audioEngine.connect(player: player, mixer: mixer)
    }

    /// Called by `AudioEngineManager` after `engine.start()` succeeds.
    ///
    /// The engine's pre-notification internal stop drops any scheduled buffer
    /// on the player node. Re-schedule the loaded track here so that subsequent
    /// `resume()` calls have a buffer to play. Whether playback restarts
    /// immediately or stays parked depends on `wasPlayingBeforeConfigChange`:
    /// playing → resume from `currentTime`; paused → re-schedule parked so the
    /// user's pause state is preserved.
    func resumeAfterEngineRestart() {
        let wasPlaying = wasPlayingBeforeConfigChange
        wasPlayingBeforeConfigChange = false
        guard let track = currentTrack else { return }

        // Fast path: existing buffer's rate matches the new player format.
        if let buffer = currentFullBuffer,
           buffer.format.sampleRate == audioEngine.playerFormat?.sampleRate {
            applySlice(from: buffer, track: track, position: currentTime,
                       generation: playbackGeneration, startPlayback: wasPlaying)
            return
        }

        // Sample rate changed: reload the buffer at the new format from the
        // current position. Generation has already been bumped in
        // handleEngineConfigurationChange; reuse it so the load's completion
        // matches a single coherent attempt.
        let savedTime = currentTime
        let gen = playbackGeneration
        currentFullBuffer = nil
        willStartTrack(track, generation: gen)
        loadBuffer(for: track, generation: gen) { [weak self] buffer in
            guard let self else { return }
            self.currentFullBuffer = buffer
            if self.waveformData == nil { self.triggerWaveformAnalysis(buffer: buffer, track: track) }
            self.applySlice(from: buffer, track: track, position: savedTime,
                            generation: gen, startPlayback: wasPlaying)
        }
    }

    // MARK: - Slicing & Scheduling

    /// Slices `fullBuffer` starting at `position` (seconds relative to cue-in) through
    /// cue-out, then either starts playback immediately (`startPlayback: true`) or
    /// parks the buffer at that position so `resume()` can begin without reloading.
    private func applySlice(from fullBuffer: AVAudioPCMBuffer,
                            track: Track,
                            position: TimeInterval,
                            generation gen: Int,
                            startPlayback: Bool = true) {
        let bufferSampleRate = fullBuffer.format.sampleRate
        let cueInFrame       = effectiveStartFrame(for: track, sampleRate: bufferSampleRate)
        let cueOutFrame      = effectiveEndFrame(for: track, sampleRate: bufferSampleRate)
        let absoluteFrame    = cueInFrame + AVAudioFramePosition(position * bufferSampleRate)

        seekTimeOffset = position

        let slice: AVAudioPCMBuffer?
        if let cueOut = cueOutFrame {
            let remaining = cueOut - absoluteFrame
            if remaining > 0 {
                slice = fullBuffer.sliced(fromFrame: absoluteFrame, length: AVAudioFrameCount(remaining))
            } else {
                slice = nil
            }
        } else {
            slice = fullBuffer.sliced(fromFrame: absoluteFrame)
        }

        guard let buffer = slice else { return }

        do {
            if startPlayback {
                try scheduleSeek(buffer) { [weak self] in
                    self?.handleTrackCompletion(generation: gen)
                }
                isPlaying = true
                startPositionTimer()
            } else {
                try prepareSeek(buffer) { [weak self] in
                    self?.handleTrackCompletion(generation: gen)
                }
                isPlaying = false
            }
            didStartTrack(track, generation: gen)
        } catch {
            print("\(type(of: self)): schedule error — \(error.localizedDescription)")
        }
    }

    /// Parks `fullBuffer` at position 0 on the player without starting playback,
    /// so a subsequent `resume()` begins at the beginning of the track.
    private func parkAtZero(fullBuffer: AVAudioPCMBuffer, track: Track) {
        let bufferSampleRate = fullBuffer.format.sampleRate
        seekTimeOffset = 0
        guard let slice = sliceForCuePoints(fullBuffer, track: track, sampleRate: bufferSampleRate) else {
            stopPlayer()
            return
        }
        do {
            try prepareSeek(slice)
        } catch {
            print("\(type(of: self)): prepare-seek error — \(error.localizedDescription)")
        }
    }

    /// Loads the full buffer for `track` on a background task, then invokes
    /// `onLoaded` on the main actor. No-ops if the generation has advanced or the
    /// task was cancelled before completion.
    private func loadBuffer(for track: Track,
                            generation gen: Int,
                            onLoaded: @escaping (AVAudioPCMBuffer) -> Void) {
        let url      = track.accessibleURL(libraryFolderURL: libraryFolderURL)
        let channel  = outputChannel
        guard let format = audioEngine.playerFormat else { return }

        // .utility (below default) avoids a Thread Performance Checker priority
        // inversion: AVAudioFile.read internally waits on default-QoS threads,
        // and a higher-QoS task waiting on a lower-QoS one trips the warning.
        loadTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                let buffer = try AudioEngineManager.loadBuffer(
                    url: url,
                    outputChannel: channel,
                    playerFormat: format
                )
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, self.playbackGeneration == gen else { return }
                    onLoaded(buffer)
                }
            } catch {
                print("\(type(of: self)): load error — \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Track Completion

    /// Internal completion dispatcher — called from the audio thread via the
    /// scheduleBuffer callback. Hops to main, checks the generation, and forwards
    /// to `onTrackCompletion(generation:)` (overridable).
    ///
    /// `.dataPlayedBack` fires both on natural buffer end *and* when the engine
    /// stops out from under the player — including when AVAudioEngine internally
    /// stops itself ahead of an `AVAudioEngineConfigurationChange`. In the latter
    /// case the audio-thread callback is dispatched to main *before* the config-
    /// change notification handler runs, so the generation guard alone is still
    /// satisfied. Distinguish the two by also checking `engine.isRunning`:
    /// natural completions fire with the engine still running; forced stops fire
    /// after the engine has gone idle.
    func handleTrackCompletion(generation gen: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.playbackGeneration == gen,
                  self.audioEngine.engine.isRunning else { return }
            self.onTrackCompletion(generation: gen)
        }
    }

    // MARK: - Position Timer

    func startPositionTimer() {
        stopPositionTimer()
        positionTimer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.updatePosition()
        }
        RunLoop.main.add(positionTimer!, forMode: .common)
    }

    func stopPositionTimer() {
        positionTimer?.invalidate()
        positionTimer = nil
    }

    private func updatePosition() {
        guard isPlaying else { return }

        if let position = playbackPosition() {
            let computed = position + seekTimeOffset
            currentTime       = max(0, min(computed, duration))
        } else if !player.isPlaying {
            // Engine stopped unexpectedly (e.g. audio device removed). Reflect that.
            isPlaying = false
        }
    }

    // MARK: - Waveform Analysis

    /// Analyzes `buffer` off the main thread and publishes `waveformData` when done.
    ///
    /// Uses its own generation counter so a result from a superseded track is discarded
    /// even if it arrives after the next track's analysis has already started.
    func triggerWaveformAnalysis(buffer: AVAudioPCMBuffer, track: Track) {
        waveformGeneration += 1
        let gen        = waveformGeneration
        let sampleRate = buffer.format.sampleRate
        let wholeFile  = AVAudioFramePosition(buffer.frameLength)
        let startFrame = waveformCoversWholeFile ? 0 : effectiveStartFrame(for: track, sampleRate: sampleRate)
        let endFrame   = waveformCoversWholeFile ? wholeFile
                         : effectiveEndFrame(for: track, sampleRate: sampleRate) ?? wholeFile
        let channel    = outputChannel

        Task.detached(priority: .utility) { [weak self] in
            let data = WaveformAnalyzer.analyze(
                buffer: buffer,
                startFrame: startFrame,
                endFrame: endFrame,
                outputChannel: channel
            )
            await MainActor.run { [weak self] in
                guard let self, self.waveformGeneration == gen else { return }
                self.waveformData = data
            }
        }
    }

    // MARK: - Private Static

    private static func schedule(_ buffer: AVAudioPCMBuffer,
                                 on player: AVAudioPlayerNode,
                                 completion: (() -> Void)?) {
        if let completion {
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                completion()
            }
        } else {
            player.scheduleBuffer(buffer)
        }
    }
}
