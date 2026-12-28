//
//  CueEditorView.swift
//  player
//

@preconcurrency import AVFoundation
import SwiftData
import SwiftUI

/// Window for adjusting one track's cue points on a waveform of the whole track.
/// Edits are saved when a drag ends; auditioning goes through the preview deck.
struct CueEditorView: View {
    static let windowID = "cue-editor"

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Query private var matches: [Track]

    @State private var waveform: WaveformData?
    @State private var range: CueRange?
    @State private var loadFailed = false
    /// The audio behind the waveform, kept so the preview deck needn't read the file again.
    @State private var decoded: PreviewPlaybackController.DecodedTrack?

    /// How much of the track to play when auditioning the cue-out point.
    private static let cueOutLeadIn: TimeInterval = 5

    init(trackID: UUID) {
        _matches = Query(filter: #Predicate<Track> { $0.id == trackID })
    }

    var body: some View {
        Group {
            if let track = matches.first {
                editor(for: track)
            }
        }
        .frame(minWidth: 820, minHeight: 260)
        // The track may be deleted from the library while this window is open.
        .onChange(of: matches.isEmpty, initial: true) {
            if matches.isEmpty { dismiss() }
        }
    }

    private func editor(for track: Track) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                TrackArtworkView(data: track.artworkData, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.headline).lineLimit(1)
                    Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }

            if loadFailed {
                ContentUnavailableView(
                    "Can't Read Audio File",
                    systemImage: "waveform.slash",
                    description: Text("The file may be missing from the library folder.")
                )
            } else if let waveform, let current = range {
                CueWaveformView(
                    waveform: waveform,
                    range: Binding(get: { range ?? current }, set: { range = $0 }),
                    onCommit: { commit(to: track) },
                    onSelectPosition: { appState.previewPlayback.cue(track, at: $0, decoded: decoded) }
                ) {
                    CuePlayhead(trackID: track.id, duration: current.duration)
                }
                controls(for: track, range: current)
            } else {
                ProgressView("Loading waveform…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding()
        .navigationTitle("Cue Points — \(track.title)")
        .task(id: track.id) { await loadWaveform(of: track) }
        .onDisappear { decoded = nil }
        // Follow changes made elsewhere, e.g. cleared in the metadata editor.
        .onChange(of: [track.cuePointIn, track.cuePointOut]) {
            guard let range else { return }
            self.range = CueRange(cueIn: track.cuePointIn, cueOut: track.cuePointOut, duration: range.duration)
        }
    }

    private func controls(for track: Track, range current: CueRange) -> some View {
        let preview = appState.previewPlayback
        let isLoaded = preview.currentTrack?.id == track.id
        let isPlaying = isLoaded && preview.isPlaying

        return HStack(spacing: 16) {
            CueTimeStepper(label: "In", time: current.cueIn, color: .green) { delta in
                range?.moveCueIn(to: current.cueIn + delta)
                commit(to: track)
            }

            Spacer()

            Button {
                if isLoaded {
                    preview.togglePlayPause()
                } else {
                    audition(track, from: current.cueIn)
                }
            } label: {
                Label(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                    .frame(width: 16)
            }
            .help(isPlaying ? "Pause" : "Play from the current position")
            Button { preview.stop() } label: {
                Label("Stop", systemImage: "stop.fill")
                    .labelStyle(.iconOnly)
                    .frame(width: 16)
            }
            .disabled(!isLoaded)
            .help("Stop and return to the cue-in point")

            Button("Play from Cue In", systemImage: "backward.end.fill") {
                audition(track, from: current.cueIn)
            }
            Button("Play to Cue Out", systemImage: "forward.end.fill") {
                audition(track, from: max(current.cueIn, current.cueOut - Self.cueOutLeadIn))
            }
            .help("Play the last \(Int(Self.cueOutLeadIn)) seconds before the cue-out point")

            Button("Reset") {
                range = CueRange(cueIn: nil, cueOut: nil, duration: current.duration)
                commit(to: track)
            }
            .disabled(current.storedCueIn == nil && current.storedCueOut == nil)
            .help("Move both cues back to the start and end of the track")

            Spacer()

            CueTimeStepper(label: "Out", time: current.cueOut, color: .red) { delta in
                range?.moveCueOut(to: current.cueOut + delta)
                commit(to: track)
            }
        }
        .focusable(false)
    }

    // MARK: - Actions

    private func commit(to track: Track) {
        guard let range else { return }
        appState.setCuePoints(in: range.storedCueIn, out: range.storedCueOut, for: track)
    }

    private func audition(_ track: Track, from time: TimeInterval) {
        appState.previewPlayback.audition(track, from: time, decoded: decoded)
    }

    private func loadWaveform(of track: Track) async {
        let url = track.accessibleURL(libraryFolderURL: appState.libraryFolderURL)
        guard let format = appState.audioEngine.playerFormat else {
            loadFailed = true
            return
        }

        let preview = appState.previewPlayback
        let channel = preview.outputChannel
        let loadedBuffer = preview.currentTrack?.id == track.id ? preview.currentFullBuffer : nil

        let result = await Task.detached(priority: .utility) { () -> (AVAudioPCMBuffer, WaveformData, TimeInterval)? in
            guard let buffer = try? loadedBuffer ?? AudioEngineManager.loadBuffer(
                url: url, outputChannel: channel, playerFormat: format
            ) else { return nil }
            let data = WaveformAnalyzer.analyze(
                buffer: buffer,
                startFrame: 0,
                endFrame: AVAudioFramePosition(buffer.frameLength),
                // Preview audio always has signal on the right, whether routed there or to both.
                outputChannel: .right
            )
            return (buffer, data, Double(buffer.frameLength) / buffer.format.sampleRate)
        }.value

        guard !Task.isCancelled else { return }
        guard let (buffer, data, duration) = result, duration > 0 else {
            loadFailed = true
            return
        }
        // Use the decoded length, not the file's metadata: playback can't slice past it.
        waveform = data
        // A buffer borrowed from the deck may predate a routing change, so don't hand it back.
        if loadedBuffer == nil {
            decoded = .init(buffer: buffer, outputChannel: channel)
        }
        range = CueRange(cueIn: track.cuePointIn, cueOut: track.cuePointOut, duration: duration)
    }
}

// MARK: - Waveform with Cue Handles

/// Whole-track waveform with draggable cue handles. Audio outside the cues is dimmed.
/// Clicking between the cues moves the playback position there.
struct CueWaveformView<Playhead: View>: View {
    let waveform: WaveformData
    @Binding var range: CueRange
    let onCommit: () -> Void
    let onSelectPosition: (TimeInterval) -> Void
    @ViewBuilder let playhead: Playhead

    /// Distance from the pointer to the handle's line when the drag began, so
    /// grabbing the edge of a handle doesn't move it.
    @State private var grabOffset: CGFloat?

    /// Each handle's tab sits outside the range it bounds, so the two never overlap.
    private static var tabWidth: CGFloat { 14 }
    private static var spaceName: String { "cueWaveform" }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let inX = x(of: range.cueIn, width: width)
            let outX = x(of: range.cueOut, width: width)

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    let bars = barsPath(in: size)
                    context.fill(bars, with: .color(.secondary.opacity(0.3)))
                    context.clip(to: Path(CGRect(x: inX, y: 0, width: outX - inX, height: size.height)))
                    context.fill(bars, with: .color(.accentColor))
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    let time = time(atX: location.x, width: width)
                    if time >= range.cueIn, time < range.cueOut { onSelectPosition(time) }
                }

                playhead.allowsHitTesting(false)

                handle(isCueIn: true, width: width, height: proxy.size.height)
                    .offset(x: inX - Self.tabWidth)
                handle(isCueIn: false, width: width, height: proxy.size.height)
                    .offset(x: outX)
            }
            .coordinateSpace(.named(Self.spaceName))
        }
        // Leave room for the tabs when the cues are at the ends of the track.
        .padding(.horizontal, Self.tabWidth)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    private func handle(isCueIn: Bool, width: CGFloat, height: CGFloat) -> some View {
        let color: Color = isCueIn ? .green : .red
        return ZStack(alignment: isCueIn ? .topTrailing : .topLeading) {
            Color.clear
            color.frame(width: 2)
            UnevenRoundedRectangle(
                topLeadingRadius: isCueIn ? 4 : 0, bottomLeadingRadius: isCueIn ? 4 : 0,
                bottomTrailingRadius: isCueIn ? 0 : 4, topTrailingRadius: isCueIn ? 0 : 4
            )
            .fill(color)
            .frame(width: Self.tabWidth, height: 26)
            .overlay {
                Image(systemName: isCueIn ? "chevron.right" : "chevron.left")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: Self.tabWidth, height: height)
        .contentShape(Rectangle())
        .pointerStyle(.columnResize)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.spaceName))
                .onChanged { value in
                    let current = isCueIn ? range.cueIn : range.cueOut
                    let offset = grabOffset ?? value.startLocation.x - x(of: current, width: width)
                    grabOffset = offset
                    // Ignore a plain click, which would otherwise round the cue to a pixel.
                    guard value.translation != .zero else { return }
                    let target = time(atX: value.location.x - offset, width: width)
                    if isCueIn { range.moveCueIn(to: target) } else { range.moveCueOut(to: target) }
                }
                .onEnded { _ in
                    grabOffset = nil
                    onCommit()
                }
        )
        .accessibilityElement()
        .accessibilityLabel(isCueIn ? "Cue in" : "Cue out")
        .accessibilityValue((isCueIn ? range.cueIn : range.cueOut).mmssTenths())
        .accessibilityAdjustableAction { direction in
            let delta: TimeInterval = direction == .increment ? 1 : -1
            if isCueIn {
                range.moveCueIn(to: range.cueIn + delta)
            } else {
                range.moveCueOut(to: range.cueOut + delta)
            }
            onCommit()
        }
    }

    private func x(of time: TimeInterval, width: CGFloat) -> CGFloat {
        range.duration > 0 ? time / range.duration * width : 0
    }

    private func time(atX x: CGFloat, width: CGFloat) -> TimeInterval {
        width > 0 ? x / width * range.duration : 0
    }

    private func barsPath(in size: CGSize) -> Path {
        let binWidth = size.width / CGFloat(max(waveform.peaks.count, 1))
        let midY = size.height / 2
        var path = Path()
        for (bin, peak) in waveform.peaks.enumerated() {
            let half = max(CGFloat(peak) * midY * 0.9, 0.5)
            path.addRect(CGRect(x: CGFloat(bin) * binWidth, y: midY - half, width: binWidth, height: half * 2))
        }
        return path
    }
}

