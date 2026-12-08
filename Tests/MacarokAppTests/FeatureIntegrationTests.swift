import Foundation
import MacarokCore
import XCTest
@testable import MacarokApp

@MainActor
final class FeatureIntegrationTests: XCTestCase {
    func testSeparatePlaybackRatesStopAfterTrackSleepTimerAndRadioHistory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FeatureIntegration-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(url: dir.appendingPathComponent("library.sqlite"))
        let musicSource = SourceRecord(id: "src-music", kind: .local, name: "Music", location: dir.absoluteString)
        let podcastSource = SourceRecord(id: "src-podcast", kind: .podcasts, name: "Podcast", location: "https://feeds.invalid/show.xml")
        try store.saveSource(musicSource)
        try store.saveSource(podcastSource)

        let song1 = TrackRecord(id: "m1", sourceID: musicSource.id, albumID: "alb1", title: "Song 1", artist: "A", album: "Album 1", duration: 180)
        let song2 = TrackRecord(id: "m2", sourceID: musicSource.id, albumID: "alb1", title: "Song 2", artist: "A", album: "Album 1", duration: 180)
        let song3 = TrackRecord(id: "m3", sourceID: musicSource.id, albumID: "alb2", title: "Song 3", artist: "B", album: "Album 2", duration: 180)
        let episode = TrackRecord(id: "p1", sourceID: podcastSource.id, albumID: "pod1", title: "Episode 1", artist: "Host", album: "Show", duration: 1800)
        try store.upsertTracks([song1, song2, song3, episode])

        let model = AppModel(store: store, preferences: AppPreferences(), registerSystemControls: false)
        await model.start()
        defer { model.stopPlayback(clearCurrent: true) }

        model.queue = [QueueItem(track: song1), QueueItem(track: song2), QueueItem(track: song3), QueueItem(track: episode)]
        model.currentQueueID = model.queue[0].id

        // Separate music vs spoken-word playback rates
        model.activePlaybackRate = 1.25
        XCTAssertEqual(model.settings.musicPlaybackRate, 1.25)
        XCTAssertEqual(model.settings.spokenPlaybackRate, 1.0)

        model.currentQueueID = model.queue[3].id
        XCTAssertTrue(model.currentIsSpokenWord)
        XCTAssertEqual(model.activePlaybackRate, 1.0)
        model.activePlaybackRate = 1.75
        XCTAssertEqual(model.settings.spokenPlaybackRate, 1.75)
        XCTAssertEqual(model.settings.musicPlaybackRate, 1.25)

        // Stop After Current Track & End of Album sleep timer
        model.currentQueueID = model.queue[0].id
        XCTAssertFalse(model.shouldStopAfterCurrentTrack(nextIndex: 1))
        model.toggleStopAfterCurrentTrack()
        XCTAssertTrue(model.shouldStopAfterCurrentTrack(nextIndex: 1))
        model.toggleStopAfterCurrentTrack()
        XCTAssertFalse(model.shouldStopAfterCurrentTrack(nextIndex: 1))

        model.setSleepTimer(.endOfAlbum)
        XCTAssertFalse(model.shouldStopAfterCurrentTrack(nextIndex: 1), "Song 2 is in the same album.")
        model.currentQueueID = model.queue[1].id
        XCTAssertTrue(model.shouldStopAfterCurrentTrack(nextIndex: 2), "Song 3 starts a new album.")
        model.cancelSleepTimer()

        // Radio Now Playing song history deduplication & artist extraction
        let radioStationTrack = TrackRecord(id: "rad1", sourceID: RadioLibrary.sourceID, title: "FIP", artist: "", album: "", duration: 0)
        model.recordRadioBroadcastTitle("Miles Davis - So What", stationTrack: radioStationTrack)
        model.recordRadioBroadcastTitle("Miles Davis - So What", stationTrack: radioStationTrack)
        model.recordRadioBroadcastTitle("Air - La Femme d'Argent", stationTrack: radioStationTrack)
        XCTAssertEqual(model.radioSongHistory.count, 2)
        XCTAssertEqual(model.radioSongHistory[0].title, "Air - La Femme d'Argent")
        XCTAssertEqual(model.radioSongHistory[0].primaryArtistOrQuery, "Air")
        XCTAssertEqual(model.radioSongHistory[1].primaryArtistOrQuery, "Miles Davis")

        // Direct light/dark toolbar appearance toggle
        XCTAssertEqual(Appearance.system.toggled(systemColorScheme: .light), .dark)
        XCTAssertEqual(Appearance.system.toggled(systemColorScheme: .dark), .light)
        XCTAssertEqual(Appearance.light.toggled(systemColorScheme: .dark), .dark)
        XCTAssertEqual(Appearance.dark.toggled(systemColorScheme: .light), .light)

