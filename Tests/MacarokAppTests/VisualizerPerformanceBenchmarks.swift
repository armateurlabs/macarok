import AppKit
import Foundation
import MacarokAudio
import SwiftUI
import XCTest
@testable import MacarokApp

/// Opt-in per-frame cost measurements for the visualizer pipeline (MACAROK_VISUALIZER_BENCHMARK=1).
/// Results are printed as `BENCH <name> <microseconds per frame>`; nothing is asserted.
@MainActor
final class VisualizerPerformanceBenchmarks: XCTestCase {
    private var enabled: Bool { ProcessInfo.processInfo.environment["MACAROK_VISUALIZER_BENCHMARK"] == "1" }

    private func report(_ name: String, iterations: Int, _ body: () -> Void) {
        for _ in 0..<10 { body() }
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations { body() }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000 / Double(iterations)
        print(String(format: "BENCH %@ %.1f", name, elapsed))
    }

    func testAnalyzerAndBridgeCost() throws {
        try XCTSkipUnless(enabled)
        let analyzer = AudioTapAnalyzer()
        var t = 0.0
        report("analyzer.nextFrame", iterations: 2_000) {
            t += 1.0 / 60.0
            _ = analyzer.nextFrame(isPlaying: true, sensitivity: 1, time: t)
        }
        let frame = analyzer.nextFrame(isPlaying: true, sensitivity: 1, time: 3)
        report("milkdrop.encodeFrameScript", iterations: 2_000) {
            _ = MilkDropWebView.Coordinator.audioFrameScript(for: frame)
        }
    }

    func testNativeStyleRenderCost() throws {
        try XCTSkipUnless(enabled)
        _ = NSApplication.shared
        let model = AppModel(preferences: AppPreferences(), registerSystemControls: false)
        let analyzer = AudioTapAnalyzer()
        let size = NSSize(width: 1200, height: 720)
        for style in NativeVisualizerStyle.allCases {
            var t = 4.0
            let hosting = NSHostingView(rootView: NativeVisualizersView(style: style, frame: analyzer.nextFrame(isPlaying: true, time: t),
                                                                         time: t, track: nil, model: model))
            hosting.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: hosting.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            defer { window.contentView = nil; window.close() }
            let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
            report("native.\(style.rawValue)", iterations: 120) {
                t += 1.0 / 60.0
                hosting.rootView = NativeVisualizersView(style: style, frame: analyzer.nextFrame(isPlaying: true, time: t),
                                                         time: t, track: nil, model: model)
                hosting.layoutSubtreeIfNeeded()
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
            }
        }
    }

    /// The real pane in an on-screen window, driven by the controller's own timer while VLC plays.
    /// MACAROK_VISUALIZER_PRESET picks the preset (default: every native style, then one MilkDrop preset).
    func testLivePaneMainThreadLoad() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MACAROK_VISUALIZER_LIVE"] == "1")
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokVisualizerLive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = directory.appendingPathComponent("tone.wav")
        try Self.toneWave(seconds: 120).write(to: audio)

        let model = AppModel(preferences: AppPreferences(), registerSystemControls: false)
        model.player.volume = 0.01
        model.visualizer.allowsAudioCapture = false
        // xctest is not a regular app, so AppKit never reports it as visible.
        model.visualizer.isAppVisible = { true }
        defer { model.player.stop() }
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1200, height: 760), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: VisualizerPane(model: model))
        window.orderFrontRegardless()
        defer { window.contentView = nil; window.close() }

        model.player.load(url: audio)
        let started = Date().addingTimeInterval(8)
        while Date() < started, model.player.state != .playing { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(model.player.state, .playing)

        let presets = ProcessInfo.processInfo.environment["MACAROK_VISUALIZER_PRESET"].map { [$0] }
            ?? NativeVisualizerStyle.allCases.map(\.presetID) + ["milkdrop:Flexi - mindblob [shiny mix]"]
        for presetID in presets {
            model.visualizer.selectPreset(model.visualizer.preset(for: presetID), on: model)
            try await Task.sleep(for: .seconds(presetID.hasPrefix("milkdrop") ? 4 : 1))
            let frames0 = model.visualizer.producedFrameCount
            let main0 = Self.mainThreadCPUSeconds(), process0 = Self.processCPUSeconds(), wall0 = ProcessInfo.processInfo.systemUptime
            try await Task.sleep(for: .seconds(4))
            let wall = ProcessInfo.processInfo.systemUptime - wall0
            let fps = Double(model.visualizer.producedFrameCount - frames0) / wall
            print(String(format: "LIVE %@ fps=%.1f main_cpu=%.1f%% process_cpu=%.1f%%", presetID, fps,
                         (Self.mainThreadCPUSeconds() - main0) / wall * 100, (Self.processCPUSeconds() - process0) / wall * 100))
        }
    }

    /// Called on the main actor, so the current thread is the main thread.
    private static func mainThreadCPUSeconds() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let port = mach_thread_self()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds + info.system_time.seconds)
            + Double(info.user_time.microseconds + info.system_time.microseconds) / 1_000_000
    }

    private static func processCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    /// 16-bit stereo chords at 44.1 kHz with a 2 Hz pulse, so every band and the beat detector move.
    private static func toneWave(seconds: Int) -> Data {
        let rate = 44_100, frames = rate * seconds
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        append(UInt32(36 + frames * 4)); data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(2)); append(UInt32(rate)); append(UInt32(rate * 4)); append(UInt16(4)); append(UInt16(16))
        data.append(Data("data".utf8)); append(UInt32(frames * 4))
        var samples = [Int16](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let t = Double(i) / Double(rate)
            let pulse = pow(max(0, sin(t * 2 * .pi * 2)), 6)
            let value = 0.35 * pulse * sin(2 * .pi * 60 * t) + 0.15 * sin(2 * .pi * 440 * t) + 0.08 * sin(2 * .pi * 3_100 * t)
            samples[2 * i] = Int16(max(-1, min(1, value)) * 32_000)
            samples[2 * i + 1] = Int16(max(-1, min(1, value * 0.8)) * 32_000)
        }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    /// Cost of publishing one frame to the whole Visualizations pane, as the 60 Hz tick does.
    func testPaneUpdateCost() throws {
        try XCTSkipUnless(enabled)
        _ = NSApplication.shared
        let model = AppModel(preferences: AppPreferences(), registerSystemControls: false)
        let analyzer = AudioTapAnalyzer()
        let hosting = NSHostingView(rootView: VisualizerPane(model: model))
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 760)
        let window = NSWindow(contentRect: hosting.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.contentView = nil; window.close() }
        var t = 4.0
        report("pane.publishAndLayout", iterations: 300) {
            t += 1.0 / 60.0
            model.visualizer.seedPreviewFrame(analyzer.nextFrame(isPlaying: true, time: t), elapsedTime: t)
            hosting.layoutSubtreeIfNeeded()
        }
    }
}
