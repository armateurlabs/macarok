import XCTest
@testable import MacarokAudio

final class AudioEnhancementsTests: XCTestCase {
    func testPlaybackClockAdvancesAtPlaybackRateAndCursorRebasesCleanly() {
        let clock = PlaybackClock(position: 10, uptime: 100, isRunning: true, rate: 1.5)
        XCTAssertEqual(clock.position(at: 104), 16, accuracy: 0.0001)

        var cursor = PlaybackCursor()
        cursor.stop(at: 20, now: 10, rate: 1.0)
        cursor.run(at: 10, rate: 1.0)
        XCTAssertEqual(cursor.clock.position(at: 14), 24, accuracy: 0.0001)

        cursor.setRate(2.0, at: 14)
        XCTAssertEqual(cursor.clock.position(at: 14), 24, accuracy: 0.0001, "Changing speed must not jump the timeline.")
        XCTAssertEqual(cursor.clock.position(at: 17), 30, accuracy: 0.0001)
    }

    func testEqualizerStateClampsAndLoadsBuiltInPresets() {
        let presets = AudioEqualizerState.builtInPresets()
        XCTAssertFalse(presets.isEmpty)
        XCTAssertEqual(presets.first?.bands.count, 10)

        var eq = AudioEqualizerState(isEnabled: true, presetName: "Custom", preamp: 40, bands: [-50, 25])
        XCTAssertEqual(eq.preamp, 20)
        XCTAssertEqual(eq.bands.count, 10)
        XCTAssertEqual(eq.bands[0], -20)
        XCTAssertEqual(eq.bands[1], 20)
        XCTAssertEqual(eq.bands[2], 0)

        eq.reset()
        XCTAssertEqual(eq.presetName, "Flat")
        XCTAssertEqual(eq.preamp, 0)
        XCTAssertTrue(eq.bands.allSatisfy { $0 == 0 })
    }

    @MainActor
    func testEngineAcceptsReplayGainEqualizerAndPlaybackRateWithoutCrashing() {
        let engine = VLCPlaybackEngine()
        engine.replayGainMode = .album
        engine.replayGainPreamp = 2.5
        engine.playbackRate = 1.5
        engine.equalizerState = AudioEqualizerState(isEnabled: true, presetName: "Rock", preamp: 1.0, bands: [4, 3, 1, 0, -1, 0, 2, 3, 4, 4])
        XCTAssertEqual(engine.playbackRate, 1.5)
        XCTAssertEqual(engine.replayGainMode, .album)
        XCTAssertEqual(engine.replayGainPreamp, 2.5)
        XCTAssertTrue(engine.equalizerState.isEnabled)
        _ = AudioOutputDevices.list()
    }
}
