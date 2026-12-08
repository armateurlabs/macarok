import Foundation
import MacarokCore
import Network
import XCTest
@testable import MacarokApp

@MainActor
final class RadioControllerTests: XCTestCase {
    func testNewSearchAndExplicitCancellationRejectLateDirectoryResponses() async throws {
        let script = RadioDirectoryScript()
        let fixture = try await makeFixture(script: script)
        defer { fixture.cleanup(); Task { await script.finishAll() } }
        let controller = fixture.controller
        let oldStation = station("Old Search", directoryID: "00000000-0000-0000-0000-000000000001")
        let newStation = station("New Search", directoryID: "00000000-0000-0000-0000-000000000002")
        controller.query = "old"
        let oldSearch = Task { await controller.search() }
        try await requireRequests(script, count: 1)
        XCTAssertTrue(controller.isSearching)

        controller.query = "new"
        let newSearch = Task { await controller.search() }
        try await requireRequests(script, count: 2)
        await script.respond(to: 1, data: try directoryData([newStation]))
        await newSearch.value
        XCTAssertEqual(controller.results.map(\.id), [newStation.id])
        XCTAssertFalse(controller.isSearching)

        // The injected transport deliberately ignores task cancellation until its reply is released.
        await script.respond(to: 0, data: try directoryData([oldStation]))
        await oldSearch.value
        XCTAssertEqual(controller.results.map(\.id), [newStation.id])
        XCTAssertFalse(controller.isSearching)
        XCTAssertNil(controller.errorMessage)

        controller.query = "cancelled"
        let cancelledSearch = Task { await controller.search() }
        try await requireRequests(script, count: 3)
        controller.cancelSearch()
        XCTAssertFalse(controller.isSearching)
        await script.respond(to: 2, data: try directoryData([oldStation]))
        await cancelledSearch.value
        XCTAssertEqual(controller.results.map(\.id), [newStation.id])
        XCTAssertNil(controller.errorMessage)
        XCTAssertTrue(try fixture.store.radioStations().isEmpty)
        XCTAssertEqual(try fixture.store.sources().map(\.id), [fixture.musicSource.id])
    }

