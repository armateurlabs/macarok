import AppKit
import Foundation
import MacarokCore

struct RadioBroadcastHistoryItem: Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    let stationID: String
    let stationName: String
    let title: String
    let heardAt: Date

    init(id: UUID = UUID(), stationID: String, stationName: String, title: String, heardAt: Date = Date()) {
        self.id = id
        self.stationID = stationID
        self.stationName = stationName
        self.title = title
        self.heardAt = heardAt
    }

    /// Best search term for artist/title lookups (extracts leading artist from "Artist - Title" for Wikipedia).
    var primaryArtistOrQuery: String {
        for separator in [" - ", " — ", " – "] {
            if let range = title.range(of: separator) {
                let left = title[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty { return left }
            }
        }
        return title
    }
}

extension AppModel {
    var isRadioSource: Bool { selectedSource?.kind == .radio }
    func isRadioTrack(_ track: TrackRecord?) -> Bool {
        guard let track else { return false }
        return track.sourceID == RadioLibrary.sourceID || radioSourceIDs.contains(track.sourceID)
    }
    var currentIsRadio: Bool { isRadioTrack(currentTrack) }
    var radioStations: [RadioStationRecord] {
        let sourceIDs = Set(sources.filter { $0.kind == .radio && scopeIncludes(sourceID: $0.id) }.map(\.id))
        return (radio?.stations ?? []).filter { station in
            sourceIDs.contains(station.sourceID) && (search.isEmpty || [station.name,station.description,station.tags].joined(separator: " ").localizedStandardContains(search))
        }
    }

    func reconnectRadio() {
        guard currentIsRadio, let id = currentQueueID else { return }
        playQueueItem(id)
    }

    func loadRadio(item: QueueItem, source: SourceRecord, generation: UUID) async throws {
        guard let station = try await performLibraryWork({ try $0.radioStation(id: item.track.id) }) else { throw AppFailure.missingFile }
        let transport = transport(for: source)
        let url = try RadioError.validatedURL(station.resolvedURL ?? station.streamURL)
        let resolved = try await RadioStreamResolver.resolve(url, transport: transport, knownHLS: station.isHLS)
        try Task.checkCancellation()
        guard playbackGeneration == generation, currentQueueID == item.id, queue.contains(where: { $0.id == item.id }) else { throw CancellationError() }
        try startResolvedRadio(resolved, item: item, source: source, transport: transport, generation: generation, allowPlaylistFallback: true)
    }

    func startResolvedRadio(_ resolved: ResolvedRadioStream, item: QueueItem, source: SourceRecord,
                            transport: SourceTransport, generation: UUID, allowPlaylistFallback: Bool) throws {
        switch resolved.kind {
        case .hls:
            try startDirectLiveRadio(url: resolved.url, transport: transport)
        case .direct:
            let itemID = item.id
            let stream = BufferedHTTPInputStream(url: resolved.url, transport: transport,
                                                bufferSeconds: settings.buffer, live: true, onTitle: { [weak self] title in
                Task { @MainActor in
                    guard let self, self.playbackGeneration == generation, self.currentQueueID == itemID,
                          self.currentIsRadio, !self.radioDisconnected else { return }
                    // An empty StreamTitle means the station is not announcing a track.
                    self.recordRadioBroadcastTitle(title, stationTrack: item.track)
                }
            }, onStationInfo: { [weak self] info in
                Task { @MainActor in
                    guard let self, self.playbackGeneration == generation, self.currentQueueID == itemID else { return }
                    self.radioStreamInfo = info.isEmpty ? nil : info
                }
            }, onPlaylistRedirect: { [weak self] redirect in
                guard allowPlaylistFallback else { return }
                Task { @MainActor in
                    self?.handleLiveRadioPlaylistRedirect(redirect, itemID: itemID, source: source, generation: generation)
                }
            })
            activePlaybackResource = nil
            activeStream = stream
            player.load(stream: stream, bufferSeconds: settings.buffer, live: true)
        }
    }

