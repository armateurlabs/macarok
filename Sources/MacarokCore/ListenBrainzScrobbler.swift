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