    func testBrowsingPersistsOnlyQueuedOrSavedStationsAndKeepsFavoriteResultsSynchronized() async throws {
        let script = RadioDirectoryScript()
        let fixture = try await makeFixture(script: script)
        defer { fixture.cleanup(); Task { await script.finishAll() } }
        let controller = fixture.controller
        let favorite = station("Favorite Station", directoryID: "00000000-0000-0000-0000-000000000011")
        let queued = station("Queued Station", directoryID: "00000000-0000-0000-0000-000000000012")
        let untouched = station("Untouched Station", directoryID: "00000000-0000-0000-0000-000000000013")
        controller.query = "station"
        controller.filter.countries = RadioFacetSelection(selected: ["FR"])
        controller.filter.languages = RadioFacetSelection(selected: ["english"])
        controller.filter.formats = RadioFacetSelection(selected: ["MP3"])
        controller.filter.bitrates = [.high]
        controller.filter.tags = RadioFacetSelection(selected: ["jazz"])
        let search = Task { await controller.search() }
        try await requireRequests(script, count: 1)
        await script.respond(to: 0, data: try directoryData([favorite, queued, untouched]))
        await search.value

        XCTAssertEqual(controller.results.count, 3)
        XCTAssertTrue(controller.results.allSatisfy { !$0.isFavorite })
        XCTAssertTrue(controller.stations.isEmpty)
        XCTAssertTrue(try fixture.store.radioStations().isEmpty, "Directory results are not an imported station catalog.")
        XCTAssertTrue(fixture.model.queue.isEmpty)
        XCTAssertFalse(try fixture.store.sources().contains { $0.kind == .radio })
        let capturedRequest = await script.request(at: 0)
        let request = try XCTUnwrap(capturedRequest)
        let parameters = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(parameters.first { $0.name == "countrycode" }?.value, "FR")
        XCTAssertEqual(parameters.first { $0.name == "language" }?.value, "english")
        XCTAssertEqual(parameters.first { $0.name == "codec" }?.value, "MP3")
        XCTAssertEqual(parameters.first { $0.name == "bitrateMin" }?.value, "129")
        XCTAssertEqual(parameters.first { $0.name == "bitrateMax" }?.value, "192")
        XCTAssertEqual(parameters.first { $0.name == "tag" }?.value, "jazz")

        await controller.addToPlaylist(queued)
        await fixture.model.flushQueue()
        XCTAssertEqual(controller.stations.map(\.id), [queued.id])
        XCTAssertEqual(try fixture.store.radioStation(id: queued.id)?.isFavorite, false)
        XCTAssertEqual(fixture.model.queue.map(\.track.id), [queued.id])
        XCTAssertEqual(try fixture.store.loadQueue()?.trackIDs, [queued.id])
        XCTAssertNil(fixture.model.currentQueueID, "Explicit Add remains passive even for an empty queue.")
        XCTAssertEqual(fixture.model.player.state, .stopped)

        await controller.saveFavorite(favorite)
        XCTAssertEqual(controller.results.first { $0.id == favorite.id }?.isFavorite, true)
        XCTAssertEqual(try fixture.store.radioStation(id: favorite.id)?.isFavorite, true)
        XCTAssertEqual(Set(try fixture.store.radioStations().map(\.id)), [favorite.id, queued.id])
        XCTAssertNil(try fixture.store.radioStation(id: untouched.id))
        XCTAssertEqual(fixture.model.queue.map(\.track.id), [queued.id])

        await controller.removeFavorite(favorite)
        XCTAssertEqual(controller.results.first { $0.id == favorite.id }?.isFavorite, false)
        XCTAssertEqual(try fixture.store.radioStation(id: favorite.id)?.isFavorite, false)
        XCTAssertNotNil(try fixture.store.track(id: favorite.id), "Unfavoriting retains the saved station and any stable references.")
        try fixture.store.saveRadioStation(favorite, favorite: true)
        await controller.reload()
        XCTAssertEqual(controller.results.first { $0.id == favorite.id }?.isFavorite, true, "Reload must synchronize cached search rows with persisted favorites.")
        XCTAssertEqual(fixture.model.queue.map(\.track.id), [queued.id])
        XCTAssertNil(controller.errorMessage)
    }

    func testAllSourcesSurvivesFavoriteURLAndPlaylistActionsWithoutReplacingCurrentEntry() async throws {
        let script = RadioDirectoryScript()
        let fixture = try await makeFixture(script: script)
        defer { fixture.cleanup(); Task { await script.finishAll() } }
        let model = fixture.model
        model.libraryScope = .all
        await model.waitForLibraryLoad()
        model.add([fixture.musicTrack, fixture.musicTrack])
        let original = model.queue
        model.currentQueueID = original[0].id
        model.selectedQueueIDs = [original[1].id]
        model.restorePosition = 12.5
        let favorite = station("Favorite", directoryID: "00000000-0000-0000-0000-000000000021")

        await fixture.controller.saveFavorite(favorite)
        XCTAssertEqual(model.libraryScope, .all)
        await fixture.controller.addURL(name: "Manual Station", address: "https://radio.invalid/manual.aac")
        XCTAssertEqual(model.libraryScope, .all)
        await fixture.controller.addToPlaylist(favorite, afterCurrent: true)
        await fixture.controller.addToPlaylist(favorite)
        await model.waitForLibraryLoad()
        await model.flushQueue()

        XCTAssertEqual(model.libraryScope, .all)
        XCTAssertEqual(model.queue.map(\.track.id), [fixture.musicTrack.id, favorite.id, fixture.musicTrack.id, favorite.id])
        XCTAssertEqual(model.queue[0].id, original[0].id)
        XCTAssertEqual(model.queue[2].id, original[1].id)
        XCTAssertNotEqual(model.queue[1].id, model.queue[3].id)
        XCTAssertEqual(model.currentQueueID, original[0].id)
        XCTAssertEqual(model.selectedQueueIDs, [original[1].id])
        XCTAssertEqual(model.restorePosition, 12.5)
        XCTAssertEqual(model.player.state, .stopped)
        XCTAssertEqual(model.albums.count, 1, "Station persistence must not turn radio into music albums.")
        XCTAssertEqual(Set(model.radioStations.map(\.id)), Set(fixture.controller.stations.map(\.id)))
        XCTAssertEqual(try fixture.store.loadQueue()?.trackIDs, model.queue.map(\.track.id))
        XCTAssertNil(fixture.controller.errorMessage)
        let directoryRequests = await script.requestCount
        XCTAssertEqual(directoryRequests, 0, "Adding direct station URLs must not query the directory.")
    }

