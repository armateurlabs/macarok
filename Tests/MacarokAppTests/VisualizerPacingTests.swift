import Foundation
import MacarokAudio
import XCTest
@testable import MacarokApp

@MainActor
final class VisualizerPacingTests: XCTestCase {
    private let tick = VisualizerFramePacer.tickInterval

    func testPacerPublishesEveryTickWhenCalm() {
        var pacer = VisualizerFramePacer()
        let published = (0..<120).filter { pacer.shouldPublish(at: Double($0) * tick, playbackUnderPressure: false) }
        XCTAssertEqual(published.count, 120)
        XCTAssertEqual(pacer.framesPerSecond, 60)
    }

    func testPlaybackPressureDropsToTwentyFramesPerSecondThenRecovers() {
        var pacer = VisualizerFramePacer()
        var now = 0.0, published = 0
        for _ in 0..<60 {
            now += tick
            if pacer.shouldPublish(at: now, playbackUnderPressure: true) { published += 1 }
        }
        XCTAssertEqual(pacer.framesPerSecond, 20)
        XCTAssertEqual(published, 20, accuracy: 1)

        // Calm again: one step back up per recovery delay, never straight to 60.
        let calmStart = now
        while now - calmStart < VisualizerFramePacer.recoveryDelay + 0.1 {
            now += tick; _ = pacer.shouldPublish(at: now, playbackUnderPressure: false)
        }
        XCTAssertEqual(pacer.framesPerSecond, 30)
        while now - calmStart < 2 * VisualizerFramePacer.recoveryDelay + 0.2 {
            now += tick; _ = pacer.shouldPublish(at: now, playbackUnderPressure: false)
        }
        XCTAssertEqual(pacer.framesPerSecond, 60)
    }

    func testLateTimerFiresMeanACongestedMainThreadAndLowerTheRate() {
        var pacer = VisualizerFramePacer()
        var now = 0.0
        // The main thread only gets to the timer every 30 ms instead of every 16.7 ms.
        for _ in 0..<60 { now += 0.030; _ = pacer.shouldPublish(at: now, playbackUnderPressure: false) }
        XCTAssertLessThan(pacer.framesPerSecond, 60)
    }

    func testPeakCapsFallAtTheSameSpeedWhateverTheFrameRate() {
        let loud = [Float](repeating: 1, count: 64), quiet = [Float](repeating: 0, count: 64)
        let fast = SpectrumPeakHold(), slow = SpectrumPeakHold()
        _ = fast.advance(spectrum: loud, time: 0); _ = slow.advance(spectrum: loud, time: 0)
        var t = 0.0
        for _ in 0..<30 { t += 1.0 / 60; _ = fast.advance(spectrum: quiet, time: t) }
        t = 0
        for _ in 0..<10 { t += 1.0 / 20; _ = slow.advance(spectrum: quiet, time: t) }
        XCTAssertLessThan(fast.caps[0], 1)
        XCTAssertEqual(fast.caps[0], slow.caps[0], accuracy: 0.08)
        let before = fast.caps
        XCTAssertEqual(fast.advance(spectrum: quiet, time: 0.5), before, "The same time value must not advance the caps twice.")
    }

    func testFrameSilenceDetection() {
        XCTAssertTrue(AudioVisualizationFrame.silent.isSilent)
        var frame = AudioVisualizationFrame.silent
        frame.spectrum[10] = 0.2
        XCTAssertFalse(frame.isSilent)
    }

    func testPausedSilentVisualizerRedrawsAtATenthOfTheRateAndFeedsReceivers() {
        let model = AppModel(preferences: AppPreferences(), registerSystemControls: false)
        let vis = model.visualizer
        vis.allowsAudioCapture = false
        vis.isAppVisible = { true }
        let receiver = RecordingReceiver()
        vis.addFrameReceiver(receiver)
        vis.attachSurface(model: model)
        defer { vis.detachSurface() }

        var now = 1_000.0
        for _ in 0..<120 { now += tick; vis.tick(now: now) }  // decays to silence first
        let frames = vis.producedFrameCount, received = receiver.count
        for _ in 0..<120 { now += tick; vis.tick(now: now) }
        XCTAssertEqual(vis.producedFrameCount - frames, 120 / VisualizerController.idleDivisor)
        XCTAssertEqual(receiver.count - received, 120 / VisualizerController.idleDivisor)
        XCTAssertTrue(vis.frame.isSilent)
    }

    func testHiddenAppPublishesNothingAndReceiversAreWeak() {
        let model = AppModel(preferences: AppPreferences(), registerSystemControls: false)
        let vis = model.visualizer
        vis.allowsAudioCapture = false
        var visible = false
        vis.isAppVisible = { visible }
        vis.attachSurface(model: model)
        defer { vis.detachSurface() }
        var receiver: RecordingReceiver? = RecordingReceiver()
        vis.addFrameReceiver(receiver!)

        var now = 1_000.0
        for _ in 0..<30 { now += tick; vis.tick(now: now) }
        XCTAssertEqual(vis.producedFrameCount, 0)
        XCTAssertEqual(receiver?.count, 0)

        visible = true
        autoreleasepool { now += tick; vis.tick(now: now) }
        XCTAssertEqual(receiver?.count, 1)
        weak var released = receiver
        receiver = nil
        XCTAssertNil(released)
        now += tick; vis.tick(now: now)  // must not reach the released receiver
    }
}

@MainActor
private final class RecordingReceiver: VisualizerFrameReceiver {
    private(set) var count = 0
    func receive(_ frame: AudioVisualizationFrame, framesPerSecond: Double) { count += 1 }
}
