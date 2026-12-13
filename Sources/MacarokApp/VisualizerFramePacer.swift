import Foundation

/// Decides how often the visualizer publishes a frame. Playback always wins: when the stream is
/// buffering or the main thread keeps missing its deadlines, the visualizer drops to a lower rate
/// before audio can be affected, then climbs back once things have been calm for a while.
struct VisualizerFramePacer {
    /// Publish every Nth tick of the 60 Hz timer: 60, 30 or 20 frames per second.
    private(set) var divisor = 1
    private var tickIndex = 0
    private var lastTick: TimeInterval?
    /// Smoothed lateness of the timer, in seconds. A congested main thread fires it late.
    private(set) var lateness: TimeInterval = 0
    private var calmSince: TimeInterval?

    static let tickInterval: TimeInterval = 1.0 / 60.0
    /// Lateness above this means the main thread no longer keeps up with 60 Hz.
    static let congestionThreshold: TimeInterval = 0.006
    /// Time without pressure or congestion before the rate steps back up.
    static let recoveryDelay: TimeInterval = 3
    static let pressureDivisor = 3

    /// Returns whether this tick should produce and publish a frame.
    mutating func shouldPublish(at now: TimeInterval, playbackUnderPressure: Bool) -> Bool {
        if let lastTick {
            let late = max(0, (now - lastTick) - Self.tickInterval)
            lateness = lateness * 0.9 + min(late, 0.1) * 0.1
        }
        lastTick = now

        if playbackUnderPressure {
            divisor = max(divisor, Self.pressureDivisor)
            calmSince = nil
        } else if lateness > Self.congestionThreshold {
            divisor = min(Self.pressureDivisor, divisor + 1)
            calmSince = nil
            // Restart the measurement at the new rate instead of stepping down again on the same backlog.
            lateness = 0
        } else if divisor > 1 {
            if let calmSince {
                if now - calmSince >= Self.recoveryDelay { divisor -= 1; self.calmSince = now }
            } else { calmSince = now }
        }

        tickIndex &+= 1
        return tickIndex % divisor == 0
    }

    var framesPerSecond: Double { 60.0 / Double(divisor) }
}
