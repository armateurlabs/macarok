import Foundation
import GRDB

public struct ListeningHistoryEvent: Equatable, Sendable {
    public let playedAt: Date
    public let track: TrackRecord

    public init(playedAt: Date, track: TrackRecord) {
        self.playedAt = playedAt
        self.track = track
    }
}

public struct ListeningPeriodStat: Equatable, Sendable, Identifiable {
    public var id: String { label }
    public let label: String
    public let plays: Int
    public let duration: Double

    public init(label: String, plays: Int, duration: Double) {
        self.label = label
        self.plays = plays
        self.duration = duration
    }
}

public struct ListeningCategoryStat: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let plays: Int
    public let duration: Double

    public init(name: String, plays: Int, duration: Double) {
        self.name = name
        self.plays = plays
        self.duration = duration
    }
}

public struct ListeningActivityBucket: Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let plays: Int
    public let duration: Double

    public init(id: String, label: String, plays: Int, duration: Double) {
        self.id = id
        self.label = label
        self.plays = plays
        self.duration = duration
    }
}

public struct ListeningStatsSnapshot: Equatable, Sendable {
    public let totalPlays: Int
    public let totalDuration: Double
    public let uniqueTracksPlayed: Int
    public let uniqueArtistsPlayed: Int
    public let activeStreakDays: Int
    public let periods: [ListeningPeriodStat]
    public let dailyActivity: [ListeningActivityBucket]
    public let topGenres: [ListeningCategoryStat]
    public let topDecades: [ListeningCategoryStat]
    public let forgottenFavorites: [TrackRecord]

    public static let empty = ListeningStatsSnapshot(
        totalPlays: 0, totalDuration: 0, uniqueTracksPlayed: 0, uniqueArtistsPlayed: 0,
        activeStreakDays: 0, periods: [], dailyActivity: [], topGenres: [], topDecades: [], forgottenFavorites: []
    )
}

public enum ListeningStatsCalculator {
    public static func compute(
        tracks: [TrackRecord],
        events: [ListeningHistoryEvent],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ListeningStatsSnapshot {
        let weekCutoff = calendar.date(byAdding: .day, value: -7, to: now) ?? now
        let monthCutoff = calendar.date(byAdding: .day, value: -30, to: now) ?? now
        let yearCutoff = calendar.date(byAdding: .day, value: -365, to: now) ?? now

        var weekPlays = 0, weekDuration = 0.0
        var monthPlays = 0, monthDuration = 0.0
        var yearPlays = 0, yearDuration = 0.0
        var allPlays = 0, allDuration = 0.0

        var uniqueTracks: Set<String> = []
        var uniqueArtists: Set<String> = []
        var genreCounts: [String: (Int, Double)] = [:]
        var decadeCounts: [Int: (Int, Double)] = [:]
        var playedDays: Set<Date> = []

        // 14-day daily activity
        let todayStart = calendar.startOfDay(for: now)
        var dailyCounts: [Date: (Int, Double)] = [:]

        for event in events {
            let duration = max(0, event.track.duration)
            allPlays += 1; allDuration += duration
            if event.playedAt >= weekCutoff { weekPlays += 1; weekDuration += duration }
            if event.playedAt >= monthCutoff { monthPlays += 1; monthDuration += duration }
            if event.playedAt >= yearCutoff { yearPlays += 1; yearDuration += duration }

            uniqueTracks.insert(event.track.id)
            let artist = event.track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            if !artist.isEmpty { uniqueArtists.insert(artist.lowercased()) }

            if let genre = event.track.genre?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty {
                let prev = genreCounts[genre] ?? (0, 0)
                genreCounts[genre] = (prev.0 + 1, prev.1 + duration)
            }
            if let year = event.track.year, year >= 1900 && year <= 2100 {
                let decade = (year / 10) * 10
                let prev = decadeCounts[decade] ?? (0, 0)
                decadeCounts[decade] = (prev.0 + 1, prev.1 + duration)
            }

            let day = calendar.startOfDay(for: event.playedAt)
            playedDays.insert(day)
            let prevDay = dailyCounts[day] ?? (0, 0)
            dailyCounts[day] = (prevDay.0 + 1, prevDay.1 + duration)
        }

        // Fall back to track playCounts if history table has fewer records (e.g. imported counts)
        if events.isEmpty {
            for track in tracks where track.playCount > 0 {
                let dur = max(0, track.duration) * Double(track.playCount)
                allPlays += track.playCount; allDuration += dur
                uniqueTracks.insert(track.id)
                let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
                if !artist.isEmpty { uniqueArtists.insert(artist.lowercased()) }
                if let genre = track.genre?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty {
                    let prev = genreCounts[genre] ?? (0, 0)
                    genreCounts[genre] = (prev.0 + track.playCount, prev.1 + dur)
                }
                if let year = track.year, year >= 1900 && year <= 2100 {
                    let decade = (year / 10) * 10
                    let prev = decadeCounts[decade] ?? (0, 0)
                    decadeCounts[decade] = (prev.0 + track.playCount, prev.1 + dur)
                }
            }
        }

        // Active streak (days ending today or yesterday)
        var streak = 0
        var checkDay = todayStart
        if !playedDays.contains(checkDay), let yesterday = calendar.date(byAdding: .day, value: -1, to: checkDay), playedDays.contains(yesterday) {
            checkDay = yesterday
        }
        while playedDays.contains(checkDay) {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: checkDay) else { break }
            checkDay = prev
        }

        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "E"
        let idFormatter = DateFormatter()
        idFormatter.dateFormat = "yyyy-MM-dd"
        let dailyBuckets: [ListeningActivityBucket] = (0..<14).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { return nil }
            let entry = dailyCounts[day] ?? (0, 0)
            return ListeningActivityBucket(id: idFormatter.string(from: day), label: dayFormatter.string(from: day), plays: entry.0, duration: entry.1)
        }

