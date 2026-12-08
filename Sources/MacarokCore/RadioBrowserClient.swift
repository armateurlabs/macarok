import Foundation

public actor RadioBrowserClient {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let transport: Transport
    private let suppliedMirrors: [URL]?
    private var mirrors: [URL] = []
    private var discoveredAt: Date?
    private var cache: [String: (Date, [RadioStationRecord])] = [:]
    private var facetCache: (Date, RadioFacetCatalog)?

    public init(mirrors: [URL]? = nil, transport: Transport? = nil) {
        suppliedMirrors = mirrors
        let session = URLSession(configuration: .ephemeral)
        self.transport = transport ?? { request in
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw RadioError.invalidResponse }
            return (data, response)
        }
    }

    public func search(query: String, country: String = "", language: String = "", tags: String = "") async throws -> [RadioStationRecord] {
        let fields = [query,country,language,tags].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let key = "legacy:\(fields.joined(separator: "\u{1f}").lowercased())"
        if let value = cache[key], Date().timeIntervalSince(value.0) < 300 { return value.1 }
        var parameters = ["limit":"50", "hidebroken":"true", "order":"clickcount", "reverse":"true"]
        for (name, value) in zip(["name","country","language","tagList"], fields) where !value.isEmpty { parameters[name] = value }
        let data = try await request(path: "json/stations/search", parameters: parameters)
        let rows: [Row]
        do { rows = try JSONDecoder().decode([Row].self, from: data) } catch { throw RadioError.invalidResponse }
        let result = Array(rows.compactMap(\.station).prefix(50)); cache[key] = (Date(), result)
        if cache.count > 100 { cache.removeAll(keepingCapacity: true) }
        return result
    }

    public func search(_ filter: RadioSearchFilter, catalog: RadioFacetCatalog = .fallback) async throws -> [RadioStationRecord] {
        let key = Self.cacheKey(for: filter, catalog: catalog)
        if let value = cache[key], Date().timeIntervalSince(value.0) < 300 { return value.1 }
        _ = await availableMirrors()
        let plans = Self.planRequests(for: filter, catalog: catalog)
        let batches: [[Row]] = try await withThrowingTaskGroup(of: (Int, [Row]).self) { group in
            for (index, parameters) in plans.enumerated() {
                group.addTask {
                    let data = try await self.request(path: "json/stations/search", parameters: parameters)
                    let rows: [Row]
                    do { rows = try JSONDecoder().decode([Row].self, from: data) } catch { throw RadioError.invalidResponse }
                    return (index, rows)
                }
            }
            var ordered = Array(repeating: [Row](), count: plans.count)
            for try await (index, rows) in group { ordered[index] = rows }
            return ordered
        }
        var seen: Set<String> = []
        var merged: [(clickCount: Int, order: Int, station: RadioStationRecord)] = []
        var order = 0
        for rows in batches {
            for row in rows {
                guard let station = row.station, seen.insert(station.id).inserted else { continue }
                guard filter.matches(station, catalog: catalog) else { continue }
                merged.append((row.clickcount ?? 0, order, station))
                order += 1
            }
        }
        if plans.count > 1 {
            merged.sort { $0.clickCount == $1.clickCount ? $0.order < $1.order : $0.clickCount > $1.clickCount }
        }
        let result = Array(merged.prefix(50).map(\.station))
        cache[key] = (Date(), result)
        if cache.count > 100 { cache.removeAll(keepingCapacity: true) }
        return result
    }

    public func loadFacets() async throws -> RadioFacetCatalog {
        if let cached = facetCache, Date().timeIntervalSince(cached.0) < 3600 { return cached.1 }
        _ = await availableMirrors()
        let fallback = RadioFacetCatalog.fallback
        async let countriesData = try? request(path: "json/countries", parameters: ["order": "stationcount", "reverse": "true", "hidebroken": "true", "limit": "60"])
        async let languagesData = try? request(path: "json/languages", parameters: ["order": "stationcount", "reverse": "true", "hidebroken": "true", "limit": "50"])
        async let codecsData = try? request(path: "json/codecs", parameters: ["order": "stationcount", "reverse": "true", "hidebroken": "true", "limit": "20"])
        async let tagsData = try? request(path: "json/tags", parameters: ["order": "stationcount", "reverse": "true", "hidebroken": "true", "limit": "60"])

        let countries = Self.parseCountries(await countriesData) ?? fallback.countries
        let languages = Self.parseLanguages(await languagesData) ?? fallback.languages
        let formats = Self.parseFormats(await codecsData) ?? fallback.formats
        let tags = Self.parseTags(await tagsData) ?? fallback.tags
        let catalog = RadioFacetCatalog(countries: countries, languages: languages, formats: formats, tags: tags)
        facetCache = (Date(), catalog)
        return catalog
    }

    public func station(directoryID: String) async throws -> RadioStationRecord? {
        guard UUID(uuidString: directoryID) != nil else { throw RadioError.invalidResponse }
        let data = try await request(path: "json/stations/byuuid/" + directoryID, parameters: [:])
        return try JSONDecoder().decode([Row].self, from: data).first?.station
    }

    nonisolated static func planRequests(for filter: RadioSearchFilter, catalog: RadioFacetCatalog) -> [[String: String]] {
        var base = ["hidebroken": "true", "order": "clickcount", "reverse": "true"]
        let trimmedQuery = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty { base["name"] = trimmedQuery }

        var needsLocalFiltering = false
        if !filter.bitrates.isEmpty {
            if filter.bitrates.contains(.other) {
                needsLocalFiltering = true
            } else {
                let mins = filter.bitrates.compactMap(\.minBitrate)
                let maxes = filter.bitrates.map(\.maxBitrate)
                if let minValue = mins.min() { base["bitrateMin"] = String(minValue) }
                if !maxes.contains(nil), let maxValue = maxes.compactMap({ $0 }).max() {
                    base["bitrateMax"] = String(maxValue)
                }
                // Non-contiguous bitrate buckets (e.g. low OR veryHigh) still need local filtering.
                if filter.bitrates.count > 1 { needsLocalFiltering = true }
            }
        }

        // Push single exact values where Radio Browser supports exact server-side matching.
        var countryPushed = false
        if !filter.countries.includeOther && filter.countries.selected.count == 1, let code = filter.countries.selected.first {
            base["countrycode"] = code.uppercased(); countryPushed = true
        }
        var languagePushed = false
        if !filter.languages.includeOther && filter.languages.selected.count == 1, let language = filter.languages.selected.first {
            base["language"] = language.lowercased(); languagePushed = true
        }
        var formatPushed = false
        if !filter.formats.includeOther && filter.formats.selected.count == 1, let codec = filter.formats.selected.first, codec.uppercased() != "HLS" {
            base["codec"] = codec.uppercased(); formatPushed = true
        }
        var tagPushed = false
        if !filter.tags.includeOther && filter.tags.selected.count == 1, let tag = filter.tags.selected.first {
            base["tag"] = tag.lowercased(); tagPushed = true
        }

        // Fan out across at most one multi-value OR dimension (bounded to <= 4 branches).
        var branches: [[String: String]] = []
        if !countryPushed && !filter.countries.isWildcard {
            let codes = filter.countries.selected.map { $0.uppercased() }.sorted()
            if !codes.isEmpty && codes.count <= (filter.countries.includeOther ? 3 : 4) {
                branches = codes.map { var p = base; p["countrycode"] = $0; return p }
                if filter.countries.includeOther { branches.append(base); needsLocalFiltering = true }
                countryPushed = true
            } else {
                needsLocalFiltering = true
            }
        }
        if branches.isEmpty && !languagePushed && !filter.languages.isWildcard {
            let values = filter.languages.selected.map { $0.lowercased() }.sorted()
            if !values.isEmpty && values.count <= (filter.languages.includeOther ? 3 : 4) {
                branches = values.map { var p = base; p["language"] = $0; return p }
                if filter.languages.includeOther { branches.append(base); needsLocalFiltering = true }
                languagePushed = true
            } else {
                needsLocalFiltering = true
            }
        }
        if branches.isEmpty && !formatPushed && !filter.formats.isWildcard {
            let codecs = filter.formats.selected.map { $0.uppercased() }.filter { $0 != "HLS" }.sorted()
            let needsBroad = filter.formats.includeOther || filter.formats.selected.contains { $0.uppercased() == "HLS" }
            if !codecs.isEmpty && codecs.count <= (needsBroad ? 3 : 4) {
                branches = codecs.map { var p = base; p["codec"] = $0; return p }
                if needsBroad { branches.append(base); needsLocalFiltering = true }
                formatPushed = true
            } else {
                needsLocalFiltering = true
            }
        }
        if branches.isEmpty && !tagPushed && !filter.tags.isWildcard {
            let values = filter.tags.selected.map { $0.lowercased() }.sorted()
            if !values.isEmpty && values.count <= (filter.tags.includeOther ? 3 : 4) {
                branches = values.map { var p = base; p["tag"] = $0; return p }
                if filter.tags.includeOther { branches.append(base); needsLocalFiltering = true }
                tagPushed = true
            } else {
                needsLocalFiltering = true
            }
        }

        if (!countryPushed && !filter.countries.isWildcard) ||
           (!languagePushed && !filter.languages.isWildcard) ||
           (!formatPushed && !filter.formats.isWildcard) ||
           (!tagPushed && !filter.tags.isWildcard) {
            needsLocalFiltering = true
        }

        if branches.isEmpty { branches = [base] }
        let limit = needsLocalFiltering ? (branches.count > 1 ? "150" : "200") : "50"
        return branches.map { var p = $0; p["limit"] = limit; return p }
    }

    private static func cacheKey(for filter: RadioSearchFilter, catalog: RadioFacetCatalog) -> String {
        func part(_ selection: RadioFacetSelection) -> String {
            selection.selected.sorted().joined(separator: ",") + (selection.includeOther ? "|*" : "")
        }
        let query = filter.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bitrates = filter.bitrates.map(\.rawValue).sorted().joined(separator: ",")
        let otherFingerprint = [
            filter.countries.includeOther ? catalog.countries.map(\.id).joined(separator: ",") : "",
            filter.languages.includeOther ? catalog.languages.map(\.id).joined(separator: ",") : "",
            filter.formats.includeOther ? catalog.formats.map(\.id).joined(separator: ",") : "",
            filter.tags.includeOther ? catalog.tags.map(\.id).joined(separator: ",") : ""
        ].joined(separator: ";")
        return ["v2", query, part(filter.countries), part(filter.languages), part(filter.formats), bitrates, part(filter.tags), otherFingerprint].joined(separator: "\u{1f}")
    }

    private func request(path: String, parameters: [String: String]) async throws -> Data {
        let endpoints = await availableMirrors()
        var lastError: Error = RadioError.invalidResponse
        for base in endpoints.prefix(3) {
            try Task.checkCancellation()
            var endpoint = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            endpoint.queryItems = parameters.keys.sorted().map { .init(name: $0, value: parameters[$0]) }
            endpoint.percentEncodedQuery = endpoint.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let url = endpoint.url else { throw RadioError.invalidURL }
            var request = URLRequest(url: url); request.timeoutInterval = 12
            request.setValue("Macarok/1.0 (https://github.com/armateurlabs/macarok)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let (data, response) = try await transport(request)
                try Task.checkCancellation()
                guard response.statusCode == 200 else { throw SourceNetworkError.httpStatus(response.statusCode) }
                guard data.count <= 4 * 1_024 * 1_024 else { throw RadioError.invalidResponse }
                return data
            } catch is CancellationError { throw CancellationError() }
            catch { lastError = error }
        }
        throw lastError
    }

    private func availableMirrors() async -> [URL] {
        if let suppliedMirrors { return suppliedMirrors }
        if let discoveredAt, Date().timeIntervalSince(discoveredAt) < 3600, !mirrors.isEmpty { return mirrors }
        let discovered: [URL] = await withTaskGroup(of: [URL]?.self) { group in
            group.addTask(priority: .utility) {
                Array(Set(Host(name: "all.api.radio-browser.info").addresses.prefix(4).compactMap { address -> URL? in
                    guard let name = Host(address: address).name?.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                          name.hasSuffix(".api.radio-browser.info") else { return nil }
                    return URL(string: "https://" + name)
                })).shuffled()
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
        let fallback = ["de1", "de2", "fi1"].compactMap { URL(string: "https://\($0).api.radio-browser.info") }
        mirrors = discovered.isEmpty ? fallback : discovered
        discoveredAt = Date()
        return mirrors
    }

    private struct CountryFacetRow: Decodable {
        let name: String
        let iso_3166_1: String?
        let stationcount: Int
    }

    private struct NamedFacetRow: Decodable {
        let name: String
        let stationcount: Int
    }

    private static func parseCountries(_ data: Data?) -> [RadioFacetOption]? {
        guard let data, let rows = try? JSONDecoder().decode([CountryFacetRow].self, from: data) else { return nil }
        var byCode: [String: RadioFacetOption] = [:]
        for row in rows {
            guard let rawCode = row.iso_3166_1?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                  rawCode.count == 2, row.stationcount > 0 else { continue }
            let label = RadioFacetCatalog.cleanCountryLabel(row.name, code: rawCode)
            if let existing = byCode[rawCode] {
                byCode[rawCode] = RadioFacetOption(id: rawCode, label: existing.label, stationCount: existing.stationCount + row.stationcount)
            } else {
                byCode[rawCode] = RadioFacetOption(id: rawCode, label: label, stationCount: row.stationcount)
            }
        }
        let sorted = byCode.values.sorted { $0.stationCount == $1.stationCount ? $0.label < $1.label : $0.stationCount > $1.stationCount }
        let limited = Array(sorted.prefix(30))
        return limited.isEmpty ? nil : limited
    }

    private static func parseLanguages(_ data: Data?) -> [RadioFacetOption]? {
        guard let data, let rows = try? JSONDecoder().decode([NamedFacetRow].self, from: data) else { return nil }
        let ignored: Set<String> = ["", "none", "unknown", "other"]
        var byKey: [String: RadioFacetOption] = [:]
        for row in rows {
            let key = row.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !ignored.contains(key), !key.contains(","), row.stationcount > 0 else { continue }
            let label = key.localizedCapitalized
            if let existing = byKey[key] {
                byKey[key] = RadioFacetOption(id: key, label: existing.label, stationCount: existing.stationCount + row.stationcount)
            } else {
                byKey[key] = RadioFacetOption(id: key, label: label, stationCount: row.stationcount)
            }
        }
        let sorted = byKey.values.sorted { $0.stationCount == $1.stationCount ? $0.label < $1.label : $0.stationCount > $1.stationCount }
        let limited = Array(sorted.prefix(25))
        return limited.isEmpty ? nil : limited
    }

    private static func parseFormats(_ data: Data?) -> [RadioFacetOption]? {
        guard let data, let rows = try? JSONDecoder().decode([NamedFacetRow].self, from: data) else { return nil }
        let allowedAudio: Set<String> = ["MP3", "AAC+", "AAC", "OGG", "OPUS", "FLAC"]
        var byKey: [String: RadioFacetOption] = [:]
        for row in rows {
            let key = row.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard allowedAudio.contains(key), row.stationcount > 0 else { continue }
            if let existing = byKey[key] {
                byKey[key] = RadioFacetOption(id: key, label: existing.label, stationCount: existing.stationCount + row.stationcount)
            } else {
                byKey[key] = RadioFacetOption(id: key, label: RadioFacetCatalog.cleanFormatLabel(key), stationCount: row.stationcount)
            }
        }
        var sorted = byKey.values.sorted { $0.stationCount == $1.stationCount ? $0.label < $1.label : $0.stationCount > $1.stationCount }
        if !sorted.isEmpty {
            sorted.append(RadioFacetOption(id: "HLS", label: "HLS", stationCount: 0))
            return sorted
        }
        return nil
    }

    private static func parseTags(_ data: Data?) -> [RadioFacetOption]? {
        guard let data, let rows = try? JSONDecoder().decode([NamedFacetRow].self, from: data) else { return nil }
        let noise: Set<String> = ["", "radio", "music", "usa", "united states", "south-america", "western-europe", "north-america", "europe"]
        var byKey: [String: RadioFacetOption] = [:]
        for row in rows {
            let key = row.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !noise.contains(key), key.count >= 2, !key.contains(","), row.stationcount > 0 else { continue }
            let label = key == "hiphop" ? "Hip-Hop" : key.localizedCapitalized
            if let existing = byKey[key] {
                byKey[key] = RadioFacetOption(id: key, label: existing.label, stationCount: existing.stationCount + row.stationcount)
            } else {
                byKey[key] = RadioFacetOption(id: key, label: label, stationCount: row.stationcount)
            }
        }
        let sorted = byKey.values.sorted { $0.stationCount == $1.stationCount ? $0.label < $1.label : $0.stationCount > $1.stationCount }
        let limited = Array(sorted.prefix(30))
        return limited.isEmpty ? nil : limited
    }

    private struct Row: Decodable {
        let stationuuid: String; let name: String; let url: String; let url_resolved: String?
        let homepage: String?; let favicon: String?; let country: String?; let countrycode: String?
        let language: String?; let tags: String?; let codec: String?; let bitrate: Int?; let hls: Int?
        let clickcount: Int?
        var station: RadioStationRecord? {
            guard (try? RadioError.validatedURL(url)) != nil else { return nil }
            return .init(name: name, streamURL: url, resolvedURL: url_resolved.flatMap { (try? RadioError.validatedURL($0)) != nil ? $0 : nil },
                         directoryID: stationuuid, homepage: homepage, artworkURL: favicon,
                         country: country ?? "", countryCode: countrycode ?? "", language: language ?? "", tags: tags ?? "", codec: codec ?? "",
                         bitrate: bitrate ?? 0, isHLS: hls == 1)
        }
    }
}

public struct ResolvedRadioStream: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case direct, hls }
    public let url: URL
    public let kind: Kind
    public init(url: URL, kind: Kind) {
        self.url = url
        self.kind = kind
    }
}

