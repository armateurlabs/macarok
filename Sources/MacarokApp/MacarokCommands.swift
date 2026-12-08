import AppKit
import KeyboardShortcuts
import MacarokAudio
import MacarokCore
import SwiftUI
import UniformTypeIdentifiers

struct MacarokCommands: Commands {
    @Bindable var model: AppModel
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            AboutMenuButton(model: model)
            Button("Check for Updates…") { model.updates.checkForUpdates() }.disabled(!model.updates.canCheckForUpdates)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(model.queueUndoPresentation.undoTitle) { model.queueUndoPresentation.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.queueUndoPresentation.canUndo)
            Button(model.queueUndoPresentation.redoTitle) { model.queueUndoPresentation.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.queueUndoPresentation.canRedo)
        }
        CommandGroup(replacing: .newItem) {
            Button("Add Music Folder…", action: model.pickFolder).keyboardShortcut("o")
            Button("Connect a Source…") { model.presentAddSource(from: .mainWindow) }.keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("Import Playlist…") { choosePlaylist() }
            Button("Save Active Playlist…", action: model.savePlaylist).keyboardShortcut("s")
            Button("Export Active Playlist…", action: model.exportPlaylist).disabled(model.queue.isEmpty)
            Divider()
            Button("Import Podcasts (OPML)…") { model.choosePodcastsOPMLToImport() }
            Button("Export Podcasts (OPML)…") { model.exportPodcastsOPML() }
                .disabled(!model.sources.contains { $0.kind == .podcasts })
        }
        CommandMenu("Playback") {
            Button("Play / Pause", action: model.togglePlayback).keyboardShortcut(model.menuShortcut("playPause"))
            Button("Previous Track", action: model.previous).keyboardShortcut(model.menuShortcut("previousTrack"))
            Button("Next Track") { model.advance() }.keyboardShortcut(model.menuShortcut("nextTrack"))
            // ⌥← / ⌥→ are handled by the arrow monitor, so text fields keep moving by word.
            Button("Previous Chapter") { model.seekChapter(forward: false) }.disabled(!model.canSeekChapters)
            Button("Next Chapter") { model.seekChapter(forward: true) }.disabled(!model.canSeekChapters)
            Divider()
            Button("Volume Up") { model.adjustVolume(by: 0.08) }.keyboardShortcut(model.menuShortcut("volumeUp"))
            Button("Volume Down") { model.adjustVolume(by: -0.08) }.keyboardShortcut(model.menuShortcut("volumeDown"))
            Button(model.settings.volume <= 0.001 ? "Unmute" : "Mute") { model.toggleMute() }.keyboardShortcut(model.menuShortcut("muteToggle"))
            Divider()
            Button("Shuffle Selected Library") { model.shuffle(model.displayedTracks) }.keyboardShortcut(model.menuShortcut("shuffleLibrary")).disabled(model.tracks.isEmpty)
            Picker("Repeat", selection: $model.settings.repeatMode) {
                Text("None").tag(RepeatMode.none)
                Text("Playlist").tag(RepeatMode.playlist)
                Text("Track").tag(RepeatMode.track)
            }
            Toggle("Stop After Current Track", isOn: Binding(
                get: { model.currentQueueID != nil && model.stopAfterQueueID == model.currentQueueID },
                set: { _ in model.toggleStopAfterCurrentTrack() }
            )).keyboardShortcut(model.menuShortcut("stopAfterCurrent")).disabled(model.currentQueueID == nil)
            Menu("Playback Speed") {
                ForEach(AppModel.playbackSpeedPresets, id: \.self) { rate in
                    Button {
                        model.activePlaybackRate = rate
                    } label: {
                        if abs(model.activePlaybackRate - rate) < 0.01 {
                            Label(String(format: "%.2g×", rate), systemImage: "checkmark")
                        } else {
                            Text(String(format: "%.2g×", rate))
                        }
                    }
                }
            }.disabled(model.currentIsRadio)
            Menu("Sleep Timer") {
                Button("Off") { model.cancelSleepTimer() }
                Divider()
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Button("\(minutes) Minutes") { model.setSleepTimer(.minutes(minutes)) }
                }
                Divider()
                Button("End of Current Track") { model.setSleepTimer(.endOfTrack) }
                Button("End of Current Album") { model.setSleepTimer(.endOfAlbum) }
            }
            Divider()
            Button("Equalizer…") { model.showsEqualizer = true }.keyboardShortcut(model.menuShortcut("toggleEqualizer"))
            Picker("ReplayGain", selection: $model.settings.replayGainMode) {
                ForEach(ReplayGainMode.allCases) { Text($0.title).tag($0) }
            }
            Menu("Audio Output") {
                Button {
                    model.selectAudioOutputDevice(nil)
                } label: {
                    if model.settings.audioOutputDeviceUID == nil {
                        Label("System Default", systemImage: "checkmark")
                    } else {
                        Text("System Default")
                    }
                }
                if !model.availableAudioOutputDevices.isEmpty { Divider() }
                ForEach(model.availableAudioOutputDevices) { device in
                    Button {
                        model.selectAudioOutputDevice(device.id)
                    } label: {
                        if model.settings.audioOutputDeviceUID == device.id {
                            Label(device.name, systemImage: "checkmark")
                        } else {
                            Text(device.name)
                        }
                    }
                }
                Divider()
                Button("Refresh Devices") { model.refreshAudioOutputDevices() }
            }
            Divider()
            Button("Clear Active Playlist", action: model.clearQueue).keyboardShortcut(model.menuShortcut("clearPlaylist")).disabled(model.queue.isEmpty)
        }
        CommandMenu("Library") {
            Button("Search Library") { NotificationCenter.default.post(name: .macarokFocusSearch, object: nil) }.keyboardShortcut(model.menuShortcut("search"))
            Button("Show Current Track", action: model.showCurrentTrack).keyboardShortcut(model.menuShortcut("showCurrentTrack"))
            Button(model.isStoppingRefresh ? "Stopping Refresh…" : model.isRefreshing ? "Stop Refresh" : model.isAllSources ? "Refresh All Sources" : "Refresh Source", action: model.toggleRefresh)
                .keyboardShortcut(model.menuShortcut("refreshSource")).disabled(model.sources.isEmpty || model.isStoppingRefresh)
            ServerScanMenuItems(model: model)
            Divider()
            Button("Home") { model.selectLibraryView(.home) }.keyboardShortcut("1")
            Button("Artists") { model.selectLibraryView(.artists) }.keyboardShortcut("2")
            Button("Albums") { model.selectLibraryView(.albums) }.keyboardShortcut("3")
            Button("Years") { model.selectLibraryView(.years) }.keyboardShortcut("4")
            Button("Folders") { model.selectLibraryView(.folders) }.keyboardShortcut("5")
            Button("Tags") { model.selectLibraryView(.tags) }.keyboardShortcut("6")
            Divider()
            Menu("Saved Playlists") {
                if model.playlists.isEmpty { Text("No saved playlists") }
                ForEach(model.playlists) { playlist in Button(playlist.name) { model.loadSavedPlaylist(playlist) } }
            }
            Menu("Smart Playlists") {
                Button("Manage Smart Playlists…") { model.showsSmartPlaylists = true }
                if !model.smartPlaylists.isEmpty {
                    Divider()
                    ForEach(model.smartPlaylists) { playlist in
                        Button(playlist.name) { model.loadSmartPlaylist(playlist, replace: true, play: true) }
                    }
                }
            }
            if !model.openSubsonicSources.isEmpty {
                Button("OpenSubsonic Playlists & Stars…") { model.showsOpenSubsonicSync = true }
            }
        }
        CommandMenu("Track") {
            Button("Add to Active Playlist") { if let track = model.selectedTrack { model.add([track]) } }.keyboardShortcut(model.menuShortcut("addToPlaylist")).disabled(model.selectedTrack == nil)
            Button("Edit Song Metadata…") { model.beginMetadataEditing(model.selectedTrack) }.keyboardShortcut("i").disabled(model.selectedTrack == nil || model.isRadioTrack(model.selectedTrack) || model.isPodcastTrack(model.selectedTrack))
            Button("Edit Album Metadata…") { model.beginAlbumMetadataEditing(model.selectedTrack) }.disabled(model.selectedTrack == nil || model.isRadioTrack(model.selectedTrack) || model.isPodcastTrack(model.selectedTrack))
            Button("Choose Artwork…") { model.beginArtworkEditing(model.selectedTrack) }.keyboardShortcut("i", modifiers: [.command, .shift]).disabled(model.selectedTrack == nil)
            if model.settings.ai.enabled {
                Divider()
                Button("Ask AI about Track…") { if let track = model.selectedTrack { model.askAI(about: track) } }.disabled(model.selectedTrack == nil)
            }
        }
        CommandMenu("View") {
            Button("Command Palette…") { model.showsCommandPalette.toggle() }
                .keyboardShortcut(model.menuShortcut("commandPalette"))
            Button(model.miniPlayer.isVisible ? "Hide Floating Mini-Player" : "Show Floating Mini-Player") {
                model.miniPlayer.toggle(model: model)
            }
            .keyboardShortcut(model.menuShortcut("toggleMiniPlayer"))
            Divider()
            Button(model.settings.showLibraryPanel ? "Hide Library" : "Show Library") {
                model.settings.showLibraryPanel.toggle()
            }
            .keyboardShortcut(model.menuShortcut("toggleLibraryPanel"))
            if model.settings.ai.enabled {
                Button(model.settings.showAIChatListPanel ? "Hide AI Conversations" : "Show AI Conversations") {
                    model.settings.showAIChatListPanel.toggle()
                }
                .keyboardShortcut(model.menuShortcut("toggleAIChatPanel"))
            }
            Button(model.settings.showPlaylistPanel ? "Hide Active Playlist" : "Show Active Playlist") {
                model.settings.showPlaylistPanel.toggle()
            }
            .keyboardShortcut(model.menuShortcut("togglePlaylistPanel"))
            Divider()
            Button("Home") { model.selectCenterPage(.home) }
                .keyboardShortcut(model.menuShortcut("showHome"))
            Button("Playing") { model.selectCenterPage(.playing) }
                .keyboardShortcut(model.menuShortcut("showPlaying"))
            if model.settings.ai.enabled {
                Button("AI Assistant") { model.showAIAssistant() }
                    .keyboardShortcut(model.menuShortcut("showAIAssistant"))
            }
            Button("Visualizations") { model.selectCenterPage(.visualizations) }
                .keyboardShortcut(model.menuShortcut("showVisualizations"))
            Divider()
            Menu("Visualizations") {
                Button("Previous Preset") { model.visualizer.selectPreviousPreset(on: model, scope: .all) }
                    .keyboardShortcut(model.menuShortcut("visualizerPreviousPreset"))
                Button("Next Preset") { model.visualizer.selectNextPreset(on: model, scope: .all) }
                    .keyboardShortcut(model.menuShortcut("visualizerNextPreset"))
                Button("Random Preset") { model.visualizer.selectRandomPreset(on: model) }
                    .keyboardShortcut(model.menuShortcut("visualizerRandomPreset"))
                Divider()
                Button("Favorite Current Preset") {
                    model.visualizer.toggleFavorite(model.settings.visualizer.selectedPresetID, on: model)
                }
                .keyboardShortcut(model.menuShortcut("visualizerToggleFavorite"))
                Toggle("Auto-Cycle Presets", isOn: $model.settings.visualizer.autoCycleEnabled)
                    .keyboardShortcut(model.menuShortcut("visualizerToggleAutoCycle"))
                Button(model.visualizer.isPoppedOut ? "Close Pop-Out Window" : "Pop-Out Window") {
                    model.visualizer.togglePopoutWindow(model: model)
                }
                .keyboardShortcut(model.menuShortcut("visualizerTogglePopout"))
            }
        }
        CommandGroup(replacing: .help) {
            Button("Playback Diagnostics…") { model.playbackDiagnostics.showWindow(appearance: model.settings.appearance.colorScheme) }
        }
    }

    private func choosePlaylist() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["m3u", "m3u8", "pls"].compactMap { UTType(filenameExtension: $0) }
        panel.prompt = "Import Playlist"
        if panel.runModal() == .OK, let url = panel.url { model.importPlaylist(url) }
    }
}

