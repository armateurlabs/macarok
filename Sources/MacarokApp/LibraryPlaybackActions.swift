import MacarokCore
import SwiftUI

struct LibraryPlaybackActions: View {
    @Bindable var model: AppModel
    var addTitle = "Add to Active Playlist"
    let tracks: () -> [TrackRecord]

    var body: some View {
        Button { model.add(tracks(), play: true) } label: {
            Label("Play Now", systemImage: "play.fill")
        }
        Button(addTitle) { model.add(tracks()) }
        Button("Add After Current Track") { model.addAfterCurrent(tracks()) }
        Divider()
        SimilarityActions(model: model, tracks: tracks)
    }
}

struct AlbumMetadataAction: View {
    @Bindable var model: AppModel
    let album: AlbumRecord
    var body: some View {
        Divider()
        Button("Edit Album Metadata…") {
            if let track = model.tracksForAlbum(album).first { model.beginAlbumMetadataEditing(track) }
        }.disabled(album.tracks.isEmpty)
        if model.sourcesByID[album.sourceID]?.kind == .openSubsonic, let controller = model.podcastDownloads {
            Divider()
            Button("Download Album for Offline", systemImage: "arrow.down.circle") {
                controller.downloadAlbumForOffline(album)
            }.disabled(album.tracks.isEmpty)
            Button("Export Album Files…", systemImage: "square.and.arrow.down.on.square") {
                controller.exportAlbum(album)
            }.disabled(album.tracks.isEmpty)
        }
        if model.settings.ai.enabled {
            Button("Ask AI about Album…") { model.askAI(aboutAlbum: album) }
        }
    }
}
