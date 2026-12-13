import Darwin
import Foundation
@testable import MacarokAudio
import XCTest

/// Opt-in (MACAROK_THREAD_PROBE=1): prints every thread's scheduling priority during VLC playback.
final class PlaybackThreadPriorityProbe: XCTestCase {
    @MainActor
    func testPrintThreadPrioritiesWhilePlaying() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MACAROK_THREAD_PROBE"] == "1")
        let url = try XCTUnwrap(Bundle.module.url(forResource: "seekable-silence.flac", withExtension: nil, subdirectory: "Fixtures"))
        let player = VLCPlaybackEngine()
        player.volume = 0.01
        defer { player.stop() }
        player.load(url: url)
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, !(player.state == .playing && player.position > 0.3) { try await Task.sleep(for: .milliseconds(25)) }
        try await Task.sleep(for: .milliseconds(300))
        for line in Self.threadLines() { print("THREAD \(line)") }
    }

    static func threadLines() -> [String] {
        let pid = getpid()
        var handles = [UInt64](repeating: 0, count: 512)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, &handles, Int32(handles.count * MemoryLayout<UInt64>.size))
        guard bytes > 0 else { return [] }
        return handles.prefix(Int(bytes) / MemoryLayout<UInt64>.size).compactMap { handle in
            var info = proc_threadinfo()
            let size = Int32(MemoryLayout<proc_threadinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTHREADINFO, handle, &info, size) == size else { return nil }
            let name = withUnsafeBytes(of: info.pth_name) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            return "base=\(info.pth_priority) cur=\(info.pth_curpri) policy=\(info.pth_policy) cpu_us=\(info.pth_user_time / 1000) name=\(name)"
        }
    }
}
