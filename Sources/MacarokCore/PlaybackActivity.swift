import Foundation
import os

/// Process-wide flag for background work: while audio plays, long loops pace themselves so the
/// decoder, which libVLC runs at the default QoS, keeps CPU time and disk bandwidth.
public enum PlaybackActivity {
    private static let state = OSAllocatedUnfairLock(initialState: false)

    public static var isActive: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    /// Items between two pauses, and the pause itself, while playback is active.
    public static let pacingInterval = 16
    public static let pacingPause: TimeInterval = 0.004

    /// Call once per unit of background work (a file read, a batch written). Sleeps briefly every
    /// `pacingInterval` calls while playback is active; costs nothing otherwise.
    public static func pace(_ counter: inout Int) {
        counter &+= 1
        guard counter % pacingInterval == 0, isActive else { return }
        Thread.sleep(forTimeInterval: pacingPause)
    }
}
