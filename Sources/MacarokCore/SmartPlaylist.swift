import Foundation
import GRDB

public enum SmartPlaylistMatchMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case all
    case any
    public var id: String { rawValue }
    public var title: String { self == .all ? "All rules (AND)" : "Any rule (OR)" }
}

public enum SmartPlaylistField: String, Codable, CaseIterable, Sendable, Identifiable {
    case rating
    case playCount
    case year
    case genre
    case artist
    case album
    case title
    case format
    case lastPlayedDaysAgo
    case addedDaysAgo
    case durationSeconds

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rating: "Rating (0–5)"
        case .playCount: "Play Count"
        case .year: "Year"
        case .genre: "Genre"
        case .artist: "Artist"
        case .album: "Album"
        case .title: "Title"
        case .format: "Format"
        case .lastPlayedDaysAgo: "Last Played (days ago)"
        case .addedDaysAgo: "Added (days ago)"
        case .durationSeconds: "Duration (seconds)"
        }
    }

    public var isNumeric: Bool {
        switch self {
        case .rating, .playCount, .year, .lastPlayedDaysAgo, .addedDaysAgo, .durationSeconds: true
        case .genre, .artist, .album, .title, .format: false
        }
    }

    public var supportedOperators: [SmartPlaylistOperator] {
        switch self {
        case .lastPlayedDaysAgo:
            return [.atLeast, .atMost, .greaterThan, .lessThan, .isEmpty, .isNotEmpty]
        case .rating, .playCount, .year, .addedDaysAgo, .durationSeconds:
            return [.atLeast, .atMost, .equals, .notEquals, .greaterThan, .lessThan]
        case .genre, .artist, .album, .title, .format:
            return [.contains, .notContains, .equals, .notEquals, .isEmpty, .isNotEmpty]
        }
    }

    public var placeholder: String {
        switch self {
        case .rating: "4"
        case .playCount: "5"
        case .year: "1995"
        case .genre: "Jazz"
        case .artist: "Miles Davis"
        case .album: "Kind of Blue"
        case .title: "Live"
        case .format: "FLAC"
        case .lastPlayedDaysAgo: "60"
        case .addedDaysAgo: "30"
        case .durationSeconds: "240"
        }
    }
}

public enum SmartPlaylistOperator: String, Codable, CaseIterable, Sendable, Identifiable {
    case equals
    case notEquals
    case contains
    case notContains
    case greaterThan
    case lessThan
    case atLeast
    case atMost
    case isEmpty
    case isNotEmpty

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .equals: "is"
        case .notEquals: "is not"
        case .contains: "contains"
        case .notContains: "does not contain"
        case .greaterThan: "greater than"
        case .lessThan: "less than"
        case .atLeast: "at least"
        case .atMost: "at most"
        case .isEmpty: "is empty / never"
        case .isNotEmpty: "is present"
        }
    }

    public var requiresValue: Bool {
        self != .isEmpty && self != .isNotEmpty
    }
}

