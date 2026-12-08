import Foundation
import KeyboardShortcuts
import MacarokCore
import XCTest
@testable import MacarokApp

@MainActor
final class ShortcutsTests: XCTestCase {
    func testDefaultLocalShortcutsHaveNoConflictsAndCoverAllCategories() {
        var seen: [KeyboardShortcuts.Shortcut: LocalShortcutAction] = [:]
        for action in LocalShortcutAction.allCases {
            if let shortcut = action.defaultShortcut {
                if let existing = seen[shortcut] {
                    XCTFail("Default shortcut conflict between \(existing.rawValue) and \(action.rawValue): \(shortcut)")
                }
                seen[shortcut] = action
            }
        }

        for category in [ShortcutControlCategory.playback, .navigation, .library, .visualizations] {
            XCTAssertFalse(LocalShortcutAction.actions(in: category, aiEnabled: true).isEmpty,
                           "Category \(category.title) must contain shortcut actions.")
        }
    }

    func testPerformLocalShortcutsExecutesVolumeNavigationAndVisualizerActions() {
        var prefs = AppPreferences()
        prefs.volume = 0.5
        let model = AppModel(preferences: prefs, registerSystemControls: false)

        model.performLocalShortcut(LocalShortcutAction.volumeUp.key)
        XCTAssertEqual(model.settings.volume, 0.58, accuracy: 0.001)

        model.performLocalShortcut(LocalShortcutAction.volumeDown.key)
        XCTAssertEqual(model.settings.volume, 0.50, accuracy: 0.001)

        model.performLocalShortcut(LocalShortcutAction.muteToggle.key)
        XCTAssertEqual(model.settings.volume, 0.0, accuracy: 0.001)

        model.performLocalShortcut(LocalShortcutAction.muteToggle.key)
        XCTAssertEqual(model.settings.volume, 0.50, accuracy: 0.001)

        model.performLocalShortcut(LocalShortcutAction.showVisualizations.key)
        XCTAssertEqual(model.centerPage, .visualizations)

        let beforePreset = model.settings.visualizer.selectedPresetID
        model.performLocalShortcut(LocalShortcutAction.visualizerNextPreset.key)
        XCTAssertNotEqual(model.settings.visualizer.selectedPresetID, beforePreset)

        let beforePanel = model.settings.showLibraryPanel
        model.performLocalShortcut(LocalShortcutAction.toggleLibraryPanel.key)
        XCTAssertEqual(model.settings.showLibraryPanel, !beforePanel)
    }

    func testLocalShortcutOverrideAndRestoreDefault() throws {
        let model = AppModel(preferences: AppPreferences(), registerSystemControls: false)
        XCTAssertEqual(model.localShortcut("visualizerNextPreset"), KeyboardShortcuts.Shortcut(.rightBracket, modifiers: .command))

        let custom = KeyboardShortcuts.Shortcut(.n, modifiers: [.command, .option])
        model.settings.localShortcuts["visualizerNextPreset"] = try JSONEncoder().encode(custom)
        XCTAssertEqual(model.localShortcut("visualizerNextPreset"), custom)

        model.settings.localShortcuts.removeValue(forKey: "visualizerNextPreset")
        XCTAssertEqual(model.localShortcut("visualizerNextPreset"), KeyboardShortcuts.Shortcut(.rightBracket, modifiers: .command))
    }

    func testCommandPaletteAndLANRemoteQRAndPreferencesRoundTrip() throws {
        var prefs = AppPreferences()
        prefs.miniPlayerAlwaysOnTop = false
        prefs.lanRemoteEnabled = true
        prefs.lanRemotePort = 9091
        XCTAssertGreaterThanOrEqual(prefs.lanRemoteToken.count, 8)

        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: data)
        XCTAssertEqual(decoded.miniPlayerAlwaysOnTop, false)
        XCTAssertEqual(decoded.lanRemoteEnabled, true)
        XCTAssertEqual(decoded.lanRemotePort, 9091)
        XCTAssertEqual(decoded.lanRemoteToken, prefs.lanRemoteToken)

        let model = AppModel(preferences: prefs, registerSystemControls: false)
        XCTAssertFalse(model.showsCommandPalette)
        model.performLocalShortcut(LocalShortcutAction.commandPalette.key)
        XCTAssertTrue(model.showsCommandPalette)

        let qr = LANRemoteServer.generateQRCodeImage(from: "http://192.168.1.10:9091/?token=\(prefs.lanRemoteToken)")
        XCTAssertNotNil(qr)
    }

    func testOpenSubsonicDownloadURLAndFilenameHelpers() throws {
        let client = OpenSubsonicClient(
            baseURL: URL(string: "https://music.example.com")!,
            credentials: SourceCredentials(username: "arthur", password: "secret"),
            transport: SourceTransport(sourceID: "test")
        )
        let url = try client.downloadURL(songID: "song-42")
        XCTAssertTrue(url.path.hasSuffix("/rest/download.view"))
        XCTAssertTrue(url.query?.contains("id=song-42") == true)

        XCTAssertEqual(PodcastDownloadsController.sanitizedFilename("AC/DC: Back?In*Black"), "AC_DC_ Back_In_Black")
        let flacTrack = TrackRecord(id: "t1", sourceID: "s1", title: "Track", format: "FLAC")
        XCTAssertEqual(PodcastDownloadsController.preferredFileExtension(for: flacTrack), "flac")
    }
}
