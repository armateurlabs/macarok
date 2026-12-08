import Foundation
import XCTest
@testable import MacarokCore

final class FeatureEnhancementsTests: XCTestCase {
    func testSmartPlaylistsPersistAndEvaluateAllAndAnyRulesWithSortingAndLimit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SmartPlaylists-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(url: dir.appendingPathComponent("library.sqlite"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let tracks = [
            TrackRecord(id: "t1", sourceID: "s1", title: "So What", artist: "Miles Davis", album: "Kind of Blue",
                        year: 1959, genre: "Jazz", duration: 562, format: "FLAC",
                        lastPlayedAt: now.addingTimeInterval(-90 * 86_400), playCount: 12, rating: 5),
            TrackRecord(id: "t2", sourceID: "s1", title: "Blue in Green", artist: "Miles Davis", album: "Kind of Blue",
                        year: 1959, genre: "Jazz", duration: 337, format: "FLAC",
                        lastPlayedAt: now.addingTimeInterval(-2 * 86_400), playCount: 1, rating: 4),
            TrackRecord(id: "t3", sourceID: "s1", title: "Unplayed Gem", artist: "Coltrane", album: "Giant Steps",
                        year: 1960, genre: "Jazz", duration: 280, format: "MP3",
                        lastPlayedAt: nil, playCount: 0, rating: 5),
            TrackRecord(id: "t4", sourceID: "s1", title: "Rock Anthem", artist: "Band", album: "Noise",
                        year: 1995, genre: "Rock", duration: 210, format: "MP3",
                        lastPlayedAt: now.addingTimeInterval(-100 * 86_400), playCount: 8, rating: 3)
        ]

        // Forgotten favorites: rating >= 4 AND lastPlayedDaysAgo >= 60
        let forgotten = SmartPlaylistRecord(
            name: "Forgotten Favorites",
            matchMode: .all,
            rules: [
                SmartPlaylistRule(field: .rating, op: .atLeast, value: "4"),
                SmartPlaylistRule(field: .lastPlayedDaysAgo, op: .atLeast, value: "60")
            ],
            sort: .highestRated,
            limit: 10
        )
        XCTAssertEqual(forgotten.evaluate(against: tracks, now: now).map(\.id), ["t1"])

        // OR rule: format FLAC OR never played (lastPlayedDaysAgo isEmpty)
        let flacOrNever = SmartPlaylistRecord(
            name: "FLAC or Unplayed",
            matchMode: .any,
            rules: [
                SmartPlaylistRule(field: .format, op: .equals, value: "FLAC"),
                SmartPlaylistRule(field: .lastPlayedDaysAgo, op: .isEmpty, value: "")
            ],
            sort: .mostPlayed,
            limit: 2
        )
        XCTAssertEqual(flacOrNever.evaluate(against: tracks, now: now).map(\.id), ["t1", "t2"])

        // SQLite round-trip
        try store.saveSmartPlaylist(forgotten)
        try store.saveSmartPlaylist(flacOrNever)
        let loaded = try store.smartPlaylists()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(Set(loaded.map(\.name)), ["Forgotten Favorites", "FLAC or Unplayed"])
        try store.deleteSmartPlaylist(id: forgotten.id)
        XCTAssertEqual(try store.smartPlaylists().map(\.id), [flacOrNever.id])
    }

    func testListeningStatsCalculatorAggregatesPeriodsGenresDecadesStreakAndForgottenFavorites() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ListeningStats-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(url: dir.appendingPathComponent("library.sqlite"))
        let source = SourceRecord(id: "src-stats", kind: .local, name: "Local", location: dir.absoluteString)
        try store.saveSource(source)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let t1 = TrackRecord(id: "s-t1", sourceID: source.id, title: "Jazz 1", artist: "Artist A", album: "Album 1",
                             year: 1994, genre: "Jazz", duration: 240,
                             lastPlayedAt: now.addingTimeInterval(-3_600), playCount: 2, rating: 5)
        let t2 = TrackRecord(id: "s-t2", sourceID: source.id, title: "Old Fav", artist: "Artist B", album: "Album 2",
                             year: 1982, genre: "Electronic", duration: 300,
                             lastPlayedAt: now.addingTimeInterval(-45 * 86_400), playCount: 5, rating: 4)
        try store.upsertTracks([t1, t2])
        try store.recordPlay(trackID: t1.id, at: now)
        try store.recordPlay(trackID: t1.id, at: now.addingTimeInterval(-86_400))
        try store.recordPlay(trackID: t2.id, at: now.addingTimeInterval(-45 * 86_400))

        let events = try store.listeningHistoryEvents(sourceIDs: [source.id])
        XCTAssertEqual(events.count, 3)

        let stats = ListeningStatsCalculator.compute(tracks: [t1, t2], events: events, now: now, calendar: calendar)
        XCTAssertEqual(stats.totalPlays, 3)
        XCTAssertEqual(stats.totalDuration, 240 + 240 + 300, accuracy: 0.1)
        XCTAssertEqual(stats.uniqueTracksPlayed, 2)
        XCTAssertEqual(stats.uniqueArtistsPlayed, 2)
        XCTAssertEqual(stats.activeStreakDays, 2)
        XCTAssertEqual(stats.topGenres.first?.name, "Jazz")
        XCTAssertEqual(stats.topGenres.first?.plays, 2)
        XCTAssertEqual(stats.topDecades.first?.name, "1990s")
        XCTAssertEqual(stats.forgottenFavorites.map(\.id), [t2.id])
    }

