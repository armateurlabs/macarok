import Foundation

public struct RadioFacetOption: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let stationCount: Int

    public init(id: String, label: String, stationCount: Int = 0) {
        self.id = id
        self.label = label
        self.stationCount = max(0, stationCount)
    }
}

public struct RadioFacetCatalog: Equatable, Sendable {
    public var countries: [RadioFacetOption]
    public var languages: [RadioFacetOption]
    public var formats: [RadioFacetOption]
    public var tags: [RadioFacetOption]

    public init(countries: [RadioFacetOption], languages: [RadioFacetOption],
                formats: [RadioFacetOption], tags: [RadioFacetOption]) {
        self.countries = countries
        self.languages = languages
        self.formats = formats
        self.tags = tags
    }

    public static let fallback = RadioFacetCatalog(
        countries: [
            .init(id: "US", label: "United States"),
            .init(id: "DE", label: "Germany"),
            .init(id: "FR", label: "France"),
            .init(id: "GB", label: "United Kingdom"),
            .init(id: "BR", label: "Brazil"),
            .init(id: "CA", label: "Canada"),
            .init(id: "IT", label: "Italy"),
            .init(id: "ES", label: "Spain"),
            .init(id: "NL", label: "Netherlands"),
            .init(id: "AU", label: "Australia"),
            .init(id: "MX", label: "Mexico"),
            .init(id: "RU", label: "Russia"),
            .init(id: "GR", label: "Greece"),
            .init(id: "PL", label: "Poland"),
            .init(id: "CH", label: "Switzerland"),
            .init(id: "BE", label: "Belgium"),
            .init(id: "AT", label: "Austria"),
            .init(id: "PT", label: "Portugal"),
            .init(id: "JP", label: "Japan"),
            .init(id: "SE", label: "Sweden")
        ],
        languages: [
            .init(id: "english", label: "English"),
            .init(id: "spanish", label: "Spanish"),
            .init(id: "german", label: "German"),
            .init(id: "french", label: "French"),
            .init(id: "portuguese", label: "Portuguese"),
            .init(id: "italian", label: "Italian"),
            .init(id: "russian", label: "Russian"),
            .init(id: "dutch", label: "Dutch"),
            .init(id: "greek", label: "Greek"),
            .init(id: "polish", label: "Polish"),
            .init(id: "chinese", label: "Chinese"),
            .init(id: "arabic", label: "Arabic"),
            .init(id: "turkish", label: "Turkish"),
            .init(id: "japanese", label: "Japanese"),
            .init(id: "romanian", label: "Romanian"),
            .init(id: "swedish", label: "Swedish")
        ],
        formats: [
            .init(id: "MP3", label: "MP3"),
            .init(id: "AAC+", label: "AAC+"),
            .init(id: "AAC", label: "AAC"),
            .init(id: "OGG", label: "Ogg"),
            .init(id: "OPUS", label: "Opus"),
            .init(id: "FLAC", label: "FLAC"),
            .init(id: "HLS", label: "HLS")
        ],
        tags: [
            .init(id: "pop", label: "Pop"),
            .init(id: "rock", label: "Rock"),
            .init(id: "news", label: "News"),
            .init(id: "talk", label: "Talk"),
            .init(id: "jazz", label: "Jazz"),
            .init(id: "classical", label: "Classical"),
            .init(id: "dance", label: "Dance"),
            .init(id: "hits", label: "Hits"),
            .init(id: "oldies", label: "Oldies"),
            .init(id: "electronic", label: "Electronic"),
            .init(id: "indie", label: "Indie"),
            .init(id: "hiphop", label: "Hip-Hop"),
            .init(id: "80s", label: "80s"),
            .init(id: "90s", label: "90s"),
            .init(id: "ambient", label: "Ambient"),
            .init(id: "metal", label: "Metal"),
            .init(id: "blues", label: "Blues"),
            .init(id: "folk", label: "Folk"),
            .init(id: "latin", label: "Latin"),
            .init(id: "chillout", label: "Chillout"),
            .init(id: "house", label: "House"),
            .init(id: "techno", label: "Techno"),
            .init(id: "soul", label: "Soul"),
            .init(id: "reggae", label: "Reggae"),
            .init(id: "sports", label: "Sports")
        ]
    )

