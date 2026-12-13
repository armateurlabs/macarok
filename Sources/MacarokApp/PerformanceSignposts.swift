import os

/// Points of interest for Instruments (os_signpost): visualizer frames and audio losses share one
/// timeline, so a profile shows whether a gap in the audio coincides with visualizer work.
/// Subsystem `labs.armateur.Macarok`, as the playback HTTP signposts.
enum PlaybackSignposts {
    static let playback = OSSignposter(subsystem: "labs.armateur.Macarok", category: "Playback Health")

    static func audioBuffersLost(total: UInt64, new: UInt64) {
        playback.emitEvent("Audio Buffers Lost", "\(new) new, \(total) total")
    }
}

enum VisualizerSignposts {
    static let signposter = OSSignposter(subsystem: "labs.armateur.Macarok", category: "Visualizer")
}
