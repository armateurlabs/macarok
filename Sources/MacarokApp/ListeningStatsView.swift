import MacarokCore
import SwiftUI

struct ListeningStatsView: View {
    @Bindable var model: AppModel
    @State private var stats: ListeningStatsSnapshot = .empty
    @State private var isLoading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if isLoading && stats.totalPlays == 0 {
                ProgressView("Computing listening insights…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if stats.totalPlays == 0 && stats.forgottenFavorites.isEmpty {
                ContentUnavailableView(
                    "No Listening Stats Yet",
                    systemImage: "chart.bar",
                    description: Text("Play tracks in your library to see listening time, top genres, decades, and forgotten favorites.")
                )
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                // Summary KPI cards
                if model.settings.ai.enabled {
                    HStack {
                        Spacer()
                        Button {
                            model.askAIForListeningInsights()
                        } label: {
                            Label("Ask AI for Insights…", systemImage: "sparkles")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 12) {
                    statCard(title: "Total Plays", value: stats.totalPlays.formatted(), symbol: "play.circle")
                    statCard(title: "Listening Time", value: formatTotalDuration(stats.totalDuration), symbol: "clock")
                    statCard(title: "Unique Tracks", value: stats.uniqueTracksPlayed.formatted(), symbol: "music.note")
                    statCard(title: "Listening Streak", value: "\(stats.activeStreakDays) \(stats.activeStreakDays == 1 ? "day" : "days")", symbol: "flame")
                }

                // Period breakdown
                if !stats.periods.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("By Period").font(.system(size: 14, weight: .semibold))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                            ForEach(stats.periods) { period in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(period.label).font(.system(size: 11)).foregroundStyle(.secondary)
                                    Text("\(period.plays.formatted()) plays").font(.system(size: 14, weight: .semibold)).monospacedDigit()
                                    Text(formatTotalDuration(period.duration)).font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
                            }
                        }
                    }
                }

                // 14-Day Activity Chart
                if !stats.dailyActivity.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Last 14 Days").font(.system(size: 14, weight: .semibold))
                        let maxPlays = max(1, stats.dailyActivity.map(\.plays).max() ?? 1)
                        HStack(alignment: .bottom, spacing: 6) {
                            ForEach(stats.dailyActivity) { bucket in
                                VStack(spacing: 4) {
                                    Spacer(minLength: 0)
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(bucket.plays > 0 ? Color.accentColor : Color.secondary.opacity(0.18))
                                        .frame(height: max(4, CGFloat(bucket.plays) / CGFloat(maxPlays) * 76))
                                        .help("\(bucket.id): \(bucket.plays) plays (\(formatTotalDuration(bucket.duration)))")
                                    Text(bucket.label.prefix(2))
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .frame(height: 100)
                        .padding(12)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
                    }
                }

                // Top Genres & Top Decades side by side
                HStack(alignment: .top, spacing: 16) {
                    if !stats.topGenres.isEmpty {
                        categoryBreakdown(title: "Top Genres", items: stats.topGenres)
                    }
                    if !stats.topDecades.isEmpty {
                        categoryBreakdown(title: "Top Decades", items: stats.topDecades)
                    }
                }

                // Forgotten Favorites
                if !stats.forgottenFavorites.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Forgotten Favorites").font(.system(size: 14, weight: .semibold))
                            Text("Rated 4+ or played 3+ times, unplayed for 30+ days")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                            Spacer()
                            Button("Play All") {
                                model.add(stats.forgottenFavorites, play: true)
                            }
                            .controlSize(.small)
                        }
                        ForEach(stats.forgottenFavorites.prefix(8)) { track in
                            HStack(spacing: 10) {
                                ArtworkView(track: track, model: model).frame(width: 34, height: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                    Text([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if track.rating > 0 {
                                    Text(String(repeating: "★", count: track.rating))
                                        .font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                                Text("\(track.playCount) plays")
                                    .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                            .onLibraryClick(inspect: { model.inspect(track) }, add: { model.doubleClick(track) })
                            .contextMenu { LibraryPlaybackActions(model: model, addTitle: "Add to Active Playlist") { [track] } }
                        }
                    }
                }
            }
        }
        .task(id: "\(model.libraryRevision)-\(model.scopeTitle)") {
            await reload()
        }
    }

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        let tracks = model.tracks
        let sourceIDs: [String]? = model.isAllSources ? nil : (model.sourceID.map { [$0] } ?? [])
        do {
            let events = try await model.performLibraryWork { store in
                try store.listeningHistoryEvents(sourceIDs: sourceIDs)
            }
            if !Task.isCancelled {
                stats = ListeningStatsCalculator.compute(tracks: tracks, events: events)
            }
        } catch {
            if !Task.isCancelled {
                stats = ListeningStatsCalculator.compute(tracks: tracks, events: [])
            }
        }
    }

    private func statCard(title: String, value: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 20, weight: .semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }

    private func categoryBreakdown(title: String, items: [ListeningCategoryStat]) -> some View {
        let peak = max(1, items.map(\.plays).max() ?? 1)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 14, weight: .semibold))
            VStack(spacing: 7) {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(item.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                            Spacer()
                            Text("\(item.plays) · \(formatTotalDuration(item.duration))")
                                .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.secondary.opacity(0.15))
                                Capsule().fill(Color.accentColor.opacity(0.75))
                                    .frame(width: max(4, geo.size.width * CGFloat(item.plays) / CGFloat(peak)))
                            }
                        }
                        .frame(height: 5)
                    }
                }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func formatTotalDuration(_ seconds: Double) -> String {
        let totalMinutes = Int((max(0, seconds) / 60).rounded())
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours >= 24 {
            let days = hours / 24
            let remHours = hours % 24
            return "\(days)d \(remHours)h"
        }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }
}