    func testFavoriteRefreshPreservesActualStoredIdentityAndOriginWhileUpdatingMetadata() async throws {
        let script = RadioDirectoryScript()
        let fixture = try await makeFixture(script: script)
        defer { fixture.cleanup(); Task { await script.finishAll() } }
        let directoryID = "00000000-0000-0000-0000-000000000031"
        var saved = station("Old Name", directoryID: directoryID)
        saved.id = "existing-station-reference"
        saved.sourceID = "existing-radio-origin"
        let notFavorite = station("Not Favorite", directoryID: "00000000-0000-0000-0000-000000000032")
        let manual = RadioStationRecord(name: "Manual Favorite", streamURL: "https://radio.invalid/manual")
        try fixture.store.saveRadioStation(saved, favorite: true)
        try fixture.store.saveRadioStation(notFavorite, favorite: false)
        try fixture.store.saveRadioStation(manual, favorite: true)
        try fixture.store.saveQueue(trackIDs: [saved.id, saved.id], currentIndex: 1, position: 0)
        let playlist = try fixture.store.savePlaylist(name: "Stable Radio References", trackIDs: [saved.id])
        var latest = station("Renamed by Directory", directoryID: directoryID)
        latest.resolvedURL = "https://cdn.invalid/new.aac"
        latest.artworkURL = "https://artwork.invalid/new.png"
        latest.country = "New Country"
        latest.codec = "AAC"
        latest.bitrate = 256
        let refresh = Task { try await fixture.controller.refreshFavorites() }
        try await requireRequests(script, count: 1)
        let capturedRequest = await script.request(at: 0)
        let request = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(request.url?.path, "/json/stations/byuuid/\(directoryID)")
        await script.respond(to: 0, data: try directoryData([latest]))
        try await refresh.value

        let updated = try XCTUnwrap(fixture.store.radioStation(id: saved.id))
        XCTAssertEqual(updated.id, saved.id)
        XCTAssertEqual(updated.sourceID, saved.sourceID)
        XCTAssertEqual(updated.directoryID, directoryID)
        XCTAssertTrue(updated.isFavorite)
        XCTAssertEqual(updated.name, latest.name)
        XCTAssertEqual(updated.resolvedURL, latest.resolvedURL)
        XCTAssertEqual(updated.artworkURL, latest.artworkURL)
        XCTAssertEqual(updated.country, latest.country)
        XCTAssertEqual(updated.codec, latest.codec)
        XCTAssertEqual(updated.bitrate, latest.bitrate)
        XCTAssertEqual(try fixture.store.track(id: saved.id)?.sourceID, saved.sourceID)
        XCTAssertEqual(try fixture.store.track(id: saved.id)?.title, latest.title)
        XCTAssertNil(try fixture.store.radioStation(id: latest.id), "The directory's derived identity must not create a second copy.")
        XCTAssertEqual(try fixture.store.loadQueue()?.trackIDs, [saved.id, saved.id])
        XCTAssertEqual(try fixture.store.playlistTracks(id: playlist.id).map(\.id), [saved.id])
        XCTAssertEqual(fixture.controller.stations.first { $0.id == saved.id }, updated)
        let directoryRequests = await script.requestCount
        XCTAssertEqual(directoryRequests, 1, "Only saved directory favorites should be refreshed.")
        XCTAssertNil(fixture.controller.errorMessage)
    }