    public static func cleanCountryLabel(_ name: String, code: String) -> String {
        switch code.uppercased() {
        case "US": return "United States"
        case "GB": return "United Kingdom"
        case "RU": return "Russia"
        case "NL": return "Netherlands"
        case "AE": return "United Arab Emirates"
        case "KR": return "South Korea"
        case "CZ": return "Czechia"
        case "TW": return "Taiwan"
        case "VN": return "Vietnam"
        case "IR": return "Iran"
        case "BO": return "Bolivia"
        case "VE": return "Venezuela"
        default:
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("the ") { return String(trimmed.dropFirst(4)) }
            return trimmed.isEmpty ? code.uppercased() : trimmed
        }
    }

    public static func cleanFormatLabel(_ codec: String) -> String {
        switch codec.uppercased() {
        case "OGG": return "Ogg"
        case "OPUS": return "Opus"
        default: return codec.uppercased()
        }
    }
}

/// Multi-select OR filter for one radio facet. Empty (`selected.isEmpty && !includeOther`) is a wildcard.
public struct RadioFacetSelection: Equatable, Hashable, Sendable {
    public var selected: Set<String>
    public var includeOther: Bool

    public init(selected: Set<String> = [], includeOther: Bool = false) {
        self.selected = selected
        self.includeOther = includeOther
    }

    public var isWildcard: Bool { selected.isEmpty && !includeOther }

    public mutating func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    public mutating func toggleOther() { includeOther.toggle() }

    public mutating func clear() {
        selected.removeAll()
        includeOther = false
    }
}

public enum RadioBitrateFilter: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case low
    case standard
    case high
    case veryHigh
    case other

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .low: "< 96 kbps"
        case .standard: "96–128 kbps"
        case .high: "129–192 kbps"
        case .veryHigh: "> 192 kbps"
        case .other: "Other / Unlisted"
        }
    }

    public var shortLabel: String {
        switch self {
        case .low: "< 96k"
        case .standard: "96–128k"
        case .high: "129–192k"
        case .veryHigh: "> 192k"
        case .other: "Other"
        }
    }

    public var minBitrate: Int? {
        switch self {
        case .low: 1
        case .standard: 96
        case .high: 129
        case .veryHigh: 193
        case .other: nil
        }
    }

    public var maxBitrate: Int? {
        switch self {
        case .low: 95
        case .standard: 128
        case .high: 192
        case .veryHigh: nil
        case .other: 0
        }
    }

    public static func bucket(for bitrate: Int) -> RadioBitrateFilter {
        switch bitrate {
        case ...0: .other
        case 1..<96: .low
        case 96...128: .standard
        case 129...192: .high
        default: .veryHigh
        }
    }
}

/// Combined radio discovery query: OR within each filter, AND across filter types, wildcard by default.
public struct RadioSearchFilter: Equatable, Hashable, Sendable {
    public var query: String
    public var countries: RadioFacetSelection
    public var languages: RadioFacetSelection
    public var formats: RadioFacetSelection
    public var bitrates: Set<RadioBitrateFilter>
    public var tags: RadioFacetSelection

    public init(query: String = "",
                countries: RadioFacetSelection = .init(),
                languages: RadioFacetSelection = .init(),
                formats: RadioFacetSelection = .init(),
                bitrates: Set<RadioBitrateFilter> = [],
                tags: RadioFacetSelection = .init()) {
        self.query = query
        self.countries = countries
        self.languages = languages
        self.formats = formats
        self.bitrates = bitrates
        self.tags = tags
    }

    public var hasActiveFilters: Bool {
        !countries.isWildcard || !languages.isWildcard || !formats.isWildcard || !bitrates.isEmpty || !tags.isWildcard
    }

