import Foundation
import GRDB
import Security

public struct ListenBrainzCredentials: Codable, Equatable, Sendable {
    public var token: String
    public var username: String?

    public init(token: String, username: String? = nil) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.username = username?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isValid: Bool { token.count >= 16 }
    public var accountID: String { StableID.make("listenbrainz", (username ?? token).lowercased()) }
}

public protocol ListenBrainzCredentialStorage: Sendable {
    func load() throws -> ListenBrainzCredentials?
    func save(_ credentials: ListenBrainzCredentials) throws
    func delete() throws
}

public struct ListenBrainzKeychainStore: ListenBrainzCredentialStorage {
    private let service: String
    public init(service: String = "labs.armateur.Macarok.listenbrainz") { self.service = service }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "personal-user-token"]
    }

    public func load() throws -> ListenBrainzCredentials? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SourceNetworkError.keychain(status) }
        guard let data = result as? Data else { throw ListenBrainzError.invalidResponse }
        return try JSONDecoder().decode(ListenBrainzCredentials.self, from: data)
    }

    public func save(_ credentials: ListenBrainzCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw SourceNetworkError.keychain(added) }
        } else if status != errSecSuccess {
            throw SourceNetworkError.keychain(status)
        }
    }

    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SourceNetworkError.keychain(status) }
    }
}

public struct ListenBrainzPreferences: Codable, Equatable, Sendable {
    public var enabled = false
    public var sharesNowPlaying = true
    public var excludedSourceIDs: Set<String> = []
    public init() {}
}

public enum ListenBrainzError: LocalizedError, Equatable, Sendable {
    case invalidToken
    case unauthorized(String)
    case throttled(Int)
    case service(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidToken: "Enter your ListenBrainz user token."
        case .unauthorized(let msg): msg.isEmpty ? "ListenBrainz rejected the user token." : msg
        case .throttled(let seconds): "ListenBrainz rate limited requests. Try again in \(seconds) seconds."
        case .service(let code, let msg): msg.isEmpty ? "ListenBrainz returned HTTP \(code)." : msg
        case .invalidResponse: "ListenBrainz returned an unreadable response."
        }
    }

    public var isTransient: Bool {
        switch self {
        case .throttled: return true
        case .service(let code, _): return code >= 500 || code == 408
        default: return false
        }
    }
}

public enum ListenBrainzStatsRange: String, CaseIterable, Sendable {
    case allTime = "all_time"
    case thisWeek = "this_week"
    case week = "week"
    case thisMonth = "this_month"
    case month = "month"
    case quarter = "quarter"
    case halfYearly = "half_yearly"
    case thisYear = "this_year"
    case year = "year"

    /// Parses canonical ListenBrainz ranges as well as Last.fm period aliases (`overall`, `7day`, `1month`, `3month`, `6month`, `12month`).
    public init(flexible rawValue: String) {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = Self(rawValue: normalized) {
            self = exact
            return
        }
        switch normalized {
        case "overall", "all", "alltime": self = .allTime
        case "7day", "7days", "last_week": self = .week
        case "1month", "30day", "last_month": self = .month
        case "3month", "3months", "90day": self = .quarter
        case "6month", "6months", "halfyear": self = .halfYearly
        case "12month", "12months", "1year", "last_year": self = .year
        default: self = .allTime
        }
    }
}

public struct ListenBrainzListen: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var listenedAt: Date?
    public var playingNow: Bool
    public var recordingMBID: String?

    public init(title: String, artist: String, album: String = "", listenedAt: Date? = nil, playingNow: Bool = false, recordingMBID: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.listenedAt = listenedAt
        self.playingNow = playingNow
        self.recordingMBID = recordingMBID
    }
}

public struct ListenBrainzTopArtist: Equatable, Sendable {
    public var name: String
    public var listenCount: Int
    public var mbid: String?

    public init(name: String, listenCount: Int, mbid: String? = nil) {
        self.name = name
        self.listenCount = listenCount
        self.mbid = mbid
    }
}

public struct ListenBrainzTopRelease: Equatable, Sendable {
    public var name: String
    public var artist: String
    public var listenCount: Int
    public var mbid: String?