    func testInvalidStationsDoNotCreateSourcesAndHLSStationsCanBeSavedAndQueued() async throws {
        let script = RadioDirectoryScript()
        let fixture = try await makeFixture(script: script)
        defer { fixture.cleanup(); Task { await script.finishAll() } }
        await fixture.controller.addURL(name: "Invalid", address: "file:///private/station.mp3")
        XCTAssertEqual(fixture.controller.errorMessage, RadioError.invalidURL.localizedDescription)
        XCTAssertTrue(fixture.model.queue.isEmpty)
        XCTAssertTrue(try fixture.store.radioStations().isEmpty)
        XCTAssertFalse(try fixture.store.sources().contains { $0.kind == .radio })
        let directoryRequests = await script.requestCount
        XCTAssertEqual(directoryRequests, 0)

        var hls = station("HLS Directory", directoryID: "00000000-0000-0000-0000-000000000041")
        hls.isHLS = true
        await fixture.controller.addToPlaylist(hls)
        XCTAssertNil(fixture.controller.errorMessage, "A valid HLS station must clear an earlier validation failure.")
        XCTAssertEqual(fixture.model.queue.map(\.track.id), [hls.id])
        XCTAssertEqual(try fixture.store.radioStation(id: hls.id)?.isHLS, true)

        await fixture.controller.addURL(name: "HLS URL", address: "https://radio.invalid/live.m3u8")
        XCTAssertNil(fixture.controller.errorMessage)
        let savedHLS = try fixture.store.radioStations().first { $0.streamURL == "https://radio.invalid/live.m3u8" }
        XCTAssertEqual(savedHLS?.isHLS, true)
        XCTAssertEqual(savedHLS?.isFavorite, true)

        await fixture.controller.addURL(name: "Direct", address: "https://radio.invalid/live.mp3")
        XCTAssertNil(fixture.controller.errorMessage)
        XCTAssertEqual(try fixture.store.radioStations().count, 3)
        XCTAssertEqual(fixture.model.queue.map(\.track.id), [hls.id])
    }

    func testPinnedCertificateHostRejectsDirectHLSRadioPlayback() async throws {
        let script = RadioDirectoryScript()
        let fixture = try await makeFixture(script: script)
        defer { fixture.cleanup(); Task { await script.finishAll() } }
        let station = RadioStationRecord(name: "Pinned HLS", streamURL: "https://pinned-hls.invalid/live.m3u8", isHLS: true)
        try fixture.store.saveRadioStation(station, favorite: true)
        let source = try XCTUnwrap(try fixture.store.sources().first { $0.kind == .radio })
        let suite = "MacarokRadioTrust-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let trustStore = CertificateTrustStore(defaults: defaults)
        trustStore.trust("aa:bb:cc", sourceID: source.id, host: "pinned-hls.invalid", port: 443)
        let transport = SourceTransport(sourceID: source.id, certificateStore: trustStore)
        defer { transport.invalidate() }
        XCTAssertFalse(transport.allowsDirectPlayback(of: URL(string: "https://pinned-hls.invalid/live.m3u8")!))
        XCTAssertThrowsError(try fixture.model.startDirectLiveRadio(url: URL(string: "https://pinned-hls.invalid/live.m3u8")!, transport: transport)) { error in
            guard case RadioError.hlsRequiresStandardTrust = error else {
                XCTFail("Expected RadioError.hlsRequiresStandardTrust, got \(error)")
                return
            }
        }
    }