    public var isWildcard: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasActiveFilters
    }

    public mutating func clearFilters() {
        countries.clear()
        languages.clear()
        formats.clear()
        bitrates.removeAll()
        tags.clear()
    }

    public func matches(_ station: RadioStationRecord, catalog: RadioFacetCatalog) -> Bool {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty, !station.name.localizedStandardContains(trimmedQuery) {
            return false
        }
        guard matchesCountry(station, catalog: catalog) else { return false }
        guard matchesLanguage(station, catalog: catalog) else { return false }
        guard matchesFormat(station, catalog: catalog) else { return false }
        guard matchesBitrate(station) else { return false }
        guard matchesTags(station, catalog: catalog) else { return false }
        return true
    }

    private func matchesCountry(_ station: RadioStationRecord, catalog: RadioFacetCatalog) -> Bool {
        guard !countries.isWildcard else { return true }
        let knownCodes = Set(catalog.countries.map { $0.id.uppercased() })
        let code = resolvedCountryCode(for: station, catalog: catalog)
        let selectedCodes = Set(countries.selected.map { $0.uppercased() })
        if let code, selectedCodes.contains(code) { return true }
        if countries.includeOther {
            return code == nil || !knownCodes.contains(code!)
        }
        return false
    }

    private func resolvedCountryCode(for station: RadioStationRecord, catalog: RadioFacetCatalog) -> String? {
        let rawCode = station.countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !rawCode.isEmpty { return rawCode }
        let name = station.country.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let match = catalog.countries.first(where: {
            $0.label.caseInsensitiveCompare(name) == .orderedSame ||
            RadioFacetCatalog.cleanCountryLabel(name, code: $0.id).caseInsensitiveCompare($0.label) == .orderedSame
        }) {
            return match.id.uppercased()
        }
        return nil
    }

    private func matchesLanguage(_ station: RadioStationRecord, catalog: RadioFacetCatalog) -> Bool {
        guard !languages.isWildcard else { return true }
        let tokens = Self.splitTokens(station.language)
        let selected = Set(languages.selected.map { $0.lowercased() })
        if tokens.contains(where: { selected.contains($0) }) { return true }
        if languages.includeOther {
            let known = Set(catalog.languages.map { $0.id.lowercased() })
            return tokens.isEmpty || tokens.contains(where: { !known.contains($0) })
        }
        return false
    }

    private func matchesFormat(_ station: RadioStationRecord, catalog: RadioFacetCatalog) -> Bool {
        guard !formats.isWildcard else { return true }
        let selected = Set(formats.selected.map { $0.uppercased() })
        let known = Set(catalog.formats.map { $0.id.uppercased() })
        let rawCodec = station.codec.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var tokens: Set<String> = []
        if !rawCodec.isEmpty && rawCodec != "UNKNOWN" { tokens.insert(rawCodec) }
        if station.isHLS { tokens.insert("HLS") }
        if !tokens.isDisjoint(with: selected) { return true }
        if formats.includeOther {
            return tokens.isEmpty || tokens.isDisjoint(with: known)
        }
        return false
    }

    private func matchesBitrate(_ station: RadioStationRecord) -> Bool {
        guard !bitrates.isEmpty else { return true }
        return bitrates.contains(RadioBitrateFilter.bucket(for: station.bitrate))
    }

    private func matchesTags(_ station: RadioStationRecord, catalog: RadioFacetCatalog) -> Bool {
        guard !tags.isWildcard else { return true }
        let stationTags = Self.splitTokens(station.tags)
        let selected = Set(tags.selected.map { $0.lowercased() })
        if stationTags.contains(where: { selected.contains($0) }) { return true }
        if tags.includeOther {
            let known = Set(catalog.tags.map { $0.id.lowercased() })
            return stationTags.isEmpty || !stationTags.contains(where: { known.contains($0) })
        }
        return false
    }

    private static func splitTokens(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
    }
}
