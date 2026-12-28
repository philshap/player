//
//  CueRange.swift
//  player
//

import Foundation

/// A track's playable range while it is being edited.
///
/// `Track` stores `nil` for a cue that was never set; here an unset cue sits at the
/// corresponding end of the track, and a cue at an end converts back to `nil`.
struct CueRange: Equatable {
    /// The shortest range that can be left between the two cues.
    static let minimumLength: TimeInterval = 1

    /// Cues this close to an end of the track count as unset.
    private static let edgeTolerance: TimeInterval = 0.05

    let duration: TimeInterval
    private(set) var cueIn: TimeInterval
    private(set) var cueOut: TimeInterval

    init(cueIn: TimeInterval?, cueOut: TimeInterval?, duration: TimeInterval) {
        self.duration = max(0, duration)
        self.cueIn = 0
        self.cueOut = self.duration
        // Apply the out point first so the in point is limited by its final position.
        if let cueOut { moveCueOut(to: cueOut) }
        if let cueIn { moveCueIn(to: cueIn) }
    }

    mutating func moveCueIn(to time: TimeInterval) {
        cueIn = time.clamped(to: 0...max(0, cueOut - Self.minimumLength))
    }

    mutating func moveCueOut(to time: TimeInterval) {
        cueOut = time.clamped(to: min(duration, cueIn + Self.minimumLength)...duration)
    }

    /// Value to store in `Track.cuePointIn`.
    var storedCueIn: TimeInterval? { cueIn <= Self.edgeTolerance ? nil : cueIn }

    /// Value to store in `Track.cuePointOut`.
    var storedCueOut: TimeInterval? { cueOut >= duration - Self.edgeTolerance ? nil : cueOut }
}