    func testAppModelPlaysDirectHLSAndFallsBackWhenExtensionlessStreamReturnsHLS() async throws {
        let segment = silentMP3(frames: 80)
        let playlist = Data("""
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:3
        #EXT-X-MEDIA-SEQUENCE:0
        #EXTINF:2.09,
        /seg-0.mp3
        #EXTINF:2.09,
        /seg-1.mp3
        #EXTINF:2.09,
        /seg-2.mp3
        """.utf8)
        let server = try LocalRadioHLSServer(routes: [
            "/live.m3u8": (contentType: "application/vnd.apple.mpegurl", body: playlist),
            "/stream": (contentType: "application/vnd.apple.mpegurl", body: playlist),
            "/seg-0.mp3": (contentType: "audio/mpeg", body: segment),
            "/seg-1.mp3": (contentType: "audio/mpeg", body: segment),
            "/seg-2.mp3": (contentType: "audio/mpeg", body: segment)
        ])
        defer { server.stop() }

        let script = RadioDirectoryScript()
        let fixture = try await makeFixture(script: script)
        defer { fixture.cleanup() }
        fixture.model.player.volume = 0

        // 1. Explicit .m3u8 URL plays directly via VLC network access.
        await fixture.controller.addURL(name: "Direct HLS", address: server.url("/live.m3u8").absoluteString, playNow: true)
        try await waitUntil {
            fixture.model.player.state == .playing && (fixture.model.player.healthSnapshot.playedAudioBuffers ?? 0) > 0
        }
        XCTAssertNil(fixture.model.activeStream)
        XCTAssertEqual(fixture.model.activePlaybackResource?.url, server.url("/live.m3u8"))
        XCTAssertFalse(fixture.model.radioDisconnected)
        XCTAssertNil(fixture.model.message)
        fixture.model.pausePlayback()
        XCTAssertEqual(fixture.model.player.state, .paused)
        XCTAssertNil(fixture.model.activePlaybackResource)

        // 2. Extensionless URL (isHLS == false) returning application/vnd.apple.mpegurl transitions seamlessly to HLS.
        await fixture.controller.addURL(name: "Extensionless HLS", address: server.url("/stream").absoluteString, playNow: true)
        try await waitUntil {
            fixture.model.player.state == .playing && (fixture.model.player.healthSnapshot.playedAudioBuffers ?? 0) > 0
        }
        XCTAssertNil(fixture.model.activeStream)
        XCTAssertEqual(fixture.model.activePlaybackResource?.url, server.url("/stream"))
        XCTAssertFalse(fixture.model.radioDisconnected)
        XCTAssertNil(fixture.model.message)
    }

    func testObsoleteRefreshCannotRecreateARemovedRadioSourceOrOverwriteItsReplacement() async throws {
        let script = RadioDirectoryScript()
        let fixture = try await makeFixture(script: script)
        defer { fixture.cleanup() }
        let saved = station("Original", directoryID: "00000000-0000-0000-0000-000000000051")
        try fixture.store.saveRadioStation(saved, favorite: true)
        let worker = LibraryBackgroundWorker(), oldGeneration = UUID(), newGeneration = UUID()
        try await worker.beginRefresh(store: fixture.store, sourceID: saved.sourceID, generation: oldGeneration, incompleteKey: nil)
        try await worker.deleteSource(store: fixture.store, sourceID: saved.sourceID, incompleteKey: "radio-test")
        do {
            try await worker.updateRadioStation(store: fixture.store, station: saved, generation: oldGeneration)
            XCTFail("A removed radio source must not be recreated by a stale refresh.")
        } catch is CancellationError { }
        XCTAssertNil(try fixture.store.radioStation(id: saved.id))
        var replacement = saved; replacement.name = "Replacement"
        try fixture.store.saveRadioStation(replacement, favorite: true)
        try await worker.beginRefresh(store: fixture.store, sourceID: saved.sourceID, generation: newGeneration, incompleteKey: nil)
        do {
            try await worker.updateRadioStation(store: fixture.store, station: saved, generation: oldGeneration)
            XCTFail("A previous generation must not overwrite the new source.")
        } catch is CancellationError { }
        XCTAssertEqual(try fixture.store.radioStation(id: saved.id)?.name, "Replacement")
        replacement.name = "Current Refresh"
        try await worker.updateRadioStation(store: fixture.store, station: replacement, generation: newGeneration)
        XCTAssertEqual(try fixture.store.radioStation(id: saved.id)?.name, "Current Refresh")
    }

