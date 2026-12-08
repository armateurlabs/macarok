import MacarokCore
import MacarokMetadata
import SwiftUI

/// Online services, one row each like Sources: what they do, their state, and their own settings in a sheet.
struct ServicesSettingsView: View {
    @Bindable var model: AppModel
    @State private var editing: Service?
    @State private var hasAcoustIDKey = false

    enum Service: String, Identifiable {
        case lastFM, listenBrainz, youtube, acoustID
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Services").font(.headline)
                Spacer()
            }.padding(.horizontal, 20).frame(height: 48).background(.bar)
            Divider()
            if let scrobbling = model.scrobbling, let links = model.songLinks {
                Form {
                    Section("Accounts and Keys") {
                        row(symbol: "waveform", name: "Last.fm", purpose: "Scrobbling and similar tracks",
                            status: Self.lastFMStatus(scrobbling), configured: scrobbling.username != nil) { editing = .lastFM }
                        if let lb = model.listenBrainz {
                            row(symbol: "sparkles", name: "ListenBrainz", purpose: "Scrobbling (optional user token) and similar artists",
                                status: Self.listenBrainzStatus(lb), configured: lb.isConnected) { editing = .listenBrainz }
                        }
                        row(symbol: "play.rectangle", name: "YouTube", purpose: "Song videos in the YouTube tab",
                            status: links.hasAPIKey ? "Personal API key saved" : "No API key: MusicBrainz links and YouTube search",
                            configured: links.hasAPIKey) { editing = .youtube }
                        row(symbol: "waveform.badge.magnifyingglass", name: "AcoustID", purpose: "Audio fingerprint identification for local & Navidrome tracks (manual and AI)",
                            status: hasAcoustIDKey ? "Application client key saved in Keychain" : "Not set up (optional free client key)",
                            configured: hasAcoustIDKey) { editing = .acoustID }
                    }
                    Section {
                        info(symbol: "book", name: "Wikipedia", purpose: "Artist and album pages, links in shared songs")
                        info(symbol: "music.note.list", name: "MusicBrainz and Cover Art Archive", purpose: "Album details, artwork, and YouTube links")
                        info(symbol: "text.quote", name: "LRCLIB", purpose: "Lyrics")
                    } header: { Text("Without an Account") } footer: {
                        Text("These services need no setup. Macarok sends them only the artist, album, or title it looks up.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
                .task {
                    await scrobbling.start()
                    await model.listenBrainz?.start()
                    _ = await links.loadAPIKey()
                    hasAcoustIDKey = ((try? AcoustIDClientKeyStore.load()) ?? "").isEmpty == false
                }
                .sheet(item: $editing, onDismiss: {
                    hasAcoustIDKey = ((try? AcoustIDClientKeyStore.load()) ?? "").isEmpty == false
                }) { service in
                    ServiceSheet(
                        title: service == .lastFM ? "Last.fm" : service == .listenBrainz ? "ListenBrainz" : service == .acoustID ? "AcoustID" : "YouTube",
                        done: { editing = nil }
                    ) {
                        switch service {
                        case .lastFM: ScrobblingSettingsView(controller: scrobbling, sources: model.sources).frame(width: 560, height: 500)
                        case .listenBrainz:
                            if let lb = model.listenBrainz {
                                ListenBrainzSettingsView(controller: lb, sources: model.sources).frame(width: 540, height: 460)
                            }
                        case .youtube: Form { YouTubeSettingsSection(links: links) }.formStyle(.grouped).frame(width: 520, height: 330)
                        case .acoustID:
                            AcoustIDSettingsView(onKeyChanged: { hasAcoustIDKey = $0 })
                                .frame(width: 520, height: 300)
                        }
                    }
                }
            } else {
                ContentUnavailableView("Services", systemImage: "network", description: Text("Open a library to configure Last.fm, ListenBrainz, and YouTube."))
                    .frame(maxHeight: .infinity)
            }
        }
    }

    static func lastFMStatus(_ controller: ScrobblingController) -> String {
        if controller.needsReauthentication { return "Reconnect to keep scrobbling" }
        if let username = controller.username { return "Connected as \(username) · scrobbling \(controller.isEnabled ? "on" : "off")" }
        return controller.isConfigured ? "API key saved · not connected" : "Not set up"
    }

    static func listenBrainzStatus(_ controller: ListenBrainzController) -> String {
        if let username = controller.username { return "Connected as \(username) · scrobbling \(controller.isEnabled ? "on" : "off")" }
        return "Not set up (similar artists still work without an account)"
    }

    private func row(symbol: String, name: String, purpose: String, status: String, configured: Bool, configure: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Color.accentColor).frame(width: 25)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(name).fontWeight(.medium)
                    if configured { Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                }
                Text(purpose).font(.caption).foregroundStyle(.secondary)
                Text(status).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Configure…", action: configure)
        }
    }

    private func info(symbol: String, name: String, purpose: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary).frame(width: 25)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).fontWeight(.medium)
                Text(purpose).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

private struct ServiceSheet<Content: View>: View {
    let title: String
    let done: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack { Text(title).font(.headline); Spacer() }.padding(.horizontal, 20).frame(height: 44).background(.bar)
            Divider()
            content()
            Divider()
            HStack { Spacer(); Button("Done", action: done).keyboardShortcut(.defaultAction) }.padding(12)
        }
    }
}

private struct AcoustIDSettingsView: View {
    let onKeyChanged: (Bool) -> Void
    @State private var clientKey = ""
    @State private var hasStoredKey = false
    @State private var notice: String?

    var body: some View {
        Form {
            Section("AcoustID Audio Fingerprinting") {
                Text("Macarok computes audio fingerprints locally using Chromaprint (fpcalc) and sends only the fingerprint and duration to AcoustID. Your audio files and tags are never uploaded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    SecureField(
                        hasStoredKey ? "Client key saved in Keychain (enter to replace)" : "Enter AcoustID application client key",
                        text: $clientKey
                    )
                    Button("Save") {
                        do {
                            try AcoustIDClientKeyStore.save(clientKey)
                            let saved = !clientKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            hasStoredKey = saved
                            clientKey = ""
                            notice = saved ? "AcoustID client key saved to macOS Keychain." : "AcoustID client key removed."
                            onKeyChanged(saved)
                        } catch {
                            notice = error.localizedDescription
                        }
                    }
                    .disabled(clientKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if hasStoredKey {
                        Button("Remove", role: .destructive) {
                            do {
                                try AcoustIDClientKeyStore.delete()
                                hasStoredKey = false
                                notice = "AcoustID client key removed."
                                onKeyChanged(false)
                            } catch {
                                notice = error.localizedDescription
                            }
                        }
                    }
                }

                if let notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("Requires an AcoustID application client key (free).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Link("Get a Client Key…", destination: URL(string: "https://acoustid.org/new-application")!)
                        .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            hasStoredKey = ((try? AcoustIDClientKeyStore.load()) ?? "").isEmpty == false
        }
    }
}
