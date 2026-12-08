import Foundation
import SwiftUI
import KeyboardShortcuts
import MacarokAI
import MacarokAudio
import MacarokCore

enum Appearance: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var colorScheme: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }

    func isEffectivelyDark(systemColorScheme: ColorScheme) -> Bool {
        self == .dark || (self == .system && systemColorScheme == .dark)
    }

    func toggled(systemColorScheme: ColorScheme) -> Appearance {
        isEffectivelyDark(systemColorScheme: systemColorScheme) ? .light : .dark
    }
}

enum RepeatMode: String, Codable, CaseIterable {
    case none, playlist, track
    var next: Self { self == .none ? .playlist : self == .playlist ? .track : .none }
    var title: String { rawValue.capitalized }
    var symbol: String { self == .track ? "repeat.1" : "repeat" }
}

enum LibraryView: String, CaseIterable, Identifiable {
    case home, artists, albums, years, folders, tags, podcasts
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .home: "house"; case .artists: "person.2"; case .albums: "square.stack"; case .years: "calendar"
        case .folders: "folder"; case .tags: "tag"; case .podcasts: "waveform"
        }
    }
}

enum ContextPage { case home, track, album, artist, folder, ai }

enum PodcastHubMode: String, CaseIterable, Identifiable {
    case browse, subscribed
    var id: String { rawValue }
    var title: String { self == .browse ? "Browse" : "Subscribed" }
}

enum CenterPage: String, CaseIterable, Identifiable {
    case home, playing, ai
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "Home"
        case .playing: "Playing"
        case .ai: "AI Assistant"
        }
    }
}

enum HomeFilter: String, CaseIterable, Identifiable {
    case all, recentlyAdded, recentlyPlayed, mostPlayed, stats
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .recentlyAdded: "Recently added"
        case .recentlyPlayed: "Recently played"
        case .mostPlayed: "Most played"
        case .stats: "Stats"
        }
    }
}

enum ContextMode: String, Codable, CaseIterable, Identifiable {
    case context, lyrics, wikipedia, youtube, editMetadata, editAlbumMetadata
    var id: String { rawValue }
    var title: String {
        switch self { case .youtube: "YouTube"; case .editMetadata: "Edit song metadata"; case .editAlbumMetadata: "Edit album metadata"; default: rawValue.capitalized }
    }
}

enum AddSourcePresenter: String, Identifiable {
    case mainWindow, settings
    var id: String { rawValue }
}

enum TrackDoubleClickAction: String, Codable, CaseIterable, Identifiable {
    case append, afterCurrent, playNow
    var id: String { rawValue }
    var title: String {
        switch self { case .append: "Add to Playlist"; case .afterCurrent: "Add After Current Track"; case .playNow: "Play Now" }
    }
}

enum PlayingAutoSwitchMode: String, Codable, CaseIterable, Identifiable {
    case manualTrackStart, oncePerLaunch, playbackSessionStart
    var id: String { rawValue }
    var title: String {
        switch self {
        case .manualTrackStart: "Every manually started track"
        case .oncePerLaunch: "First playback after app launch"
        case .playbackSessionStart: "First playback after Stop or playlist end"
        }
    }
}