    private func makeFixture(script: RadioDirectoryScript) async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokRadioController-\(UUID().uuidString)")
        let store = try LibraryStore(url: directory.appendingPathComponent("library.sqlite"))
        let source = SourceRecord(id: "radio-test-music", kind: .local, name: "Music", location: directory.absoluteString)
        let track = TrackRecord(id: "radio-test-song", sourceID: source.id, title: "Song", artist: "Artist", album: "Album", duration: 120)
        try store.saveSource(source)
        try store.upsertTracks([track])
        let model = AppModel(store: store, preferences: AppPreferences(), registerSystemControls: false)
        await model.start()
        let client = RadioBrowserClient(mirrors: [URL(string: "https://directory.invalid")!], transport: { request in try await script.send(request) })
        let controller = RadioController(model: model, directory: client)
        model.radio = controller
        await controller.reload()
        return Fixture(directory: directory, store: store, model: model, controller: controller, musicSource: source, musicTrack: track)
    }

    private func station(_ name: String, directoryID: String) -> RadioStationRecord {
        RadioStationRecord(name: name, streamURL: "https://radio.invalid/\(directoryID).mp3", directoryID: directoryID,
                           country: "France", countryCode: "FR", language: "English", tags: "jazz", codec: "MP3", bitrate: 192)
    }

    private func directoryData(_ stations: [RadioStationRecord]) throws -> Data {
        let rows = stations.map { station -> [String: Any] in
            var row: [String: Any] = ["stationuuid": station.directoryID!, "name": station.name, "url": station.streamURL,
                                      "country": station.country, "countrycode": station.countryCode, "language": station.language, "tags": station.tags,
                                      "codec": station.codec, "bitrate": station.bitrate, "hls": station.isHLS ? 1 : 0]
            if let value = station.resolvedURL { row["url_resolved"] = value }
            if let value = station.artworkURL { row["favicon"] = value }
            return row
        }
        return try JSONSerialization.data(withJSONObject: rows)
    }

    private func requireRequests(_ script: RadioDirectoryScript, count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ContinuousClock.now < deadline {
            if await script.requestCount >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The radio directory request did not start.")
        throw URLError(.timedOut)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Condition was not met before the timeout.")
        throw URLError(.timedOut)
    }

    private func silentMP3(frames: Int) -> Data {
        var frame = Data([0xFF, 0xFB, 0x90, 0x00])
        frame.append(Data(repeating: 0, count: 413))
        var data = Data(capacity: frame.count * frames)
        for _ in 0..<frames { data.append(frame) }
        return data
    }

    private struct Fixture {
        let directory: URL
        let store: LibraryStore
        let model: AppModel
        let controller: RadioController
        let musicSource: SourceRecord
        let musicTrack: TrackRecord
        @MainActor func cleanup() {
            controller.cancelSearch()
            model.cancelRefresh()
            model.stopPlayback(clearCurrent: true)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

/// Responses remain gated even after cancellation, exercising late transport completion at the controller boundary.
private actor RadioDirectoryScript {
    private var requests: [URLRequest] = []
    private var pending: [Int: CheckedContinuation<(Data, HTTPURLResponse), Error>] = [:]
    var requestCount: Int { requests.count }

    func request(at index: Int) -> URLRequest? { requests.indices.contains(index) ? requests[index] : nil }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let index = requests.count
        requests.append(request)
        return try await withCheckedThrowingContinuation { pending[index] = $0 }
    }

    func respond(to index: Int, data: Data) {
        guard requests.indices.contains(index), let continuation = pending.removeValue(forKey: index), let url = requests[index].url else { return }
        continuation.resume(returning: (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!))
    }

    func finishAll() {
        let continuations = Array(pending.values)
        pending.removeAll()
        for continuation in continuations { continuation.resume(throwing: CancellationError()) }
    }
}

private final class LocalRadioHLSServer: @unchecked Sendable {
    typealias Route = (contentType: String, body: Data)
    private let listener: NWListener
    private let queue = DispatchQueue(label: "MacarokAppTests.LocalRadioHLSServer")
    private let routes: [String: Route]
    private var port: UInt16 = 0

    init(routes: [String: Route]) throws {
        self.routes = routes
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        var startError: Error?
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error): startError = error; ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        listener.start(queue: queue)
        if ready.wait(timeout: .now() + 5) == .timedOut { listener.cancel(); throw URLError(.timedOut) }
        if let startError { listener.cancel(); throw startError }
        guard let boundPort = listener.port?.rawValue else { listener.cancel(); throw URLError(.cannotConnectToHost) }
        port = boundPort
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }
    func stop() { listener.cancel() }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8),
                  let firstLine = request.split(separator: "\r\n").first else {
                connection.cancel(); return
            }
            let parts = firstLine.split(separator: " ")
            let rawPath = parts.count >= 2 ? String(parts[1]) : "/"
            let path = rawPath.split(separator: "?").first.map(String.init) ?? "/"
            let response: Data
            if let route = self.routes[path] {
                let header = "HTTP/1.1 200 OK\r\nContent-Type: \(route.contentType)\r\nContent-Length: \(route.body.count)\r\nConnection: close\r\n\r\n"
                response = Data(header.utf8) + route.body
            } else {
                response = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            }
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
