import MacarokCore
import SwiftUI

extension AppModel {
    var openSubsonicSources: [SourceRecord] {
        sources.filter { $0.kind == .openSubsonic }
    }

    func syncRatingToOpenSubsonic(track: TrackRecord, rating: Int) {
        guard settings.openSubsonicSyncStars,
              let source = sourcesByID[track.sourceID],
              source.kind == .openSubsonic,
              let remoteID = track.remoteID else { return }
        Task {
            do {
                let client = try await subsonicClient(source)
                try await client.setRating(songID: remoteID, rating: rating)
                if rating >= 4 {
                    try? await client.star(songID: remoteID)
                } else if rating == 0 {
                    try? await client.unstar(songID: remoteID)
                }
            } catch {
                // Rating is already saved locally; surface server error gently in status.
                status = "Saved rating locally (server sync failed: \(error.localizedDescription))."
            }
        }
    }

    func fetchOpenSubsonicPlaylists(source: SourceRecord) async throws -> [RemotePlaylist] {
        let client = try await subsonicClient(source)
        return try await client.playlists()
    }

    func importOpenSubsonicPlaylist(_ remote: RemotePlaylist, from source: SourceRecord, play: Bool, saveLocally: Bool) async {
        do {
            status = "Loading server playlist “\(remote.name)”…"
            let client = try await subsonicClient(source)
            let entries = try await client.playlistTracks(id: remote.id)
            let localTracks: [TrackRecord] = try await performLibraryWork { store in
                var resolved: [TrackRecord] = []
                for entry in entries {
                    let trackID = StableID.make(source.id, "opensubsonic", entry.id)
                    if let existing = try store.track(id: trackID) {
                        resolved.append(existing)
                    } else {
                        let record = entry.asTrackRecord(sourceID: source.id)
                        try store.upsertTracks([record])
                        resolved.append(record)
                    }
                }
                return resolved
            }
            guard !localTracks.isEmpty else {
                status = "Server playlist “\(remote.name)” has no playable tracks."
                return
            }
            if saveLocally {
                _ = try await performLibraryWork { try $0.savePlaylist(name: remote.name, trackIDs: localTracks.map(\.id)) }
                playlists = try await performLibraryWork { try $0.playlists() }
            }
            let before = queueEditState()
            queue = localTracks.map(QueueItem.init)
            registerQueueEdit(before, name: "Load Server Playlist “\(remote.name)”")
            if play, let first = queue.first { playQueueItem(first.id) }
            else { saveQueue() }
            status = "Loaded \(localTracks.count) tracks from “\(remote.name)”."
        } catch {
            fail("Could not load server playlist", error.localizedDescription)
        }
    }

    func exportActivePlaylistToOpenSubsonic(name rawName: String, source: SourceRecord) async throws -> Int {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return 0 }
        let songIDs = queue.compactMap { item -> String? in
            guard item.track.sourceID == source.id, let remoteID = item.track.remoteID else { return nil }
            return remoteID
        }
        guard !songIDs.isEmpty else {
            throw OpenSubsonicError(code: 0, message: "None of the tracks in the active playlist belong to “\(source.name)”.")
        }
        let client = try await subsonicClient(source)
        _ = try await client.createPlaylist(name: name, songIDs: songIDs)
        status = "Exported “\(name)” (\(songIDs.count) tracks) to \(source.name)."
        return songIDs.count
    }

    func pullOpenSubsonicStars(source: SourceRecord) async throws -> Int {
        let client = try await subsonicClient(source)
        let starred = try await client.starredSongIDs()
        guard !starred.isEmpty else { return 0 }
        let updated: [TrackRecord] = try await performLibraryWork { store in
            var changed: [TrackRecord] = []
            for remoteID in starred {
                let id = StableID.make(source.id, "opensubsonic", remoteID)
                if let track = try store.track(id: id), track.rating == 0 {
                    try store.setRating(trackID: id, rating: 5)
                    if let refreshed = try store.track(id: id) { changed.append(refreshed) }
                }
            }
            return changed
        }
        if !updated.isEmpty { patchLibraryTracks(updated, kind: .rating) }
        status = updated.isEmpty
            ? "Starred tracks on \(source.name) are already up to date."
            : "Synced \(updated.count) starred tracks from \(source.name)."
        return updated.count
    }
}