    public init(name: String, artist: String, listenCount: Int, mbid: String? = nil) {
        self.name = name
        self.artist = artist
        self.listenCount = listenCount
        self.mbid = mbid
    }
}

public struct ListenBrainzTopRecording: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var listenCount: Int
    public var recordingMBID: String?

    public init(title: String, artist: String, album: String = "", listenCount: Int, recordingMBID: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.listenCount = listenCount
        self.recordingMBID = recordingMBID
    }
}

public struct ListenBrainzActivityBucket: Equatable, Sendable {
    public var timeRange: String
    public var listenCount: Int
    public var fromTimestamp: Int?
    public var toTimestamp: Int?

    public init(timeRange: String, listenCount: Int, fromTimestamp: Int? = nil, toTimestamp: Int? = nil) {
        self.timeRange = timeRange
        self.listenCount = listenCount
        self.fromTimestamp = fromTimestamp
        self.toTimestamp = toTimestamp
    }
}

public struct ListenBrainzLovedTrack: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var recordingMBID: String?
    public var createdAt: Date?

    public init(title: String, artist: String, album: String = "", recordingMBID: String? = nil, createdAt: Date? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.recordingMBID = recordingMBID
        self.createdAt = createdAt
    }
}

public struct ListenBrainzStatsPage<Item: Equatable & Sendable>: Equatable, Sendable {
    public var items: [Item]
    public var totalCount: Int
    public var range: ListenBrainzStatsRange
    public var statsUnavailable: Bool

    public init(items: [Item], totalCount: Int, range: ListenBrainzStatsRange, statsUnavailable: Bool = false) {
        self.items = items
        self.totalCount = totalCount
        self.range = range
        self.statsUnavailable = statsUnavailable
    }
}

public struct ListenBrainzOutboxSummary: Equatable, Sendable {
    public var pending: Int
    public var failed: Int
    public init(pending: Int = 0, failed: Int = 0) { self.pending = pending; self.failed = failed }
}

public enum ListenBrainzStoreStorage {
    public static func registerMigration(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("listenbrainz-outbox-v1") { db in
            try db.execute(sql: """
                CREATE TABLE listenBrainzOutbox (
                    accountID TEXT NOT NULL,
                    occurrenceID TEXT NOT NULL,
                    startedAt DOUBLE NOT NULL,
                    payload BLOB NOT NULL,
                    state TEXT NOT NULL DEFAULT 'pending',
                    attempts INTEGER NOT NULL DEFAULT 0,
                    nextAttemptAt DOUBLE NOT NULL DEFAULT 0,
                    message TEXT,
                    PRIMARY KEY (accountID, occurrenceID)
                );
                CREATE INDEX listenBrainzOutbox_pending ON listenBrainzOutbox(accountID, state, startedAt);
                """)
        }
    }
}

extension LibraryStore {
    public func listenBrainzPreferences() throws -> ListenBrainzPreferences {
        guard let data = try value(forKey: "Macarok.listenbrainz.preferences") else { return ListenBrainzPreferences() }
        return try JSONDecoder().decode(ListenBrainzPreferences.self, from: data)
    }

    public func saveListenBrainzPreferences(_ preferences: ListenBrainzPreferences) throws {
        try setValue(JSONEncoder().encode(preferences), forKey: "Macarok.listenbrainz.preferences")
    }