        // Collapsible panels & AI Assistant opt-in / clean deactivation
        XCTAssertTrue(model.settings.showLibraryPanel)
        XCTAssertTrue(model.settings.showPlaylistPanel)
        XCTAssertTrue(model.settings.showAIChatListPanel)
        // AI Assistant is enabled by default for new users, with Built-in Web Search & Onboarding
        XCTAssertTrue(model.settings.ai.enabled)
        XCTAssertTrue(model.settings.ai.webSearchEnabled)
        XCTAssertEqual(model.settings.ai.webSearchProvider, .builtIn)
        XCTAssertFalse(model.settings.hasCompletedOnboarding)
        model.replayOnboarding()
        XCTAssertTrue(model.showsOnboarding)
        model.showsOnboarding = false

        model.selectCenterPage(.ai)
        XCTAssertEqual(model.centerPage, .ai)

        // Native AI ToolKit execution (search_library, create_smart_playlist, update_audio_settings, askAI)
        let searchOut = await MacarokAIToolKit.execute(toolName: "search_library", argumentsJSON: #"{"query":"Song 1"}"#, model: model)
        XCTAssertTrue(searchOut.contains("Song 1"))
        let spOut = await MacarokAIToolKit.execute(
            toolName: "create_smart_playlist",
            argumentsJSON: #"{"name":"AI Test Mix","rules":[{"field":"title","op":"contains","value":"Song"}],"loadNow":true,"playNow":false}"#,
            model: model
        )
        XCTAssertTrue(spOut.contains("\"saved\":true"))
        let audioOut = await MacarokAIToolKit.execute(
            toolName: "update_audio_settings",
            argumentsJSON: #"{"replayGainMode":"album","equalizerEnabled":true,"appearance":"dark"}"#,
            model: model
        )
        XCTAssertTrue(audioOut.contains("\"ok\":true"))
        XCTAssertEqual(model.settings.replayGainMode, .album)
        XCTAssertTrue(model.settings.equalizer.isEnabled)
        XCTAssertEqual(model.settings.appearance, .dark)

        model.askAI(about: song1, prompt: "Analyze this")
        XCTAssertEqual(model.aiAssistant.pendingAttachments.first?.title, "Song 1")

        // Active Playlist full edit tools (replace, add, deduplicate, sort, remove, save_current)
        let replaceOut = await MacarokAIToolKit.execute(
            toolName: "edit_active_playlist",
            argumentsJSON: #"{"action":"replace","trackIDs":["\#(song1.id)","\#(song2.id)","\#(song1.id)"],"playNow":true}"#,
            model: model
        )
        XCTAssertTrue(replaceOut.contains("\"ok\":true"))
        XCTAssertEqual(model.queue.count, 3)
        XCTAssertEqual(model.centerPage, .ai, "Starting playback from AI chat must keep the user on the AI tab.")

        let dedupOut = await MacarokAIToolKit.execute(
            toolName: "edit_active_playlist",
            argumentsJSON: #"{"action":"deduplicate"}"#,
            model: model
        )
        XCTAssertTrue(dedupOut.contains("\"removedCount\":1"))
        XCTAssertEqual(model.queue.count, 2)

        let sortOut = await MacarokAIToolKit.execute(
            toolName: "edit_active_playlist",
            argumentsJSON: #"{"action":"sort","sortBy":"title","ascending":false}"#,
            model: model
        )
        XCTAssertTrue(sortOut.contains("\"ok\":true"))
        XCTAssertEqual(model.queue.first?.track.title, "Song 2")

        let savePlOut = await MacarokAIToolKit.execute(
            toolName: "manage_saved_playlists",
            argumentsJSON: #"{"action":"save_current","name":"AI Curated"}"#,
            model: model
        )
        XCTAssertTrue(savePlOut.contains("\"ok\":true"))
        XCTAssertTrue(model.playlists.contains(where: { $0.name == "AI Curated" }))

        // Markdown block parser (headings, lists, code, tables, blockquotes)
        let md = """
        ## Playlist Ready
        - **Track 1** — *Miles Davis*
        - Track 2

        | Artist | Album |
        | --- | --- |
        | Miles Davis | Kind of Blue |

        ```json
        {"ok": true}
        ```
        """
        let blocks = MarkdownBlockParser.parse(md)
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks[0], .heading(level: 2, text: "Playlist Ready"))
        if case .table(let headers, let rows) = blocks[2] {
            XCTAssertEqual(headers, ["Artist", "Album"])
            XCTAssertEqual(rows, [["Miles Davis", "Kind of Blue"]])
        } else {
            XCTFail("Expected table block")
        }
        XCTAssertEqual(blocks[3], .codeBlock(language: "json", code: #"{"ok": true}"#))

        model.settings.ai.enabled = false
        XCTAssertEqual(model.centerPage, .playing, "Disabling AI automatically leaves the AI tab.")
    }
}
