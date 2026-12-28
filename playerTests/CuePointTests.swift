//
//  CuePointTests.swift
//  playerTests
//

import AVFoundation
import SwiftUI
import XCTest
@testable import player

@MainActor
final class CuePointTests: XCTestCase {

    // MARK: - CueRange

    func test_unsetCues_sitAtTrackEnds_andStoreNil() {
        let range = CueRange(cueIn: nil, cueOut: nil, duration: 100)
        XCTAssertEqual(range.cueIn, 0)
        XCTAssertEqual(range.cueOut, 100)
        XCTAssertNil(range.storedCueIn)
        XCTAssertNil(range.storedCueOut)
    }

    func test_cueDraggedBackToEnd_storesNil() {
        var range = CueRange(cueIn: 10, cueOut: 90, duration: 100)
        XCTAssertEqual(range.storedCueIn, 10)
        XCTAssertEqual(range.storedCueOut, 90)
        range.moveCueIn(to: -5)
        range.moveCueOut(to: 500)
        XCTAssertNil(range.storedCueIn)
        XCTAssertNil(range.storedCueOut)
    }

    func test_cuesCannotCross() {
        var range = CueRange(cueIn: 10, cueOut: 50, duration: 100)
        range.moveCueIn(to: 80)
        XCTAssertEqual(range.cueIn, 49)
        range.moveCueOut(to: 0)
        XCTAssertEqual(range.cueOut, 50)
    }

    func test_invalidStoredCues_andShortTracks_giveValidRange() {
        let crossed = CueRange(cueIn: 80, cueOut: 20, duration: 100)
        XCTAssertLessThan(crossed.cueIn, crossed.cueOut)
        let short = CueRange(cueIn: 0.2, cueOut: 0.4, duration: 0.5)
        XCTAssertEqual(short.cueIn, 0)
        XCTAssertEqual(short.cueOut, 0.5)
    }

    // MARK: - Editing cues on a loaded track

    private func makeTrack(duration: Double) throws -> Track {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let frames = AVAudioFrameCount(duration * 44_100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = sin(Float(i) * 0.05) * 0.1 }
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).caf")
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return Track(relativePath: url.lastPathComponent, fileURL: url, title: "T", duration: duration)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func test_reload_keepsPlaceInAudio_orReturnsToCueIn() async throws {
        let deck = PreviewPlaybackController(audioEngine: AudioEngineManager())
        let track = try makeTrack(duration: 20)
        deck.playTrack(track, startPlayback: false)
        await waitUntil { deck.currentFullBuffer != nil }
        deck.seek(to: 10)

        track.cuePointIn = 4
        XCTAssertEqual(deck.duration, 20, "Editing the track alone must not affect the deck")
        deck.reloadCuePoints()
        XCTAssertEqual(deck.duration, 16)
        XCTAssertEqual(deck.currentTime, 6)
        XCTAssertEqual(deck.trackTime, 10)

        track.cuePointOut = 8
        deck.reloadCuePoints()
        XCTAssertEqual(deck.duration, 4)
        XCTAssertEqual(deck.trackTime, 4)
    }

    func test_mainDeck_ignoresCueEditsWhilePlaying() async throws {
        let deck = MainPlaybackController(audioEngine: AudioEngineManager())
        deck.volume = 0
        let track = try makeTrack(duration: 20)
        deck.loadTracks([track])
        deck.play()
        await waitUntil { deck.isPlaying && deck.currentFullBuffer != nil }
        XCTAssertTrue(deck.isPlaying)

        track.cuePointOut = 5
        deck.reloadCuePoints()
        XCTAssertTrue(deck.isPlaying)
        XCTAssertEqual(deck.duration, 20)

        deck.pause()
        deck.reloadCuePoints()
        XCTAssertEqual(deck.duration, 5)
        deck.stop()
    }

    func test_audition_playsFromTimeInFile_whetherOrNotLoaded() async throws {
        let deck = PreviewPlaybackController(audioEngine: AudioEngineManager())
        deck.volume = 0
        let track = try makeTrack(duration: 20)
        track.cuePointIn = 5

        deck.audition(track, from: 12)
        await waitUntil { deck.isPlaying && deck.currentFullBuffer != nil }
        XCTAssertTrue(deck.isPlaying)
        XCTAssertEqual(deck.trackTime, 12, accuracy: 1)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(deck.trackTime, 12.2, accuracy: 1)

        deck.stop()
        deck.audition(track, from: 8)
        XCTAssertTrue(deck.isPlaying)
        XCTAssertEqual(deck.trackTime, 8, accuracy: 1)
        deck.stop()
    }

    func test_cue_movesPositionWithoutChangingPlayState() async throws {
        let deck = PreviewPlaybackController(audioEngine: AudioEngineManager())
        deck.volume = 0
        let track = try makeTrack(duration: 20)
        track.cuePointIn = 5

        deck.cue(track, at: 12)
        await waitUntil { deck.currentFullBuffer != nil }
        XCTAssertFalse(deck.isPlaying, "Loading by click must not start playback")
        XCTAssertEqual(deck.trackTime, 12, accuracy: 0.01)

        deck.resume()
        deck.cue(track, at: 8)
        XCTAssertTrue(deck.isPlaying, "A playing track keeps playing")

        deck.pause()
        deck.cue(track, at: 15)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(deck.isPlaying, "A paused track stays paused")
        XCTAssertEqual(deck.trackTime, 15, accuracy: 0.01)
        deck.resume()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(deck.trackTime, 15.2, accuracy: 0.3)

        // Clicking in another track's editor while this one plays.
        let other = try makeTrack(duration: 20)
        deck.cue(other, at: 3)
        await waitUntil { deck.currentFullBuffer != nil }
        XCTAssertFalse(deck.isPlaying)
        XCTAssertEqual(deck.trackTime, 3, accuracy: 0.01)
        deck.stop()
    }

