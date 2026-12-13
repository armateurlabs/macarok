import AppKit
import Foundation
import MacarokCore
import Observation

struct EpisodeDownloadProgress: Equatable {
    let received: Int64
    let expected: Int64?
    var fraction: Double? { expected.flatMap { $0 > 0 ? min(1, Double(received) / Double($0)) : nil } }
}

private final class DownloadProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -Double.infinity
    func accepts(received: Int64, expected: Int64?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - last >= 0.2 || expected == received else { return false }
        last = now; return true
    }
}

@MainActor private final class WeakDownloadController {
    weak var value: PodcastDownloadsController?
    init(_ value: PodcastDownloadsController) { self.value = value }
}

@MainActor @Observable
final class PodcastDownloadsController {
    let directory: URL
    private(set) var downloads: [String: PodcastDownload] = [:]
    private(set) var progress: [String: EpisodeDownloadProgress] = [:]
    private(set) var errors: [String: String] = [:]
    private(set) var isLoading = false
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let storage: PodcastDownloadStore
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var requests: [String: UUID] = [:]
    @ObservationIgnored private var taskSources: [String: String] = [:]

    init(model: AppModel, directory: URL) {
        self.model = model; self.directory = directory
        storage = PodcastDownloadStore(directory: directory)
    }

    func start() async {
        isLoading = true; defer { isLoading = false }
        do { downloads = Dictionary(uniqueKeysWithValues: try await storage.list().map { ($0.id, $0) }) }
        catch { model?.fail("Could not read podcast downloads", error.localizedDescription) }
    }

    static func key(_ track: TrackRecord) -> String { PodcastDownloadStore.key(sourceID: track.sourceID, trackID: track.id) }
    func localURL(for track: TrackRecord) -> URL? {
        downloads[Self.key(track)].map { directory.appendingPathComponent($0.filename) }
    }
    func isDownloading(_ track: TrackRecord) -> Bool { progress[Self.key(track)] != nil }

    func download(_ track: TrackRecord) {
        let key = Self.key(track)
        guard tasks[key] == nil, downloads[key] == nil,
              let model, let source = model.sources.first(where: { $0.id == track.sourceID }), model.supportsDownloads(track) else { return }
        let id = UUID(); requests[key] = id; taskSources[key] = source.id
        errors[key] = nil; progress[key] = EpisodeDownloadProgress(received: 0, expected: nil)
        let transport = model.transport(for: source), gate = DownloadProgressGate(), storage = storage
        let receiver = WeakDownloadController(self)
        let preferredExt = Self.preferredFileExtension(for: track)
        // Offline copies are not urgent: they run below playback, which may be streaming from the same server.
        tasks[key] = Task(priority: .utility) { [weak self] in
            do {
                let record: PodcastDownload
                if source.kind == .openSubsonic, let remoteID = track.remoteID {
                    let client = try await model.subsonicClient(source)
                    let primaryURL = try client.downloadURL(songID: remoteID)
                    let fallbackURL = try client.streamURL(songID: remoteID)
                    let reportProgress: @Sendable (Int64, Int64?) -> Void = { received, expected in
                        guard gate.accepts(received: received, expected: expected) else { return }
                        Task { @MainActor in
                            guard let self = receiver.value, self.requests[key] == id else { return }
                            let next = EpisodeDownloadProgress(received: received, expected: expected)
                            if self.progress[key] != next { self.progress[key] = next }
                        }
                    }
                    do {
                        record = try await storage.download(track: track, transport: transport, remoteURL: primaryURL, preferredExtension: preferredExt, progress: reportProgress)
                    } catch {
                        try Task.checkCancellation()
                        record = try await storage.download(track: track, transport: transport, remoteURL: fallbackURL, preferredExtension: preferredExt, progress: reportProgress)
                    }
                } else {
                    record = try await storage.download(track: track, transport: transport, preferredExtension: preferredExt) { received, expected in
                        guard gate.accepts(received: received, expected: expected) else { return }
                        Task { @MainActor in
                            guard let self = receiver.value, self.requests[key] == id else { return }
                            let next = EpisodeDownloadProgress(received: received, expected: expected)
                            if self.progress[key] != next { self.progress[key] = next }
                        }
                    }
                }
                guard let self, self.requests[key] == id else { return }
                self.downloads[key] = record
                self.model?.status = "Downloaded \"\(track.title)\" for offline playback."
            } catch is CancellationError { }
            catch {
                guard let self, self.requests[key] == id else { return }
                if !Task.isCancelled {
                    self.errors[key] = error.localizedDescription
                    self.model?.fail("Download failed", error.localizedDescription)
                }
            }
            guard let self, self.requests[key] == id else { return }
            self.progress[key] = nil; self.tasks[key] = nil; self.requests[key] = nil; self.taskSources[key] = nil
        }
    }

    func downloadAlbumForOffline(_ album: AlbumRecord) {
        guard let model else { return }
        let tracks = model.tracksForAlbum(album)
        var queued = 0
        for track in tracks where model.supportsDownloads(track) && localURL(for: track) == nil && !isDownloading(track) {
            download(track)
            queued += 1
        }
        if queued > 0 {
            model.status = "Downloading \(queued) track\(queued == 1 ? "" : "s") from \"\(album.title)\" for offline playback…"
        } else {
            model.status = "\"\(album.title)\" is already downloaded for offline playback."
        }
    }