public struct SmartPlaylistRule: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var field: SmartPlaylistField
    public var op: SmartPlaylistOperator
    public var value: String

    public init(id: UUID = UUID(), field: SmartPlaylistField = .rating, op: SmartPlaylistOperator = .atLeast, value: String = "4") {
        self.id = id
        self.field = field
        self.op = op
        self.value = value
    }

    public func matches(_ track: TrackRecord, now: Date = Date()) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch field {
        case .rating:
            return matchNumber(Double(track.rating), target: Double(trimmed))
        case .playCount:
            return matchNumber(Double(track.playCount), target: Double(trimmed))
        case .year:
            guard let year = track.year else { return op == .isEmpty || op == .notEquals }
            return matchNumber(Double(year), target: Double(trimmed))
        case .durationSeconds:
            return matchNumber(track.duration, target: Double(trimmed))
        case .addedDaysAgo:
            let days = max(0, now.timeIntervalSince(track.addedAt) / 86_400)
            return matchNumber(days, target: Double(trimmed))
        case .lastPlayedDaysAgo:
            switch op {
            case .isEmpty: return track.lastPlayedAt == nil
            case .isNotEmpty: return track.lastPlayedAt != nil
            default:
                guard let lastPlayed = track.lastPlayedAt else { return false }
                let days = max(0, now.timeIntervalSince(lastPlayed) / 86_400)
                return matchNumber(days, target: Double(trimmed))
            }
        case .genre:
            return matchString(track.genre ?? "", target: trimmed)
        case .artist:
            return matchString(track.artist, target: trimmed)
        case .album:
            return matchString(track.album, target: trimmed)
        case .title:
            return matchString(track.title, target: trimmed)
        case .format:
            return matchString(track.format, target: trimmed)
        }
    }

    private func matchNumber(_ actual: Double, target: Double?) -> Bool {
        switch op {
        case .isEmpty: return actual == 0
        case .isNotEmpty: return actual > 0
        default:
            guard let target, target.isFinite else { return true }
            switch op {
            case .equals: return abs(actual - target) < 0.0001
            case .notEquals: return abs(actual - target) >= 0.0001
            case .greaterThan: return actual > target
            case .lessThan: return actual < target
            case .atLeast: return actual >= target
            case .atMost: return actual <= target
            case .contains: return String(Int(actual)).contains(String(Int(target)))
            case .notContains: return !String(Int(actual)).contains(String(Int(target)))
            case .isEmpty, .isNotEmpty: return false
            }
        }
    }

    private func matchString(_ actual: String, target: String) -> Bool {
        let cleaned = actual.trimmingCharacters(in: .whitespacesAndNewlines)
        switch op {
        case .isEmpty: return cleaned.isEmpty
        case .isNotEmpty: return !cleaned.isEmpty
        case .equals: return cleaned.caseInsensitiveCompare(target) == .orderedSame
        case .notEquals: return cleaned.caseInsensitiveCompare(target) != .orderedSame
        case .contains: return target.isEmpty || cleaned.localizedStandardContains(target)
        case .notContains: return target.isEmpty ? false : !cleaned.localizedStandardContains(target)
        case .greaterThan, .atLeast: return cleaned.localizedStandardCompare(target) == .orderedDescending
        case .lessThan, .atMost: return cleaned.localizedStandardCompare(target) == .orderedAscending
        }
    }
}

public enum SmartPlaylistSort: String, Codable, CaseIterable, Sendable, Identifiable {
    case libraryOrder
    case mostPlayed
    case leastPlayed
    case recentlyPlayed
    case recentlyAdded
    case highestRated
    case newestYear
    case random

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .libraryOrder: "Library Order"
        case .mostPlayed: "Most Played"
        case .leastPlayed: "Least Played"
        case .recentlyPlayed: "Recently Played"
        case .recentlyAdded: "Recently Added"
        case .highestRated: "Highest Rated"
        case .newestYear: "Newest Year"
        case .random: "Random Shuffle"
        }
    }
}

