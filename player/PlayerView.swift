//
//  PlayerView.swift
//  player
//

import SwiftUI
import AppKit

// MARK: - Artwork Color Extraction

private extension NSImage {
    /// Extracts the dominant saturated hue from the image using a 16×16
    /// downsample and a 36-bucket hue histogram. Falls back to nil if the
    /// image is mostly grey/black.
    func dominantAccentColor() -> NSColor? {
        guard let cgImage = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var raw = [UInt8](repeating: 0, count: 16 * 16 * 4)
        guard let ctx = CGContext(
            data: &raw, width: 16, height: 16,
            bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: 16, height: 16))

        var buckets = [Int](repeating: 0, count: 36)
        var satAcc  = [CGFloat](repeating: 0, count: 36)
        var briAcc  = [CGFloat](repeating: 0, count: 36)

        for i in 0..<(16 * 16) {
            let r = CGFloat(raw[i*4])   / 255
            let g = CGFloat(raw[i*4+1]) / 255
            let b = CGFloat(raw[i*4+2]) / 255
            let hi = max(r, g, b), lo = min(r, g, b)
            let delta = hi - lo
            guard delta > 0.15, hi > 0.1 else { continue }
            var h: CGFloat
            if hi == r      { h = (g - b) / delta }
            else if hi == g { h = 2 + (b - r) / delta }
            else            { h = 4 + (r - g) / delta }
            h = (h / 6).truncatingRemainder(dividingBy: 1)
            if h < 0 { h += 1 }
            let bucket = Int(h * 36) % 36
            buckets[bucket] += 1
            satAcc[bucket] += delta / hi
            briAcc[bucket] += hi
        }

        guard let (idx, cnt) = buckets.enumerated()
                                .max(by: { $0.element < $1.element }),
              cnt > 0 else { return nil }

        let c = CGFloat(cnt)
        return NSColor(
            hue:        CGFloat(idx) / 36,
            saturation: max(0.55, satAcc[idx] / c),
            brightness: max(0.65, briAcc[idx] / c),
            alpha:      1
        )
    }
}

// MARK: - Tint Color Helpers

/// Extracts a tint Color from album artwork, falling back to a hash-based hue.
private func tintColor(for track: Track?) -> Color {
    guard let track else { return .accentColor }
    if let data = track.artworkData,
       let image = NSImage(data: data),
       let nsColor = image.dominantAccentColor() {
        return Color(nsColor)
    }
    var v: UInt64 = 14695981039346656037
    for c in (track.title + track.artist).unicodeScalars {
        v ^= UInt64(c.value)
        v = v &* 1099511628211
    }
    return Color(hue: Double(v % 360) / 360.0, saturation: 0.58, brightness: 0.84)
}

// MARK: - BPM Badge

private struct BPMBadge: View {
    let bpm: Double?
    let tint: Color

    var body: some View {
        if let bpm {
            HStack(spacing: 2) {
                Text(String(Int(bpm.rounded())))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tint.opacity(0.9))
                Text("BPM")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(tint.opacity(0.5))
            }
        }
    }
}

// MARK: - Level Meter Strip

private struct LevelMeterStrip: View {
    let tint: Color
    let level: Float

    private let segmentCount = 14

    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(0..<segmentCount, id: \.self) { i in
                let fraction = Double(i) / Double(segmentCount - 1)
                let lit = Double(level) > fraction
                Capsule()
                    .fill(segColor(fraction: fraction, lit: lit))
                    .frame(height: 4)
            }
        }
    }

    private func segColor(fraction: Double, lit: Bool) -> Color {
        guard lit else { return Color.secondary.opacity(0.2) }
        if fraction > 0.85 { return Color(red: 1.0, green: 0.35, blue: 0.29) }
        if fraction > 0.65 { return Color(red: 0.91, green: 0.70, blue: 0.29) }
        return tint
    }
}

// MARK: - Circular Transport Button