    public func enqueueListenBrainz(_ submission: LastFMSubmission, accountID: String) throws {
        let data = try JSONEncoder().encode(submission)
        try database.write { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO listenBrainzOutbox(accountID, occurrenceID, startedAt, payload)
                VALUES (?, ?, ?, ?)
                """, arguments: [accountID, submission.id, submission.startedAt.timeIntervalSince1970, data])
        }
    }

    public func listenBrainzBatch(accountID: String, at date: Date = Date(), limit: Int = 50) throws -> [LastFMOutboxEntry] {
        try database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM listenBrainzOutbox WHERE accountID = ? AND state = 'pending'
                ORDER BY startedAt, occurrenceID LIMIT ?
                """, arguments: [accountID, min(50, max(1, limit))])
            return try rows.prefix { (row: Row) in
                let next: Double = row["nextAttemptAt"]
                return next <= date.timeIntervalSince1970
            }.map { row in
                let data: Data = row["payload"]
                return LastFMOutboxEntry(
                    submission: try JSONDecoder().decode(LastFMSubmission.self, from: data),
                    attempts: row["attempts"],
                    nextAttemptAt: Date(timeIntervalSince1970: row["nextAttemptAt"])
                )
            }
        }
    }

    public func markListenBrainzAccepted(ids: [String], accountID: String) throws {
        guard !ids.isEmpty else { return }
        try database.write { db in
            for id in ids {
                try db.execute(sql: "DELETE FROM listenBrainzOutbox WHERE accountID = ? AND occurrenceID = ?", arguments: [accountID, id])
            }
        }
    }

    public func markListenBrainzRetry(ids: [String], accountID: String, nextAttemptAt: Date, message: String) throws {
        guard !ids.isEmpty else { return }
        try database.write { db in
            for id in ids {
                try db.execute(sql: """
                    UPDATE listenBrainzOutbox SET attempts = attempts + 1, nextAttemptAt = ?, message = ?
                    WHERE accountID = ? AND occurrenceID = ?
                    """, arguments: [nextAttemptAt.timeIntervalSince1970, message, accountID, id])
            }
        }
    }

    public func markListenBrainzFailed(ids: [String], accountID: String, message: String) throws {
        guard !ids.isEmpty else { return }
        try database.write { db in
            for id in ids {
                try db.execute(sql: """
                    UPDATE listenBrainzOutbox SET state = 'failed', message = ?
                    WHERE accountID = ? AND occurrenceID = ?
                    """, arguments: [message, accountID, id])
            }
        }
    }

    public func listenBrainzSummary(accountID: String) throws -> ListenBrainzOutboxSummary {
        try database.read { db in
            let pending = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM listenBrainzOutbox WHERE accountID = ? AND state = 'pending'", arguments: [accountID]) ?? 0
            let failed = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM listenBrainzOutbox WHERE accountID = ? AND state = 'failed'", arguments: [accountID]) ?? 0
            return ListenBrainzOutboxSummary(pending: pending, failed: failed)
        }
    }
}