public struct SmartPlaylistRecord: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var matchMode: SmartPlaylistMatchMode
    public var rules: [SmartPlaylistRule]
    public var sort: SmartPlaylistSort
    public var limit: Int?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString,
                name: String,
                matchMode: SmartPlaylistMatchMode = .all,
                rules: [SmartPlaylistRule] = [],
                sort: SmartPlaylistSort = .libraryOrder,
                limit: Int? = nil,
                createdAt: Date = Date(),
                updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.matchMode = matchMode
        self.rules = rules
        self.sort = sort
        self.limit = limit.flatMap { $0 > 0 ? $0 : nil }
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public func evaluate(against tracks: [TrackRecord], now: Date = Date()) -> [TrackRecord] {
        var matched = tracks.filter { track in
            guard track.isAvailable else { return false }
            guard !rules.isEmpty else { return true }
            switch matchMode {
            case .all: return rules.allSatisfy { $0.matches(track, now: now) }
            case .any: return rules.contains { $0.matches(track, now: now) }
            }
        }
        switch sort {
        case .libraryOrder:
            matched.sort(by: TrackRecord.libraryOrder)
        case .mostPlayed:
            matched.sort { $0.playCount == $1.playCount ? TrackRecord.libraryOrder($0, $1) : $0.playCount > $1.playCount }
        case .leastPlayed:
            matched.sort { $0.playCount == $1.playCount ? TrackRecord.libraryOrder($0, $1) : $0.playCount < $1.playCount }
        case .recentlyPlayed:
            matched.sort {
                switch ($0.lastPlayedAt, $1.lastPlayedAt) {
                case let (a?, b?): return a == b ? TrackRecord.libraryOrder($0, $1) : a > b
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return TrackRecord.libraryOrder($0, $1)
                }
            }
        case .recentlyAdded:
            matched.sort { $0.addedAt == $1.addedAt ? TrackRecord.libraryOrder($0, $1) : $0.addedAt > $1.addedAt }
        case .highestRated:
            matched.sort { $0.rating == $1.rating ? ($0.playCount > $1.playCount) : $0.rating > $1.rating }
        case .newestYear:
            matched.sort { ($0.year ?? 0) == ($1.year ?? 0) ? TrackRecord.libraryOrder($0, $1) : ($0.year ?? 0) > ($1.year ?? 0) }
        case .random:
            matched.shuffle()
        }
        if let limit, limit > 0, matched.count > limit {
            return Array(matched.prefix(limit))
        }
        return matched
    }

    public static var starterTemplates: [SmartPlaylistRecord] {
        [
            SmartPlaylistRecord(
                id: "smart-forgotten-favorites",
                name: "Forgotten Favorites",
                matchMode: .all,
                rules: [
                    SmartPlaylistRule(field: .rating, op: .atLeast, value: "4"),
                    SmartPlaylistRule(field: .lastPlayedDaysAgo, op: .atLeast, value: "60")
                ],
                sort: .highestRated,
                limit: 50
            ),
            SmartPlaylistRecord(
                id: "smart-never-played",
                name: "Never Played",
                matchMode: .all,
                rules: [SmartPlaylistRule(field: .playCount, op: .equals, value: "0")],
                sort: .recentlyAdded,
                limit: 100
            ),
            SmartPlaylistRecord(
                id: "smart-top-rated",
                name: "Top Rated",
                matchMode: .all,
                rules: [SmartPlaylistRule(field: .rating, op: .atLeast, value: "5")],
                sort: .mostPlayed,
                limit: 100
            ),
            SmartPlaylistRecord(
                id: "smart-lossless-flac",
                name: "Lossless FLAC",
                matchMode: .all,
                rules: [SmartPlaylistRule(field: .format, op: .contains, value: "FLAC")],
                sort: .libraryOrder,
                limit: nil
            ),
            SmartPlaylistRecord(
                id: "smart-1990s",
                name: "1990s Collection",
                matchMode: .all,
                rules: [
                    SmartPlaylistRule(field: .year, op: .atLeast, value: "1990"),
                    SmartPlaylistRule(field: .year, op: .atMost, value: "1999")
                ],
                sort: .mostPlayed,
                limit: 100
            )
        ]
    }
}

public enum SmartPlaylistStorage {
    static func registerMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("smart-playlists-v1") { db in
            try db.execute(sql: """
                CREATE TABLE smartPlaylists (
                    id TEXT PRIMARY KEY NOT NULL,
                    payload BLOB NOT NULL,
                    updatedAt DATETIME NOT NULL
                );
                """)
        }
    }
}

extension LibraryStore {
    public func smartPlaylists() throws -> [SmartPlaylistRecord] {
        try database.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT payload FROM smartPlaylists ORDER BY updatedAt DESC")
            let decoder = JSONDecoder()
            return rows.compactMap { row in
                guard let data: Data = row["payload"] else { return nil }
                return try? decoder.decode(SmartPlaylistRecord.self, from: data)
            }
        }
    }

    @discardableResult
    public func saveSmartPlaylist(_ playlist: SmartPlaylistRecord) throws -> SmartPlaylistRecord {
        var copy = playlist
        copy.updatedAt = Date()
        let payload = try JSONEncoder().encode(copy)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO smartPlaylists(id, payload, updatedAt) VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET payload = excluded.payload, updatedAt = excluded.updatedAt
                """, arguments: [copy.id, payload, copy.updatedAt])
        }
        return copy
    }

    public func deleteSmartPlaylist(id: String) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM smartPlaylists WHERE id = ?", arguments: [id])
        }
    }
}