extension AppModel {
    func localShortcut(_ name: String) -> KeyboardShortcuts.Shortcut? {
        if let data = settings.localShortcuts[name] { return (try? JSONDecoder().decode(KeyboardShortcuts.Shortcut?.self, from: data)) ?? nil }
        return LocalShortcutAction(rawValue: name)?.defaultShortcut
    }

    func menuShortcut(_ name: String) -> KeyboardShortcut? {
        guard let shortcut = localShortcut(name), !shortcut.modifiers.isEmpty else { return nil }
        return shortcut.toSwiftUI
    }

    func performLocalShortcut(_ name: String) {
        guard let action = LocalShortcutAction(rawValue: name) else { return }
        switch action {
        case .playPause: togglePlayback()
        case .previousTrack: previous()
        case .nextTrack: advance()
        case .volumeUp: adjustVolume(by: 0.08)
        case .volumeDown: adjustVolume(by: -0.08)
        case .muteToggle: toggleMute()
        case .cycleRepeat: cycleRepeat()
        case .shuffleLibrary: if !tracks.isEmpty { shuffle(displayedTracks) }
        case .stopAfterCurrent: if currentQueueID != nil { toggleStopAfterCurrentTrack() }
        case .toggleEqualizer: showsEqualizer.toggle()

        case .commandPalette: showsCommandPalette.toggle()
        case .toggleMiniPlayer: miniPlayer.toggle(model: self)
        case .showHome: selectCenterPage(.home)
        case .showPlaying: selectCenterPage(.playing)
        case .showAIAssistant: showAIAssistant()
        case .showVisualizations: selectCenterPage(.visualizations)
        case .toggleLibraryPanel: settings.showLibraryPanel.toggle()
        case .toggleAIChatPanel: if settings.ai.enabled { settings.showAIChatListPanel.toggle() }
        case .togglePlaylistPanel: settings.showPlaylistPanel.toggle()

        case .search: NotificationCenter.default.post(name: .macarokFocusSearch, object: nil)
        case .showCurrentTrack: showCurrentTrack()
        case .addToPlaylist: if let track = selectedTrack { add([track]) }
        case .refreshSource: if !sources.isEmpty && !isStoppingRefresh { toggleRefresh() }
        case .clearPlaylist: if !queue.isEmpty { clearQueue() }

        case .visualizerPreviousPreset: visualizer.selectPreviousPreset(on: self, scope: .all)
        case .visualizerNextPreset: visualizer.selectNextPreset(on: self, scope: .all)
        case .visualizerRandomPreset: visualizer.selectRandomPreset(on: self)
        case .visualizerToggleFavorite: visualizer.toggleFavorite(settings.visualizer.selectedPresetID, on: self)
        case .visualizerToggleAutoCycle: settings.visualizer.autoCycleEnabled.toggle()
        case .visualizerTogglePopout: visualizer.togglePopoutWindow(model: self)
        }
    }
}

/// "About Macarok" shows Settings › About instead of the standard panel.
private struct AboutMenuButton: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Button("About Macarok") {
            model.requestedSettingsTab = .about
            openSettings()
        }
    }
}
