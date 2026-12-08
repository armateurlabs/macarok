import Foundation
import SwiftUI
import KeyboardShortcuts
import MacarokAI
import MacarokAudio
import MacarokCore

enum Appearance: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { L10n.tr(rawValue.capitalized) }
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
    var title: String { L10n.tr(rawValue.capitalized) }
    var symbol: String { self == .track ? "repeat.1" : "repeat" }
}

enum LibraryView: String, CaseIterable, Identifiable {
    case home, artists, albums, years, folders, tags, podcasts
    var id: String { rawValue }
    var title: String { L10n.tr(rawValue.capitalized) }
    var symbol: String {
        switch self {
        case .home: "house"; case .artists: "person.2"; case .albums: "square.stack"; case .years: "calendar"
        case .folders: "folder"; case .tags: "tag"; case .podcasts: "waveform"
        }
    }
}

enum ContextPage { case home, track, album, artist, folder, ai, visualizations }

enum PodcastHubMode: String, CaseIterable, Identifiable {
    case browse, subscribed
    var id: String { rawValue }
    var title: String { L10n.tr(self == .browse ? "Browse" : "Subscribed") }
}

enum CenterPage: String, CaseIterable, Identifiable {
    case home, playing, ai, visualizations
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: L10n.tr("Home")
        case .playing: L10n.tr("Playing")
        case .ai: L10n.tr("AI Assistant")
        case .visualizations: L10n.tr("Visualizations")
        }
    }
    var compactTitle: String {
        switch self {
        case .home: L10n.tr("Home")
        case .playing: L10n.tr("Playing")
        case .ai: L10n.tr("AI")
        case .visualizations: L10n.tr("Visuals")
        }
    }
}

enum VisualizerTitleOverlayMode: String, Codable, CaseIterable, Identifiable {
    case always, onTrackChange, never
    var id: String { rawValue }
    var title: String {
        switch self {
        case .always: L10n.tr("Always Show")
        case .onTrackChange: L10n.tr("On Track Change")
        case .never: L10n.tr("Never")
        }
    }
}

enum VisualizerPresetScope: String, Codable, CaseIterable, Identifiable {
    case all, native, milkdrop, favorites
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: L10n.tr("All Presets")
        case .native: L10n.tr("Native Only")
        case .milkdrop: L10n.tr("MilkDrop Only")
        case .favorites: L10n.tr("Favorites")
        }
    }
}

struct VisualizerSettings: Codable, Equatable {
    var selectedPresetID: String = "native:winamp-spectrum"
    var autoCycleEnabled: Bool = false
    var autoCycleIntervalSeconds: Int = 25
    var autoCycleScope: VisualizerPresetScope = .all
    var blendSeconds: Double = 2.5
    var shuffleCycle: Bool = true
    var titleOverlayMode: VisualizerTitleOverlayMode = .onTrackChange
    var titleOverlayShowArtwork: Bool = true
    var milkdropTitleSplash: Bool = true
    var sensitivity: Double = 1.0
    var favoritePresetIDs: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selectedPresetID = (try? c.decodeIfPresent(String.self, forKey: .selectedPresetID)) ?? "native:winamp-spectrum"
        autoCycleEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .autoCycleEnabled)) ?? false
        autoCycleIntervalSeconds = max(5, min(600, (try? c.decodeIfPresent(Int.self, forKey: .autoCycleIntervalSeconds)) ?? 25))
        autoCycleScope = (try? c.decodeIfPresent(VisualizerPresetScope.self, forKey: .autoCycleScope)) ?? .all
        blendSeconds = max(0, min(10, (try? c.decodeIfPresent(Double.self, forKey: .blendSeconds)) ?? 2.5))
        shuffleCycle = (try? c.decodeIfPresent(Bool.self, forKey: .shuffleCycle)) ?? true
        titleOverlayMode = (try? c.decodeIfPresent(VisualizerTitleOverlayMode.self, forKey: .titleOverlayMode)) ?? .onTrackChange
        titleOverlayShowArtwork = (try? c.decodeIfPresent(Bool.self, forKey: .titleOverlayShowArtwork)) ?? true
        milkdropTitleSplash = (try? c.decodeIfPresent(Bool.self, forKey: .milkdropTitleSplash)) ?? true
        sensitivity = max(0.3, min(2.5, (try? c.decodeIfPresent(Double.self, forKey: .sensitivity)) ?? 1.0))
        favoritePresetIDs = (try? c.decodeIfPresent([String].self, forKey: .favoritePresetIDs)) ?? []
    }
}

enum HomeFilter: String, CaseIterable, Identifiable {
    case all, recentlyAdded, recentlyPlayed, mostPlayed, stats
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: L10n.tr("All")
        case .recentlyAdded: L10n.tr("Recently added")
        case .recentlyPlayed: L10n.tr("Recently played")
        case .mostPlayed: L10n.tr("Most played")
        case .stats: L10n.tr("Stats")
        }
    }
}

enum ContextMode: String, Codable, CaseIterable, Identifiable {
    case context, lyrics, wikipedia, youtube, editMetadata, editAlbumMetadata
    var id: String { rawValue }
    var title: String {
        switch self {
        case .youtube: L10n.tr("YouTube")
        case .editMetadata: L10n.tr("Edit song metadata")
        case .editAlbumMetadata: L10n.tr("Edit album metadata")
        default: L10n.tr(rawValue.capitalized)
        }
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
        switch self {
        case .append: L10n.tr("Add to Playlist")
        case .afterCurrent: L10n.tr("Add After Current Track")
        case .playNow: L10n.tr("Play Now")
        }
    }
}

