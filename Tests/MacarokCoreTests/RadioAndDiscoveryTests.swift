import Foundation
import XCTest
@testable import MacarokCore

final class RadioAndDiscoveryTests: XCTestCase {
    func testStationStorageKeepsStableQueueReferencesAfterUnfavoriting() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(url: directory.appendingPathComponent("library.sqlite"))
        var station = RadioStationRecord(name: "Synthetic Radio", streamURL: "https://radio.invalid/live", directoryID: UUID().uuidString)
        try store.saveRadioStation(station, favorite: true)
        try store.saveQueue(trackIDs: [station.id], currentIndex: 0, position: 0)
        _ = try store.savePlaylist(name: "Stations", trackIDs: [station.id])
        station.name = "Renamed Station"; station.resolvedURL = "https://cdn.invalid/new"
        try store.saveRadioStation(station, favorite: false)
        XCTAssertEqual(try store.sources().first?.kind, .radio)
        XCTAssertEqual(try store.radioStation(id: station.id)?.name, "Renamed Station")
        XCTAssertEqual(try store.radioStation(id: station.id)?.isFavorite, false)
        XCTAssertEqual(try store.loadQueue()?.trackIDs, [station.id])
        XCTAssertNotNil(try store.track(id: station.id))
        XCTAssertEqual(try store.radioStations(query: "renamed").count, 1)
        try store.deleteSource(id: RadioLibrary.sourceID)
        XCTAssertNil(try store.radioStation(id: station.id))
    }

    func testICYFramingSurvivesEveryChunkBoundaryAndPreservesAudio() throws {
        let first = Data("StreamTitle='Synthetic Artist - First';".utf8)
        let second = Data("StreamTitle='Second';".utf8)
        func block(_ metadata: Data) -> Data {
            let count = (metadata.count + 15) / 16
            return Data([UInt8(count)]) + metadata + Data(repeating: 0, count: count * 16 - metadata.count)
        }
        let wire = Data("abcd".utf8) + block(first) + Data("efgh".utf8) + block(second) + Data("ijkl".utf8) + Data([0])
        for chunkSize in 1...wire.count {
            var decoder = try ICYMetadataDecoder(interval: 4)
            var audio = Data(); var updates: [ICYTitleUpdate] = []
            for start in stride(from: 0, to: wire.count, by: chunkSize) {
                let part = decoder.consume(wire.subdata(in: start..<min(wire.count, start + chunkSize)))
                audio.append(part.audio); updates += part.updates
            }
            XCTAssertEqual(audio, Data("abcdefghijkl".utf8))
            XCTAssertEqual(updates.map(\.title), ["Synthetic Artist - First", "Second"])
            XCTAssertEqual(updates.map(\.audioOffset), [4, 8])
        }
        XCTAssertThrowsError(try ICYMetadataDecoder(interval: 0))
    }

    func testICYTitleStopsBeforeTheStreamURLField() throws {
        func block(_ text: String) -> Data {
            let metadata = Data(text.utf8), count = (metadata.count + 15) / 16
            return Data([UInt8(count)]) + metadata + Data(repeating: 0, count: count * 16 - metadata.count)
        }
        var decoder = try ICYMetadataDecoder(interval: 1)
        let wire = Data("a".utf8) + block("StreamTitle='';StreamUrl='';") + Data("b".utf8)
            + block("StreamTitle='Don't Stop';StreamUrl='https://radio.invalid/';") + Data("c".utf8)
            + block("StreamTitle='Artist - Title';")
        XCTAssertEqual(decoder.consume(wire).updates.map(\.title), ["", "Don't Stop", "Artist - Title"])
    }

    func testStreamHeadersDescribeTheStationWithoutServerPlaceholders() throws {
        let url = try XCTUnwrap(URL(string: "https://radio.invalid/live"))
        let announced = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "icy-name": "Synthetic FM", "icy-genre": "Minimal, Techno", "icy-description": "Unspecified description",
            "icy-url": "synthetic.invalid", "icy-br": "192,128", "Content-Type": "audio/mpeg; charset=binary",
            "ice-audio-info": "ice-samplerate=44100;ice-bitrate=96;ice-channels=2"]))
        let info = RadioStreamInfo(response: announced)
        XCTAssertEqual(info, RadioStreamInfo(name: "Synthetic FM", genre: "Minimal, Techno", description: nil,
                                             homepage: URL(string: "https://synthetic.invalid"), bitrate: 192,
                                             sampleRate: 44_100, contentType: "audio/mpeg"))
        let silent = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                   headerFields: ["icy-name": "no name", "icy-url": "javascript:alert(1)"]))
        XCTAssertTrue(RadioStreamInfo(response: silent).isEmpty)
    }

    func testApplePodcastChartKeepsChartOrderAndShowsWithoutAFeed() async throws {
        let requests = RequestLog()
        let catalog = ApplePodcastCatalog(transport: { request in
            await requests.append(request.url!)
            let url = request.url!.absoluteString
            let body: String
            if url.contains("/rss/toppodcasts/") {
                body = #"{"feed":{"entry":[{"id":{"attributes":{"im:id":"2"}}},{"id":{"attributes":{"im:id":"1"}}}]}}"#
            } else if url.contains("/lookup") {
                body = #"{"results":[{"collectionId":1,"collectionName":"First","artistName":"A","feedUrl":"https://feeds.invalid/1","primaryGenreName":"Science","trackCount":12},{"collectionId":2,"collectionName":"Second","artistName":"B","primaryGenreName":"Science"}]}"#
            } else {
                body = #"{"results":[{"collectionId":3,"collectionName":"Found","artistName":"C","feedUrl":"https://feeds.invalid/3"}]}"#
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let top = try await catalog.top(country: "FR", genreID: 1533)
        XCTAssertEqual(top.map(\.title), ["Second", "First"], "Chart order is kept, not lookup order.")
        XCTAssertNil(top[0].feedURL, "A show without a public feed is still listed.")
        XCTAssertEqual(top[1].episodeCount, 12)
        let found = try await catalog.search("science", country: "fr", genreID: 1533)
        XCTAssertEqual(found.map(\.title), ["Found"])
        let urls = await requests.urls.map(\.absoluteString)
        XCTAssertTrue(urls[0].hasPrefix("https://itunes.apple.com/fr/rss/toppodcasts/limit=50/genre=1533/json"))
        XCTAssertTrue(urls[1].contains("id=2,1") && urls[1].contains("country=fr"))
        XCTAssertTrue(urls[2].contains("genreId=1533") && urls[2].contains("country=fr") && urls[2].contains("term=science"))
        _ = try await catalog.top(country: "fr", genreID: 1533)
        let count = await requests.urls.count
        XCTAssertEqual(count, 3, "A chart is cached.")
    }

    func testPodcastDirectoriesNormalizeDedupeCacheAndAvoidCredentials() async throws {
        let probe = DirectoryProbe()
        let json = Data(#"{"results":[{"collectionName":"Synthetic Science","artistName":"Example Publisher","feedUrl":"https://publisher.invalid/rss"},{"trackName":"Duplicate","feedUrl":"https://publisher.invalid/rss"},{"trackName":"Invalid","feedUrl":"file:///private/test"}]}"#.utf8)
        let client = PodcastDirectoryClient(transport: { request in
            await probe.record(request)
            return (json, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, sleep: { _ in })
        let index = try await client.search(query: "Synthetic Science", provider: .podcastIndex)
        let cached = try await client.search(query: "synthetic science", provider: .podcastIndex)
        let apple = try await client.search(query: "Synthetic Science", provider: .apple)
        XCTAssertEqual(index.count, 1); XCTAssertEqual(index, cached)
        XCTAssertEqual(apple.first?.provider, .apple)
        let requests = await probe.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].url?.host, "api.podcastindex.org")
        XCTAssertEqual(requests[1].url?.host, "itunes.apple.com")
        XCTAssertNotNil(requests[0].value(forHTTPHeaderField: "User-Agent"))
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(requests[0].value(forHTTPHeaderField: "X-Auth-Key"))
    }

    func testPodcastRateLimitAndMalformedResponseStayErrors() async throws {
        let client = PodcastDirectoryClient(transport: { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After":"12"])!)
        }, sleep: { _ in })
        do { _ = try await client.search(query: "example"); XCTFail("Expected throttling") }
        catch PodcastDirectoryError.throttled(let delay) { XCTAssertEqual(delay, 12) }
        let invalid = PodcastDirectoryClient(transport: { request in
            (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        do { _ = try await invalid.search(query: "example"); XCTFail("Expected malformed response") }
        catch RadioError.invalidResponse { }
    }

    func testRadioDirectoryFailsOverAndReturnsHLSCapabilityWithoutImporting() async throws {
        let probe = DirectoryProbe()
        let uuid = UUID().uuidString
        let data = Data("[{\"stationuuid\":\"\(uuid)\",\"name\":\"Synthetic Radio\",\"url\":\"https://radio.invalid/live\",\"url_resolved\":\"https://radio.invalid/live\",\"hls\":1,\"bitrate\":128,\"codec\":\"AAC\"}]".utf8)
        let client = RadioBrowserClient(mirrors: [URL(string:"https://first.invalid")!, URL(string:"https://second.invalid")!], transport: { request in
            await probe.record(request)
            if request.url?.host == "first.invalid" { throw URLError(.cannotConnectToHost) }
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let results = try await client.search(query: "Synthetic", country: "France", language: "french", tags: "jazz")
        XCTAssertEqual(results.count, 1); XCTAssertEqual(results.first?.isHLS, true)
        XCTAssertEqual(results.first?.directoryID, uuid)
        XCTAssertEqual(results.first?.isFavorite, false)
        let requests = await probe.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests[1].url?.query?.contains("country=France") == true)
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Authorization"))
    }

    func testRadioSearchFilterSupportsWildcardOrWithinFacetAndAcrossFacetsAndOther() {
        let catalog = RadioFacetCatalog(
            countries: [
                .init(id: "FR", label: "France", stationCount: 2000),
                .init(id: "DE", label: "Germany", stationCount: 4000)
            ],
            languages: [
                .init(id: "french", label: "French", stationCount: 1500),
                .init(id: "german", label: "German", stationCount: 3000)
            ],
            formats: [
                .init(id: "MP3", label: "MP3", stationCount: 10000),
                .init(id: "AAC+", label: "AAC+", stationCount: 3000),
                .init(id: "HLS", label: "HLS", stationCount: 0)
            ],
            tags: [
                .init(id: "jazz", label: "Jazz", stationCount: 1200),
                .init(id: "rock", label: "Rock", stationCount: 2500)
            ]
        )

        let frMP3 = RadioStationRecord(name: "France Inter", streamURL: "https://radio.invalid/fr.mp3", country: "France", countryCode: "FR", language: "french", tags: "news,jazz", codec: "MP3", bitrate: 192)
        let deAACPlus = RadioStationRecord(name: "Deutschlandfunk", streamURL: "https://radio.invalid/de.aac", country: "Germany", countryCode: "DE", language: "german", tags: "rock,indie", codec: "AAC+", bitrate: 128)
        let jpOther = RadioStationRecord(name: "Tokyo Wave", streamURL: "https://radio.invalid/jp.ogg", country: "Japan", countryCode: "JP", language: "japanese", tags: "ambient,citypop", codec: "OGG", bitrate: 0)
        let frHLS = RadioStationRecord(name: "France Musique HLS", streamURL: "https://radio.invalid/fm.m3u8", country: "France", countryCode: "FR", language: "french", tags: "classical", codec: "AAC", bitrate: 256, isHLS: true)

        // Default wildcard matches every station.
        let wildcard = RadioSearchFilter()
        XCTAssertTrue(wildcard.isWildcard)
        XCTAssertTrue([frMP3, deAACPlus, jpOther, frHLS].allSatisfy { wildcard.matches($0, catalog: catalog) })

        // OR within same filter + AND across different filter types.
        var combined = RadioSearchFilter()
        combined.countries = RadioFacetSelection(selected: ["FR", "DE"])
        combined.formats = RadioFacetSelection(selected: ["MP3", "AAC+"])
        combined.bitrates = [.standard, .high]
        XCTAssertTrue(combined.matches(frMP3, catalog: catalog))
        XCTAssertTrue(combined.matches(deAACPlus, catalog: catalog))
        XCTAssertFalse(combined.matches(jpOther, catalog: catalog), "JP fails country filter.")
        XCTAssertFalse(combined.matches(frHLS, catalog: catalog), "256 kbps AAC HLS fails format & bitrate filters.")

        // HLS format option matches stations flagged isHLS.
        var hlsOnly = RadioSearchFilter()
        hlsOnly.formats = RadioFacetSelection(selected: ["HLS"])
        XCTAssertTrue(hlsOnly.matches(frHLS, catalog: catalog))
        XCTAssertFalse(hlsOnly.matches(frMP3, catalog: catalog))

        // Other rule matches values outside the preloaded catalog (and rejects preloaded ones).
        var otherOnly = RadioSearchFilter()
        otherOnly.countries = RadioFacetSelection(includeOther: true)
        otherOnly.languages = RadioFacetSelection(includeOther: true)
        otherOnly.formats = RadioFacetSelection(includeOther: true)
        otherOnly.bitrates = [.other]
        otherOnly.tags = RadioFacetSelection(includeOther: true)
        XCTAssertTrue(otherOnly.matches(jpOther, catalog: catalog))
        XCTAssertFalse(otherOnly.matches(frMP3, catalog: catalog))
        XCTAssertFalse(otherOnly.matches(deAACPlus, catalog: catalog))

        // Combining preloaded selection OR Other matches both selected and unlisted values.
        var frOrOther = RadioSearchFilter()
        frOrOther.countries = RadioFacetSelection(selected: ["FR"], includeOther: true)
        XCTAssertTrue(frOrOther.matches(frMP3, catalog: catalog))
        XCTAssertTrue(frOrOther.matches(jpOther, catalog: catalog))
        XCTAssertFalse(frOrOther.matches(deAACPlus, catalog: catalog))
    }

    func testRadioBrowserLoadsPreloadedFacetsAndFansOutOrQueriesWithAndFiltering() async throws {
        let probe = DirectoryProbe()
        let countriesJSON = Data("""
        [{"name":"The United States Of America","iso_3166_1":"US","stationcount":5000},
         {"name":"France","iso_3166_1":"FR","stationcount":2200},
         {"name":"Germany","iso_3166_1":"DE","stationcount":4100}]
        """.utf8)
        let languagesJSON = Data("""
        [{"name":"french","stationcount":1800},
         {"name":"german","stationcount":3200},
         {"name":"unknown","stationcount":999}]
        """.utf8)
        let codecsJSON = Data("""
        [{"name":"MP3","stationcount":20000},
         {"name":"AAC+","stationcount":5000},
         {"name":"UNKNOWN","stationcount":4000},
         {"name":"AAC,H.264","stationcount":800}]
        """.utf8)
        let tagsJSON = Data("""
        [{"name":"jazz","stationcount":2400},
         {"name":"rock","stationcount":3100},
         {"name":"radio","stationcount":9000}]
        """.utf8)

        let frRows = Data("""
        [{"stationuuid":"00000000-0000-0000-0000-000000000101","name":"France Inter","url":"https://fr.invalid/inter.mp3","country":"France","countrycode":"FR","language":"french","tags":"news,jazz","codec":"MP3","bitrate":192,"hls":0,"clickcount":500},
         {"stationuuid":"00000000-0000-0000-0000-000000000102","name":"France Low","url":"https://fr.invalid/low.ogg","country":"France","countrycode":"FR","language":"french","tags":"jazz","codec":"OGG","bitrate":64,"hls":0,"clickcount":900}]
        """.utf8)
        let deRows = Data("""
        [{"stationuuid":"00000000-0000-0000-0000-000000000103","name":"Berlin Beat","url":"https://de.invalid/beat.aac","country":"Germany","countrycode":"DE","language":"german","tags":"electronic","codec":"AAC+","bitrate":128,"hls":0,"clickcount":750},
         {"stationuuid":"00000000-0000-0000-0000-000000000101","name":"France Inter","url":"https://fr.invalid/inter.mp3","country":"France","countrycode":"FR","language":"french","tags":"news,jazz","codec":"MP3","bitrate":192,"hls":0,"clickcount":500}]
        """.utf8)

        let client = RadioBrowserClient(mirrors: [URL(string: "https://directory.invalid")!], transport: { request in
            await probe.record(request)
            let path = request.url?.path ?? ""
            let query = request.url?.query ?? ""
            let body: Data
            if path.hasSuffix("/json/countries") { body = countriesJSON }
            else if path.hasSuffix("/json/languages") { body = languagesJSON }
            else if path.hasSuffix("/json/codecs") { body = codecsJSON }
            else if path.hasSuffix("/json/tags") { body = tagsJSON }
            else if query.contains("countrycode=FR") { body = frRows }
            else if query.contains("countrycode=DE") { body = deRows }
            else { body = Data("[]".utf8) }
            return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })

        let facets = try await client.loadFacets()
        XCTAssertEqual(facets.countries.map(\.id), ["US", "DE", "FR"])
        XCTAssertEqual(facets.countries.first(where: { $0.id == "US" })?.label, "United States")
        XCTAssertEqual(facets.languages.map(\.id), ["german", "french"])
        XCTAssertEqual(facets.formats.map(\.id), ["MP3", "AAC+", "HLS"], "UNKNOWN and composite codecs must be excluded so they match Other.")
        XCTAssertEqual(facets.tags.map(\.id), ["rock", "jazz"])

        // Search: (Country = FR OR DE) AND (Format = MP3 OR AAC+) AND (Bitrate = 96-128 OR 129-192)
        var filter = RadioSearchFilter()
        filter.countries = RadioFacetSelection(selected: ["FR", "DE"])
        filter.formats = RadioFacetSelection(selected: ["MP3", "AAC+"])
        filter.bitrates = [.standard, .high]

        let plans = RadioBrowserClient.planRequests(for: filter, catalog: facets)
        XCTAssertEqual(plans.count, 2)
        XCTAssertEqual(Set(plans.compactMap { $0["countrycode"] }), ["FR", "DE"])
        XCTAssertEqual(plans.first?["bitrateMin"], "96")
        XCTAssertEqual(plans.first?["bitrateMax"], "192")

        let results = try await client.search(filter, catalog: facets)
        XCTAssertEqual(results.map(\.name), ["Berlin Beat", "France Inter"], "Results must be deduplicated, clickcount-sorted, and filtered by AND across formats/bitrates.")

        // Single AAC+ codec must percent-encode '+' as '%2B' so Radio Browser does not decode it as a space.
        var aacPlusFilter = RadioSearchFilter()
        aacPlusFilter.formats = RadioFacetSelection(selected: ["AAC+"])
        _ = try await client.search(aacPlusFilter, catalog: facets)
        let lastQuery = await probe.requests.last?.url?.query
        XCTAssertTrue(lastQuery?.contains("codec=AAC%2B") == true, "Expected percent-encoded AAC+, got \(lastQuery ?? "nil")")
    }
}

private actor DirectoryProbe {
    private(set) var requests: [URLRequest] = []
    func record(_ request: URLRequest) { requests.append(request) }
}

private actor RequestLog {
    private(set) var urls: [URL] = []
    func append(_ url: URL) { urls.append(url) }
}
