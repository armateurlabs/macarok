import MacarokCore
import XCTest
@testable import MacarokApp

@MainActor
final class SharingTests: XCTestCase {
    func testSharedTextUsesKnownSongLinksAndEpisodePages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokSharing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(url: root.appendingPathComponent("library.sqlite"))
        let music = SourceRecord(id: "music", kind: .local, name: "Music", location: root.absoluteString)
        let song = TrackRecord(id: "song", sourceID: music.id, title: "Alors on danse (Radio Edit)", artist: "Stromae", album: "Cheese")
        let show = SourceRecord(id: "show", kind: .podcasts, name: "Show", location: "https://example.org/feed.xml")
        let episode = TrackRecord(id: "episode", sourceID: show.id, title: "Episode 1", artist: "Host", album: "The Show",
                                  fileURL: "https://example.org/episode-1.mp3")
        try store.saveSource(music, tracks: [song])
        try store.saveSource(show, tracks: [episode])
        let key = try XCTUnwrap(SongKey(track: song))
        try store.saveSongWikipedia(URL(string: "https://en.wikipedia.org/wiki/Alors_on_danse"), for: key)
        try store.saveSongVideo(YouTubeVideo(id: "SXoQHp2cQQc", title: "Alors On Danse", channel: "Stromae", origin: .musicBrainz), for: key)
        let model = AppModel(store: store, registerSystemControls: false)
        await model.start()

        let songText = await model.shareText(for: song)
        XCTAssertEqual(songText, "Alors on danse (Radio Edit) — Stromae\nhttps://en.wikipedia.org/wiki/Alors_on_danse\nhttps://www.youtube.com/watch?v=SXoQHp2cQQc")
        let episodeText = await model.shareText(for: episode)
        XCTAssertEqual(episodeText, "The Show — Episode 1\nhttps://example.org/episode-1.mp3", "Without an episode page, the episode's own address is shared.")
        await model.finishPlaybackAccess()
    }

    func testYouTubePlayerEventsAndInlinePages() {
        XCTAssertEqual(YouTubeWeb.playerEvent(["event": "state", "value": 1]), .playing)
        XCTAssertEqual(YouTubeWeb.playerEvent(["event": "state", "value": 2]), .stopped)
        for code in [101, 150, 153] { XCTAssertEqual(YouTubeWeb.playerEvent(["event": "error", "value": code]), .refused, "\(code)") }
        XCTAssertEqual(YouTubeWeb.playerEvent(["event": "error", "value": 100]), .missing)
        XCTAssertNil(YouTubeWeb.playerEvent(["event": "state", "value": 3]))
        XCTAssertTrue(YouTubeWeb.staysInline(URL(string: "https://www.youtube.com/results?search_query=x")))
        XCTAssertTrue(YouTubeWeb.staysInline(URL(string: "https://consent.youtube.com/m?continue=x")))
        XCTAssertFalse(YouTubeWeb.staysInline(URL(string: "https://example.com")))
        XCTAssertFalse(YouTubeWeb.staysInline(URL(string: "http://www.youtube.com")))
    }

    func testYouTubeNavigationBackAndForwardHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokYTNav-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(url: root.appendingPathComponent("library.sqlite"))
        let song = TrackRecord(id: "s1", sourceID: "local", title: "So What", artist: "Miles Davis", album: "Kind of Blue")
        let key = try XCTUnwrap(SongKey(track: song))
        let videoA = YouTubeVideo(id: "ylXk1LBvIqU", title: "So What (Audio)", channel: "Miles Davis", origin: .musicBrainz)
        let videoB = YouTubeVideo(id: "zqNTltOGh5c", title: "So What (Live)", channel: "Jazz Live", origin: .chosen)
        try store.saveSongVideo(videoA, for: key)

        let links = SongLinksController(store: store)
        links.show(song, kind: .local)
        // Wait briefly for cached lookup
        for _ in 0..<20 where links.currentVideo == nil {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(links.currentVideo?.id, videoA.id)
        XCTAssertFalse(links.canNavigateBack)
        XCTAssertFalse(links.canNavigateForward)

        // Choose another video -> Back should return to videoA
        links.choose(videoB)
        XCTAssertEqual(links.currentVideo?.id, videoB.id)
        XCTAssertTrue(links.canNavigateBack)
        XCTAssertFalse(links.canNavigateForward)

        // Go to YouTube search -> Back returns to videoB, then videoA
        links.searchYouTube()
        if case .searching = links.state {} else { XCTFail("Expected searching state") }
        XCTAssertTrue(links.canNavigateBack)

        links.goBack()
        XCTAssertEqual(links.currentVideo?.id, videoB.id)
        XCTAssertTrue(links.canNavigateBack)
        XCTAssertTrue(links.canNavigateForward)

        links.goBack()
        XCTAssertEqual(links.currentVideo?.id, videoA.id)
        XCTAssertFalse(links.canNavigateBack)
        XCTAssertTrue(links.canNavigateForward)

        // Forward moves back to videoB then search
        links.goForward()
        XCTAssertEqual(links.currentVideo?.id, videoB.id)
        links.goForward()
        if case .searching = links.state {} else { XCTFail("Expected searching state on forward") }
        XCTAssertFalse(links.canNavigateForward)
    }

    func testYouTubePreviewDoesNotAutoSaveUntilExplicitlyPinned() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokYTPin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(url: root.appendingPathComponent("library.sqlite"))
        let song = TrackRecord(id: "s2", sourceID: "local", title: "Blue in Green", artist: "Miles Davis", album: "Kind of Blue")
        let key = try XCTUnwrap(SongKey(track: song))

        // Stub offline client so no network calls happen during test.
        let offlineClient = SongLinkClient { _ in throw URLError(.notConnectedToInternet) }
        let links = SongLinksController(store: store, client: offlineClient)
        links.show(song, kind: .local)
        for _ in 0..<20 {
            if case .searching = links.state { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        if case .searching = links.state {} else { XCTFail("Expected searching state") }

        // Clicking a video from search previews it without persisting to SQLite.
        links.preview(videoID: "TLDflhhdPCg")
        for _ in 0..<20 where links.currentVideo == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(links.currentVideo?.id, "TLDflhhdPCg")
        XCTAssertFalse(links.isCurrentVideoSaved)
        XCTAssertNil(try store.songLinks(key).video)

        // Explicitly pinning saves it to SQLite.
        links.toggleSaveCurrentVideo()
        XCTAssertTrue(links.isCurrentVideoSaved)
        for _ in 0..<20 where (try? store.songLinks(key).video) == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(try store.songLinks(key).video?.id, "TLDflhhdPCg")

        // Unpinning removes it from SQLite.
        links.toggleSaveCurrentVideo()
        XCTAssertFalse(links.isCurrentVideoSaved)
        for _ in 0..<20 where (try? store.songLinks(key).video) != nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(try store.songLinks(key).video)
    }
}