private struct TransportButton: View {
    let icon: String
    let action: () -> Void
    var isPrimary: Bool = false
    var size: CGFloat = 34
    var tint: Color = .accentColor
    var isDisabled: Bool = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isPrimary ? tint : Color.white.opacity(0.12))
                    .shadow(color: isPrimary ? tint.opacity(0.45) : .clear, radius: 7, y: 2)
                Image(systemName: icon)
                    .font(.system(size: size * 0.33, weight: .medium))
                    .foregroundStyle(isPrimary
                        ? Color.black.opacity(0.82)
                        : Color.primary.opacity(0.75))
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.38 : 1)
        .focusable(false)
    }
}

// MARK: - Channel Header

private struct ChannelHeader: View {
    let systemImage: String
    let label: String
    let tint: Color
    var showMeter: Bool = false
    var meterLevel: Float = 0

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary.opacity(0.7))
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.78))
            Spacer()
            if showMeter {
                LevelMeterStrip(tint: tint, level: meterLevel)
                    .frame(width: 84)
            }
        }
        .frame(height: 22)
    }
}

// MARK: - Up Next Card

private struct UpNextCard: View {
    let track: Track?
    var tint: Color = .accentColor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Up Next")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary.opacity(0.55))
                .kerning(0.8)
                .textCase(.uppercase)

            if let track {
                HStack(spacing: 10) {
                    TrackArtworkView(data: track.artworkData, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if !track.artist.isEmpty {
                            Text(track.artist)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary.opacity(0.65))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    BPMBadge(bpm: track.bpm, tint: tint)
                }
            } else {
                Text("—")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(.black.opacity(0.35))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

// MARK: - Deck Waveform Background

// MARK: - Main View

struct PlayerView: View {
    @Environment(AppState.self) private var appState

    /// Cached tints — recomputed only when the loaded track changes, not on every render.
    @State private var mainTint:    Color = .accentColor
    @State private var previewTint: Color = .accentColor

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                MainDeckView(
                    controller: appState.mainPlayback,
                    tint: mainTint,
                    isPerformanceMode: appState.isPerformanceMode
                )
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 16)

                Divider()
                    .opacity(0.35)

                PreviewDeckView(
                    controller: appState.previewPlayback,
                    tint: previewTint,
                    // Cue points are locked, like other edits, while performing.
                    isEditable: !appState.isPerformanceMode,
                    onSetCuePoints: { track, range in
                        appState.setCuePoints(in: range.storedCueIn, out: range.storedCueOut, for: track)
                    }
                )
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
            }
            .frame(minWidth: 520, minHeight: 470)
            .navigationTitle(appState.isPerformanceMode ? "Player — Performance" : "Player")
            .preferredColorScheme(.dark)
        }
        .task(id: appState.mainPlayback.currentTrack?.id) {
            mainTint = tintColor(for: appState.mainPlayback.currentTrack)
        }
        .task(id: appState.previewPlayback.currentTrack?.id) {
            previewTint = tintColor(for: appState.previewPlayback.currentTrack)
        }
    }
}

// MARK: - Helpers

private func waveformLevel(_ controller: some PlaybackController) -> Float {
    guard let data = controller.waveformData,
          !data.peaks.isEmpty,
          controller.duration > 0 else { return 0 }
    let fraction = controller.currentTime / controller.duration
    let idx = Int(fraction * Double(data.peaks.count)).clamped(to: 0...(data.peaks.count - 1))
    return data.peaks[idx]
}

// MARK: - Main Deck

private struct MainDeckView: View {
    let controller: MainPlaybackController
    let tint: Color
    let isPerformanceMode: Bool

    private let height: CGFloat = 162

