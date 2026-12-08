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
    }
}
