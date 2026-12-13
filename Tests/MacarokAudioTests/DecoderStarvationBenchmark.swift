import Darwin
import Foundation
@testable import MacarokAudio
import XCTest

/// Opt-in (MACAROK_AUDIO_STRESS=1): plays a real file while every core spins at a given QoS and
/// reports VLC's lost audio buffers and how far the playback clock falls behind the wall clock.
/// It answers whether background work at that QoS can starve libVLC's default-QoS decoder.
final class DecoderStarvationBenchmark: XCTestCase {
    @MainActor
    func testLostAudioUnderCompetingLoad() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MACAROK_AUDIO_STRESS"] == "1")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokStress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("tone.wav")
        try Self.tone(seconds: 120).write(to: url)
        let seconds = Double(ProcessInfo.processInfo.environment["MACAROK_AUDIO_STRESS_SECONDS"] ?? "") ?? 8
        let spinners = ProcessInfo.processInfo.activeProcessorCount * 2

        let cases: [(String, QualityOfService?)] = [("none", nil), ("background", .background), ("utility", .utility),
                                                        ("default", .default), ("userInitiated", .userInitiated)]
        for (name, qos) in cases {
            let player = VLCPlaybackEngine()
            player.volume = 0.01
            player.load(url: url)
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline, !(player.state == .playing && player.position > 0.5) { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(player.state, .playing)

            let stop = StopFlag()
            let loadPriority = PriorityBox()
            if let qos {
                // Dedicated threads: the global background pool caps its width and would not run them all.
                for _ in 0..<spinners {
                    let thread = Thread {
                        loadPriority.value = Self.currentPriority()
                        var x = 0.0
                        while !stop.value { for i in 0..<10_000 { x += sin(Double(i)) } }
                        _ = x
                    }
                    thread.qualityOfService = qos
                    thread.start()
                }
                try await Task.sleep(for: .milliseconds(300))
            }
            let lost0 = player.healthSnapshot.lostAudioBuffers ?? 0
            let position0 = player.position, wall0 = ProcessInfo.processInfo.systemUptime
            try await Task.sleep(for: .seconds(seconds))
            let wall = ProcessInfo.processInfo.systemUptime - wall0
            let advanced = player.position - position0
            let lost = (player.healthSnapshot.lostAudioBuffers ?? 0) - lost0
            stop.value = true
            print(String(format: "STRESS load=%@ load_priority=%d spinners=%d lost_buffers=%llu clock_lag_ms=%.0f",
                         name, loadPriority.value, qos == nil ? 0 : spinners, lost, (wall - advanced) * 1000))
            player.stop()
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    private static func currentPriority() -> Int32 {
        var info = proc_threadinfo()
        var tid: UInt64 = 0
        pthread_threadid_np(nil, &tid)
        _ = proc_pidinfo(getpid(), PROC_PIDTHREADID64INFO, tid, &info, Int32(MemoryLayout<proc_threadinfo>.size))
        return info.pth_priority
    }

    private static func tone(seconds: Int) -> Data {
        let rate = 48_000, frames = rate * seconds
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        append(UInt32(36 + frames * 4)); data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(2)); append(UInt32(rate)); append(UInt32(rate * 4)); append(UInt16(4)); append(UInt16(16))
        data.append(Data("data".utf8)); append(UInt32(frames * 4))
        var samples = [Int16](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let v = Int16(sin(2 * .pi * 440 * Double(i) / Double(rate)) * 8_000)
            samples[2 * i] = v; samples[2 * i + 1] = v
        }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

private final class PriorityBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int32 = 0
    var value: Int32 {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}