    var body: some View {
        let isStereo = controller.outputChannel == .both

        VStack(spacing: 8) {
            // Channel header (above the waveform block)
            HStack {
                ChannelHeader(
                    systemImage: "speaker.wave.2.fill",
                    label: isStereo ? "Main Output (L+R)" : "Main Output (L)",
                    tint: tint,
                    showMeter: true,
                    meterLevel: waveformLevel(controller)
                )
                SystemVolumeSlider()
                    .padding(.leading, 6)
                Button {
                    controller.outputChannel = isStereo ? .left : .both
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.12))
                        Image(systemName: isStereo ? "speaker.2.fill" : "speaker.fill")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary.opacity(0.7))
                    }
                    .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(isStereo ? "Switch to left channel only" : "Switch to stereo output")
            }

            // Deck body — waveform fills full height, content overlaid
            ZStack {
                // Layer 0: waveform background (inset so time labels sit in the margins)
                WaveformSeekBar(
                    waveformData: controller.waveformData,
                    currentTime: controller.currentTime,
                    duration: max(controller.duration, 0.01),
                    tint: tint,
                    onBeginSeek: { controller.beginInteractiveSeek() },
                    onSeek: { controller.seek(to: $0) },
                    onEndSeek: { controller.endInteractiveSeek() }
                )
                .padding(.horizontal, 48)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(!isPerformanceMode)

                // Layer 1: time labels at vertical center, in the left/right margins
                HStack {
                    Text(controller.currentTime.mmss())
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(tint)
                        .frame(width: 46, alignment: .trailing)
                    Spacer()
                    Text(controller.duration.mmss())
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary.opacity(0.5))
                        .frame(width: 46, alignment: .leading)
                }
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)

                // Layer 3: track info + controls
                VStack(spacing: 0) {
                    // Track info
                    HStack(alignment: .center, spacing: 14) {
                        TrackArtworkView(
                            data: controller.currentTrack?.artworkData,
                            size: 60
                        )
                        VStack(alignment: .leading, spacing: 5) {
                            Text(controller.currentTrack?.title ?? "No track loaded")
                                .font(.system(size: 21, weight: .semibold))
                                .tracking(-0.3)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(controller.currentTrack != nil ? .primary : .secondary)
                            if let track = controller.currentTrack {
                                HStack(spacing: 8) {
                                    if !track.artist.isEmpty {
                                        Text(track.artist)
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary.opacity(0.85))
                                            .lineLimit(1)
                                    }
                                    if track.bpm != nil {
                                        Text("·").foregroundStyle(.secondary.opacity(0.35))
                                    }
                                    BPMBadge(bpm: track.bpm, tint: tint)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.52), in: RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if isPerformanceMode {
                            UpNextCard(track: controller.upcomingTrack, tint: tint)
                                .frame(width: 220)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)

                    Spacer(minLength: 0)

                    // Transport controls
                    VStack(spacing: 4) {
                        HStack(spacing: 4) {
                            TransportButton(
                                icon: "backward.fill",
                                action: { controller.previousTrack() },
                                size: 30, tint: tint
                            )
                            TransportButton(
                                icon: "arrow.counterclockwise",
                                action: { controller.seek(to: 0) },
                                size: 30, tint: tint,
                                isDisabled: controller.currentTrack == nil
                            )
                            TransportButton(
                                icon: controller.isPlaying ? "pause.fill" : "play.fill",
                                action: { controller.togglePlayPause() },
                                isPrimary: true, size: 40, tint: tint
                            )
                            TransportButton(
                                icon: "forward.fill",
                                action: { controller.nextTrack() },
                                size: 30, tint: tint
                            )
                            TransportButton(
                                icon: "stop.fill",
                                action: { controller.stop() },
                                size: 30, tint: tint
                            )
                            if isPerformanceMode {
                                Spacer().frame(width: 4)
                                GapPickerView(controller: controller)
                            }
                        }
                        .padding(.bottom, 10)
                    }
                }
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

// MARK: - Volume Control

/// Slider flanked by speaker icons that step the volume down/up when clicked
/// (hold to repeat). Shared by the preview deck and the system volume control.
private struct VolumeControl: View {
    @Binding var value: Float
    let step: Float
    let name: String

    var body: some View {
        HStack(spacing: 3) {
            Button { value = (value - step).clamped(to: 0...1) } label: {
                Image(systemName: "speaker.fill")
            }
            .help("\(name) down")
            Slider(
                value: Binding(get: { Double(value) }, set: { value = Float($0) }),
                in: 0...1
            )
            .focusable(false)
            .frame(width: 84)
            Button { value = (value + step).clamped(to: 0...1) } label: {
                Image(systemName: "speaker.wave.3.fill")
            }
            .help("\(name) up")
        }
        .buttonStyle(VolumeStepButtonStyle())
        .buttonRepeatBehavior(.enabled)
        .focusable(false)
    }
}

/// Icon button with a hover highlight (shows it's clickable) and a pressed
/// state (confirms the click landed).
private struct VolumeStepButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.caption)
                .foregroundStyle(
                    configuration.isPressed || isHovered
                        ? AnyShapeStyle(.primary)
                        : AnyShapeStyle(.secondary.opacity(0.55))
                )
                .scaleEffect(configuration.isPressed ? 0.85 : 1)
                .frame(width: 20, height: 20)
                .background(
                    Circle().fill(Color.white.opacity(
                        configuration.isPressed ? 0.22 : (isHovered ? 0.1 : 0)
                    ))
                )
                .contentShape(Circle())
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.1), value: isHovered)
        }
    }
}

