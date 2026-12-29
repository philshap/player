//
//  CueWaveformView.swift
//  player
//

import SwiftUI

// MARK: - Waveform with Cue Handles

/// Whole-track waveform with draggable cue handles. Audio outside the cues is dimmed.
/// Clicking or dragging between the cues moves the playback position.
struct CueWaveformView: View {
    let waveform: WaveformData
    @Binding var range: CueRange
    let onCommit: () -> Void
    let onBeginSeek: () -> Void
    /// Called with a time measured from the start of the track, always inside the cues.
    let onSeek: (TimeInterval) -> Void
    let onEndSeek: () -> Void
    var tint: Color = .accentColor
    /// Playback position measured from the start of the track. A closure so that only the
    /// played region observes it, and the bars aren't redrawn on every tick.
    let currentTime: () -> TimeInterval

    /// Distance from the pointer to the handle's line when the drag began, so
    /// grabbing the edge of a handle doesn't move it.
    @State private var grabOffset: CGFloat?

    /// Whether the current drag on the waveform began between the cues.
    @State private var isSeeking = false

    /// Each handle's tab sits outside the range it bounds, so the two never overlap.
    private static var tabWidth: CGFloat { 14 }
    private static var outsideOpacity: Double { 0.1 }
    private static var spaceName: String { "cueWaveform" }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let inX = x(of: range.cueIn, width: width)
            let outX = x(of: range.cueOut, width: width)

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    context.drawWaveformBars(waveform, size: size, tint: tint) { x in
                        x >= inX && x <= outX ? WaveformSeekBar.unplayedOpacity : Self.outsideOpacity
                    }
                }
                .contentShape(Rectangle())
                .gesture(seekGesture(width: width))

                PlayedRegion(
                    bars: WaveformBars(waveform: waveform, tint: tint),
                    cueIn: range.cueIn, duration: range.duration, currentTime: currentTime
                )
                .allowsHitTesting(false)

                handle(isCueIn: true, width: width, height: proxy.size.height)
                    .offset(x: inX - Self.tabWidth)
                handle(isCueIn: false, width: width, height: proxy.size.height)
                    .offset(x: outX)
            }
            .coordinateSpace(.named(Self.spaceName))
        }
        // Leave room for the tabs when the cues are at the ends of the track.
        .padding(.horizontal, Self.tabWidth)
    }

    private func seekGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isSeeking {
                    let start = time(atX: value.startLocation.x, width: width)
                    guard start >= range.cueIn, start < range.cueOut else { return }
                    isSeeking = true
                    onBeginSeek()
                }
                // Stop just short of cue-out, where there is nothing left to play.
                let latest = max(range.cueIn, range.cueOut - 0.05)
                onSeek(time(atX: value.location.x, width: width).clamped(to: range.cueIn...latest))
            }
            .onEnded { _ in
                guard isSeeking else { return }
                isSeeking = false
                onEndSeek()
            }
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
}

private struct WaveformBars: View {
    let waveform: WaveformData
    let tint: Color

    var body: some View {
        Canvas { context, size in
            context.drawWaveformBars(waveform, size: size, tint: tint) { _ in 1 }
        }
    }
}

/// Full-strength bars from cue-in up to the playback position, and the playhead.
private struct PlayedRegion: View {
    let bars: WaveformBars
    let cueIn: TimeInterval
    let duration: TimeInterval
    let currentTime: () -> TimeInterval

    var body: some View {
        if duration > 0 {
            let start = cueIn / duration
            let now = (currentTime() / duration).clamped(to: 0...1)
            bars.mask {
                GeometryReader { proxy in
                    Rectangle()
                        .frame(width: max(0, now - start) * proxy.size.width)
                        .offset(x: start * proxy.size.width)
                }
            }
            CuePlayheadLine(fraction: now)
        }
    }
}

// MARK: - Playhead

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
struct CueTimeStepper: View {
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