    func test_audition_withDecodedAudio_startsWithoutReadingFile() throws {
        let engine = AudioEngineManager()
        let deck = PreviewPlaybackController(audioEngine: engine)
        deck.volume = 0
        let track = try makeTrack(duration: 20)
        track.cuePointIn = 5
        let buffer = try AudioEngineManager.loadBuffer(
            url: track.accessibleURL(libraryFolderURL: nil), outputChannel: .right,
            playerFormat: engine.playerFormat)
        let decoded = PreviewPlaybackController.DecodedTrack(buffer: buffer, outputChannel: .right)

        // No waiting: the deck must be ready as soon as the call returns.
        deck.audition(track, from: 12, decoded: decoded)
        XCTAssertTrue(deck.currentFullBuffer === buffer)
        XCTAssertTrue(deck.isPlaying)
        XCTAssertEqual(deck.trackTime, 12, accuracy: 0.1)

        // Audio decoded for the old routing would come out of the wrong channel.
        deck.unload()
        deck.outputChannel = .both
        deck.cue(track, at: 12, decoded: decoded)
        XCTAssertNil(deck.currentFullBuffer)
        deck.unload()
    }

    func test_previewReturnsToCueInAtEnd_andCanPlayAgain() async throws {
        let deck = PreviewPlaybackController(audioEngine: AudioEngineManager())
        deck.volume = 0
        let track = try makeTrack(duration: 20)
        track.cuePointIn = 5
        deck.audition(track, from: 19.5)
        await waitUntil { deck.isPlaying && deck.currentFullBuffer != nil }
        await waitUntil { !deck.isPlaying }
        XCTAssertFalse(deck.isPlaying)
        XCTAssertEqual(deck.trackTime, 5)

        deck.togglePlayPause()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(deck.isPlaying)
        XCTAssertEqual(deck.trackTime, 5.3, accuracy: 0.3)
        deck.stop()
    }

    // MARK: - Playhead

    /// A line whose thickness or brightness changes with its position blinks as it travels.
    func test_playheadLine_looksTheSameAtEveryPosition() throws {
        for scale in [1.0, 2.0] {
            var looks: Set<[UInt8]> = []
            for step in 0..<40 {
                let view = CuePlayheadLine(fraction: 0.4 + Double(step) * 0.0013)
                    .frame(width: 100, height: 4)
                    .environment(\.displayScale, scale)
                let renderer = ImageRenderer(content: view)
                renderer.scale = scale
                let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                let row = (0..<image.pixelsWide).map {
                    UInt8((image.colorAt(x: $0, y: 1)?.alphaComponent ?? 0) * 255)
                }
                looks.insert(row.filter { $0 > 0 })
            }
            XCTAssertEqual(looks.count, 1, "At \(scale)x the line is drawn as \(looks)")
        }
    }

    // MARK: - Dragging

    private final class RangeBox { var range: CueRange; var commits = 0; init(_ r: CueRange) { range = r } }

    /// Drags on a hosted waveform with real mouse events. The track is laid out at 1 pt per second.
    private func drag(from start: CGFloat, to end: CGFloat, in box: RangeBox) async {
        let tab: CGFloat = 14, height: CGFloat = 100
        let width = box.range.duration + 2 * tab
        let view = CueWaveformView(
            waveform: WaveformData(peaks: [0.5, 1]),
            range: Binding(get: { box.range }, set: { box.range = $0 }),
            onCommit: { box.commits += 1 }, onSelectPosition: { _ in }
        ) { EmptyView() }.frame(width: width, height: height)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        defer { window.close() }
        try? await Task.sleep(for: .milliseconds(100))

        let steps: [(NSEvent.EventType, CGFloat)] = [
            (.leftMouseDown, start), (.leftMouseDragged, (start + end) / 2),
            (.leftMouseDragged, end), (.leftMouseUp, end),
        ]
        for (type, x) in steps {
            let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x + tab, y: 50), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            window.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    func test_draggingHandles_movesCues_andCommitsOnce() async {
        let box = RangeBox(CueRange(cueIn: nil, cueOut: nil, duration: 400))
        // Grab the middle of each tab; the cue moves by the drag distance.
        await drag(from: -7, to: 93, in: box)
        XCTAssertEqual(box.range.cueIn, 100, accuracy: 0.5)
        XCTAssertEqual(box.range.cueOut, 400)
        XCTAssertEqual(box.commits, 1)
        await drag(from: 407, to: 307, in: box)
        XCTAssertEqual(box.range.cueIn, 100, accuracy: 0.5)
        XCTAssertEqual(box.range.cueOut, 300, accuracy: 0.5)
        XCTAssertEqual(box.commits, 2)
    }
}