/// The Mac's output volume (not the app mixer), with 1/64 steps for micro
/// adjustments. Hidden when the default output device has no volume control
/// (e.g. HDMI).
private struct SystemVolumeSlider: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var systemVolume = appState.systemVolume
        if systemVolume.isAvailable {
            HStack(spacing: 3) {
                Text("SYS")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .kerning(0.6)
                VolumeControl(
                    value: $systemVolume.volume,
                    step: SystemVolumeController.microStep,
                    name: "System volume"
                )
            }
        }
    }
}

// MARK: - Gap Picker (isolated observation to avoid re-rendering the whole deck)

private struct GapPickerView: View {
    let controller: MainPlaybackController

    var body: some View {
        if controller.isInGap {
            HStack(spacing: 4) {
                Text("Next in \(String(format: "%.0f", controller.gapRemaining))s")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .monospacedDigit()
                Button("Skip") { controller.nextTrack() }
                    .font(.caption)
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
            }
        } else {
            Picker("After track", selection: Binding(
                get: { controller.pauseAfterTrack ? -1.0 as TimeInterval : controller.gapDuration },
                set: { value in
                    if value == -1.0 {
                        controller.pauseAfterTrack = true
                        controller.gapDuration = 0
                    } else {
                        controller.pauseAfterTrack = false
                        controller.gapDuration = value
                    }
                }
            )) {
                Text("No gap").tag(0.0 as TimeInterval)
                Text("1s").tag(1.0 as TimeInterval)
                Text("2s").tag(2.0 as TimeInterval)
                Text("3s").tag(3.0 as TimeInterval)
                Text("5s").tag(5.0 as TimeInterval)
                Divider()
                Text("Pause after track").tag(-1.0 as TimeInterval)
            }
            .fixedSize()
            .focusable(false)
        }
    }
}

// MARK: - Preview Deck

/// Preview transport plus cue point editing for the loaded track.
struct PreviewDeckView: View {
    let controller: PreviewPlaybackController
    let tint: Color
    let isEditable: Bool
    let onSetCuePoints: (Track, CueRange) -> Void

    var body: some View {
        let isStereo = controller.outputChannel == .both

        VStack(spacing: 8) {
            // Channel header
            HStack {
                ChannelHeader(
                    systemImage: "headphones",
                    label: isStereo ? "Preview / Cue (L+R)" : "Preview / Cue (R)",
                    tint: tint
                )
                Button {
                    controller.outputChannel = isStereo ? .right : .both
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.12))
                        Image(systemName: isStereo ? "speaker.2.fill" : "speaker.fill")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary.opacity(0.7))
                    }
                    .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(isStereo ? "Switch to right channel only" : "Switch to stereo output")
            }

            // Track info and transport
            HStack(spacing: 10) {
                TrackArtworkView(data: controller.currentTrack?.artworkData, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(controller.currentTrack?.title ?? "No track loaded")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(controller.currentTrack != nil ? .primary : .secondary)
                    if let track = controller.currentTrack {
                        HStack(spacing: 6) {
                            Text(track.artist)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            BPMBadge(bpm: track.bpm, tint: tint)
                        }
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                TransportButton(
                    icon: controller.isPlaying ? "pause.fill" : "play.fill",
                    action: { controller.togglePlayPause() },
                    isPrimary: true, size: 32, tint: tint
                )
                TransportButton(icon: "stop.fill", action: { controller.stop() }, size: 32, tint: tint)
                VolumeControl(
                    value: Binding(get: { controller.volume }, set: { controller.volume = $0 }),
                    step: 0.05,
                    name: "Preview volume"
                )
            }

            Group {
                if let track = controller.currentTrack {
                    PreviewCueEditor(
                        controller: controller, track: track, tint: tint,
                        isEditable: isEditable, onSetCuePoints: onSetCuePoints
                    )
                    // Discard an unfinished drag when another track is loaded.
                    .id(track.id)
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5))
                }
            }
            .frame(minHeight: 124)
        }
    }
}