public actor ListenBrainzScrobbleClient {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let baseURL: URL
    private let transport: Transport

    public init(baseURL: URL = URL(string: "https://api.listenbrainz.org/1")!, transport: Transport? = nil) {
        self.baseURL = baseURL
        let session = URLSession(configuration: .ephemeral)
        self.transport = transport ?? { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ListenBrainzError.invalidResponse }
            return (data, http)
        }
    }

    public func validateToken(_ token: String) async throws -> String {
        let cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 16 else { throw ListenBrainzError.invalidToken }
        var request = URLRequest(url: baseURL.appendingPathComponent("validate-token"))
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Token \(cleaned)", forHTTPHeaderField: "Authorization")
        request.setValue("Macarok/1.0 (https://github.com/armateurlabs/macarok)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await transport(request)
        guard response.statusCode == 200 else {
            throw parseError(statusCode: response.statusCode, data: data, response: response)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["valid"] as? Bool == true,
              let username = json["user_name"] as? String, !username.isEmpty else {
            throw ListenBrainzError.unauthorized("The ListenBrainz user token is not valid.")
        }
        return username
    }

    public func submitPlayingNow(track: LastFMTrackSnapshot, token: String) async throws {
        guard track.isEligible else { return }
        let body: [String: Any] = [
            "listen_type": "playing_now",
            "payload": [["track_metadata": Self.metadataPayload(for: track)]]
        ]
        try await postListens(body: body, token: token)
    }

    public func submitListens(_ submissions: [LastFMSubmission], token: String) async throws {
        guard !submissions.isEmpty else { return }
        let payload: [[String: Any]] = submissions.map { submission in
            [
                "listened_at": Int(submission.startedAt.timeIntervalSince1970),
                "track_metadata": Self.metadataPayload(for: submission.track)
            ]
        }
        let body: [String: Any] = [
            "listen_type": submissions.count == 1 ? "single" : "import",
            "payload": payload
        ]
        try await postListens(body: body, token: token)
    }

    // MARK: - Read API (Profile, Listens, Charts, Activity & Loved Tracks)

    public func listenCount(username: String, token: String? = nil) async throws -> Int {
        let encoded = try encodedUsername(username)
        guard let json = try await getJSON(path: "user/\(encoded)/listen-count", queryItems: [], token: token),
              let payload = json["payload"] as? [String: Any],
              let count = Self.integer(payload["count"]) else {
            throw ListenBrainzError.invalidResponse
        }
        return count
    }

    public func recentListens(username: String, limit: Int = 25, token: String? = nil) async throws -> [ListenBrainzListen] {
        let encoded = try encodedUsername(username)
        let clamped = max(1, min(100, limit))
        guard let json = try await getJSON(
            path: "user/\(encoded)/listens",
            queryItems: [URLQueryItem(name: "count", value: "\(clamped)")],
            token: token
        ),
              let payload = json["payload"] as? [String: Any] else {
            throw ListenBrainzError.invalidResponse
        }
        let listens = payload["listens"] as? [[String: Any]] ?? []
        return listens.prefix(clamped).compactMap(Self.parseListen)
    }

    public func playingNow(username: String, token: String? = nil) async throws -> ListenBrainzListen? {
        let encoded = try encodedUsername(username)
        guard let json = try await getJSON(path: "user/\(encoded)/playing-now", queryItems: [], token: token),
              let payload = json["payload"] as? [String: Any] else {
            throw ListenBrainzError.invalidResponse
        }
        let listens = payload["listens"] as? [[String: Any]] ?? []
        return listens.compactMap(Self.parseListen).first
    }

    public func topArtists(
        username: String,
        range: ListenBrainzStatsRange = .allTime,
        limit: Int = 25,
        token: String? = nil
    ) async throws -> ListenBrainzStatsPage<ListenBrainzTopArtist> {
        let encoded = try encodedUsername(username)
        let clamped = max(1, min(100, limit))
        guard let json = try await getJSON(
            path: "stats/user/\(encoded)/artists",
            queryItems: [
                URLQueryItem(name: "range", value: range.rawValue),
                URLQueryItem(name: "count", value: "\(clamped)")
            ],
            token: token,
            allowNoContent: true
        ) else {
            return ListenBrainzStatsPage(items: [], totalCount: 0, range: range, statsUnavailable: true)
        }
        guard let payload = json["payload"] as? [String: Any] else { throw ListenBrainzError.invalidResponse }
        let rows = payload["artists"] as? [[String: Any]] ?? []
        let items: [ListenBrainzTopArtist] = rows.prefix(clamped).compactMap { row in
            guard let name = row["artist_name"] as? String, !name.isEmpty else { return nil }
            let count = Self.integer(row["listen_count"]) ?? 0
            let mbid = (row["artist_mbid"] as? String) ?? (row["artist_mbids"] as? [String])?.first
            return ListenBrainzTopArtist(name: name, listenCount: count, mbid: mbid)
        }
        let total = Self.integer(payload["total_artist_count"]) ?? items.count
        return ListenBrainzStatsPage(items: items, totalCount: total, range: range, statsUnavailable: false)
    }

    public func topReleases(
        username: String,
        range: ListenBrainzStatsRange = .allTime,
        limit: Int = 25,
        token: String? = nil
    ) async throws -> ListenBrainzStatsPage<ListenBrainzTopRelease> {
        let encoded = try encodedUsername(username)
        let clamped = max(1, min(100, limit))
        guard let json = try await getJSON(
            path: "stats/user/\(encoded)/releases",
            queryItems: [
                URLQueryItem(name: "range", value: range.rawValue),
                URLQueryItem(name: "count", value: "\(clamped)")
            ],
            token: token,
            allowNoContent: true
        ) else {
            return ListenBrainzStatsPage(items: [], totalCount: 0, range: range, statsUnavailable: true)
        }
        guard let payload = json["payload"] as? [String: Any] else { throw ListenBrainzError.invalidResponse }
        let rows = payload["releases"] as? [[String: Any]] ?? []
        let items: [ListenBrainzTopRelease] = rows.prefix(clamped).compactMap { row in
            guard let name = row["release_name"] as? String, !name.isEmpty else { return nil }
            let artist = row["artist_name"] as? String ?? ""
            let count = Self.integer(row["listen_count"]) ?? 0
            let mbid = row["release_mbid"] as? String
            return ListenBrainzTopRelease(name: name, artist: artist, listenCount: count, mbid: mbid)
        }
        let total = Self.integer(payload["total_release_count"]) ?? items.count
        return ListenBrainzStatsPage(items: items, totalCount: total, range: range, statsUnavailable: false)
    }

    public func topRecordings(
        username: String,
        range: ListenBrainzStatsRange = .allTime,
        limit: Int = 25,
        token: String? = nil
    ) async throws -> ListenBrainzStatsPage<ListenBrainzTopRecording> {
        let encoded = try encodedUsername(username)
        let clamped = max(1, min(100, limit))
        guard let json = try await getJSON(
            path: "stats/user/\(encoded)/recordings",
            queryItems: [
                URLQueryItem(name: "range", value: range.rawValue),
                URLQueryItem(name: "count", value: "\(clamped)")
            ],
            token: token,
            allowNoContent: true
        ) else {
            return ListenBrainzStatsPage(items: [], totalCount: 0, range: range, statsUnavailable: true)
        }
        guard let payload = json["payload"] as? [String: Any] else { throw ListenBrainzError.invalidResponse }
        let rows = payload["recordings"] as? [[String: Any]] ?? []
        let items: [ListenBrainzTopRecording] = rows.prefix(clamped).compactMap { row in
            guard let title = row["track_name"] as? String, !title.isEmpty else { return nil }
            let artist = row["artist_name"] as? String ?? ""
            let album = row["release_name"] as? String ?? ""
            let count = Self.integer(row["listen_count"]) ?? 0
            let mbid = row["recording_mbid"] as? String
            return ListenBrainzTopRecording(title: title, artist: artist, album: album, listenCount: count, recordingMBID: mbid)
        }
        let total = Self.integer(payload["total_recording_count"]) ?? items.count
        return ListenBrainzStatsPage(items: items, totalCount: total, range: range, statsUnavailable: false)
    }

    public func listeningActivity(
        username: String,
        range: ListenBrainzStatsRange = .year,
        token: String? = nil
    ) async throws -> ListenBrainzStatsPage<ListenBrainzActivityBucket> {
        let encoded = try encodedUsername(username)
        guard let json = try await getJSON(
            path: "stats/user/\(encoded)/listening-activity",
            queryItems: [URLQueryItem(name: "range", value: range.rawValue)],
            token: token,
            allowNoContent: true
        ) else {
            return ListenBrainzStatsPage(items: [], totalCount: 0, range: range, statsUnavailable: true)
        }
        guard let payload = json["payload"] as? [String: Any] else { throw ListenBrainzError.invalidResponse }
        let rows = payload["listening_activity"] as? [[String: Any]] ?? []
        let items: [ListenBrainzActivityBucket] = rows.compactMap { row in
            guard let label = row["time_range"] as? String else { return nil }
            let count = Self.integer(row["listen_count"]) ?? 0
            return ListenBrainzActivityBucket(
                timeRange: label,
                listenCount: count,
                fromTimestamp: Self.integer(row["from_ts"]),
                toTimestamp: Self.integer(row["to_ts"])
            )
        }
        let total = items.reduce(0) { $0 + $1.listenCount }
        return ListenBrainzStatsPage(items: items, totalCount: total, range: range, statsUnavailable: false)
    }

    public func lovedTracks(username: String, limit: Int = 25, token: String? = nil) async throws -> (tracks: [ListenBrainzLovedTrack], totalCount: Int) {
        let encoded = try encodedUsername(username)
        let clamped = max(1, min(100, limit))
        guard let json = try await getJSON(
            path: "feedback/user/\(encoded)/get-feedback",
            queryItems: [
                URLQueryItem(name: "score", value: "1"),
                URLQueryItem(name: "count", value: "\(clamped)"),
                URLQueryItem(name: "metadata", value: "true")
            ],
            token: token
        ) else {
            return ([], 0)
        }
        let rows = json["feedback"] as? [[String: Any]] ?? []
        let tracks: [ListenBrainzLovedTrack] = rows.prefix(clamped).compactMap { row in
            let meta = row["track_metadata"] as? [String: Any]
            let title = (meta?["track_name"] as? String) ?? ""
            let artist = (meta?["artist_name"] as? String) ?? ""
            let album = (meta?["release_name"] as? String) ?? ""
            let mbid = row["recording_mbid"] as? String
            guard !title.isEmpty || mbid != nil else { return nil }
            let created = Self.integer(row["created"]).map { Date(timeIntervalSince1970: TimeInterval($0)) }
            return ListenBrainzLovedTrack(title: title, artist: artist, album: album, recordingMBID: mbid, createdAt: created)
        }
        let total = Self.integer(json["total_count"]) ?? tracks.count
        return (tracks, total)
    }

    private func encodedUsername(_ username: String) throws -> String {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              !encoded.isEmpty else {
            throw ListenBrainzError.invalidResponse
        }
        return encoded
    }

    private func getJSON(
        path: String,
        queryItems: [URLQueryItem],
        token: String?,
        allowNoContent: Bool = false
    ) async throws -> [String: Any]? {
        let base = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var components = URLComponents(string: "\(base)/\(path)") else {
            throw ListenBrainzError.invalidResponse
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw ListenBrainzError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Macarok/1.2 (https://github.com/armateurlabs/macarok)", forHTTPHeaderField: "User-Agent")
        if let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), token.count >= 16 {
            request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await transport(request)
        if allowNoContent && response.statusCode == 204 {
            return nil
        }
        guard (200...299).contains(response.statusCode) else {
            throw parseError(statusCode: response.statusCode, data: data, response: response)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ListenBrainzError.invalidResponse
        }
        return json
    }

    private static func parseListen(_ entry: [String: Any]) -> ListenBrainzListen? {
        guard let meta = entry["track_metadata"] as? [String: Any] else { return nil }
        let title = meta["track_name"] as? String ?? ""
        let artist = meta["artist_name"] as? String ?? ""
        let album = meta["release_name"] as? String ?? ""
        guard !title.isEmpty || !artist.isEmpty else { return nil }
        let listenedAt = Self.integer(entry["listened_at"]).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let playingNow = entry["playing_now"] as? Bool ?? false
        let mapping = meta["mbid_mapping"] as? [String: Any]
        let additional = meta["additional_info"] as? [String: Any]
        let recordingMBID = (mapping?["recording_mbid"] as? String) ?? (additional?["recording_mbid"] as? String)
        return ListenBrainzListen(
            title: title,
            artist: artist,
            album: album,
            listenedAt: listenedAt,
            playingNow: playingNow,
            recordingMBID: recordingMBID
        )
    }

    private static func integer(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private func postListens(body: [String: Any], token: String) async throws {
        let cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 16 else { throw ListenBrainzError.invalidToken }
        var request = URLRequest(url: baseURL.appendingPathComponent("submit-listens"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Token \(cleaned)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Macarok/1.0 (https://github.com/armateurlabs/macarok)", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await transport(request)
        guard (200...299).contains(response.statusCode) else {
            throw parseError(statusCode: response.statusCode, data: data, response: response)
        }
    }

    private static func metadataPayload(for track: LastFMTrackSnapshot) -> [String: Any] {
        var meta: [String: Any] = [
            "artist_name": track.artist,
            "track_name": track.title
        ]
        if !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            meta["release_name"] = track.album
        }
        var additional: [String: Any] = ["media_player": "Macarok"]
        if track.duration > 0 { additional["duration_ms"] = Int((track.duration * 1000).rounded()) }
        if let number = track.trackNumber, number > 0 { additional["tracknumber"] = number }
        meta["additional_info"] = additional
        return meta
    }

    private func parseError(statusCode: Int, data: Data, response: HTTPURLResponse) -> ListenBrainzError {
        let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String ?? ""
        if statusCode == 401 || statusCode == 403 { return .unauthorized(message) }
        if statusCode == 429 {
            let reset = Int(response.value(forHTTPHeaderField: "X-RateLimit-Reset-In") ?? response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
            return .throttled(max(5, reset))
        }
        return .service(statusCode, message)
    }
}