    func testPodcastOPMLRoundTripsEscapesDeduplicatesAndRejectsUnsafeSchemes() throws {
        let exported = PodcastOPML.export(subscriptions: [
            OPMLSubscription(title: "Science & \"Sound\" <Live>", feedURL: URL(string: "https://feeds.invalid/science.xml")!, websiteURL: URL(string: "https://science.invalid")!),
            OPMLSubscription(title: "Duplicate Feed", feedURL: URL(string: "https://feeds.invalid/science.xml")!),
            OPMLSubscription(title: "History Daily", feedURL: URL(string: "https://feeds.invalid/history.rss")!)
        ])
        let parsed = try PodcastOPML.parse(exported)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].title, "Science & \"Sound\" <Live>")
        XCTAssertEqual(parsed[0].feedURL.absoluteString, "https://feeds.invalid/science.xml")
        XCTAssertEqual(parsed[0].websiteURL?.absoluteString, "https://science.invalid")
        XCTAssertEqual(parsed[1].title, "History Daily")

        let nestedXML = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="2.0"><body>
          <outline text="Tech">
            <outline type="rss" text="ATP" xmlUrl="https://atp.invalid/rss" />
            <outline type="rss" text="Bad" xmlUrl="file:///etc/passwd" />
          </outline>
        </body></opml>
        """.utf8)
        let nested = try PodcastOPML.parse(nestedXML)
        XCTAssertEqual(nested.map(\.title), ["ATP"])
    }

    func testListenBrainzClientAndOutboxStoreLifecycle() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ListenBrainz-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(url: dir.appendingPathComponent("library.sqlite"))

        final class Box: @unchecked Sendable {
            var requests: [URLRequest] = []
        }
        let box = Box()
        let client = ListenBrainzScrobbleClient(transport: { request in
            box.requests.append(request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/validate-token") {
                let body = Data(#"{"valid":true,"user_name":"arthur"}"#.utf8)
                return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(#"{"status":"ok"}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })

        let token = "12345678-1234-1234-1234-1234567890ab"
        let username = try await client.validateToken(token)
        XCTAssertEqual(username, "arthur")

        let track = TrackRecord(id: "lb1", sourceID: "s1", title: "Teardrop", artist: "Massive Attack", album: "Mezzanine", duration: 330)
        let snapshot = LastFMTrackSnapshot(track: track)
        try await client.submitPlayingNow(track: snapshot, token: token)

        let submission = LastFMSubmission(id: "occ-1", track: snapshot, startedAt: Date(timeIntervalSince1970: 1_700_000_000))
        try store.enqueueListenBrainz(submission, accountID: "acct-lb")
        let batch = try store.listenBrainzBatch(accountID: "acct-lb")
        XCTAssertEqual(batch.count, 1)
        try await client.submitListens(batch.map(\.submission), token: token)
        try store.markListenBrainzAccepted(ids: ["occ-1"], accountID: "acct-lb")
        XCTAssertEqual(try store.listenBrainzSummary(accountID: "acct-lb"), ListenBrainzOutboxSummary(pending: 0, failed: 0))
        XCTAssertEqual(box.requests.count, 3)
        XCTAssertEqual(box.requests[0].value(forHTTPHeaderField: "Authorization"), "Token \(token)")
    }

    func testListenBrainzReadEndpointsChartsActivityLovedAndNoContent() async throws {
        XCTAssertEqual(ListenBrainzStatsRange(flexible: "overall"), .allTime)
        XCTAssertEqual(ListenBrainzStatsRange(flexible: "7day"), .week)
        XCTAssertEqual(ListenBrainzStatsRange(flexible: "1month"), .month)
        XCTAssertEqual(ListenBrainzStatsRange(flexible: "3month"), .quarter)
        XCTAssertEqual(ListenBrainzStatsRange(flexible: "6month"), .halfYearly)
        XCTAssertEqual(ListenBrainzStatsRange(flexible: "12month"), .year)
        XCTAssertEqual(ListenBrainzStatsRange(flexible: "this_month"), .thisMonth)

        let client = ListenBrainzScrobbleClient(transport: { request in
            let url = request.url!
            let path = url.path
            let query = url.query ?? ""
            let response: (Int, String)
            if path.hasSuffix("/listen-count") {
                response = (200, #"{"payload":{"count":4210}}"#)
            } else if path.hasSuffix("/playing-now") {
                response = (200, #"{"payload":{"playing_now":true,"listens":[{"playing_now":true,"track_metadata":{"artist_name":"Air","track_name":"La Femme d'Argent","release_name":"Moon Safari"}}]}}"#)
            } else if path.hasSuffix("/listens") {
                response = (200, #"{"payload":{"listens":[{"listened_at":1700000000,"track_metadata":{"artist_name":"Daft Punk","track_name":"Veridis Quo","release_name":"Discovery","mbid_mapping":{"recording_mbid":"rec-1"}}}]}}"#)
            } else if path.hasSuffix("/artists") && query.contains("range=this_week") {
                response = (204, "")
            } else if path.hasSuffix("/artists") {
                response = (200, #"{"payload":{"artists":[{"artist_name":"Wax Tailor","listen_count":429,"artist_mbid":"art-1"}],"total_artist_count":120}}"#)
            } else if path.hasSuffix("/releases") {
                response = (200, #"{"payload":{"releases":[{"release_name":"Mezzanine","artist_name":"Massive Attack","listen_count":155,"release_mbid":"rel-1"}],"total_release_count":85}}"#)
            } else if path.hasSuffix("/recordings") {
                response = (200, #"{"payload":{"recordings":[{"track_name":"Teardrop","artist_name":"Massive Attack","release_name":"Mezzanine","listen_count":64,"recording_mbid":"rec-2"}],"total_recording_count":400}}"#)
            } else if path.hasSuffix("/listening-activity") {
                response = (200, #"{"payload":{"listening_activity":[{"from_ts":1704067200,"to_ts":1735689599,"listen_count":312,"time_range":"2024"}]}}"#)
            } else if path.hasSuffix("/get-feedback") {
                response = (200, #"{"total_count":9,"feedback":[{"created":1741972335,"recording_mbid":"rec-3","score":1,"track_metadata":{"artist_name":"Portishead","track_name":"Roads","release_name":"Dummy"}}]}"#)
            } else {
                response = (404, #"{"error":"not found"}"#)
            }
            return (Data(response.1.utf8), HTTPURLResponse(url: url, statusCode: response.0, httpVersion: nil, headerFields: nil)!)
        })

        let count = try await client.listenCount(username: "arthur")
        XCTAssertEqual(count, 4210)

        let nowPlaying = try await client.playingNow(username: "arthur")
        XCTAssertEqual(nowPlaying?.artist, "Air")
        XCTAssertEqual(nowPlaying?.playingNow, true)

        let recent = try await client.recentListens(username: "arthur", limit: 10)
        XCTAssertEqual(recent.count, 1)
        XCTAssertEqual(recent[0].title, "Veridis Quo")
        XCTAssertEqual(recent[0].recordingMBID, "rec-1")

        let artists = try await client.topArtists(username: "arthur", range: .allTime, limit: 10)
        XCTAssertFalse(artists.statsUnavailable)
        XCTAssertEqual(artists.totalCount, 120)
        XCTAssertEqual(artists.items.first, ListenBrainzTopArtist(name: "Wax Tailor", listenCount: 429, mbid: "art-1"))

        let unavailable = try await client.topArtists(username: "arthur", range: .thisWeek, limit: 10)
        XCTAssertTrue(unavailable.statsUnavailable)
        XCTAssertTrue(unavailable.items.isEmpty)

        let releases = try await client.topReleases(username: "arthur", range: .allTime, limit: 10)
        XCTAssertEqual(releases.items.first, ListenBrainzTopRelease(name: "Mezzanine", artist: "Massive Attack", listenCount: 155, mbid: "rel-1"))

        let recordings = try await client.topRecordings(username: "arthur", range: .year, limit: 10)
        XCTAssertEqual(recordings.items.first, ListenBrainzTopRecording(title: "Teardrop", artist: "Massive Attack", album: "Mezzanine", listenCount: 64, recordingMBID: "rec-2"))

        let activity = try await client.listeningActivity(username: "arthur", range: .allTime)
        XCTAssertEqual(activity.totalCount, 312)
        XCTAssertEqual(activity.items.first?.timeRange, "2024")

        let loved = try await client.lovedTracks(username: "arthur", limit: 10)
        XCTAssertEqual(loved.totalCount, 9)
        XCTAssertEqual(loved.tracks.first?.title, "Roads")
        XCTAssertEqual(loved.tracks.first?.artist, "Portishead")
    }

    func testOpenSubsonicPlaylistsAndStarsAndRatingsRequests() async throws {
        let recorded = URLRecorder()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        MockURLProtocol.handler = { request in
            await recorded.append(request.url!)
            let path = request.url?.path ?? ""
            let body: String
            if path.hasSuffix("/getPlaylists.view") {
                body = #"{"subsonic-response":{"status":"ok","playlists":{"playlist":[{"id":"pl1","name":"Favorites","songCount":2,"duration":420,"owner":"arthur"}]}}}"#
            } else if path.hasSuffix("/getPlaylist.view") {
                body = #"{"subsonic-response":{"status":"ok","playlist":{"id":"pl1","name":"Favorites","entry":[{"id":"song1","albumId":"alb1","title":"Song One","artist":"Artist","album":"Album","duration":210,"suffix":"flac"}]}}}"#
            } else if path.hasSuffix("/createPlaylist.view") {
                body = #"{"subsonic-response":{"status":"ok","playlist":{"id":"pl2","name":"Road Trip","songCount":2,"duration":400}}}"#
            } else if path.hasSuffix("/getStarred2.view") {
                body = #"{"subsonic-response":{"status":"ok","starred2":{"song":[{"id":"song1"},{"id":"song2"}]}}}"#
            } else {
                body = #"{"subsonic-response":{"status":"ok"}}"#
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let transport = SourceTransport(sourceID: "sub-test", configuration: configuration)
        defer { transport.invalidate() }
        let client = OpenSubsonicClient(baseURL: URL(string: "https://subsonic.invalid")!,
                                        credentials: SourceCredentials(username: "u", password: "p"),
                                        transport: transport)

        let playlists = try await client.playlists()
        XCTAssertEqual(playlists.map(\.name), ["Favorites"])
        let tracks = try await client.playlistTracks(id: "pl1")
        XCTAssertEqual(tracks.map(\.title), ["Song One"])
        let created = try await client.createPlaylist(name: "Road Trip", songIDs: ["song1", "song2"])
        XCTAssertEqual(created?.id, "pl2")
        try await client.star(songID: "song1")
        try await client.unstar(songID: "song2")
        try await client.setRating(songID: "song1", rating: 5)
        let starred = try await client.starredSongIDs()
        XCTAssertEqual(starred, ["song1", "song2"])

        let urls = await recorded.urls
        let createURL = try XCTUnwrap(urls.first { $0.path.hasSuffix("/createPlaylist.view") })
        let items = URLComponents(url: createURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.filter { $0.name == "songId" }.map(\.value), ["song1", "song2"])
        XCTAssertTrue(urls.contains { $0.path.hasSuffix("/setRating.view") && ($0.query?.contains("rating=5") == true) })
    }
}

private actor URLRecorder {
    private(set) var urls: [URL] = []
    func append(_ url: URL) { urls.append(url) }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let req = request
        let client = self.client
        Task {
            do {
                guard let handler = Self.handler else { return }
                let (data, response) = try await handler(req)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    override func stopLoading() {}
}