// MARK: - Preview Cue Editor

/// The preview deck's waveform, showing the whole track with draggable cue points.
private struct PreviewCueEditor: View {
    let controller: PreviewPlaybackController
    let track: Track
    let tint: Color
    let isEditable: Bool
    let onSetCuePoints: (Track, CueRange) -> Void

    /// Cue positions while a handle is being dragged; saved when the drag ends.
    @State private var draggedRange: CueRange?

    /// How much of the track to play when auditioning the cue-out point.
    private static let cueOutLeadIn: TimeInterval = 5

    var body: some View {
        let range = draggedRange ?? CueRange(
            cueIn: track.cuePointIn, cueOut: track.cuePointOut, duration: controller.fileDuration
        )

        VStack(spacing: 8) {
            if let waveform = controller.waveformData {
                CueWaveformView(
                    waveform: waveform,
                    range: Binding(get: { range }, set: { draggedRange = $0 }),
                    onCommit: { save(draggedRange ?? range) },
                    onBeginSeek: { controller.beginInteractiveSeek() },
                    onSeek: { controller.seek(toTrackTime: $0) },
                    onEndSeek: { controller.endInteractiveSeek() },
                    tint: tint,
                    isEditable: isEditable
                ) {
                    PreviewPlayhead(controller: controller)
                }
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.quaternary.opacity(0.5))
                    .overlay { ProgressView().controlSize(.small) }
            }
            controls(range)
        }
    }

    private func controls(_ range: CueRange) -> some View {
        HStack(spacing: 8) {
            CueTimeStepper(label: "In", time: range.cueIn, color: .green) { delta in
                var range = range
                range.moveCueIn(to: range.cueIn + delta)
                save(range)
            }
            .disabled(!isEditable)
            Button("Play from Cue In", systemImage: "backward.end.fill") {
                controller.play(fromTrackTime: range.cueIn)
            }
            .help("Play from the cue-in point")

            Spacer(minLength: 0)
            PreviewTimeLabel(controller: controller, tint: tint)
            Button("Reset") {
                save(CueRange(cueIn: nil, cueOut: nil, duration: range.duration))
            }
            .labelStyle(.titleOnly)
            .disabled(!isEditable || (range.storedCueIn == nil && range.storedCueOut == nil))
            .help("Move both cues back to the start and end of the track")
            Spacer(minLength: 0)

            Button("Play to Cue Out", systemImage: "forward.end.fill") {
                controller.play(fromTrackTime: max(range.cueIn, range.cueOut - Self.cueOutLeadIn))
            }
            .help("Play the last \(Int(Self.cueOutLeadIn)) seconds before the cue-out point")
            CueTimeStepper(label: "Out", time: range.cueOut, color: .red) { delta in
                var range = range
                range.moveCueOut(to: range.cueOut + delta)
                save(range)
            }
            .disabled(!isEditable)
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .focusable(false)
        // The waveform's decoded length is needed to place the cues.
        .disabled(controller.waveformData == nil)
    }

    private func save(_ range: CueRange) {
        onSetCuePoints(track, range)
        draggedRange = nil
    }
}

// The two views below are the only observers of the preview deck's `currentTime`, so the
// waveform isn't redrawn on every tick.

private struct PreviewPlayhead: View {
    let controller: PreviewPlaybackController

    var body: some View {
        let duration = controller.fileDuration
        if duration > 0 {
            CuePlayheadLine(fraction: (controller.trackTime / duration).clamped(to: 0...1))
        }
    }
}

/// Position and length measured from the start of the file, to match the cue times.
private struct PreviewTimeLabel: View {
    let controller: PreviewPlaybackController
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Text(controller.trackTime.mmss()).foregroundStyle(tint)
            Text("/ \(controller.fileDuration.mmss())").foregroundStyle(.secondary)
        }
        .font(.system(size: 11, design: .monospaced))
    }
}