public enum RadioStreamResolver {
    /// Resolves wrappers only, without downloading an unbounded audio stream.
    public static func resolve(_ url: URL, transport: SourceTransport, knownHLS: Bool = false,
                               inspectAsPlaylist: Bool = false, timeout: Duration = .seconds(15)) async throws -> ResolvedRadioStream {
        let request = RadioResolutionRequest()
        return try await withThrowingTaskGroup(of: ResolvedRadioStream.self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try await resolveWrappers(url, transport: transport, knownHLS: knownHLS,
                                              inspectAsPlaylist: inspectAsPlaylist, request: request)
                } onCancel: { request.cancel() }
            }
            group.addTask { try await Task.sleep(for: timeout); throw URLError(.timedOut) }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private static func resolveWrappers(_ url: URL, transport: SourceTransport, knownHLS: Bool,
                                        inspectAsPlaylist: Bool, request activeRequest: RadioResolutionRequest) async throws -> ResolvedRadioStream {
        var current = try RadioError.validatedURL(url.absoluteString)
        var seen: Set<URL> = []
        for step in 0..<4 {
            try Task.checkCancellation()
            guard seen.insert(current).inserted else { throw RadioError.playlistLoop }
            let ext = current.pathExtension.lowercased()
            if ext == "m3u8" { return ResolvedRadioStream(url: current, kind: .hls) }
            let shouldInspect = ext == "m3u" || ext == "pls" || (step == 0 && inspectAsPlaylist)
            guard shouldInspect else { return ResolvedRadioStream(url: current, kind: knownHLS ? .hls : .direct) }
            var request = URLRequest(url: current)
            request.timeoutInterval = 15
            let (bytes, response) = try await transport.bytes(for: request)
            activeRequest.install(bytes.task)
            defer { bytes.task.cancel() }
            guard (200..<300).contains(response.statusCode) else { throw RadioError.invalidResponse }
            let base = try RadioError.validatedURL((response.url ?? current).absoluteString)
            let contentType = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
            if base.pathExtension.lowercased() == "m3u8" || contentType.contains("apple.mpegurl") {
                return ResolvedRadioStream(url: base, kind: .hls)
            }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < 1_024 * 1_024 else { throw RadioError.invalidResponse }
                data.append(byte)
            }
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? ""
            if text.contains("#EXT-X-") { return ResolvedRadioStream(url: base, kind: .hls) }
            let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let isPLS = ext == "pls" || text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("[playlist]")
            let candidates: [String]
            if isPLS {
                candidates = lines.filter { $0.lowercased().hasPrefix("file") && $0.contains("=") }
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                    .map { String($0.split(separator: "=", maxSplits: 1).last ?? "") }
            } else { candidates = lines.filter { !$0.isEmpty && !$0.hasPrefix("#") } }
            guard let next = candidates.compactMap({ URL(string: $0, relativeTo: base)?.absoluteURL })
                .first(where: { (try? RadioError.validatedURL($0.absoluteString)) != nil }) else { throw RadioError.emptyPlaylist }
            current = next
        }
        throw RadioError.playlistLoop
    }
}

/// Cancels a trickling body immediately when the overall resolver deadline wins.
private final class RadioResolutionRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false
    func install(_ value: URLSessionTask) {
        lock.lock()
        let cancel = cancelled
        if !cancel { task = value }
        lock.unlock()
        if cancel { value.cancel() }
    }
    func cancel() {
        lock.lock(); cancelled = true; let task = task; self.task = nil; lock.unlock()
        task?.cancel()
    }
}