enum PlayingAutoSwitchMode: String, Codable, CaseIterable, Identifiable {
    case manualTrackStart, oncePerLaunch, playbackSessionStart
    var id: String { rawValue }
    var title: String {
        switch self {
        case .manualTrackStart: L10n.tr("Every manually started track")
        case .oncePerLaunch: L10n.tr("First playback after app launch")
        case .playbackSessionStart: L10n.tr("First playback after Stop or playlist end")
        }
    }
}

struct AppPreferences: Codable {
    var appearance: Appearance = .system
    var language: AppLanguage = .system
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
    var lyricsTranslationLanguage: String = AppPreferences.defaultLyricsTranslationLanguage
    var lyricsTranslationMode: LyricsTranslationMode = .bilingual
    var ai = AIConfiguration()
    var visualizer = VisualizerSettings()
    var miniPlayerAlwaysOnTop = true
    var lanRemoteEnabled = false
    var lanRemotePort = 8742
    var lanRemoteToken: String = AppPreferences.generateRemoteToken()
    var buffer: Double? { customBuffer ? min(120, max(1, bufferSeconds)) : nil }

    static func generateRemoteToken() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var bytes = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return String(bytes.map { alphabet[Int($0) % alphabet.count] })
    }

    static var defaultLyricsTranslationLanguage: String {
        let code = Locale.current.language.languageCode?.identifier ?? "en"
        switch code {
        case "fr": return "French"
        case "es": return "Spanish"
        case "de": return "German"
        case "it": return "Italian"
        case "pt": return "Portuguese"
        case "ja": return "Japanese"
        case "ko": return "Korean"
        case "zh": return "Chinese"
        case "ru": return "Russian"
        case "ar": return "Arabic"
        case "nl": return "Dutch"
        case "pl": return "Polish"
        default: return "English"
        }
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case appearance, language, showMenuBar, repeatMode, trackDoubleClickAction, doubleClickPlays, playingAutoSwitchMode, customBuffer, bufferSeconds, volume, localShortcuts, librarySortOrder
        // Renamed when album groups became the default, so unreleased builds' saved Off does not persist.
        case playlistAlbumGroups = "showPlaylistAlbumGroups"
        case playlistShowsSources = "showPlaylistSources"
        case similarMixFollow, archiveQuality, podcastRefreshInterval
        case replayGainMode, replayGainPreamp, equalizer, customEqualizerPresets
        case musicPlaybackRate, spokenPlaybackRate, audioOutputDeviceUID, openSubsonicSyncStars
        case showLibraryPanel, showPlaylistPanel, showAIChatListPanel, hasCompletedOnboarding
        case lyricsTranslationLanguage, lyricsTranslationMode, ai, visualizer
        case miniPlayerAlwaysOnTop, lanRemoteEnabled, lanRemotePort, lanRemoteToken
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        appearance = try values.decodeIfPresent(Appearance.self, forKey: .appearance) ?? .system
        language = (try? values.decodeIfPresent(AppLanguage.self, forKey: .language)) ?? .system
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
        lyricsTranslationLanguage = (try? values.decodeIfPresent(String.self, forKey: .lyricsTranslationLanguage)) ?? AppPreferences.defaultLyricsTranslationLanguage
        lyricsTranslationMode = (try? values.decodeIfPresent(LyricsTranslationMode.self, forKey: .lyricsTranslationMode)) ?? .bilingual
        ai = (try? values.decodeIfPresent(AIConfiguration.self, forKey: .ai)) ?? AIConfiguration()
        visualizer = (try? values.decodeIfPresent(VisualizerSettings.self, forKey: .visualizer)) ?? VisualizerSettings()
        miniPlayerAlwaysOnTop = (try? values.decodeIfPresent(Bool.self, forKey: .miniPlayerAlwaysOnTop)) ?? true
        lanRemoteEnabled = (try? values.decodeIfPresent(Bool.self, forKey: .lanRemoteEnabled)) ?? false
        lanRemotePort = min(65_535, max(1024, (try? values.decodeIfPresent(Int.self, forKey: .lanRemotePort)) ?? 8742))
        let decodedToken = (try? values.decodeIfPresent(String.self, forKey: .lanRemoteToken)) ?? ""
        lanRemoteToken = decodedToken.count >= 8 ? decodedToken : AppPreferences.generateRemoteToken()
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(appearance, forKey: .appearance)
        try values.encode(language, forKey: .language)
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
        try values.encode(lyricsTranslationLanguage, forKey: .lyricsTranslationLanguage)
        try values.encode(lyricsTranslationMode, forKey: .lyricsTranslationMode)
        try values.encode(ai, forKey: .ai)
        try values.encode(visualizer, forKey: .visualizer)
        try values.encode(miniPlayerAlwaysOnTop, forKey: .miniPlayerAlwaysOnTop)
        try values.encode(lanRemoteEnabled, forKey: .lanRemoteEnabled)
        try values.encode(lanRemotePort, forKey: .lanRemotePort)
        try values.encode(lanRemoteToken, forKey: .lanRemoteToken)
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
    static let volumeUp = Self("volumeUp")
    static let volumeDown = Self("volumeDown")
    static let muteToggle = Self("muteToggle")
    static let showMacarok = Self("showMacarok")
    static let showAIAssistant = Self("showAIAssistant")
    static let aiPushToTalk = Self("aiPushToTalk", initial: .init(.space, modifiers: [.option]))
    static let visualizerNextPreset = Self("visualizerNextPreset")
    static let visualizerRandomPreset = Self("visualizerRandomPreset")
}

extension Double {
    var playbackTime: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let value = Int(self)
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%d:%02d", value / 60, value % 60)
    }
}