    func startDirectLiveRadio(url: URL, transport: SourceTransport) throws {
        let validated = try RadioError.validatedURL(url.absoluteString)
        guard transport.allowsDirectPlayback(of: validated) else { throw RadioError.hlsRequiresStandardTrust }
        activeStream?.close(); activeStream = nil
        activePlaybackResource = PreparedQueuePlayback(url: validated)
        player.load(url: validated, bufferSeconds: settings.buffer, live: true)
    }

    func handleLiveRadioPlaylistRedirect(_ redirect: LivePlaylistRedirect, itemID: UUID, source: SourceRecord, generation: UUID) {
        guard playbackGeneration == generation, currentQueueID == itemID,
              let item = queue.first(where: { $0.id == itemID }), activeStream != nil else { return }
        activeStream?.close(); activeStream = nil
        activePlaybackResource = nil
        radioDisconnected = false
        player.stop()
        let transport = transport(for: source)
        playbackTask?.cancel()
        playbackTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.playbackGeneration == generation { self.playbackTask = nil } }
            do {
                let resolved: ResolvedRadioStream
                if redirect.isHLS {
                    resolved = ResolvedRadioStream(url: redirect.url, kind: .hls)
                } else {
                    resolved = try await RadioStreamResolver.resolve(redirect.url, transport: transport, inspectAsPlaylist: true)
                }
                try Task.checkCancellation()
                guard self.playbackGeneration == generation, self.currentQueueID == itemID,
                      self.queue.contains(where: { $0.id == itemID }) else { return }
                try self.startResolvedRadio(resolved, item: item, source: source, transport: transport,
                                            generation: generation, allowPlaylistFallback: false)
                self.status = "Playing “\(item.track.title)”."
                self.updateNowPlaying()
            } catch is CancellationError { }
            catch {
                if !Task.isCancelled, self.playbackGeneration == generation, self.currentQueueID == itemID {
                    self.playbackIntentQueueID = nil
                    self.playbackDiagnostics.record(.failed, occurrenceID: generation, media: self.playbackMediaKind, failure: error)
                    self.radioDisconnected = true
                    self.fail("Could not play the track", error.localizedDescription)
                }
            }
        }
    }

    func recordRadioBroadcastTitle(_ rawTitle: String, stationTrack: TrackRecord?) {
        let cleaned = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        radioBroadcastTitle = cleaned.isEmpty ? nil : cleaned
        guard !cleaned.isEmpty, let stationTrack else { return }
        if let latest = radioSongHistory.first,
           latest.stationID == stationTrack.id,
           latest.title.caseInsensitiveCompare(cleaned) == .orderedSame {
            return
        }
        let item = RadioBroadcastHistoryItem(
            stationID: stationTrack.id,
            stationName: stationTrack.title,
            title: cleaned,
            heardAt: Date()
        )
        radioSongHistory.insert(item, at: 0)
        if radioSongHistory.count > 50 {
            radioSongHistory.removeLast(radioSongHistory.count - 50)
        }
    }

    func clearRadioSongHistory(stationID: String? = nil) {
        if let stationID {
            radioSongHistory.removeAll { $0.stationID == stationID }
        } else {
            radioSongHistory.removeAll()
        }
    }

    func copyRadioSongTitle(_ title: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(title, forType: .string)
        status = "Copied “\(title)”."
    }

    func searchRadioSongInLibrary(_ title: String) {
        if isRadioSource {
            if let musicSource = sources.first(where: { $0.kind == .local || $0.kind == .openSubsonic }) {
                libraryScope = .all
                _ = musicSource
            }
        }
        search = title
        if libraryView == .home { libraryView = .artists }
        NotificationCenter.default.post(name: .macarokFocusSearch, object: nil)
    }

    func openRadioSongOnYouTube(_ title: String) {
        NSWorkspace.shared.open(YouTubeWeb.searchURL(title))
    }

    func openRadioSongOnWikipedia(_ title: String) {
        let query = RadioBroadcastHistoryItem(stationID: "", stationName: "", title: title).primaryArtistOrQuery
        var components = URLComponents(string: "https://en.wikipedia.org/w/index.php")!
        components.queryItems = [URLQueryItem(name: "search", value: query)]
        if let url = components.url { NSWorkspace.shared.open(url) }
    }
}