struct AppPreferences: Codable {
    var appearance: Appearance = .system
    var showMenuBar = false
    var repeatMode: RepeatMode = .none
    var trackDoubleClickAction: TrackDoubleClickAction = .append
    var playingAutoSwitchMode: PlayingAutoSwitchMode = .manualTrackStart
    var doubleClickPlays: Bool {
        get { trackDoubleClickAction == .playNow }
        set { trackDoubleClickAction = newValue ? .playNow : .append }
    }
    var customBuffer = false
    var bufferSeconds: Double = 20
    var volume: Double = 0.75
    var localShortcuts: [String: Data] = [:]
    var librarySortOrder = LibrarySortOrder()
    var playlistAlbumGroups = true
    var playlistShowsSources = true
    var similarMixFollow: SimilarMixFollow = .blend
    var archiveQuality: ArchiveAudioQuality = .high
    /// Seconds between automatic podcast feed refreshes; 0 turns them off.
    var podcastRefreshInterval: TimeInterval = 3600
    var replayGainMode: ReplayGainMode = .off
    var replayGainPreamp: Float = 0
    var equalizer = AudioEqualizerState()
    var customEqualizerPresets: [AudioEqualizerPreset] = []
    var musicPlaybackRate: Double = 1.0
    var spokenPlaybackRate: Double = 1.0
    var audioOutputDeviceUID: String? = nil
    var openSubsonicSyncStars = false
    var showLibraryPanel = true
    var showPlaylistPanel = true
    var showAIChatListPanel = true
    var hasCompletedOnboarding = false
    var ai = AIConfiguration()
    var buffer: Double? { customBuffer ? min(120, max(1, bufferSeconds)) : nil }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case appearance, showMenuBar, repeatMode, trackDoubleClickAction, doubleClickPlays, playingAutoSwitchMode, customBuffer, bufferSeconds, volume, localShortcuts, librarySortOrder
        // Renamed when album groups became the default, so unreleased builds' saved Off does not persist.
        case playlistAlbumGroups = "showPlaylistAlbumGroups"
        case playlistShowsSources = "showPlaylistSources"
        case similarMixFollow, archiveQuality, podcastRefreshInterval
        case replayGainMode, replayGainPreamp, equalizer, customEqualizerPresets
        case musicPlaybackRate, spokenPlaybackRate, audioOutputDeviceUID, openSubsonicSyncStars
        case showLibraryPanel, showPlaylistPanel, showAIChatListPanel, hasCompletedOnboarding, ai
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        appearance = try values.decodeIfPresent(Appearance.self, forKey: .appearance) ?? .system
        showMenuBar = try values.decodeIfPresent(Bool.self, forKey: .showMenuBar) ?? false
        repeatMode = try values.decodeIfPresent(RepeatMode.self, forKey: .repeatMode) ?? .none
        trackDoubleClickAction = try values.decodeIfPresent(TrackDoubleClickAction.self, forKey: .trackDoubleClickAction)
            ?? ((try values.decodeIfPresent(Bool.self, forKey: .doubleClickPlays) ?? false) ? .playNow : .append)
        playingAutoSwitchMode = (try? values.decodeIfPresent(String.self, forKey: .playingAutoSwitchMode))
            .flatMap(PlayingAutoSwitchMode.init(rawValue:)) ?? .manualTrackStart
        customBuffer = try values.decodeIfPresent(Bool.self, forKey: .customBuffer) ?? false
        bufferSeconds = try values.decodeIfPresent(Double.self, forKey: .bufferSeconds) ?? 20
        volume = try values.decodeIfPresent(Double.self, forKey: .volume) ?? 0.75
        localShortcuts = try values.decodeIfPresent([String: Data].self, forKey: .localShortcuts) ?? [:]
        librarySortOrder = (try? values.decodeIfPresent(LibrarySortOrder.self, forKey: .librarySortOrder)) ?? LibrarySortOrder()
        playlistAlbumGroups = (try? values.decodeIfPresent(Bool.self, forKey: .playlistAlbumGroups)) ?? true
        playlistShowsSources = (try? values.decodeIfPresent(Bool.self, forKey: .playlistShowsSources)) ?? true
        similarMixFollow = (try? values.decodeIfPresent(SimilarMixFollow.self, forKey: .similarMixFollow)) ?? .blend
        archiveQuality = (try? values.decodeIfPresent(ArchiveAudioQuality.self, forKey: .archiveQuality)) ?? .high
        podcastRefreshInterval = max(0, (try? values.decodeIfPresent(TimeInterval.self, forKey: .podcastRefreshInterval)) ?? 3600)
        replayGainMode = (try? values.decodeIfPresent(ReplayGainMode.self, forKey: .replayGainMode)) ?? .off
        replayGainPreamp = min(12, max(-12, (try? values.decodeIfPresent(Float.self, forKey: .replayGainPreamp)) ?? 0))
        equalizer = (try? values.decodeIfPresent(AudioEqualizerState.self, forKey: .equalizer)) ?? AudioEqualizerState()
        customEqualizerPresets = (try? values.decodeIfPresent([AudioEqualizerPreset].self, forKey: .customEqualizerPresets)) ?? []
        musicPlaybackRate = min(3.0, max(0.5, (try? values.decodeIfPresent(Double.self, forKey: .musicPlaybackRate)) ?? 1.0))
        spokenPlaybackRate = min(3.0, max(0.5, (try? values.decodeIfPresent(Double.self, forKey: .spokenPlaybackRate)) ?? 1.0))
        audioOutputDeviceUID = try? values.decodeIfPresent(String.self, forKey: .audioOutputDeviceUID)
        openSubsonicSyncStars = (try? values.decodeIfPresent(Bool.self, forKey: .openSubsonicSyncStars)) ?? false
        showLibraryPanel = (try? values.decodeIfPresent(Bool.self, forKey: .showLibraryPanel)) ?? true
        showPlaylistPanel = (try? values.decodeIfPresent(Bool.self, forKey: .showPlaylistPanel)) ?? true
        showAIChatListPanel = (try? values.decodeIfPresent(Bool.self, forKey: .showAIChatListPanel)) ?? true
        hasCompletedOnboarding = (try? values.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding)) ?? false
        ai = (try? values.decodeIfPresent(AIConfiguration.self, forKey: .ai)) ?? AIConfiguration()
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(appearance, forKey: .appearance)
        try values.encode(showMenuBar, forKey: .showMenuBar)
        try values.encode(repeatMode, forKey: .repeatMode)
        try values.encode(trackDoubleClickAction, forKey: .trackDoubleClickAction)
        try values.encode(playingAutoSwitchMode, forKey: .playingAutoSwitchMode)
        try values.encode(customBuffer, forKey: .customBuffer)
        try values.encode(bufferSeconds, forKey: .bufferSeconds)
        try values.encode(volume, forKey: .volume)
        try values.encode(localShortcuts, forKey: .localShortcuts)
        try values.encode(librarySortOrder, forKey: .librarySortOrder)
        try values.encode(playlistAlbumGroups, forKey: .playlistAlbumGroups)
        try values.encode(playlistShowsSources, forKey: .playlistShowsSources)
        try values.encode(similarMixFollow, forKey: .similarMixFollow)
        try values.encode(archiveQuality, forKey: .archiveQuality)
        try values.encode(podcastRefreshInterval, forKey: .podcastRefreshInterval)
        try values.encode(replayGainMode, forKey: .replayGainMode)
        try values.encode(replayGainPreamp, forKey: .replayGainPreamp)
        try values.encode(equalizer, forKey: .equalizer)
        try values.encode(customEqualizerPresets, forKey: .customEqualizerPresets)
        try values.encode(musicPlaybackRate, forKey: .musicPlaybackRate)
        try values.encode(spokenPlaybackRate, forKey: .spokenPlaybackRate)
        try values.encodeIfPresent(audioOutputDeviceUID, forKey: .audioOutputDeviceUID)
        try values.encode(openSubsonicSyncStars, forKey: .openSubsonicSyncStars)
        try values.encode(showLibraryPanel, forKey: .showLibraryPanel)
        try values.encode(showPlaylistPanel, forKey: .showPlaylistPanel)
        try values.encode(showAIChatListPanel, forKey: .showAIChatListPanel)
        try values.encode(hasCompletedOnboarding, forKey: .hasCompletedOnboarding)
        try values.encode(ai, forKey: .ai)
    }

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "Macarok.preferences"), let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
    func save() { if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: "Macarok.preferences") } }
}

extension KeyboardShortcuts.Name {
    static let playPause = Self("playPause")
    static let nextTrack = Self("nextTrack")
    static let previousTrack = Self("previousTrack")
    static let showMacarok = Self("showMacarok")
    static let showAIAssistant = Self("showAIAssistant")
    static let aiPushToTalk = Self("aiPushToTalk", initial: .init(.space, modifiers: [.option]))
}

extension Double {
    var playbackTime: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let value = Int(self)
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%d:%02d", value / 60, value % 60)
    }
}