        let genreStats: [ListeningCategoryStat] = genreCounts.map { key, value in
            ListeningCategoryStat(name: key, plays: value.0, duration: value.1)
        }
        let sortedGenres = genreStats.sorted { lhs, rhs in
            lhs.plays == rhs.plays ? lhs.name < rhs.name : lhs.plays > rhs.plays
        }
        let topGenres = Array(sortedGenres.prefix(8))

        let decadeStats: [ListeningCategoryStat] = decadeCounts.map { key, value in
            ListeningCategoryStat(name: "\(key)s", plays: value.0, duration: value.1)
        }
        let sortedDecades = decadeStats.sorted { lhs, rhs in
            lhs.plays == rhs.plays ? lhs.name < rhs.name : lhs.plays > rhs.plays
        }
        let topDecades = Array(sortedDecades.prefix(8))

        let forgottenCutoff = calendar.date(byAdding: .day, value: -30, to: now) ?? now
        let forgotten = tracks
            .filter { track in
                guard track.isAvailable, (track.rating >= 4 || track.playCount >= 3) else { return false }
                guard let lastPlayed = track.lastPlayedAt else { return track.rating >= 4 }
                return lastPlayed < forgottenCutoff
            }
            .sorted {
                if $0.rating != $1.rating { return $0.rating > $1.rating }
                if $0.playCount != $1.playCount { return $0.playCount > $1.playCount }
                return ($0.lastPlayedAt ?? .distantPast) < ($1.lastPlayedAt ?? .distantPast)
            }
            .prefix(12)

        let periods = [
            ListeningPeriodStat(label: "Last 7 Days", plays: weekPlays, duration: weekDuration),
            ListeningPeriodStat(label: "Last 30 Days", plays: monthPlays, duration: monthDuration),
            ListeningPeriodStat(label: "Last Year", plays: yearPlays, duration: yearDuration),
            ListeningPeriodStat(label: "All Time", plays: allPlays, duration: allDuration)
        ]

        return ListeningStatsSnapshot(
            totalPlays: allPlays,
            totalDuration: allDuration,
            uniqueTracksPlayed: uniqueTracks.count,
            uniqueArtistsPlayed: uniqueArtists.count,
            activeStreakDays: streak,
            periods: periods,
            dailyActivity: dailyBuckets,
            topGenres: Array(topGenres),
            topDecades: Array(topDecades),
            forgottenFavorites: Array(forgotten)
        )
    }
}

extension LibraryStore {
    public func listeningHistoryEvents(sourceIDs: [String]? = nil) throws -> [ListeningHistoryEvent] {
        try database.read { db in
            let sql: String
            let arguments: StatementArguments
            if let sourceIDs {
                guard !sourceIDs.isEmpty else { return [] }
                let placeholders = Array(repeating: "?", count: sourceIDs.count).joined(separator: ",")
                sql = """
                    SELECT listeningHistory.playedAt AS _playedAt, tracks.*
                    FROM listeningHistory
                    JOIN tracks ON tracks.id = listeningHistory.trackID
                    WHERE tracks.sourceID IN (\(placeholders))
                    ORDER BY listeningHistory.playedAt DESC
                    """
                arguments = StatementArguments(sourceIDs)
            } else {
                sql = """
                    SELECT listeningHistory.playedAt AS _playedAt, tracks.*
                    FROM listeningHistory
                    JOIN tracks ON tracks.id = listeningHistory.trackID
                    ORDER BY listeningHistory.playedAt DESC
                    """
                arguments = []
            }
            let rows = try Row.fetchAll(db, sql: sql, arguments: arguments)
            return rows.compactMap { row in
                guard let playedAt: Date = row["_playedAt"],
                      let track = try? TrackRecord(row: row) else { return nil }
                return ListeningHistoryEvent(playedAt: playedAt, track: track)
            }
        }
    }
}