struct OpenSubsonicSyncSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedSourceID: String = ""
    @State private var playlists: [RemotePlaylist] = []
    @State private var isLoading = false
    @State private var isSyncingStars = false
    @State private var isExporting = false
    @State private var exportName = ""
    @State private var errorMessage: String?
    @State private var noticeMessage: String?

    private var activeSource: SourceRecord? {
        model.openSubsonicSources.first(where: { $0.id == selectedSourceID }) ?? model.openSubsonicSources.first
    }

    private var exportableCount: Int {
        guard let source = activeSource else { return 0 }
        return model.queue.filter { $0.track.sourceID == source.id && $0.track.remoteID != nil }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("OpenSubsonic Playlists & Stars").font(.title2.weight(.semibold))
                    Text("Import/export server playlists and synchronize track stars and ratings.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.openSubsonicSources.count > 1 {
                    Picker("Server", selection: $selectedSourceID) {
                        ForEach(model.openSubsonicSources) { Text($0.name).tag($0.id) }
                    }
                    .frame(width: 190)
                }
            }

            if let source = activeSource {
                GroupBox("Ratings & Stars Sync") {
                    HStack(spacing: 12) {
                        Toggle("Push ratings & stars to server automatically", isOn: $model.settings.openSubsonicSyncStars)
                        Spacer()
                        Button {
                            Task { await syncStars(source: source) }
                        } label: {
                            if isSyncingStars { ProgressView().controlSize(.small) }
                            else { Label("Pull Starred Tracks", systemImage: "star.fill") }
                        }
                        .disabled(isSyncingStars)
                    }
                    .padding(4)
                }

                GroupBox("Export Active Playlist to \(source.name)") {
                    HStack(spacing: 8) {
                        TextField("New server playlist name", text: $exportName)
                            .textFieldStyle(.roundedBorder)
                        Button("Export (\(exportableCount))") {
                            Task { await exportPlaylist(source: source) }
                        }
                        .disabled(isExporting || exportableCount == 0 || exportName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(4)
                }

                HStack {
                    Text("Server Playlists").font(.headline)
                    Spacer()
                    Button { Task { await loadPlaylists(source: source) } } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(isLoading)
                }

                Group {
                    if isLoading {
                        ProgressView("Loading playlists from \(source.name)…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if playlists.isEmpty {
                        ContentUnavailableView("No Server Playlists", systemImage: "music.note.list",
                                               description: Text("No playlists were returned by \(source.name)."))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(playlists) { playlist in
                            HStack(spacing: 10) {
                                Image(systemName: "music.note.list").foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name).fontWeight(.medium)
                                    Text("\(playlist.songCount) tracks · \(playlist.duration.playbackTime)" + (playlist.owner.map { " · \($0)" } ?? ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Import") {
                                    Task {
                                        await model.importOpenSubsonicPlaylist(playlist, from: source, play: false, saveLocally: true)
                                        noticeMessage = "Imported “\(playlist.name)” into Macarok."
                                    }
                                }
                                Button("Play") {
                                    Task {
                                        await model.importOpenSubsonicPlaylist(playlist, from: source, play: true, saveLocally: false)
                                        dismiss()
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                        }
                        .listStyle(.inset)
                    }
                }
            } else {
                ContentUnavailableView("No OpenSubsonic Server", systemImage: "server.rack",
                                       description: Text("Connect an OpenSubsonic or Navidrome server in Sources first."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
            } else if let noticeMessage {
                Text(noticeMessage).font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 650, height: 560)
        .onAppear {
            if selectedSourceID.isEmpty, let first = model.openSubsonicSources.first {
                selectedSourceID = first.id
            }
        }
        .task(id: selectedSourceID) {
            if let source = activeSource { await loadPlaylists(source: source) }
        }
    }

    private func loadPlaylists(source: SourceRecord) async {
        isLoading = true; errorMessage = nil
        defer { isLoading = false }
        do {
            playlists = try await model.fetchOpenSubsonicPlaylists(source: source)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func syncStars(source: SourceRecord) async {
        isSyncingStars = true; errorMessage = nil; noticeMessage = nil
        defer { isSyncingStars = false }
        do {
            let count = try await model.pullOpenSubsonicStars(source: source)
            noticeMessage = count == 0 ? "All starred tracks on \(source.name) were already synced." : "Synced \(count) starred tracks from \(source.name)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func exportPlaylist(source: SourceRecord) async {
        isExporting = true; errorMessage = nil; noticeMessage = nil
        defer { isExporting = false }
        do {
            let count = try await model.exportActivePlaylistToOpenSubsonic(name: exportName, source: source)
            noticeMessage = "Exported “\(exportName)” (\(count) tracks) to \(source.name)."
            exportName = ""
            await loadPlaylists(source: source)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
