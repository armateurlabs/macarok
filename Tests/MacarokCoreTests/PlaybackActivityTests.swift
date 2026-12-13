import Foundation
@testable import MacarokCore
import XCTest

final class PlaybackActivityTests: XCTestCase {
    func testBackgroundLoopsPauseOnlyWhilePlaybackIsActive() {
        let previous = PlaybackActivity.isActive
        defer { PlaybackActivity.isActive = previous }
        let items = PlaybackActivity.pacingInterval * 10

        PlaybackActivity.isActive = false
        var counter = 0
        var start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<items { PlaybackActivity.pace(&counter) }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, PlaybackActivity.pacingPause * 2)

        PlaybackActivity.isActive = true
        counter = 0
        start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<items { PlaybackActivity.pace(&counter) }
        XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - start, PlaybackActivity.pacingPause * 10 * 0.9)
    }
}