    /// Exports a track copy to a user-chosen file path (ideal for sharing). Reuses any local offline copy if present.
    func exportTrack(_ track: TrackRecord) {
        guard let model, let source = model.sources.first(where: { $0.id == track.sourceID }) else { return }
        let ext = Self.preferredFileExtension(for: track) ?? "audio"
        let baseName = Self.sanitizedFilename([track.artist, track.title].filter { !$0.isEmpty }.joined(separator: " - "))
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(baseName.isEmpty ? "track" : baseName).\(ext)"
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.copyOrDownloadTrack(track, source: source, to: destination)
                model.status = "Exported \"\(track.title)\" to \(destination.lastPathComponent)."
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                model.fail("Could not export \"\(track.title)\"", error.localizedDescription)
            }
        }
    }

    /// Exports an entire album to a user-chosen folder (`Artist - Album/01 - Title.ext`) for sharing.
    func exportAlbum(_ album: AlbumRecord) {
        guard let model else { return }
        let tracks = model.tracksForAlbum(album)
        guard !tracks.isEmpty, let first = tracks.first,
              let source = model.sources.first(where: { $0.id == first.sourceID }) else { return }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export Album Here"
        guard panel.runModal() == .OK, let rootFolder = panel.url else { return }

        let folderName = Self.sanitizedFilename([album.artist, album.title].filter { !$0.isEmpty }.joined(separator: " - "))
        let targetDir = rootFolder.appendingPathComponent(folderName.isEmpty ? "Album" : folderName, isDirectory: true)

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                for (index, track) in tracks.enumerated() {
                    model.status = "Exporting \"\(album.title)\" (\(index + 1)/\(tracks.count)): \(track.title)…"
                    let ext = Self.preferredFileExtension(for: track) ?? "audio"
                    let num = track.trackNumber ?? (index + 1)
                    let titlePart = Self.sanitizedFilename(track.title)
                    let fileName = String(format: "%02d - %@.%@", num, titlePart.isEmpty ? "Track" : titlePart, ext)
                    let fileURL = targetDir.appendingPathComponent(fileName)
                    try await self.copyOrDownloadTrack(track, source: source, to: fileURL)
                }
                model.status = "Exported \(tracks.count) tracks from \"\(album.title)\"."
                NSWorkspace.shared.activateFileViewerSelecting([targetDir])
            } catch {
                model.fail("Could not export album \"\(album.title)\"", error.localizedDescription)
            }
        }
    }

    private func copyOrDownloadTrack(_ track: TrackRecord, source: SourceRecord, to destination: URL) async throws {
        // Fast path: if already downloaded for offline playback, copy straight from disk.
        if let existing = localURL(for: track), FileManager.default.isReadableFile(atPath: existing.path) {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: existing, to: destination)
            return
        }

        guard let model else { throw AppFailure.missingSource }
        let transport = model.transport(for: source)
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: staging) }

        if source.kind == .openSubsonic, let remoteID = track.remoteID {
            let client = try await model.subsonicClient(source)
            let primaryURL = try client.downloadURL(songID: remoteID)
            let fallbackURL = try client.streamURL(songID: remoteID)
            do {
                _ = try await transport.download(from: primaryURL, to: staging)
            } catch {
                try Task.checkCancellation()
                _ = try await transport.download(from: fallbackURL, to: staging)
            }
        } else if let remoteURL = track.url {
            _ = try await transport.download(from: remoteURL, to: staging)
        } else {
            throw AppFailure.missingFile
        }

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: staging, to: destination)
    }

    static func preferredFileExtension(for track: TrackRecord) -> String? {
        let allowed = Set(["mp3", "m4a", "m4b", "mp4", "aac", "ogg", "opus", "flac", "wav", "aiff", "aif", "wv", "alac"])
        let fmt = track.format.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if allowed.contains(fmt) { return fmt }
        if fmt == "mpeg" || fmt == "mp3" { return "mp3" }
        if let urlExt = track.url?.pathExtension.lowercased(), allowed.contains(urlExt) { return urlExt }
        return nil
    }

    static func sanitizedFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return String(cleaned.prefix(120))
    }

    func cancel(_ track: TrackRecord) { cancel(key: Self.key(track)) }
    private func cancel(key: String) {
        tasks[key]?.cancel()
    }
    func cancel(sourceIDs: Set<String>) {
        for key in Array(taskSources.keys) where taskSources[key].map(sourceIDs.contains) == true { cancel(key: key) }
    }
    func cancelAll() { for key in Array(tasks.keys) { cancel(key: key) } }

    func reveal(_ download: PodcastDownload) {
        Task {
            if let url = await storage.file(for: download) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            else { downloads[download.id] = nil; model?.status = "The downloaded episode is no longer on disk. Download it again to keep a local copy." }
        }
    }
    func openFolder() {
        Task {
            do { _ = try await storage.list(); NSWorkspace.shared.open(directory) }
            catch { model?.fail("Could not open downloads", error.localizedDescription) }
        }
    }
    func remove(_ download: PodcastDownload) {
        guard canRemove(download) else { return }
        Task {
            do { try await storage.remove(id: download.id); downloads[download.id] = nil }
            catch { model?.fail("Could not remove download", error.localizedDescription) }
        }
    }
    func canRemove(_ download: PodcastDownload) -> Bool {
        guard let model, let current = model.currentTrack,
              current.id == download.trackID && current.sourceID == download.sourceID else { return true }
        return [.stopped, .failed].contains(model.player.state)
    }
}
