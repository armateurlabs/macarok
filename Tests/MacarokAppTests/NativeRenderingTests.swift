import AppKit
import Foundation
import MacarokAudio
import MacarokCore
import MacarokMetadata
import SwiftUI
import XCTest
@testable import MacarokApp

/// Native geometry checks and opt-in software renders, without screen capture or UI interaction.
@MainActor
final class NativeRenderingTests: XCTestCase {
    func testCenterHeadersStayCenteredAcrossNavigationAndAppearances() async throws {
        _ = NSApplication.shared
        let model = AppModel(preferences: AppPreferences(), registerSystemControls: false)
        for scheme in [ColorScheme.light, .dark] {
            for width in [CGFloat(370), 590, 900] {
                let hosting = NSHostingView(rootView: CenterPanelHeader(model: model)
                    .frame(width: width, height: 86)
                    .environment(\.colorScheme, scheme))
                hosting.sizingOptions = []
                hosting.frame = NSRect(x: 0, y: 0, width: width, height: 86)
                let window = NSWindow(contentRect: hosting.bounds, styleMask: [.borderless], backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                window.contentView = hosting
                defer { window.contentView = nil; window.close() }
                var rowCenters: [CGFloat]?
                for page in CenterPage.allCases {
                    model.centerPage = page
                    if page == .ai || page == .visualizations {
                        for _ in 0..<6 { hosting.layoutSubtreeIfNeeded(); await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
                        let controls = segmentedControls(in: hosting)
                        XCTAssertEqual(controls.count, 1, "AI Assistant and Visualizations keep only the primary header selector.")
                        if let primaryFrame = controls.first.map({ $0.convert($0.bounds, to: hosting) }) {
                            XCTAssertEqual(primaryFrame.midX, width / 2, accuracy: 1, "Primary selector must remain centered in AI and Visualizations views.")
                            XCTAssertGreaterThanOrEqual(primaryFrame.minX, 0)
                            XCTAssertLessThanOrEqual(primaryFrame.maxX, width + 1)
                            if let rowCenters { XCTAssertEqual(primaryFrame.midY, rowCenters[0], accuracy: 1) }
                        }
                        XCTAssertFalse(window.isVisible)
                        continue
                    }
                    let count = page == .home ? HomeFilter.allCases.count : ContextMode.allCases.count
                    for index in 0..<count {
                        if page == .home { model.homeFilter = HomeFilter.allCases[index] }
                        else { model.contextMode = ContextMode.allCases[index] }
                        for _ in 0..<6 { hosting.layoutSubtreeIfNeeded(); await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
                        let controls = segmentedControls(in: hosting)
                        XCTAssertEqual(controls.count, 2, "Every page and empty state must keep both header selectors.")
                        let frames = controls.map { $0.convert($0.bounds, to: hosting) }.sorted { $0.midY < $1.midY }
                        guard frames.count == 2 else { continue }
                        for frame in frames {
                            XCTAssertEqual(frame.midX, width / 2, accuracy: 1, "Selectors must remain centered in the context panel.")
                            XCTAssertGreaterThanOrEqual(frame.minX, 0)
                            XCTAssertLessThanOrEqual(frame.maxX, width + 1)
                            XCTAssertLessThanOrEqual(frame.height, 42)
                        }
                        XCTAssertEqual(frames[1].midY - frames[0].midY, 43, accuracy: 1, "Both rows reserve 42 points plus the full-width divider.")
                        if let rowCenters {
                            for (frame, expected) in zip(frames, rowCenters) { XCTAssertEqual(frame.midY, expected, accuracy: 1) }
                        } else { rowCenters = frames.map(\.midY) }
                        XCTAssertFalse(window.isVisible)
                    }
                }
            }
        }
    }

    func testRenderDemoComponentsInLightAndDarkAppearance() async throws {
        guard let outputPath = ProcessInfo.processInfo.environment["MACAROK_SNAPSHOT_DIRECTORY"], !outputPath.isEmpty else {
            throw XCTSkip("Set MACAROK_SNAPSHOT_DIRECTORY to opt in to offscreen native component rendering.")
        }
        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let demo = packageRoot.appendingPathComponent(".build/demo-library", isDirectory: true)
        let marker = demo.appendingPathComponent(".macarok-demo.json")
        guard FileManager.default.fileExists(atPath: marker.path) else {
            XCTFail("Generate synthetic fixtures first: python3 scripts/create-demo-library.py .build/demo-library")
            return
        }
        let manifest = try JSONDecoder().decode(DemoManifest.self, from: Data(contentsOf: marker))
        XCTAssertEqual(manifest.name, "Macarok Demo")
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokNativeRender-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = try LibraryStore(url: temporary.appendingPathComponent("render.sqlite"))
        let source = SourceRecord(id: "native-render-demo", kind: .local, name: "Macarok Demo", location: demo.absoluteString)
        let scanner = LibraryScanner(artworkCacheURL: temporary.appendingPathComponent("Artwork", isDirectory: true))
        let scan = try await scanner.scan(source: source, metadataReader: { try TagLibMetadataService.read(url: $0) })
        XCTAssertTrue(scan.isComplete)
        XCTAssertEqual(scan.tracks.count, manifest.expectedTracks)
        XCTAssertTrue(scan.warnings.isEmpty, scan.warnings.joined(separator: "\n"))
        try store.saveSource(source)
        try store.upsertTracks(scan.tracks)
        try store.saveRadioStation(RadioStationRecord(id: "native-render-radio", name: "Macarok Demo Radio", streamURL: "https://radio.invalid/live.mp3",
                                                     country: "France", language: "English", codec: "MP3", bitrate: 192, isFavorite: true))
        try store.saveSource(SourceRecord(id: "native-render-podcast", kind: .podcasts, name: "Macarok Demo Podcast",
                                          location: "https://podcast.invalid/feed.xml"))

        // Seed only the isolated index so Home has visible listening history.
        for (index, track) in scan.tracks.prefix(5).enumerated() {
            for _ in 0..<(index + 1) {
                try store.recordPlay(trackID: track.id, at: Date().addingTimeInterval(-Double(index + 1) * 3_600))
            }
        }
        var preferences = AppPreferences()
        preferences.volume = 0
        let model = AppModel(store: store, preferences: preferences, registerSystemControls: false)
        await model.start()
        model.scrobbling = ScrobblingController(store: store, credentials: NativePreviewLastFMKeys())
        let emptyStore = try LibraryStore(url: temporary.appendingPathComponent("empty.sqlite"))
        try emptyStore.saveSource(source)
        let emptyModel = AppModel(store: emptyStore, preferences: preferences, registerSystemControls: false)
        await emptyModel.start()
        model.sourceID = source.id
        await model.waitForLibraryLoad()
        let cueAlbum = try XCTUnwrap(model.albums.first { $0.tracks.contains(where: \.isCUETrack) })
        XCTAssertEqual(cueAlbum.tracks.count, 3)
        let cueTrack = try XCTUnwrap(cueAlbum.tracks.dropFirst().first)
        model.add(Array(model.tracks.filter { !$0.isCUETrack }.prefix(5)) + cueAlbum.tracks)
        model.currentQueueID = model.queue.first?.id
        model.settings.repeatMode = .playlist

        // NSApplication supplies the AppKit environment. No application activation or window ordering occurs.
        _ = NSApplication.shared
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            emptyModel.centerPage = .home
            emptyModel.contextMode = .context
            emptyModel.isRefreshing = true
            emptyModel.refreshProgress = "Reading album 14 of 200…"
            try await render(ContextPane(model: emptyModel), size: NSSize(width: 370, height: 680), scheme: scheme,
                             destination: output.appendingPathComponent("empty-home-loading-\(suffix).png"))
            emptyModel.isRefreshing = false
            try await render(ContextPane(model: emptyModel), size: NSSize(width: 590, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("empty-home-idle-\(suffix).png"))
            model.settings.appearance = scheme == .light ? .light : .dark
            model.libraryView = .home
            model.contextPage = .home
            model.homeFilter = .all
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("home-\(suffix).png"))
            model.isRefreshing = true
            model.refreshProgress = "Connecting to Macarok Demo and waiting for the music server…"
            try await render(LibraryPane(model: model), size: NSSize(width: 245, height: 680), scheme: scheme,
                             destination: output.appendingPathComponent("library-refreshing-\(suffix).png"))
            model.isStoppingRefresh = true
            try await render(LibraryPane(model: model), size: NSSize(width: 245, height: 680), scheme: scheme,
                             destination: output.appendingPathComponent("library-stopping-\(suffix).png"))
            model.isRefreshing = false; model.isStoppingRefresh = false; model.refreshProgress = ""
            for filter in [HomeFilter.recentlyAdded, .recentlyPlayed, .mostPlayed] {
                model.homeFilter = filter
                try await render(ContextPane(model: model), size: NSSize(width: 590, height: 860), scheme: scheme,
                                 destination: output.appendingPathComponent("home-\(filter.rawValue)-\(suffix).png"))
            }
            model.homeFilter = .all

            model.libraryView = .albums
            model.inspect(cueAlbum)
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("cue-album-\(suffix).png"))

            model.libraryView = .tags
            model.inspect(cueTrack)
            model.contextTab = "Tags"
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("track-tags-\(suffix).png"))
            model.centerPage = .playing
            try await render(ContextPane(model: model), size: NSSize(width: 370, height: 680), scheme: scheme,
                             destination: output.appendingPathComponent("playing-tags-narrow-\(suffix).png"))

            let editingQueueID = try XCTUnwrap(model.currentQueueID)
            let editingTrack = try XCTUnwrap(model.currentTrack)
            model.beginMetadataEditing(editingTrack)
            let session = try XCTUnwrap(model.metadataEditingSession)
            session.draft.title = editingTrack.title + " — Draft"
            for width in [CGFloat(370), 590] {
                try await render(ContextPane(model: model), size: NSSize(width: width, height: 860), scheme: scheme,
                                 destination: output.appendingPathComponent("inline-metadata-\(Int(width))-\(suffix).png"))
            }
            let nextEntry = try XCTUnwrap(model.queue.first { $0.id != editingQueueID })
            model.currentQueueID = nextEntry.id
            XCTAssertEqual(model.playingContextTrack?.id, editingTrack.id)
            XCTAssertEqual(model.metadataEditingSession?.id, session.id)
            XCTAssertEqual(session.draft.title, editingTrack.title + " — Draft")
            XCTAssertEqual(model.contextMode, .editMetadata)
            try await render(ContextPane(model: model), size: NSSize(width: 590, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("inline-metadata-pinned-\(suffix).png"))
            model.finishMetadataEditing()
            XCTAssertEqual(model.playingContextTrack?.id, nextEntry.track.id)
            XCTAssertEqual(model.contextTab, "Tags")
            model.currentQueueID = editingQueueID

            try await render(SettingsView(model: model), size: NSSize(width: 650, height: 555), scheme: scheme,
                             destination: output.appendingPathComponent("settings-\(suffix).png"))
            for (tab, name) in [(SettingsTab.playback, "playback"), (.shortcuts, "shortcuts")] {
                try await render(SettingsView(model: model, initialTab: tab), size: NSSize(width: 650, height: 555), scheme: scheme,
                                 destination: output.appendingPathComponent("settings-\(name)-\(suffix).png"))
            }
            try await render(SettingsView(model: model, initialTab: .scrobbling), size: NSSize(width: 650, height: 555), scheme: scheme,
                             destination: output.appendingPathComponent("settings-scrobbling-\(suffix).png"))
            try await render(MetadataEditor(model: model, track: cueTrack), size: NSSize(width: 680, height: 720), scheme: scheme,
                             destination: output.appendingPathComponent("metadata-editor-\(suffix).png"))
            try await render(AddSourceSheet(model: model, initialKind: .bandcamp), size: NSSize(width: 790, height: 650), scheme: scheme,
                             destination: output.appendingPathComponent("source-catalog-\(suffix).png"))
            try await render(PodcastDiscoverySheet { _ in }, size: NSSize(width: 650, height: 590), scheme: scheme,
                             destination: output.appendingPathComponent("podcast-discovery-\(suffix).png"))
            for repeatMode in RepeatMode.allCases {
                model.settings.repeatMode = repeatMode
                try await render(QueuePane(model: model, player: model.player), size: NSSize(width: 270, height: 680), scheme: scheme,
                                 destination: output.appendingPathComponent("playlist-\(repeatMode.rawValue)-\(suffix).png"))
            }
            model.settings.repeatMode = .none
            model.settings.playlistAlbumGroups = true
            try await render(QueuePane(model: model, player: model.player), size: NSSize(width: 330, height: 680), scheme: scheme,
                             destination: output.appendingPathComponent("playlist-album-groups-\(suffix).png"))
            model.libraryScope = .source(RadioLibrary.sourceID)
            await model.waitForLibraryLoad()
            model.contextPage = .home
            try await render(MainWindow(model: model), size: NSSize(width: 1050, height: 680), scheme: scheme,
                             destination: output.appendingPathComponent("radio-library-\(suffix).png"))
            model.libraryScope = .source(source.id)
            await model.waitForLibraryLoad()
        }
        let duplicateSource = SourceRecord(id: "native-render-secondary", kind: .openSubsonic, name: "Second Library", location: "https://music.invalid")
        try store.saveSource(duplicateSource)
        let original = try XCTUnwrap(scan.tracks.first { !$0.isCUETrack })
        var duplicate = original
        duplicate.id = "native-render-duplicate-track"
        duplicate.sourceID = duplicateSource.id
        duplicate.fileURL = nil
        duplicate.remoteID = "native-render-remote"
        // Keep the same raw album identifier to exercise source-qualified presentation identity.
        var longAlbum = original
        longAlbum.id = "native-render-long-title-track"
        longAlbum.albumID = "native-render-long-title-album"
        longAlbum.album = "A Longer Album Title That Occupies Two Lines"
        try store.upsertTracks([duplicate, longAlbum])
        for track in [duplicate, longAlbum] { try store.recordPlay(trackID: track.id, at: Date()) }
        model.sources = try store.sources()
        model.libraryScope = .all
        await model.waitForLibraryLoad()
        XCTAssertEqual(Set(model.tracks.map(\.sourceID)), [source.id, duplicateSource.id])
        XCTAssertEqual(Set(model.albums.map(\.presentationID)).count, model.albums.count)
        XCTAssertEqual(model.albums.filter { $0.id == original.albumID }.count, 2)
        let current = try XCTUnwrap(model.currentTrack)
        let document = LRCParser.parse("[00:00.00]A quiet road beneath the stars\n[00:03.00]A second line for our synthetic song\n[00:06.00]The music carries on\n", source: .manual)
        try store.saveLyrics(.from(document), for: LyricsLookupQuery(track: current), manual: true)

        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            model.contextMode = .context
            model.libraryView = .home
            model.contextPage = .home
            try await render(MainWindow(model: model), size: NSSize(width: 1050, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("all-home-narrow-\(suffix).png"))
            try await render(MainWindow(model: model), size: NSSize(width: 1600, height: 1000), scheme: scheme,
                             destination: output.appendingPathComponent("all-home-wide-\(suffix).png"))
            model.inspectArtist(original.albumArtist)
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("artist-albums-\(suffix).png"))
            model.centerPage = .playing
            model.contextMode = .lyrics
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("lyrics-synced-\(suffix).png"))
            emptyModel.centerPage = .playing
            emptyModel.contextMode = .lyrics
            try await render(ContextPane(model: emptyModel), size: NSSize(width: 370, height: 680), scheme: scheme,
                             destination: output.appendingPathComponent("lyrics-empty-\(suffix).png"))
            try await render(SettingsView(model: model, initialTab: .sources), size: NSSize(width: 650, height: 555), scheme: scheme,
                             destination: output.appendingPathComponent("settings-sources-\(suffix).png"))
            try await render(QueuePane(model: model, player: model.player), size: NSSize(width: 330, height: 680), scheme: scheme,
                             destination: output.appendingPathComponent("playlist-all-sources-\(suffix).png"))
            model.settings.playlistShowsSources = false
            try await render(QueuePane(model: model, player: model.player), size: NSSize(width: 330, height: 680), scheme: scheme,
                             destination: output.appendingPathComponent("playlist-all-sources-hidden-\(suffix).png"))
            model.settings.playlistShowsSources = true
        }
        XCTAssertEqual(model.player.state, .stopped)
    }

    /// Internet Archive browsing rendered from seeded response caches; no request reaches archive.org.
    func testRenderInternetArchiveSourcesInLightAndDarkAppearance() async throws {
        guard let outputPath = ProcessInfo.processInfo.environment["MACAROK_SNAPSHOT_DIRECTORY"], !outputPath.isEmpty else {
            throw XCTSkip("Set MACAROK_SNAPSHOT_DIRECTORY to opt in to offscreen native component rendering.")
        }
        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let demo = packageRoot.appendingPathComponent(".build/demo-library", isDirectory: true)
        let covers = ["Meridian Atlas/2005 - Afterlight", "Paper Satellites/2013 - Field Notes", "North Window/2026 - Continuous Album"]
            .map { demo.appendingPathComponent($0).appendingPathComponent("cover.png").path }
        guard covers.allSatisfy(FileManager.default.fileExists(atPath:)) else {
            XCTFail("Generate synthetic fixtures first: python3 scripts/create-demo-library.py .build/demo-library")
            return
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokArchiveRender-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = try LibraryStore(url: temporary.appendingPathComponent("archive.sqlite"))
        let live = SourceRecord(id: "native-render-live", kind: .internetArchive, name: "Live Music Archive",
                                location: ArchiveCollection.liveMusic.location, createdAt: Date(timeIntervalSince1970: 1))
        let books = SourceRecord(id: "native-render-librivox", kind: .internetArchive, name: "LibriVox",
                                 location: ArchiveCollection.librivox.location, createdAt: Date(timeIntervalSince1970: 2))
        try store.saveSource(live); try store.saveSource(books)

        // Synthetic recordings of fictional bands; LibriVox uses a public-domain novel.
        let venues = [("03-04", "Riverside Ballroom", "Portland, OR", "Soundboard", 4.7), ("03-05", "The Lantern Hall", "Seattle, WA", "Audience (Schoeps MK4 > DAT)", 4.2),
                      ("03-08", "Granite Street Theatre", "Boise, ID", "Soundboard > DAT", 4.5), ("03-11", "Juniper Pavilion", "Denver, CO", "Matrix (SBD + AUD)", 4.9),
                      ("03-12", "Juniper Pavilion", "Denver, CO", "Audience", 4.1), ("03-15", "Old Mill Auditorium", "Lawrence, KS", "Soundboard", 4.6),
                      ("03-18", "Harborfront Hall", "Chicago, IL", "Soundboard > DAT", 4.8), ("03-19", "The Velvet Room", "Madison, WI", "Audience (AKG C460)", 4.0),
                      ("03-22", "Lakeshore Music Hall", "Cleveland, OH", "Soundboard", 4.4), ("03-25", "Elm Street Armory", "Ann Arbor, MI", "Matrix", 4.6)]
        let shows = venues.map { day, venue, city, recording, rating in
            ["identifier": "harborlights1994-\(day)", "title": "Harbor Lights Live at \(venue) on 1994-\(day)", "creator": "Harbor Lights",
             "date": "1994-\(day)T00:00:00Z", "year": 1994, "venue": venue, "coverage": city, "source": recording, "avg_rating": rating] as [String: Any]
        }
        func save(_ object: Any, url: URL) throws {
            try store.saveArchiveResponse(JSONSerialization.data(withJSONObject: object), key: url.absoluteString, now: Date())
        }
        try save(["response": ["numFound": shows.count, "docs": shows]],
                 url: InternetArchiveClient.searchURL(.shows(artist: "HarborLights", year: 1994), collection: .liveMusic, page: 1, pageSize: 50))

        func item(_ identifier: String, metadata: [String: Any], titles: [String], lengths: [Double], format: String = "Flac") -> ArchiveItem {
            let files: [[String: Any]] = titles.enumerated().map { index, title in
                ["name": "\(identifier)-t\(index + 1).\(format == "Flac" ? "flac" : "mp3")", "format": format, "source": "original",
                 "title": title, "track": String(index + 1), "length": String(lengths[index % lengths.count])]
            }
            let data = try! JSONSerialization.data(withJSONObject: ["metadata": metadata.merging(["identifier": identifier]) { $1 }, "files": files])
            return try! InternetArchiveClient.parseItem(data: data, identifier: identifier)
        }
        let setList = ["Northbound", "Lantern Song", "Copper Tide", "The Long Way Round", "Signal Fires", "Harbor Lights Theme", "Undertow", "Last Ferry Home"]
        let lengths: [Double] = [412.6, 295.3, 538.1, 361.8, 744.2, 289.5, 503.7, 466.0]
        let liveItems = [
            (item("harborlights1994-03-18", metadata: ["title": "Harbor Lights Live at Harborfront Hall on 1994-03-18", "creator": "Harbor Lights", "date": "1994-03-18",
                                                       "venue": "Harborfront Hall", "coverage": "Chicago, IL", "source": "Soundboard > DAT"],
                   titles: setList, lengths: lengths), covers[0]),
            (item("harborlights1994-03-11", metadata: ["title": "Harbor Lights Live at Juniper Pavilion on 1994-03-11", "creator": "Harbor Lights", "date": "1994-03-11",
                                                       "venue": "Juniper Pavilion", "coverage": "Denver, CO", "source": "Matrix (SBD + AUD)"],
                   titles: Array(setList.reversed()), lengths: lengths), covers[0]),
            (item("juniperstatic2002-07-04", metadata: ["title": "Juniper Static Live at Clearwater Park on 2002-07-04", "creator": "Juniper Static", "date": "2002-07-04",
                                                        "venue": "Clearwater Park", "coverage": "Asheville, NC", "source": "Audience"],
                   titles: ["Morning Static", "Red Clay", "Blue Hour Jam", "Fireflies"], lengths: lengths), covers[1]),
        ]
        var liveQueue: [TrackRecord] = []
        for (value, cover) in liveItems {
            let tracks = value.trackRecords(sourceID: live.id, collection: .liveMusic, quality: .high, artworkPath: cover)
            try store.materializeArchiveItem(ArchiveItemRecord(sourceID: live.id, identifier: value.identifier, title: value.albumTitle(for: .liveMusic),
                                                               creator: value.creator, subtitle: [value.date, value.recordingSource].compactMap { $0 }.joined(separator: " · ")),
                                             tracks: tracks, saved: true)
            if liveQueue.isEmpty { liveQueue = tracks }
            for (index, track) in tracks.prefix(3).enumerated() {
                try store.recordPlay(trackID: track.id, at: Date().addingTimeInterval(-Double(index + 1) * 5_400))
            }
        }

        let chapters = ["Marseilles—The Arrival", "Father and Son", "The Catalans", "Conspiracy", "The Marriage Feast", "The Deputy Procureur du Roi",
                        "The Examination", "The Château d’If", "The Evening of the Betrothal", "The King’s Closet at the Tuileries", "The Corsican Ogre", "Father and Son"]
        let book = item("count_monte_cristo_demo_librivox", metadata: [
            "title": "The Count of Monte Cristo", "creator": "Alexandre Dumas", "date": "2010-05-14", "language": "eng",
            "description": "Edmond Dantès, a young sailor falsely accused of treason, is imprisoned in the Château d’If. After a daring escape, he returns as the wealthy Count of Monte Cristo to reward those who helped him and to take revenge on those who betrayed him. Read by LibriVox volunteers."],
            titles: chapters.enumerated().map { String(format: "%03d - Chapter %d: %@", $0.offset + 1, $0.offset + 1, $0.element) },
            lengths: [1_382, 1_046, 1_571, 1_204, 1_918, 1_457], format: "128Kbps MP3")
        try save(["metadata": ["identifier": book.identifier, "title": book.title, "creator": book.creator, "date": book.date!, "language": "eng", "description": book.description],
                  "files": book.files.map { ["name": $0.name, "format": $0.format, "source": "original", "title": $0.title!, "track": $0.track!, "length": String($0.length!)] }],
                 url: URL(string: "https://archive.org/metadata/")!.appendingPathComponent(book.identifier))
        let bookTracks = book.trackRecords(sourceID: books.id, collection: .librivox, quality: .high, artworkPath: covers[2])
        try store.materializeArchiveItem(ArchiveItemRecord(sourceID: books.id, identifier: book.identifier, title: book.title, creator: book.creator,
                                                           subtitle: book.creator), tracks: bookTracks, saved: true)
        try store.saveArchiveResume(sourceID: books.id, identifier: book.identifier, trackID: bookTracks[2].id, position: 754)

        var preferences = AppPreferences()
        preferences.volume = 0
        let model = AppModel(store: store, preferences: preferences, registerSystemControls: false)
        await model.start()
        let controller = try XCTUnwrap(model.archive)
        controller.loadsRemoteArtwork = false
        _ = NSApplication.shared
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            model.settings.appearance = scheme == .light ? .light : .dark
            model.contextMode = .context

            model.sourceID = live.id
            await model.waitForLibraryLoad(); await controller.reload(sourceID: live.id)
            model.clearQueue(); model.add(liveQueue); model.currentQueueID = model.queue.dropFirst().first?.id
            controller.tabs[live.id] = .browse
            controller.paths[live.id] = [.browse: [.artist(id: "HarborLights", name: "Harbor Lights"),
                                                   .shows(artistID: "HarborLights", artistName: "Harbor Lights", year: 1994)]]
            model.centerPage = .home; model.libraryView = .home; model.contextPage = .home
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("archive-live-\(suffix).png"))

            model.sourceID = books.id
            await model.waitForLibraryLoad(); await controller.reload(sourceID: books.id)
            model.clearQueue(); model.add(Array(bookTracks[2...7])); model.currentQueueID = model.queue.first?.id
            controller.tabs[books.id] = .browse
            controller.paths[books.id] = [.browse: [.item(id: book.identifier, title: book.title)]]
            model.centerPage = .playing
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("archive-librivox-\(suffix).png"))
        }
        XCTAssertEqual(model.player.state, .stopped)
    }

    /// Podcast browsing rendered from a seeded library; no feed is fetched.
    func testRenderPodcastLibraryInLightAndDarkAppearance() async throws {
        guard let outputPath = ProcessInfo.processInfo.environment["MACAROK_SNAPSHOT_DIRECTORY"], !outputPath.isEmpty else {
            throw XCTSkip("Set MACAROK_SNAPSHOT_DIRECTORY to opt in to offscreen native component rendering.")
        }
        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let demo = packageRoot.appendingPathComponent(".build/demo-library", isDirectory: true)
        let covers = ["Meridian Atlas/2005 - Afterlight", "Paper Satellites/2013 - Field Notes", "North Window/2026 - Continuous Album"]
            .map { demo.appendingPathComponent($0).appendingPathComponent("cover.png").path }
        guard covers.allSatisfy(FileManager.default.fileExists(atPath:)) else {
            XCTFail("Generate synthetic fixtures first: python3 scripts/create-demo-library.py .build/demo-library")
            return
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokPodcastRender-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = try LibraryStore(url: temporary.appendingPathComponent("podcasts.sqlite"))
        let now = Date()
        // Fictional shows with synthetic episodes.
        let shows: [(id: String, title: String, author: String, cover: String, about: String, episodes: [String])] = [
            ("render-field-notes", "Field Notes Weekly", "Paper Satellites", covers[1],
             "Conversations about field recording, tape loops, and the places sounds come from. A new episode every week.",
             ["Recording the Tide", "Microphones in the Snow", "The Quietest Room", "Night Trains", "Listening to Bridges", "Wind on Wire"]),
            ("render-afterlight", "Afterlight Radio", "Meridian Atlas", covers[0],
             "A monthly hour of ambient and electronic music with the stories behind each track.",
             ["Episode 12: Long Shadows", "Episode 11: Harbour Glow", "Episode 10: Blue Hour"]),
            ("render-window", "The Continuous Album", "North Window", covers[2],
             "A serial documentary about making one album over a year.", ["Part 3: Mixing", "Part 2: Takes", "Part 1: Songs"]),
        ]
        var allTracks: [String: [TrackRecord]] = [:]
        for (index, show) in shows.enumerated() {
            let source = SourceRecord(id: show.id, kind: .podcasts, name: show.title, location: "https://podcasts.invalid/\(show.id).xml",
                                      createdAt: Date(timeIntervalSince1970: Double(index + 1)))
            let feed = PodcastFeed(url: source.url!, title: show.title, author: show.author, description: show.about, episodes: show.episodes.enumerated().map { offset, title in
                PodcastEpisode(id: "\(show.id)-\(offset)", title: title, description: PodcastClient.plainText(fromHTML: offset == 1 ? """
                    <p>We take three microphones up a frozen valley and record what the snow does to sound.</p>
                    <p><strong>IN THIS EPISODE</strong><br>▪️ Why snow absorbs high frequencies<br>▪️ Keeping batteries warm</p>
                    <p>CHAPTERS<br>00:00 Introduction<br>03:12 The valley<br>17:45 Night recording</p>
                    <p>Show notes: <a href="https://podcasts.invalid/notes">https://podcasts.invalid/notes</a></p>
                    """ : "Notes for \(title)."),
                               audioURL: URL(string: "https://podcasts.invalid/\(show.id)/\(offset).mp3")!,
                               publicationDate: now.addingTimeInterval(-Double(index * 2 + offset * 6) * 86_400 - 3_600),
                               duration: Double(1_800 + offset * 420))
            })
            let tracks = feed.episodes.map { $0.asTrackRecord(sourceID: source.id, feed: feed, artworkPath: show.cover) }
            try store.saveSource(source, tracks: tracks)
            try store.savePodcastFeed(sourceID: source.id, feed: feed, validators: PodcastFeedValidators(), now: now.addingTimeInterval(-900))
            allTracks[source.id] = tracks
        }
        let fieldNotes = try XCTUnwrap(allTracks["render-field-notes"]), afterlight = try XCTUnwrap(allTracks["render-afterlight"])
        try store.savePodcastProgress([
            PodcastProgressRecord(trackID: fieldNotes[1].id, sourceID: "render-field-notes", position: 1_020, duration: fieldNotes[1].duration, isFinished: false),
            PodcastProgressRecord(trackID: afterlight[0].id, sourceID: "render-afterlight", position: 640, duration: afterlight[0].duration, isFinished: false),
            PodcastProgressRecord(trackID: fieldNotes[3].id, sourceID: "render-field-notes", position: fieldNotes[3].duration, duration: fieldNotes[3].duration, isFinished: true),
            PodcastProgressRecord(trackID: fieldNotes[4].id, sourceID: "render-field-notes", position: fieldNotes[4].duration, duration: fieldNotes[4].duration, isFinished: true),
        ])

        var preferences = AppPreferences()
        preferences.volume = 0
        let model = AppModel(store: store, preferences: preferences, registerSystemControls: false)
        await model.start()
        model.libraryScope = .all
        await model.waitForLibraryLoad()
        _ = NSApplication.shared
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            model.settings.appearance = scheme == .light ? .light : .dark
            model.clearQueue(); model.add([afterlight[0], fieldNotes[0]])
            model.podcasts.openShowID = nil; model.podcasts.hubSegment = .shows
            model.libraryView = .podcasts; model.contextPage = .home
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("podcasts-shows-\(suffix).png"))

            model.podcasts.hubSegment = .new
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("podcasts-new-\(suffix).png"))

            model.openPodcastShow("render-field-notes")
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("podcasts-show-\(suffix).png"))

            model.add([fieldNotes[1]])
            model.currentQueueID = model.queue.last?.id
            model.restorePosition = 1_020
            _ = await model.podcasts.chapters(for: fieldNotes[1])
            model.podcasts.loadCurrentChapters()
            model.centerPage = .playing; model.inspect(fieldNotes[1]); model.contextMode = .lyrics
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: scheme,
                             destination: output.appendingPathComponent("podcasts-playing-\(suffix).png"))
            model.contextMode = .context; model.currentQueueID = nil; model.restorePosition = 0
        }
        XCTAssertEqual(model.player.state, .stopped)
    }

    /// V2.0 showcase renders: Visualizations, Command Palette, Listening Stats, Bilingual Lyrics, Mini-Player, Shortcuts & General Settings.
    func testRenderV2Showcase() async throws {
        guard let outputPath = ProcessInfo.processInfo.environment["MACAROK_SNAPSHOT_DIRECTORY"], !outputPath.isEmpty else {
            throw XCTSkip("Set MACAROK_SNAPSHOT_DIRECTORY to opt in to offscreen native component rendering.")
        }
        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let demo = packageRoot.appendingPathComponent(".build/demo-library", isDirectory: true)
        let marker = demo.appendingPathComponent(".macarok-demo.json")
        guard FileManager.default.fileExists(atPath: marker.path) else {
            XCTFail("Generate synthetic fixtures first: python3 scripts/create-demo-library.py .build/demo-library")
            return
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokV2Render-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = try LibraryStore(url: temporary.appendingPathComponent("v2-render.sqlite"))
        let source = SourceRecord(id: "v2-render-demo", kind: .local, name: "Macarok Demo", location: demo.absoluteString)
        let scanner = LibraryScanner(artworkCacheURL: temporary.appendingPathComponent("Artwork", isDirectory: true))
        let scan = try await scanner.scan(source: source, metadataReader: { try TagLibMetadataService.read(url: $0) })
        try store.saveSource(source)
        try store.upsertTracks(scan.tracks)
        for (index, track) in scan.tracks.enumerated() {
            let count = max(1, (scan.tracks.count - index) % 6 + 1)
            for play in 0..<count {
                try store.recordPlay(trackID: track.id, at: Date().addingTimeInterval(-Double((index * 3 + play) * 3_600)))
            }
        }

        var preferences = AppPreferences()
        preferences.volume = 0.72
        preferences.appearance = .dark
        preferences.language = .english
        preferences.visualizer.titleOverlayMode = .always
        preferences.lyricsTranslationMode = .bilingual
        preferences.lyricsTranslationLanguage = "French"
        let model = AppModel(store: store, preferences: preferences, registerSystemControls: false)
        await model.start()
        model.sourceID = source.id
        await model.waitForLibraryLoad()
        let featuredTracks = scan.tracks.filter { $0.album == "Afterlight" } + scan.tracks.filter { $0.album != "Afterlight" }
        model.add(Array(featuredTracks.prefix(8)))
        model.currentQueueID = model.queue.first?.id
        model.restorePosition = 2.4

        // Build a rich synthetic stereo audio frame for vibrant offscreen visualizer snapshots.
        let spectrum: [Float] = (0..<64).map { i in
            let x = Float(i) / 63.0
            let bass = exp(-pow((x - 0.12) / 0.14, 2)) * 0.92
            let mid = exp(-pow((x - 0.42) / 0.18, 2)) * 0.74
            let treble = exp(-pow((x - 0.76) / 0.16, 2)) * 0.56
            let ripple = 0.14 * sin(Float(i) * 0.95 + 0.4) + 0.08 * cos(Float(i) * 1.7)
            return max(0.06, min(0.98, bass + mid + treble + ripple))
        }
        let leftWave: [Float] = (0..<512).map { i in
            let t = Float(i) / 512.0 * .pi * 6.0
            return 0.55 * sin(t) + 0.25 * sin(t * 2.3 + 0.7) + 0.15 * cos(t * 5.1)
        }
        let rightWave: [Float] = (0..<512).map { i in
            let t = Float(i) / 512.0 * .pi * 6.0
            return 0.52 * sin(t + 0.45) + 0.28 * cos(t * 2.1 - 0.3) + 0.14 * sin(t * 4.7)
        }
        let previewFrame = AudioVisualizationFrame(
            spectrum: spectrum,
            leftWaveform: leftWave,
            rightWaveform: rightWave,
            bass: 0.84, mid: 0.68, treble: 0.52, rms: 0.71,
            peakLeft: 0.86, peakRight: 0.79, beat: 0.78,
            isLiveAudio: true
        )
        model.visualizer.seedPreviewFrame(previewFrame, elapsedTime: 12.6, tapStatus: .active)

        _ = NSApplication.shared

        // 1. Visualizations (Winamp Classic Spectrum, Album Cover Halo, Synthwave Horizon, Analog VU Meters)
        model.centerPage = .visualizations
        for (style, filename) in [
            (NativeVisualizerStyle.winampSpectrum, "visualizations-spectrum-dark.png"),
            (.albumCoverHalo, "visualizations-halo-dark.png"),
            (.synthwaveHorizon, "visualizations-synthwave-dark.png"),
            (.analogVUMeters, "visualizations-vu-dark.png"),
        ] {
            model.settings.visualizer.selectedPresetID = style.presetID
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: .dark,
                             destination: output.appendingPathComponent(filename))
        }

        // 2. Listening Stats & Insights (Home › Stats)
        model.centerPage = .home
        model.homeFilter = .stats
        try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: .dark,
                         destination: output.appendingPathComponent("listening-stats-dark.png"))
        model.homeFilter = .all

        // 3. Command Palette (⌘K)
        model.showsCommandPalette = true
        try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: .dark,
                         destination: output.appendingPathComponent("command-palette-dark.png"))
        model.showsCommandPalette = false

        // 4. Bilingual Translated Synchronized Lyrics
        if let current = model.currentTrack {
            let lrc = """
            [00:00.00]A quiet road beneath the stars
            [00:04.00]Silver echoes across the bay
            [00:08.00]Signals glowing through the dark
            [00:12.00]The night remembers every melody
            """
            let doc = LRCParser.parse(lrc, source: .manual)
            let query = LyricsLookupQuery(track: current)
            try store.saveLyrics(.from(doc), for: query, manual: true)
            let translation = LyricsTranslationDocument(
                targetLanguage: "French",
                detectedSourceLanguage: "English",
                lines: [
                    "Une route paisible sous les étoiles",
                    "Des échos d'argent sur la baie",
                    "Des signaux brillant dans la nuit",
                    "La nuit se souvient de chaque mélodie",
                ],
                sourceHash: doc.translationSourceHash,
                providerName: "Macarok AI"
            )
            try store.saveLyricsTranslation(translation, for: query)
            model.centerPage = .playing
            model.contextMode = .lyrics
            model.lyricsRevision += 1
            try await render(MainWindow(model: model), size: NSSize(width: 1380, height: 860), scheme: .dark,
                             destination: output.appendingPathComponent("lyrics-bilingual-dark.png"))
        }

        // 5. Floating Always-on-Top Mini-Player
        try await render(
            FloatingMiniPlayerView(model: model, controller: model.miniPlayer),
            size: NSSize(width: 392, height: 128),
            scheme: .dark,
            destination: output.appendingPathComponent("mini-player-dark.png")
        )

        // 6. Settings › Shortcuts & Settings › General (Language + LAN Web Remote)
        try await render(SettingsView(model: model, initialTab: .shortcuts), size: NSSize(width: 680, height: 600), scheme: .dark,
                         destination: output.appendingPathComponent("settings-shortcuts-dark.png"))
        try await render(SettingsView(model: model, initialTab: .general), size: NSSize(width: 680, height: 600), scheme: .dark,
                         destination: output.appendingPathComponent("settings-general-dark.png"))
    }

    private func segmentedControls(in view: NSView) -> [NSSegmentedControl] {
        if let control = view as? NSSegmentedControl { return [control] }
        return view.subviews.flatMap { segmentedControls(in: $0) }
    }

    private func render<Content: View>(_ content: Content, size: NSSize, scheme: ColorScheme, destination: URL) async throws {
        let appearance = try XCTUnwrap(NSAppearance(named: scheme == .light ? .aqua : .darkAqua))
        let hosting = NSHostingView(rootView: content
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, scheme)
            .environment(\.locale, Locale(identifier: "en_US")))
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = hosting
        window.setContentSize(size)
        defer {
            window.contentView = nil
            window.close()
        }
        XCTAssertFalse(window.isVisible)
        // Allow SwiftUI layout and local artwork tasks to settle without sending events or entering a modal loop.
        for _ in 0..<12 {
            hosting.layoutSubtreeIfNeeded()
            await Task.yield()
            try await Task.sleep(for: .milliseconds(25))
        }
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        XCTAssertGreaterThanOrEqual(bitmap.pixelsWide, Int(size.width))
        XCTAssertGreaterThanOrEqual(bitmap.pixelsHigh, Int(size.height))
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(data.count, 4_096, "A component render should contain visible controls and text.")
        XCTAssertGreaterThan(sampledColorCount(bitmap), 2, "The native component rendered a blank bitmap.")
        try data.write(to: destination, options: .atomic)
        XCTAssertFalse(window.isVisible)
    }

    private func sampledColorCount(_ bitmap: NSBitmapImageRep) -> Int {
        var colors = Set<String>()
        for row in 0..<60 {
            for column in 0..<60 {
                let x = min(bitmap.pixelsWide - 1, column * max(1, bitmap.pixelsWide - 1) / 59)
                let y = min(bitmap.pixelsHigh - 1, row * max(1, bitmap.pixelsHigh - 1) / 59)
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) {
                    colors.insert("\(Int(color.redComponent * 255)),\(Int(color.greenComponent * 255)),\(Int(color.blueComponent * 255)),\(Int(color.alphaComponent * 255))")
                }
            }
        }
        return colors.count
    }

    private struct DemoManifest: Decodable {
        var name: String
        var expectedTracks: Int
        enum CodingKeys: String, CodingKey { case name; case expectedTracks = "expected_tracks" }
    }
}

private struct NativePreviewLastFMKeys: LastFMCredentialStorage {
    func load() throws -> LastFMCredentialRecord? {
        LastFMCredentialRecord(application: LastFMAppCredentials(apiKey: "preview-api-key", sharedSecret: "preview-secret"))
    }
    func save(_ credentials: LastFMCredentialRecord) throws { }
    func delete() throws { }
}