// MARK: - Playhead (isolated observation)

/// Sole observer of the preview deck's `currentTime`, so the waveform isn't redrawn on every tick.
private struct CuePlayhead: View {
    let trackID: UUID
    let duration: TimeInterval
    @Environment(AppState.self) private var appState

    var body: some View {
        let preview = appState.previewPlayback
        if preview.currentTrack?.id == trackID, duration > 0 {
            let fraction = (preview.trackTime / duration).clamped(to: 0...1)
            CuePlayheadLine(fraction: fraction)
        }
    }
}

/// The vertical line marking the playback position, at `fraction` of the available width.
struct CuePlayheadLine: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(.primary)
                // Whole points only: a fractional width is rounded differently at each
                // position on a 1x display, which makes the moving line blink.
                .frame(width: 2)
                .offset(x: fraction * proxy.size.width)
        }
    }
}

// MARK: - Time Readout

/// Shows a cue's time with a stepper for adjustments finer than a drag allows.
private struct CueTimeStepper: View {
    let label: String
    let time: TimeInterval
    let color: Color
    let onStep: (TimeInterval) -> Void

    var body: some View {
        Stepper {
            HStack(spacing: 4) {
                Text(label).foregroundStyle(color).fontWeight(.semibold)
                Text(time.mmssTenths()).monospacedDigit()
            }
        } onIncrement: {
            onStep(0.1)
        } onDecrement: {
            onStep(-0.1)
        }
        .fixedSize()
        .help("Adjust by 0.1 seconds")
    }
}
