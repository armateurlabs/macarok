import AppKit
import MacarokAudio
import MacarokCore
import SwiftUI

struct CommandPaletteItem: Identifiable {
    enum Section: String {
        case actions = "Actions"
        case tracks = "Tracks"
        case albums = "Albums"
        case radio = "Internet Radio"
        case playlists = "Playlists"
        case presets = "Visualizer Presets"
        case ai = "AI Assistant"
    }

    let id: String
    let section: Section
    let title: String
    let subtitle: String?
    let symbol: String
    let badge: String?
    let shortcutHint: String?
    let perform: @MainActor () -> Void
}

/// Spotlight / Raycast-style universal launcher (`⌘K`) for instant playback, navigation,
/// library search, visualizer presets, audio output, and AI prompts.
struct CommandPaletteOverlay: View {
    @Bindable var model: AppModel
    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var searchFocused: Bool

    private var items: [CommandPaletteItem] {
        buildItems(matching: query)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.32)
                .ignoresSafeArea()
                .onTapGesture { close() }

            VStack(spacing: 0) {
                // Search header
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("Jump to song, album, radio, preset, action, or ask AI…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($searchFocused)
                        .onSubmit { executeSelected() }
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Text("ESC")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                Divider()

                let currentItems = items
                if currentItems.isEmpty {
                    ContentUnavailableView(
                        "No Matches",
                        systemImage: "magnifyingglass",
                        description: Text("Try searching for a track, album, visualizer preset, or action.")
                    )
                    .frame(height: 240)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(currentItems.enumerated()), id: \.element.id) { index, item in
                                    if index == 0 || currentItems[index - 1].section != item.section {
                                        Text(item.section.rawValue.uppercased())
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 12)
                                            .padding(.top, index == 0 ? 6 : 10)
                                            .padding(.bottom, 3)
                                    }
                                    paletteRow(item: item, isSelected: index == selectedIndex)
                                        .id(item.id)
                                        .onTapGesture {
                                            selectedIndex = index
                                            execute(item)
                                        }
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.bottom, 8)
                        }
                        .frame(maxHeight: 380)
                        .onChange(of: selectedIndex) { _, newIdx in
                            if currentItems.indices.contains(newIdx) {
                                proxy.scrollTo(currentItems[newIdx].id, anchor: .center)
                            }
                        }
                    }
                }

                Divider()

                // Footer hints
                HStack(spacing: 14) {
                    Label("↑↓ Navigate", systemImage: "arrow.up.arrow.down")
                    Label("↩ Run", systemImage: "return")
                    Spacer()
                    Text("\(currentItems.count) results")
                        .monospacedDigit()
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.03))
            }
            .frame(width: 600)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 32, y: 14)
            .padding(.top, 56)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            selectedIndex = 0
            searchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            let count = items.count
            if count > 0 { selectedIndex = (selectedIndex - 1 + count) % count }
            return .handled
        }
        .onKeyPress(.downArrow) {
            let count = items.count
            if count > 0 { selectedIndex = (selectedIndex + 1) % count }
            return .handled
        }
        .onKeyPress(.escape) {
            close()
            return .handled
        }
    }

    private func paletteRow(item: CommandPaletteItem, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol)
                .font(.system(size: 13.5))
                .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .lineLimit(1)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if let badge = item.badge {
                Text(badge)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(0.08)))
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
            }

            if let hint = item.shortcutHint {
                Text(hint)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor : Color.clear)
        )
        .contentShape(Rectangle())
    }

    private func executeSelected() {
        let currentItems = items
        guard currentItems.indices.contains(selectedIndex) else { return }
        execute(currentItems[selectedIndex])
    }

    private func execute(_ item: CommandPaletteItem) {
        close()
        item.perform()
    }

    private func close() {
        model.showsCommandPalette = false
    }

    // MARK: - Search & Command Catalog

    private func buildItems(matching rawQuery: String) -> [CommandPaletteItem] {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [CommandPaletteItem] = []

        // 1. Core Actions
        let actions = buildQuickActions()
        if q.isEmpty {
            results.append(contentsOf: actions.prefix(12))
            // Also show top 4 native/favorite visualizer presets right away for fast discovery
            let favSet = Set(model.settings.visualizer.favoritePresetIDs)
            let featuredPresets = (model.visualizer.allPresets.filter { favSet.contains($0.id) }
                                   + model.visualizer.nativePresets).prefix(4)
            for preset in featuredPresets {
                results.append(presetItem(preset))
            }
            return results
        }

        let matchedActions = actions.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || ($0.subtitle?.localizedCaseInsensitiveContains(q) ?? false)
        }
        results.append(contentsOf: matchedActions.prefix(8))

        // 2. Tracks
        let matchedTracks = model.tracks.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.album.localizedCaseInsensitiveContains(q)
        }.prefix(8)
        for track in matchedTracks {
            results.append(CommandPaletteItem(
                id: "track:\(track.id)",
                section: .tracks,
                title: track.title,
                subtitle: [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " — "),
                symbol: "music.note",
                badge: "Play",
                shortcutHint: nil
            ) {
                _ = model.replaceQueue(with: [track], name: track.title, play: true)
            })
        }

        // 3. Albums
        let matchedAlbums = model.albums.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
        }.prefix(6)
        for album in matchedAlbums {
            results.append(CommandPaletteItem(
                id: "album:\(album.sourceID):\(album.id)",
                section: .albums,
                title: album.title,
                subtitle: "\(album.artist) · \(album.tracks.count) tracks",
                symbol: "square.stack",
                badge: "Album",
                shortcutHint: nil
            ) {
                _ = model.replaceQueue(with: album.tracks, name: album.title, play: true)
            })
        }

        // 4. Radio Stations
        let matchedStations = model.radioStations.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.tags.localizedCaseInsensitiveContains(q)
                || $0.country.localizedCaseInsensitiveContains(q)
        }.prefix(5)
        for station in matchedStations {
            results.append(CommandPaletteItem(
                id: "radio:\(station.id)",
                section: .radio,
                title: station.name,
                subtitle: [station.country, station.tags].filter { !$0.isEmpty }.joined(separator: " · "),
                symbol: "antenna.radiowaves.left.and.right",
                badge: "Live",
                shortcutHint: nil
            ) {
                _ = model.replaceQueue(with: [station.track], name: station.name, play: true)
            })
        }

        // 5. Playlists & Smart Playlists
        for playlist in model.playlists where playlist.name.localizedCaseInsensitiveContains(q) {
            results.append(CommandPaletteItem(
                id: "pl:\(playlist.id)",
                section: .playlists,
                title: playlist.name,
                subtitle: "Saved Playlist",
                symbol: "music.note.list",
                badge: nil,
                shortcutHint: nil
            ) {
                model.loadSavedPlaylist(playlist)
            })
        }
        for smart in model.smartPlaylists where smart.name.localizedCaseInsensitiveContains(q) {
            results.append(CommandPaletteItem(
                id: "smart:\(smart.id)",
                section: .playlists,
                title: smart.name,
                subtitle: "Smart Playlist",
                symbol: "wand.and.stars",
                badge: "Smart",
                shortcutHint: nil
            ) {
                model.loadSmartPlaylist(smart, replace: true, play: true)
            })
        }

        // 6. Visualizer Presets (Native + 300 MilkDrop)
        let matchedPresets = model.visualizer.allPresets.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || ($0.subtitle?.localizedCaseInsensitiveContains(q) ?? false)
        }.prefix(8)
        for preset in matchedPresets {
            results.append(presetItem(preset))
        }

        // 7. Ask AI fallback
        if model.settings.ai.enabled {
            results.append(CommandPaletteItem(
                id: "ai:ask",
                section: .ai,
                title: "Ask AI: \"\(q)\"",
                subtitle: "Send prompt to Macarok AI Assistant",
                symbol: "sparkles",
                badge: "AI",
                shortcutHint: nil
            ) {
                model.showAIAssistant()
                model.aiAssistant.draftMessage = q
                model.aiAssistant.sendCurrentDraft(model: model)
            })
        }

        return results
    }

    private func presetItem(_ preset: VisualizerPreset) -> CommandPaletteItem {
        CommandPaletteItem(
            id: "vis:\(preset.id)",
            section: .presets,
            title: preset.name,
            subtitle: preset.subtitle,
            symbol: "sparkles.tv",
            badge: preset.engine == .milkdrop ? "MilkDrop" : "Native",
            shortcutHint: nil
        ) {
            model.selectCenterPage(.visualizations)
            model.visualizer.selectPreset(preset, on: model)
        }
    }

    private func buildQuickActions() -> [CommandPaletteItem] {
        var list: [CommandPaletteItem] = [
            CommandPaletteItem(
                id: "act:playPause", section: .actions,
                title: model.player.state == .playing ? "Pause Playback" : "Resume / Play",
                subtitle: model.currentTrack.map { "\($0.title) — \($0.artist)" } ?? "Toggle playback",
                symbol: model.player.state == .playing ? "pause.circle" : "play.circle",
                badge: nil, shortcutHint: model.localShortcut("playPause")?.description
            ) { model.togglePlayback() },

            CommandPaletteItem(
                id: "act:next", section: .actions,
                title: "Next Track", subtitle: "Skip forward in Active Playlist",
                symbol: "forward.end", badge: nil,
                shortcutHint: model.localShortcut("nextTrack")?.description
            ) { model.advance() },

            CommandPaletteItem(
                id: "act:prev", section: .actions,
                title: "Previous Track", subtitle: "Restart or go back one track",
                symbol: "backward.end", badge: nil,
                shortcutHint: model.localShortcut("previousTrack")?.description
            ) { model.previous() },

            CommandPaletteItem(
                id: "act:miniplayer", section: .actions,
                title: model.miniPlayer.isVisible ? "Hide Floating Mini-Player" : "Show Floating Mini-Player",
                subtitle: "Always-on-top compact player with live spectrum",
                symbol: "pip", badge: nil,
                shortcutHint: model.localShortcut("toggleMiniPlayer")?.description
            ) { model.miniPlayer.toggle(model: model) },

            CommandPaletteItem(
                id: "act:visualizations", section: .actions,
                title: "Open Visualizations", subtitle: "Hybrid Native 60 FPS + 300 MilkDrop presets",
                symbol: "sparkles.tv", badge: nil,
                shortcutHint: model.localShortcut("showVisualizations")?.description
            ) { model.selectCenterPage(.visualizations) },

            CommandPaletteItem(
                id: "act:vis-random", section: .actions,
                title: "Random Visualizer Preset", subtitle: "Pick a random Native or MilkDrop preset",
                symbol: "shuffle", badge: nil,
                shortcutHint: model.localShortcut("visualizerRandomPreset")?.description
            ) {
                model.selectCenterPage(.visualizations)
                model.visualizer.selectRandomPreset(on: model)
            },

            CommandPaletteItem(
                id: "act:vis-popout", section: .actions,
                title: model.visualizer.isPoppedOut ? "Close Visualizer Pop-Out" : "Open Visualizer Pop-Out Window",
                subtitle: "Detachable fullscreen visualizer window",
                symbol: "arrow.up.left.and.arrow.down.right", badge: nil,
                shortcutHint: model.localShortcut("visualizerTogglePopout")?.description
            ) { model.visualizer.togglePopoutWindow(model: model) },

            CommandPaletteItem(
                id: "act:equalizer", section: .actions,
                title: "Open 10-Band Equalizer", subtitle: model.settings.equalizer.isEnabled ? "Currently On" : "Currently Off",
                symbol: "slider.vertical.3", badge: nil,
                shortcutHint: model.localShortcut("toggleEqualizer")?.description
            ) { model.showsEqualizer = true },

            CommandPaletteItem(
                id: "act:mute", section: .actions,
                title: model.settings.volume <= 0.001 ? "Unmute Audio" : "Mute Audio",
                subtitle: "Volume \(Int((model.settings.volume * 100).rounded()))%",
                symbol: model.settings.volume <= 0.001 ? "speaker.wave.2" : "speaker.slash",
                badge: nil, shortcutHint: model.localShortcut("muteToggle")?.description
            ) { model.toggleMute() },

            CommandPaletteItem(
                id: "act:shuffle", section: .actions,
                title: "Shuffle Selected Library", subtitle: "Create a shuffled queue from the active library",
                symbol: "shuffle.circle", badge: nil,
                shortcutHint: model.localShortcut("shuffleLibrary")?.description
            ) { if !model.tracks.isEmpty { model.shuffle(model.displayedTracks) } },

            CommandPaletteItem(
                id: "act:repeat", section: .actions,
                title: "Cycle Repeat Mode", subtitle: "Current: \(model.settings.repeatMode.title)",
                symbol: model.settings.repeatMode.symbol, badge: nil,
                shortcutHint: model.localShortcut("cycleRepeat")?.description
            ) { model.cycleRepeat() },

            CommandPaletteItem(
                id: "act:stopAfter", section: .actions,
                title: "Toggle Stop After Current Track", subtitle: "Pause playback when this track ends",
                symbol: "stop.circle", badge: nil,
                shortcutHint: model.localShortcut("stopAfterCurrent")?.description
            ) { model.toggleStopAfterCurrentTrack() },

            CommandPaletteItem(
                id: "act:lanRemote", section: .actions,
                title: model.settings.lanRemoteEnabled ? "Disable LAN Web Remote" : "Enable LAN Web Remote (iPhone / QR)",
                subtitle: model.lanRemote.connectionURL ?? "Control Macarok from your phone on Wi-Fi",
                symbol: "iphone.radiowaves.left.and.right", badge: model.settings.lanRemoteEnabled ? "ON" : "OFF",
                shortcutHint: nil
            ) { model.settings.lanRemoteEnabled.toggle() },

            CommandPaletteItem(
                id: "act:sleep15", section: .actions,
                title: "Sleep Timer: 15 Minutes", subtitle: "Stop playback in 15 minutes",
                symbol: "moon.zzz", badge: nil, shortcutHint: nil
            ) { model.setSleepTimer(.minutes(15)) },

            CommandPaletteItem(
                id: "act:sleep30", section: .actions,
                title: "Sleep Timer: 30 Minutes", subtitle: "Stop playback in 30 minutes",
                symbol: "moon.zzz", badge: nil, shortcutHint: nil
            ) { model.setSleepTimer(.minutes(30)) },

            CommandPaletteItem(
                id: "act:sleepEnd", section: .actions,
                title: "Sleep Timer: End of Current Track", subtitle: "Stop playback when track finishes",
                symbol: "moon.zzz", badge: nil, shortcutHint: nil
            ) { model.setSleepTimer(.endOfTrack) },

            CommandPaletteItem(
                id: "act:sleepOff", section: .actions,
                title: "Cancel Sleep Timer", subtitle: "Turn off active sleep timer",
                symbol: "moon", badge: nil, shortcutHint: nil
            ) { model.cancelSleepTimer() },

            CommandPaletteItem(
                id: "act:home", section: .actions,
                title: "Go to Home", subtitle: "Center panel Home overview & stats",
                symbol: "house", badge: nil, shortcutHint: model.localShortcut("showHome")?.description
            ) { model.selectCenterPage(.home) },

            CommandPaletteItem(
                id: "act:playing", section: .actions,
                title: "Go to Playing", subtitle: "Now Playing context, lyrics, Wikipedia & YouTube",
                symbol: "music.note", badge: nil, shortcutHint: model.localShortcut("showPlaying")?.description
            ) { model.selectCenterPage(.playing) },

            CommandPaletteItem(
                id: "act:smartPlaylists", section: .actions,
                title: "Manage Smart Playlists…", subtitle: "Create or edit dynamic rule-based playlists",
                symbol: "wand.and.stars", badge: nil, shortcutHint: nil
            ) { model.showsSmartPlaylists = true },
        ]

        if model.settings.ai.enabled {
            list.append(CommandPaletteItem(
                id: "act:ai", section: .actions,
                title: "Open AI Assistant", subtitle: "Chat with Macarok AI Assistant",
                symbol: "sparkles", badge: nil,
                shortcutHint: model.localShortcut("showAIAssistant")?.description
            ) { model.showAIAssistant() })
        }

        // Dynamic audio output devices
        for device in model.availableAudioOutputDevices {
            let active = model.settings.audioOutputDeviceUID == device.id
            list.append(CommandPaletteItem(
                id: "out:\(device.id)", section: .actions,
                title: "Audio Output: \(device.name)",
                subtitle: active ? "Active output device" : "Switch audio output",
                symbol: "hifispeaker",
                badge: active ? "Active" : nil,
                shortcutHint: nil
            ) { model.selectAudioOutputDevice(device.id) })
        }

        return list
    }
}
