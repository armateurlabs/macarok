import Foundation
import MacarokAudio
import XCTest
@testable import MacarokApp

@MainActor
final class VisualizerTests: XCTestCase {
    func testAudioTapAnalyzerProducesValidSpectrumAndStereoEncoding() {
        let analyzer = AudioTapAnalyzer()
        let silent = analyzer.nextFrame(isPlaying: false, sensitivity: 1.0, time: 0.0)
        XCTAssertEqual(silent.spectrum.count, 64)
        XCTAssertEqual(silent.leftWaveform.count, 512)
        XCTAssertEqual(silent.rightWaveform.count, 512)
        XCTAssertEqual(silent.rms, 0)

        let playing = analyzer.nextFrame(isPlaying: true, sensitivity: 1.2, time: 1.25)
        XCTAssertEqual(playing.spectrum.count, 64)
        XCTAssertTrue(playing.spectrum.allSatisfy { $0 >= 0 && $0 <= 1 })
        XCTAssertGreaterThan(playing.rms, 0.01)

        let encoded = playing.encodedStereoBase64()
        let leftData = Data(base64Encoded: encoded.left)
        let rightData = Data(base64Encoded: encoded.right)
        XCTAssertEqual(leftData?.count, 512)
        XCTAssertEqual(rightData?.count, 512)
    }

    func testVisualizerSettingsRoundTripAndClamping() throws {
        var prefs = AppPreferences()
        prefs.visualizer.selectedPresetID = "milkdrop:Flexi - mindblob [shiny mix]"
        prefs.visualizer.autoCycleEnabled = true
        prefs.visualizer.autoCycleIntervalSeconds = 45
        prefs.visualizer.blendSeconds = 4.0
        prefs.visualizer.titleOverlayMode = .always
        prefs.visualizer.titleOverlayShowArtwork = false
        prefs.visualizer.sensitivity = 1.4
        prefs.visualizer.favoritePresetIDs = ["native:winamp-spectrum", "milkdrop:Flexi - mindblob [shiny mix]"]

        let encoded = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: encoded)
        XCTAssertEqual(decoded.visualizer, prefs.visualizer)

        // Verify out-of-range values clamp cleanly during decode
        let extremeJSON = """
        {"autoCycleIntervalSeconds": 1, "blendSeconds": 99.0, "sensitivity": 9.0}
        """.data(using: .utf8)!
        let clamped = try JSONDecoder().decode(VisualizerSettings.self, from: extremeJSON)
        XCTAssertEqual(clamped.autoCycleIntervalSeconds, 5)
        XCTAssertEqual(clamped.blendSeconds, 10.0)
        XCTAssertEqual(clamped.sensitivity, 2.5)
    }

    func testVisualizerControllerLoadsNativeAndBundledMilkDropCatalog() {
        let model = AppModel(preferences: AppPreferences(), registerSystemControls: false)
        let vis = model.visualizer
        XCTAssertEqual(vis.nativePresets.count, 8)
        XCTAssertGreaterThanOrEqual(vis.milkdropPresetNames.count, 250, "Bundled offline MilkDrop index should load all ~300 presets.")
        XCTAssertEqual(vis.allPresets.count, vis.nativePresets.count + vis.milkdropPresetNames.count)

        let initial = vis.currentPreset(in: model.settings.visualizer)
        XCTAssertEqual(initial.id, "native:winamp-spectrum")

        vis.selectNextPreset(on: model, scope: .native)
        XCTAssertEqual(model.settings.visualizer.selectedPresetID, "native:phosphor-oscilloscope")

        vis.selectPreviousPreset(on: model, scope: .native)
        XCTAssertEqual(model.settings.visualizer.selectedPresetID, "native:winamp-spectrum")

        vis.toggleFavorite("native:winamp-spectrum", on: model)
        XCTAssertTrue(vis.isFavorite("native:winamp-spectrum", in: model.settings.visualizer))
        vis.toggleFavorite("native:winamp-spectrum", on: model)
        XCTAssertFalse(vis.isFavorite("native:winamp-spectrum", in: model.settings.visualizer))
    }

    func testCenterNavigationKeepsVisualizationsTabOpenOnPlaybackStart() {
        let model = AppModel(preferences: AppPreferences(), registerSystemControls: false)
        model.selectCenterPage(.visualizations)
        XCTAssertEqual(model.centerPage, .visualizations)
        XCTAssertEqual(model.contextPage, .visualizations)
        XCTAssertNil(model.librarySelection)

        model.showPlayingForPlaybackStart(origin: .manual)
        XCTAssertEqual(model.centerPage, .visualizations, "Starting playback should not leave the active Visualizations tab.")
    }
}
