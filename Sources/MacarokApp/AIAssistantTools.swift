import Foundation
import MacarokAI
import MacarokAudio
import MacarokCore
import MacarokMetadata

struct PendingToolApproval: Identifiable, Sendable {
    let id: String
    let toolName: String
    let title: String
    let summary: String
    let risk: AIToolRisk
    let argumentsJSON: String
}

@MainActor
enum MacarokAIToolKit {
    private static let webSearchClient = AIWebSearchClient()
    private static let mcpClient = AIMCPClient()
    private static let podcastCatalog = ApplePodcastCatalog()
    private static let radioBrowser = RadioBrowserClient()
    private static let archiveClient = InternetArchiveClient(transport: SourceTransport(sourceID: "ai.internetArchive"))

    static func toolDefinitions(for configuration: AIConfiguration) -> [AIToolDefinition] {
        var tools: [AIToolDefinition] = [
            AIToolDefinition(
                name: "search_library",
                description: "Search across all indexed Macarok libraries (local music, OpenSubsonic/Navidrome, subscribed podcasts, saved radio stations, Internet Archive, LibriVox) by text, artist, album, genre, format, year, or minimum rating.",
                inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"},"artist":{"type":"string"},"album":{"type":"string"},"genre":{"type":"string"},"format":{"type":"string"},"minRating":{"type":"integer"},"sourceKind":{"type":"string","enum":["local","openSubsonic","podcasts","radio","internetArchive"]},"limit":{"type":"integer"}}}"#,
                risk: .readOnly
            ),
            AIToolDefinition(
                name: "get_listening_stats",
                description: "Read Macarok's local listening statistics: total plays, total duration, active daily streak, top genres, top decades, and forgotten favorites.",
                inputSchemaJSON: #"{"type":"object","properties":{}}"#,
                risk: .readOnly
            ),
            AIToolDefinition(
                name: "get_lastfm_data",
                description: "Read data from the user's connected Last.fm account in Macarok: profile summary, recent scrobbles, top artists, top albums, top tracks (by period: overall, 7day, 1month, 3month, 6month, 12month), loved tracks, or similar artists/tracks.",
                inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string","enum":["profile","recent_tracks","top_artists","top_albums","top_tracks","loved_tracks","similar_artists","similar_tracks"]},"period":{"type":"string","enum":["overall","7day","1month","3month","6month","12month"]},"artist":{"type":"string"},"title":{"type":"string"},"username":{"type":"string"},"limit":{"type":"integer"}},"required":["query"]}"#,
                risk: .readOnly
            ),
            AIToolDefinition(
                name: "get_listenbrainz_data",
                description: "Read free, open-source ListenBrainz data: user profile & total listen count, recent listens, playing-now status, top artists, top albums (releases), top tracks (recordings), loved tracks, listening activity (by range: all_time, this_week, week, this_month, month, quarter, half_yearly, this_year, year), or similar artists (works even without a ListenBrainz account).",
                inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string","enum":["profile","recent_listens","playing_now","top_artists","top_albums","top_tracks","loved_tracks","listening_activity","similar_artists"]},"range":{"type":"string","enum":["all_time","this_week","week","this_month","month","quarter","half_yearly","this_year","year"]},"artist":{"type":"string"},"username":{"type":"string"},"limit":{"type":"integer"}},"required":["query"]}"#,
                risk: .readOnly
            ),
            AIToolDefinition(
                name: "get_active_playlist",
                description: "Read the currently playing track and entries in Macarok's Active Playlist (queue), with optional offset and limit.",
                inputSchemaJSON: #"{"type":"object","properties":{"offset":{"type":"integer"},"limit":{"type":"integer"}}}"#,
                risk: .readOnly
            ),
            AIToolDefinition(
                name: "edit_active_playlist",
                description: "Edit Macarok's Active Playlist directly (all edits support native Cmd-Z Undo). Supports: add (append or insertNext after current), replace, remove (by 1-based indices and/or trackIDs), move (fromIndex to toIndex, 1-based), reorder (orderIndices 1-based), sort (artist|album|title|year|duration|rating|playCount|reverse), shuffle, deduplicate, and clear.",
                inputSchemaJSON: #"{"type":"object","properties":{"action":{"type":"string","enum":["add","replace","remove","move","reorder","sort","shuffle","deduplicate","clear"]},"trackIDs":{"type":"array","items":{"type":"string"}},"indices":{"type":"array","items":{"type":"integer"}},"fromIndex":{"type":"integer"},"toIndex":{"type":"integer"},"orderIndices":{"type":"array","items":{"type":"integer"}},"sortBy":{"type":"string","enum":["artist","album","title","year","duration","rating","playCount","reverse"]},"ascending":{"type":"boolean"},"insertNext":{"type":"boolean"},"playNow":{"type":"boolean"},"label":{"type":"string"}},"required":["action"]}"#,
                risk: .interactive
            ),
            AIToolDefinition(
                name: "manage_saved_playlists",
                description: "List saved library playlists, save the current Active Playlist under a name, create a new named playlist from trackIDs, or load a saved playlist into the Active Playlist.",
                inputSchemaJSON: #"{"type":"object","properties":{"action":{"type":"string","enum":["list","save_current","create","load"]},"name":{"type":"string"},"playlistID":{"type":"string"},"trackIDs":{"type":"array","items":{"type":"string"}},"replace":{"type":"boolean"},"playNow":{"type":"boolean"}},"required":["action"]}"#,
                risk: .interactive
            ),
            AIToolDefinition(
                name: "control_playback",
                description: "Control Macarok audio playback directly: play, pause, toggle, next, previous, stop, play_index (1-based index in Active Playlist), or seek (seconds).",
                inputSchemaJSON: #"{"type":"object","properties":{"action":{"type":"string","enum":["play","pause","toggle","next","previous","stop","play_index","seek"]},"index":{"type":"integer"},"seconds":{"type":"number"}},"required":["action"]}"#,
                risk: .interactive
            ),
            AIToolDefinition(
                name: "create_smart_playlist",
                description: "Create and save a dynamic Smart Playlist in Macarok's SQLite library and optionally load/play it now.",
                inputSchemaJSON: #"{"type":"object","properties":{"name":{"type":"string"},"matchMode":{"type":"string","enum":["all","any"]},"rules":{"type":"array","items":{"type":"object","properties":{"field":{"type":"string","enum":["title","artist","album","genre","year","rating","playCount","format","duration","lastPlayedDaysAgo"]},"op":{"type":"string","enum":["contains","notContains","equals","notEquals","atLeast","atMost","isEmpty"]},"value":{"type":"string"}},"required":["field","op","value"]}},"sort":{"type":"string","enum":["highestRated","mostPlayed","recentlyAdded","recentlyPlayed","title","artist","random"]},"limit":{"type":"integer"},"loadNow":{"type":"boolean"},"playNow":{"type":"boolean"}},"required":["name","rules"]}"#,
                risk: .interactive
            ),
            AIToolDefinition(
                name: "play_tracks",
                description: "Shortcut to load or append specific library tracks (by track IDs returned from search_library) into the Active Playlist and optionally start playback (supports Cmd-Z undo).",
                inputSchemaJSON: #"{"type":"object","properties":{"trackIDs":{"type":"array","items":{"type":"string"}},"replace":{"type":"boolean"},"playNow":{"type":"boolean"},"label":{"type":"string"}},"required":["trackIDs"]}"#,
                risk: .interactive
            ),
            AIToolDefinition(
                name: "update_audio_settings",
                description: "Modify Macarok playback or audio settings: ReplayGain mode/preamp, Equalizer enabled/preset, playback speed, sleep timer, stop after current track, or appearance (light/dark/system).",
                inputSchemaJSON: #"{"type":"object","properties":{"replayGainMode":{"type":"string","enum":["off","track","album"]},"replayGainPreamp":{"type":"number"},"equalizerEnabled":{"type":"boolean"},"equalizerPreset":{"type":"string"},"playbackRate":{"type":"number"},"sleepTimerMinutes":{"type":"integer"},"sleepTimerMode":{"type":"string","enum":["off","endOfTrack","endOfAlbum"]},"stopAfterCurrentTrack":{"type":"boolean"},"appearance":{"type":"string","enum":["system","light","dark"]}}}"#,
                risk: .mutating
            )
        ]

        if configuration.searchAllLibrariesEnabled {
            tools.append(contentsOf: [
                AIToolDefinition(
                    name: "search_podcasts",
                    description: "Search the Apple Podcasts directory for new shows by keyword and country code (e.g. FR, US).",
                    inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"},"country":{"type":"string"},"limit":{"type":"integer"}},"required":["query"]}"#,
                    risk: .readOnly
                ),
                AIToolDefinition(
                    name: "subscribe_podcast",
                    description: "Subscribe to a podcast in Macarok using its RSS feedURL (typically returned by search_podcasts).",
                    inputSchemaJSON: #"{"type":"object","properties":{"feedURL":{"type":"string"},"title":{"type":"string"}},"required":["feedURL"]}"#,
                    risk: .interactive
                ),
                AIToolDefinition(
                    name: "search_web_radio",
                    description: "Search live Internet Radio stations via Radio Browser by name, genre/tag, country, language, or codec (including HLS/MP3/AAC+).",
                    inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"},"tag":{"type":"string"},"country":{"type":"string"},"language":{"type":"string"},"codec":{"type":"string"},"limit":{"type":"integer"}}}"#,
                    risk: .readOnly
                ),
                AIToolDefinition(
                    name: "play_radio_station",
                    description: "Save a web radio station to Macarok's Radio library and optionally start playing it immediately.",
                    inputSchemaJSON: #"{"type":"object","properties":{"name":{"type":"string"},"streamURL":{"type":"string"},"homepageURL":{"type":"string"},"country":{"type":"string"},"tags":{"type":"string"},"playNow":{"type":"boolean"}},"required":["name","streamURL"]}"#,
                    risk: .interactive
                ),
                AIToolDefinition(
                    name: "search_internet_archive",
                    description: "Search Live Music Archive concerts or LibriVox audiobooks on Internet Archive.",
                    inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"},"collection":{"type":"string","enum":["liveMusicArchive","librivox"]},"limit":{"type":"integer"}},"required":["query"]}"#,
                    risk: .readOnly
                )
            ])
        }

        // Metadata audit & AI retagging (diff proposal is read-only/safe; applying writes tags via TagLib with explicit approval)
        tools.append(contentsOf: [
            AIToolDefinition(
                name: "audit_library_metadata",
                description: "Inspect local or remote library tracks to detect missing genres, missing release years, missing track/disc numbers, inconsistent album artists, or potential duplicates.",
                inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"},"artist":{"type":"string"},"album":{"type":"string"},"issue":{"type":"string","enum":["all","missing_genre","missing_year","missing_track_number","inconsistent_album_artist","duplicates"]},"limit":{"type":"integer"}}}"#,
                risk: .readOnly
            ),
            AIToolDefinition(
                name: "propose_metadata_edits",
                description: "Build an interactive before/after metadata diff proposal card in the chat so the user can review and selectively apply tag changes (title, artist, albumArtist, album, year, genre, trackNumber, discNumber) with checkboxes. Never modifies files until the user approves.",
                inputSchemaJSON: #"{"type":"object","properties":{"title":{"type":"string"},"summary":{"type":"string"},"source":{"type":"string"},"edits":{"type":"array","items":{"type":"object","properties":{"trackID":{"type":"string"},"title":{"type":"string"},"artist":{"type":"string"},"albumArtist":{"type":"string"},"album":{"type":"string"},"year":{"type":"integer"},"genre":{"type":"string"},"trackNumber":{"type":"integer"},"discNumber":{"type":"integer"},"reason":{"type":"string"}},"required":["trackID"]}}},"required":["title","edits"]}"#,
                risk: .readOnly
            ),
            AIToolDefinition(
                name: "apply_metadata_edits",
                description: "Write tag edits directly to audio files (TagLib) and Macarok's SQLite library. Destructive operation — always gated by explicit user approval. Prefer propose_metadata_edits first so the user can inspect the diff.",
                inputSchemaJSON: #"{"type":"object","properties":{"edits":{"type":"array","items":{"type":"object","properties":{"trackID":{"type":"string"},"title":{"type":"string"},"artist":{"type":"string"},"albumArtist":{"type":"string"},"album":{"type":"string"},"year":{"type":"integer"},"genre":{"type":"string"},"trackNumber":{"type":"integer"},"discNumber":{"type":"integer"}},"required":["trackID"]}}},"required":["edits"]}"#,
                risk: .destructive
            ),
            AIToolDefinition(
                name: "identify_track_audio",
                description: "Identify an unknown or untagged track (local file OR OpenSubsonic/Navidrome track) using local Chromaprint (fpcalc) audio fingerprinting and AcoustID. Requires an AcoustID client key saved in Settings › Services › AcoustID.",
                inputSchemaJSON: #"{"type":"object","properties":{"trackID":{"type":"string"}},"required":["trackID"]}"#,
                risk: .readOnly
            ),
            AIToolDefinition(
                name: "search_musicbrainz",
                description: "Search MusicBrainz releases by artist and album, or fetch the full tracklist of a specific MusicBrainz releaseID to verify official track titles, years, and track numbers.",
                inputSchemaJSON: #"{"type":"object","properties":{"artist":{"type":"string"},"album":{"type":"string"},"releaseID":{"type":"string"},"limit":{"type":"integer"}}}"#,
                risk: .readOnly
            ),
            AIToolDefinition(
                name: "request_manual_identification",
                description: "Present interactive Manual Identification cards in the chat for tracks that cannot be safely auto-tagged (e.g. '01', radio clips, or low-confidence matches), giving the user 1-click Listen and Identify / Edit Metadata buttons.",
                inputSchemaJSON: #"{"type":"object","properties":{"tracks":{"type":"array","items":{"type":"object","properties":{"trackID":{"type":"string"},"reason":{"type":"string"}},"required":["trackID"]}}},"required":["tracks"]}"#,
                risk: .readOnly
            )
        ])

        // Dedicated OpenSubsonic / Navidrome tools
        if configuration.navidromeMCPEnabled {
            tools.append(contentsOf: [
                AIToolDefinition(
                    name: "search_subsonic",
                    description: "Query a connected OpenSubsonic / Navidrome server live: search songs/albums/artists, or browse starred, recent, newest, frequent, highest, or random albums.",
                    inputSchemaJSON: #"{"type":"object","properties":{"mode":{"type":"string","enum":["search","starred","recent","newest","frequent","highest","random"]},"query":{"type":"string"},"sourceName":{"type":"string"},"limit":{"type":"integer"}},"required":["mode"]}"#,
                    risk: .readOnly
                ),
                AIToolDefinition(
                    name: "get_subsonic_genres",
                    description: "List all genres and song/album counts from connected OpenSubsonic / Navidrome servers.",
                    inputSchemaJSON: #"{"type":"object","properties":{"sourceName":{"type":"string"}}}"#,
                    risk: .readOnly
                ),
                AIToolDefinition(
                    name: "sync_subsonic_playlists",
                    description: "List OpenSubsonic/Navidrome server playlists, import one into Macarok's Active Playlist, or (when Navidrome write is enabled) export the Active Playlist / create a new server playlist.",
                    inputSchemaJSON: #"{"type":"object","properties":{"action":{"type":"string","enum":["list","import","export_active","create"]},"sourceName":{"type":"string"},"playlistID":{"type":"string"},"name":{"type":"string"},"songIDs":{"type":"array","items":{"type":"string"}},"playNow":{"type":"boolean"},"saveLocally":{"type":"boolean"}},"required":["action"]}"#,
                    risk: configuration.navidromeMCPAllowWrite ? .mutating : .interactive
                )
            ])
            if configuration.navidromeMCPAllowWrite {
                tools.append(
                    AIToolDefinition(
                        name: "star_or_rate_subsonic",
                        description: "Star/unstar or set a 0–5 rating directly on an OpenSubsonic / Navidrome server track.",
                        inputSchemaJSON: #"{"type":"object","properties":{"trackID":{"type":"string"},"remoteSongID":{"type":"string"},"sourceName":{"type":"string"},"starred":{"type":"boolean"},"rating":{"type":"integer"}}}"#,
                        risk: .destructive
                    )
                )
            }
        }

        // Scheduled AI Routines
        tools.append(contentsOf: [
            AIToolDefinition(
                name: "list_ai_routines",
                description: "List all configured scheduled AI Routines (daily, weekly, on-launch, or manual) and their last execution status.",
                inputSchemaJSON: #"{"type":"object","properties":{}}"#,
                risk: .readOnly
            ),
            AIToolDefinition(
                name: "manage_ai_routine",
                description: "Create, update, toggle, delete, run_now, or stop_running for scheduled AI Routines (e.g., weekly Smart Playlist generation or late-night calm mix + sleep timer). Weekdays use 1=Sun..7=Sat (6=Friday).",
                inputSchemaJSON: #"{"type":"object","properties":{"action":{"type":"string","enum":["create","update","toggle","delete","run_now","stop_running"]},"routineID":{"type":"string"},"name":{"type":"string"},"prompt":{"type":"string"},"triggerKind":{"type":"string","enum":["daily","weekly","onLaunch","manual"]},"hour":{"type":"integer"},"minute":{"type":"integer"},"weekdays":{"type":"array","items":{"type":"integer"}},"enabled":{"type":"boolean"}},"required":["action"]}"#,
                risk: .mutating
            )
        ])

        if configuration.lyricsAccessEnabled {
            tools.append(contentsOf: [
                AIToolDefinition(
                    name: "get_lyrics",
                    description: "Read lyrics for the current track, a library track by trackID, or a specified artist/title. Checks manually saved/pasted lyrics, embedded audio tags, local .lrc/.txt sidecars, OpenSubsonic server lyrics, and multi-strategy advanced LRCLIB search.",
                    inputSchemaJSON: #"{"type":"object","properties":{"trackID":{"type":"string"},"artist":{"type":"string"},"title":{"type":"string"},"album":{"type":"string"},"allowWebFallbackHint":{"type":"boolean"}}}"#,
                    risk: .readOnly
                ),
                AIToolDefinition(
                    name: "save_lyrics",
                    description: "Save or inject lyrics (plain text or timestamped LRC) directly into Macarok's Lyrics pane and library cache for the current track or a specified trackID, so they appear live immediately. Optionally writes them to local audio tags/.lrc sidecar when writeToFiles=true.",
                    inputSchemaJSON: #"{"type":"object","properties":{"trackID":{"type":"string"},"lyrics":{"type":"string"},"writeToFiles":{"type":"boolean"},"openLyricsPane":{"type":"boolean"}},"required":["lyrics"]}"#,
                    risk: .interactive
                ),
                AIToolDefinition(
                    name: "translate_lyrics",
                    description: "Translate the current track's (or specified trackID's) lyrics into any target language (e.g. French, English, Spanish, Japanese), cache the translation in Macarok, and display it live in the Lyrics pane in bilingual or translation-only mode.",
                    inputSchemaJSON: #"{"type":"object","properties":{"trackID":{"type":"string"},"targetLanguage":{"type":"string"},"translatedLines":{"type":"array","items":{"type":"string"}},"displayMode":{"type":"string","enum":["bilingual","translatedOnly","original"]},"forceRetranslate":{"type":"boolean"}},"required":["targetLanguage"]}"#,
                    risk: .interactive
                )
            ])
        }

        if configuration.webSearchEnabled {
            tools.append(contentsOf: [
                AIToolDefinition(
                    name: "web_search",
                    description: "Search the web using Macarok's embedded web search (Built-in or configured External URL) for song lyrics, music reviews, discographies, artist discovery, concert info, or album release years.",
                    inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"},"limit":{"type":"integer"}},"required":["query"]}"#,
                    risk: .readOnly
                ),
                AIToolDefinition(
                    name: "fetch_web_page",
                    description: "Fetch a public HTTP/HTTPS web page (e.g. from web_search results) and extract its clean readable text with preserved line breaks — ideal for reading full song lyrics pages before calling save_lyrics.",
                    inputSchemaJSON: #"{"type":"object","properties":{"url":{"type":"string"},"maxCharacters":{"type":"integer"}},"required":["url"]}"#,
                    risk: .readOnly
                )
            ])
        }

        return tools
    }

    static func discoverMCPTools(for configuration: AIConfiguration) async -> [AIMCPDiscoveredTool] {
        let enabledServers = configuration.customMCPServers.filter(\.enabled)
        guard !enabledServers.isEmpty else { return [] }
        var all: [AIMCPDiscoveredTool] = []
        for server in enabledServers {
            if let tools = try? await mcpClient.listTools(server: server) {
                all.append(contentsOf: tools)
            }
        }
        return all
    }

    static func testMCPServer(_ server: AIMCPServerConfig) async throws -> [AIMCPDiscoveredTool] {
        try await mcpClient.listTools(server: server)
    }

    static func executeMCPTool(_ tool: AIMCPDiscoveredTool, server: AIMCPServerConfig, argumentsJSON: String) async -> String {
        do {
            let output = try await mcpClient.callTool(server: server, toolName: tool.remoteName, argumentsJSON: argumentsJSON)
            return output.isEmpty ? #"{"ok":true}"# : output
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    static func risk(for toolName: String, in tools: [AIToolDefinition], argumentsJSON: String = "{}") -> AIToolRisk {
        if toolName == "sync_subsonic_playlists" {
            let args = parseJSONObject(argumentsJSON)
            let action = (args["action"] as? String ?? "list").lowercased()
            switch action {
            case "list": return .readOnly
            case "import": return .interactive
            default: return .destructive
            }
        }
        if toolName == "save_lyrics" {
            let args = parseJSONObject(argumentsJSON)
            return (args["writeToFiles"] as? Bool == true) ? .mutating : .interactive
        }
        return tools.first(where: { $0.name == toolName })?.risk ?? .mutating
    }

    static func approvalSummary(toolName: String, argumentsJSON: String) -> (title: String, summary: String) {
        let args = parseJSONObject(argumentsJSON)
        switch toolName {
        case "save_lyrics":
            return ("Write Lyrics to Audio Files", "Save lyrics into Macarok and write them to the local audio file / .lrc sidecar.")
        case "update_audio_settings":
            return ("Modify Macarok Settings", "Apply playback/audio settings change: \(argumentsJSON)")
        case "apply_metadata_edits":
            let count = (args["edits"] as? [[String: Any]])?.count ?? 0
            return ("Write Audio File Tags (\(count) tracks)", "Modify tags in TagLib audio files and Macarok's library database.")
        case "star_or_rate_subsonic":
            return ("Update Navidrome / OpenSubsonic Rating", "Write star or rating directly to your remote OpenSubsonic server: \(argumentsJSON)")
        case "sync_subsonic_playlists":
            let action = args["action"] as? String ?? "sync"
            let name = args["name"] as? String ?? ""
            return ("Write OpenSubsonic Playlist", "Perform `\(action)` on your remote OpenSubsonic server \(name.isEmpty ? "" : "(\(name))").")
        case "manage_ai_routine":
            let action = args["action"] as? String ?? "manage"
            let name = args["name"] as? String ?? ""
            return ("Manage AI Routine (\(action))", name.isEmpty ? argumentsJSON : "\(action.capitalized) routine “\(name)”")
        default:
            return ("Execute \(toolName)", argumentsJSON)
        }
    }

    static func execute(toolName: String, argumentsJSON: String, model: AppModel) async -> String {
        let args = parseJSONObject(argumentsJSON)
        switch toolName {
        case "search_library":
            return executeSearchLibrary(args: args, model: model)
        case "get_listening_stats":
            return await executeListeningStats(model: model)
        case "get_lastfm_data":
            return await executeLastFMData(args: args, model: model)
        case "get_listenbrainz_data":
            return await executeListenBrainzData(args: args, model: model)
        case "get_active_playlist":
            return executeGetActivePlaylist(args: args, model: model)
        case "edit_active_playlist":
            return executeEditActivePlaylist(args: args, model: model)
        case "manage_saved_playlists":
            return await executeManageSavedPlaylists(args: args, model: model)
        case "control_playback":
            return executeControlPlayback(args: args, model: model)
        case "get_lyrics":
            return await executeGetLyrics(args: args, model: model)
        case "save_lyrics":
            return await executeSaveLyrics(args: args, model: model)
        case "translate_lyrics":
            return await executeTranslateLyrics(args: args, model: model)
        case "search_podcasts":
            return await executeSearchPodcasts(args: args)
        case "subscribe_podcast":
            return await executeSubscribePodcast(args: args, model: model)
        case "search_web_radio":
            return await executeSearchWebRadio(args: args)
        case "play_radio_station":
            return await executePlayRadioStation(args: args, model: model)
        case "search_internet_archive":
            return await executeSearchInternetArchive(args: args)
        case "web_search":
            return await executeWebSearch(args: args, configuration: model.settings.ai)
        case "fetch_web_page":
            return await executeFetchWebPage(args: args, configuration: model.settings.ai)
        case "create_smart_playlist":
            return executeCreateSmartPlaylist(args: args, model: model)
        case "play_tracks":
            return executePlayTracks(args: args, model: model)
        case "update_audio_settings":
            return executeUpdateAudioSettings(args: args, model: model)
        case "audit_library_metadata":
            return executeAuditLibraryMetadata(args: args, model: model)
        case "propose_metadata_edits":
            return executeProposeMetadataEdits(args: args, model: model)
        case "apply_metadata_edits":
            return await executeApplyMetadataEdits(args: args, model: model)
        case "identify_track_audio":
            return await executeIdentifyTrackAudio(args: args, model: model)
        case "search_musicbrainz":
            return await executeSearchMusicBrainz(args: args)
        case "request_manual_identification":
            return executeRequestManualIdentification(args: args, model: model)
        case "search_subsonic":
            return await executeSearchSubsonic(args: args, model: model)
        case "get_subsonic_genres":
            return await executeGetSubsonicGenres(args: args, model: model)
        case "sync_subsonic_playlists":
            return await executeSyncSubsonicPlaylists(args: args, model: model)
        case "star_or_rate_subsonic":
            return await executeStarOrRateSubsonic(args: args, model: model)
        case "list_ai_routines":
            return executeListRoutines(model: model)
        case "manage_ai_routine":
            return executeManageRoutine(args: args, model: model)
        default:
            return #"{"error":"Unknown tool: \#(toolName)"}"#
        }
    }

    // MARK: - Tool implementations

    private static func executeSearchLibrary(args: [String: Any], model: AppModel) -> String {
        let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let artist = (args["artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let album = (args["album"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let genre = (args["genre"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let format = (args["format"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let minRating = args["minRating"] as? Int ?? 0
        let sourceKindRaw = args["sourceKind"] as? String
        let limit = max(1, min(40, args["limit"] as? Int ?? 20))

        let matched = model.tracks.filter { track in
            if !track.isAvailable { return false }
            if let sourceKindRaw, let src = model.sourcesByID[track.sourceID], src.kind.rawValue != sourceKindRaw { return false }
            if minRating > 0 && track.rating < minRating { return false }
            if !artist.isEmpty && !track.artist.lowercased().contains(artist) && !track.albumArtist.lowercased().contains(artist) { return false }
            if !album.isEmpty && !track.album.lowercased().contains(album) { return false }
            let trackGenre = track.genre ?? ""
            if !genre.isEmpty && !trackGenre.lowercased().contains(genre) { return false }
            if !format.isEmpty && !track.format.lowercased().contains(format) { return false }
            if !query.isEmpty {
                let hay = "\(track.title) \(track.artist) \(track.album) \(trackGenre)".lowercased()
                if !hay.contains(query) { return false }
            }
            return true
        }

        var rows: [[String: Any]] = []
        for t in matched.prefix(limit) {
            let sourceName = model.sourcesByID[t.sourceID]?.name ?? t.sourceID
            let row: [String: Any] = [
                "id": t.id,
                "title": t.title,
                "artist": t.artist,
                "album": t.album,
                "year": t.year ?? 0,
                "genre": t.genre ?? "",
                "format": t.format,
                "duration": Int(t.duration),
                "rating": t.rating,
                "playCount": t.playCount,
                "source": sourceName
            ]
            rows.append(row)
        }
        return encodeJSON(["totalMatches": matched.count, "tracks": rows])
    }

    private static func executeListeningStats(model: AppModel) async -> String {
        let tracks = model.tracks
        let sourceIDs = Array(Set(tracks.map(\.sourceID)))
        let events: [ListeningHistoryEvent]
        do {
            events = try await model.performLibraryWork { store in
                try store.listeningHistoryEvents(sourceIDs: sourceIDs)
            }
        } catch {
            events = []
        }
        let stats = ListeningStatsCalculator.compute(tracks: tracks, events: events)
        let topGenres: [[String: Any]] = stats.topGenres.prefix(6).map { ["name": $0.name, "plays": $0.plays] }
        let topDecades: [[String: Any]] = stats.topDecades.prefix(6).map { ["name": $0.name, "plays": $0.plays] }
        let forgotten: [[String: Any]] = stats.forgottenFavorites.prefix(8).map {
            ["id": $0.id, "title": $0.title, "artist": $0.artist, "rating": $0.rating]
        }
        let payload: [String: Any] = [
            "totalPlays": stats.totalPlays,
            "totalHours": round((stats.totalDuration / 3600.0) * 10) / 10,
            "uniqueTracksPlayed": stats.uniqueTracksPlayed,
            "uniqueArtistsPlayed": stats.uniqueArtistsPlayed,
            "activeStreakDays": stats.activeStreakDays,
            "topGenres": topGenres,
            "topDecades": topDecades,
            "forgottenFavorites": forgotten
        ]
        return encodeJSON(payload)
    }

    private static func executeLastFMData(args: [String: Any], model: AppModel) async -> String {
        guard let scrobbling = model.scrobbling, let client = scrobbling.similarityClient else {
            return encodeJSON(["error": "Last.fm is not configured in Macarok Settings › Services."])
        }
        let query = args["query"] as? String ?? "profile"
        let requestedUser = (args["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = (requestedUser?.isEmpty == false ? requestedUser : nil) ?? scrobbling.username
        let period = LastFMPeriod(rawValue: args["period"] as? String ?? "overall") ?? .overall
        let limit = max(1, min(50, args["limit"] as? Int ?? 15))

        do {
            switch query {
            case "profile":
                guard let username, !username.isEmpty else {
                    return encodeJSON(["error": "No Last.fm username connected."])
                }
                let info = try await client.userInfo(username: username)
                return encodeJSON([
                    "username": info.username,
                    "realName": info.realName,
                    "country": info.country,
                    "playcount": info.playcount,
                    "artistCount": info.artistCount,
                    "albumCount": info.albumCount,
                    "trackCount": info.trackCount,
                    "url": info.url
                ])

            case "recent_tracks":
                guard let username, !username.isEmpty else {
                    return encodeJSON(["error": "No Last.fm username connected."])
                }
                let tracks = try await client.recentTracks(username: username, limit: limit)
                let rows: [[String: Any]] = tracks.map { t in
                    ["title": t.title, "artist": t.artist, "album": t.album, "nowPlaying": t.nowPlaying, "date": t.dateText ?? ""]
                }
                return encodeJSON(["username": username, "count": rows.count, "tracks": rows])

            case "top_artists":
                guard let username, !username.isEmpty else {
                    return encodeJSON(["error": "No Last.fm username connected."])
                }
                let items = try await client.topArtists(username: username, period: period, limit: limit)
                let rows: [[String: Any]] = items.map { ["rank": $0.rank, "name": $0.name, "playcount": $0.playcount] }
                return encodeJSON(["username": username, "period": period.rawValue, "count": rows.count, "artists": rows])

            case "top_albums":
                guard let username, !username.isEmpty else {
                    return encodeJSON(["error": "No Last.fm username connected."])
                }
                let items = try await client.topAlbums(username: username, period: period, limit: limit)
                let rows: [[String: Any]] = items.map { ["rank": $0.rank, "name": $0.name, "artist": $0.artist ?? "", "playcount": $0.playcount] }
                return encodeJSON(["username": username, "period": period.rawValue, "count": rows.count, "albums": rows])

            case "top_tracks":
                guard let username, !username.isEmpty else {
                    return encodeJSON(["error": "No Last.fm username connected."])
                }
                let items = try await client.topTracks(username: username, period: period, limit: limit)
                let rows: [[String: Any]] = items.map { ["rank": $0.rank, "name": $0.name, "artist": $0.artist ?? "", "playcount": $0.playcount] }
                return encodeJSON(["username": username, "period": period.rawValue, "count": rows.count, "tracks": rows])

            case "loved_tracks":
                guard let username, !username.isEmpty else {
                    return encodeJSON(["error": "No Last.fm username connected."])
                }
                let tracks = try await client.lovedTracks(username: username, limit: limit)
                let rows: [[String: Any]] = tracks.map { ["title": $0.title, "artist": $0.artist, "date": $0.dateText ?? ""] }
                return encodeJSON(["username": username, "count": rows.count, "tracks": rows])

            case "similar_artists":
                let artist = (args["artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? model.currentTrack?.artist ?? ""
                guard !artist.isEmpty else { return encodeJSON(["error": "artist is required for similar_artists."]) }
                let similar = try await client.similarArtists(artist: artist, limit: limit)
                let rows: [[String: Any]] = similar.prefix(limit).map { ["name": $0.name, "match": round($0.score * 100) / 100] }
                return encodeJSON(["artist": artist, "count": rows.count, "similarArtists": rows])

            case "similar_tracks":
                let artist = (args["artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? model.currentTrack?.artist ?? ""
                let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? model.currentTrack?.title ?? ""
                guard !artist.isEmpty, !title.isEmpty else { return encodeJSON(["error": "artist and title are required for similar_tracks."]) }
                let similar = try await client.similarTracks(artist: artist, title: title, limit: limit)
                let rows: [[String: Any]] = similar.prefix(limit).map { ["artist": $0.artist, "title": $0.title, "match": round($0.score * 100) / 100] }
                return encodeJSON(["artist": artist, "title": title, "count": rows.count, "similarTracks": rows])

            default:
                return encodeJSON(["error": "Unsupported Last.fm query '\(query)'."])
            }
        } catch let error as LastFMError where error.isProRequired {
            return encodeJSON([
                "error": error.localizedDescription,
                "code": 33,
                "reason": "pro_required",
                "hint": "This is a Last.fm API policy change (not a temporary server outage or expired session). Reconnecting will not resolve it unless the account owning the API key has an active Last.fm Pro subscription. Suggest ListenBrainz or local library stats instead."
            ])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeListenBrainzData(args: [String: Any], model: AppModel) async -> String {
        guard model.settings.ai.listenBrainzReadEnabled else {
            return encodeJSON(["error": "ListenBrainz reading is disabled in Settings › AI Assistant."])
        }
        let query = (args["query"] as? String ?? "recent_listens").trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = max(1, min(50, args["limit"] as? Int ?? 15))
        let rawRange = (args["range"] as? String) ?? (args["period"] as? String) ?? "all_time"
        let range = ListenBrainzStatsRange(flexible: rawRange)

        // Similar artists uses ListenBrainz's public MusicBrainz + Labs similarity API and requires no account.
        if query == "similar_artists" {
            let artist = (args["artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? model.currentTrack?.artist ?? ""
            guard !artist.isEmpty else {
                return encodeJSON(["error": "An artist name is required for similar_artists."])
            }
            do {
                let similar = try await ListenBrainzClient().similarArtists(artist: artist)
                let rows: [[String: Any]] = similar.prefix(limit).map {
                    ["name": $0.name, "match": round($0.score * 100) / 100]
                }
                return encodeJSON(["artist": artist, "count": rows.count, "similarArtists": rows])
            } catch {
                return encodeJSON(["error": error.localizedDescription])
            }
        }

        let requestedUser = (args["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let username = (requestedUser?.isEmpty == false ? requestedUser : nil) ?? model.listenBrainz?.username,
              !username.isEmpty else {
            return encodeJSON(["error": "ListenBrainz is not connected in Macarok Settings › Services (or provide a public username)."])
        }

        let client = model.listenBrainz?.apiClient ?? ListenBrainzScrobbleClient()
        let token = model.listenBrainz?.apiToken
        let iso = ISO8601DateFormatter()

        do {
            switch query {
            case "profile":
                let totalListens = try await client.listenCount(username: username, token: token)
                let nowPlaying = try? await client.playingNow(username: username, token: token)
                var result: [String: Any] = [
                    "username": username,
                    "listenCount": totalListens,
                    "profileURL": "https://listenbrainz.org/user/\(username)/"
                ]
                if let nowPlaying {
                    result["playingNow"] = [
                        "title": nowPlaying.title,
                        "artist": nowPlaying.artist,
                        "album": nowPlaying.album
                    ]
                }
                return encodeJSON(result)

            case "recent_listens":
                let listens = try await client.recentListens(username: username, limit: limit, token: token)
                let rows: [[String: Any]] = listens.map { item in
                    var row: [String: Any] = [
                        "title": item.title,
                        "artist": item.artist,
                        "album": item.album,
                        "playingNow": item.playingNow
                    ]
                    if let listenedAt = item.listenedAt { row["listenedAt"] = iso.string(from: listenedAt) }
                    if let mbid = item.recordingMBID { row["recordingMBID"] = mbid }
                    return row
                }
                return encodeJSON(["username": username, "count": rows.count, "listens": rows])

            case "playing_now":
                if let current = try await client.playingNow(username: username, token: token) {
                    return encodeJSON([
                        "username": username,
                        "playingNow": true,
                        "track": [
                            "title": current.title,
                            "artist": current.artist,
                            "album": current.album
                        ]
                    ])
                }
                return encodeJSON(["username": username, "playingNow": false])

            case "top_artists":
                let page = try await client.topArtists(username: username, range: range, limit: limit, token: token)
                if page.statsUnavailable {
                    return encodeJSON([
                        "username": username,
                        "range": page.range.rawValue,
                        "statsUnavailable": true,
                        "artists": [],
                        "note": "ListenBrainz has not computed top artist stats for range '\(page.range.rawValue)' yet. Try 'all_time' or 'year'."
                    ])
                }
                let rows: [[String: Any]] = page.items.enumerated().map { index, item in
                    var row: [String: Any] = ["rank": index + 1, "name": item.name, "listenCount": item.listenCount]
                    if let mbid = item.mbid { row["mbid"] = mbid }
                    return row
                }
                return encodeJSON([
                    "username": username,
                    "range": page.range.rawValue,
                    "totalArtists": page.totalCount,
                    "count": rows.count,
                    "artists": rows
                ])

            case "top_albums":
                let page = try await client.topReleases(username: username, range: range, limit: limit, token: token)
                if page.statsUnavailable {
                    return encodeJSON([
                        "username": username,
                        "range": page.range.rawValue,
                        "statsUnavailable": true,
                        "albums": [],
                        "note": "ListenBrainz has not computed top album stats for range '\(page.range.rawValue)' yet. Try 'all_time' or 'year'."
                    ])
                }
                let rows: [[String: Any]] = page.items.enumerated().map { index, item in
                    var row: [String: Any] = [
                        "rank": index + 1,
                        "name": item.name,
                        "artist": item.artist,
                        "listenCount": item.listenCount
                    ]
                    if let mbid = item.mbid { row["mbid"] = mbid }
                    return row
                }
                return encodeJSON([
                    "username": username,
                    "range": page.range.rawValue,
                    "totalAlbums": page.totalCount,
                    "count": rows.count,
                    "albums": rows
                ])

            case "top_tracks":
                let page = try await client.topRecordings(username: username, range: range, limit: limit, token: token)
                if page.statsUnavailable {
                    return encodeJSON([
                        "username": username,
                        "range": page.range.rawValue,
                        "statsUnavailable": true,
                        "tracks": [],
                        "note": "ListenBrainz has not computed top track stats for range '\(page.range.rawValue)' yet. Try 'all_time' or 'year'."
                    ])
                }
                let rows: [[String: Any]] = page.items.enumerated().map { index, item in
                    var row: [String: Any] = [
                        "rank": index + 1,
                        "title": item.title,
                        "artist": item.artist,
                        "album": item.album,
                        "listenCount": item.listenCount
                    ]
                    if let mbid = item.recordingMBID { row["recordingMBID"] = mbid }
                    return row
                }
                return encodeJSON([
                    "username": username,
                    "range": page.range.rawValue,
                    "totalTracks": page.totalCount,
                    "count": rows.count,
                    "tracks": rows
                ])

            case "loved_tracks":
                let result = try await client.lovedTracks(username: username, limit: limit, token: token)
                let rows: [[String: Any]] = result.tracks.map { item in
                    var row: [String: Any] = [
                        "title": item.title,
                        "artist": item.artist,
                        "album": item.album
                    ]
                    if let mbid = item.recordingMBID { row["recordingMBID"] = mbid }
                    if let created = item.createdAt { row["lovedAt"] = iso.string(from: created) }
                    return row
                }
                return encodeJSON([
                    "username": username,
                    "totalLoved": result.totalCount,
                    "count": rows.count,
                    "tracks": rows
                ])

            case "listening_activity":
                let activityRange = (args["range"] as? String) != nil || (args["period"] as? String) != nil ? range : .year
                let page = try await client.listeningActivity(username: username, range: activityRange, token: token)
                if page.statsUnavailable {
                    return encodeJSON([
                        "username": username,
                        "range": page.range.rawValue,
                        "statsUnavailable": true,
                        "activity": [],
                        "note": "ListenBrainz has not computed listening activity for range '\(page.range.rawValue)' yet. Try 'all_time' or 'year'."
                    ])
                }
                let nonEmpty = page.items.filter { $0.listenCount > 0 }
                let buckets = (nonEmpty.isEmpty ? page.items : nonEmpty).suffix(limit)
                let rows: [[String: Any]] = buckets.map { item in
                    ["timeRange": item.timeRange, "listenCount": item.listenCount]
                }
                return encodeJSON([
                    "username": username,
                    "range": page.range.rawValue,
                    "totalListensInRange": page.totalCount,
                    "buckets": rows
                ])

            default:
                return encodeJSON(["error": "Unsupported ListenBrainz query '\(query)'."])
            }
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeGetActivePlaylist(args: [String: Any], model: AppModel) -> String {
        let offset = max(0, args["offset"] as? Int ?? 0)
        let limit = max(1, min(150, args["limit"] as? Int ?? 60))
        let slice = model.queue.dropFirst(offset).prefix(limit)
        var items: [[String: Any]] = []
        for (i, item) in slice.enumerated() {
            items.append([
                "index": offset + i + 1,
                "trackID": item.track.id,
                "title": item.track.title,
                "artist": item.track.artist,
                "album": item.track.album,
                "year": item.track.year ?? 0,
                "duration": Int(item.track.duration),
                "rating": item.track.rating,
                "isCurrent": item.id == model.currentQueueID
            ])
        }
        let currentObj: Any = model.currentTrack.map {
            ["id": $0.id, "title": $0.title, "artist": $0.artist, "album": $0.album] as [String: Any]
        } ?? NSNull()
        return encodeJSON([
            "totalCount": model.queue.count,
            "offset": offset,
            "returnedCount": items.count,
            "currentTrack": currentObj,
            "items": items
        ])
    }

    private static func executeEditActivePlaylist(args: [String: Any], model: AppModel) -> String {
        guard let action = args["action"] as? String else {
            return encodeJSON(["error": "Missing required 'action' parameter."])
        }
        let label = args["label"] as? String
        let byID = Dictionary(model.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        switch action {
        case "add":
            let ids = args["trackIDs"] as? [String] ?? []
            let resolved = ids.compactMap { byID[$0] }
            guard !resolved.isEmpty else { return encodeJSON(["error": "No matching tracks found for trackIDs."]) }
            let insertNext = args["insertNext"] as? Bool ?? false
            let playNow = args["playNow"] as? Bool ?? false
            if insertNext, let currentIdx = model.currentIndex {
                let before = model.queueEditState()
                let newItems = resolved.map(QueueItem.init)
                model.queue.insert(contentsOf: newItems, at: min(model.queue.count, currentIdx + 1))
                model.registerQueueEdit(before, name: label ?? "Insert Next")
                model.saveQueue()
            } else {
                model.add(resolved, play: playNow)
            }
            return encodeJSON(["ok": true, "action": "add", "addedCount": resolved.count, "playlistCount": model.queue.count])

        case "replace":
            let ids = args["trackIDs"] as? [String] ?? []
            let resolved = ids.compactMap { byID[$0] }
            guard !resolved.isEmpty else { return encodeJSON(["error": "No matching tracks found for trackIDs."]) }
            let playNow = args["playNow"] as? Bool ?? false
            let before = model.queueEditState()
            model.queue = resolved.map(QueueItem.init)
            model.registerQueueEdit(before, name: label ?? "Replace Playlist")
            if playNow, let first = model.queue.first {
                model.playQueueItem(first.id)
            } else {
                model.saveQueue()
            }
            return encodeJSON(["ok": true, "action": "replace", "playlistCount": model.queue.count, "playing": playNow])

        case "remove":
            let indices = (args["indices"] as? [Int] ?? []).compactMap { idx -> Int? in
                let zero = idx - 1
                return (zero >= 0 && zero < model.queue.count) ? zero : nil
            }
            let removeIDs = Set(args["trackIDs"] as? [String] ?? [])
            var offsets = IndexSet(indices)
            if !removeIDs.isEmpty {
                for (i, item) in model.queue.enumerated() where removeIDs.contains(item.track.id) {
                    offsets.insert(i)
                }
            }
            guard !offsets.isEmpty else { return encodeJSON(["error": "No matching indices or trackIDs in Active Playlist."]) }
            model.removeQueue(offsets)
            return encodeJSON(["ok": true, "action": "remove", "removedCount": offsets.count, "playlistCount": model.queue.count])

        case "move":
            guard let from1 = args["fromIndex"] as? Int, let to1 = args["toIndex"] as? Int else {
                return encodeJSON(["error": "fromIndex and toIndex (1-based) are required for move."])
            }
            let from0 = from1 - 1
            guard from0 >= 0 && from0 < model.queue.count else {
                return encodeJSON(["error": "fromIndex \(from1) is out of range (1..\(model.queue.count))."])
            }
            let clampedTo0 = max(0, min(model.queue.count - 1, to1 - 1))
            let destination = clampedTo0 > from0 ? clampedTo0 + 1 : clampedTo0
            model.moveQueue(from: IndexSet(integer: from0), to: destination)
            return encodeJSON(["ok": true, "action": "move", "fromIndex": from1, "toIndex": clampedTo0 + 1, "playlistCount": model.queue.count])

        case "reorder":
            let order1 = args["orderIndices"] as? [Int] ?? []
            let count = model.queue.count
            guard !order1.isEmpty else { return encodeJSON(["error": "orderIndices (1-based) is required."]) }
            var used = Set<Int>()
            var reordered: [QueueItem] = []
            for idx1 in order1 {
                let idx0 = idx1 - 1
                if idx0 >= 0 && idx0 < count && used.insert(idx0).inserted {
                    reordered.append(model.queue[idx0])
                }
            }
            for i in 0..<count where !used.contains(i) {
                reordered.append(model.queue[i])
            }
            let before = model.queueEditState()
            model.queue = reordered
            model.registerQueueEdit(before, name: label ?? "Reorder Playlist")
            model.saveQueue()
            return encodeJSON(["ok": true, "action": "reorder", "playlistCount": model.queue.count])

        case "sort":
            let sortBy = args["sortBy"] as? String ?? "artist"
            let ascending = args["ascending"] as? Bool ?? true
            let before = model.queueEditState()
            if sortBy == "reverse" {
                model.queue.reverse()
            } else {
                model.queue.sort { a, b in
                    let ordered: Bool
                    switch sortBy {
                    case "artist": ordered = a.track.artist.localizedCaseInsensitiveCompare(b.track.artist) == .orderedAscending
                    case "album": ordered = a.track.album.localizedCaseInsensitiveCompare(b.track.album) == .orderedAscending
                    case "title": ordered = a.track.title.localizedCaseInsensitiveCompare(b.track.title) == .orderedAscending
                    case "year": ordered = (a.track.year ?? 0) < (b.track.year ?? 0)
                    case "duration": ordered = a.track.duration < b.track.duration
                    case "rating": ordered = a.track.rating < b.track.rating
                    case "playCount": ordered = a.track.playCount < b.track.playCount
                    default: ordered = a.track.title.localizedCaseInsensitiveCompare(b.track.title) == .orderedAscending
                    }
                    return ascending ? ordered : !ordered
                }
            }
            model.registerQueueEdit(before, name: label ?? "Sort Playlist")
            model.saveQueue()
            return encodeJSON(["ok": true, "action": "sort", "sortBy": sortBy, "ascending": ascending, "playlistCount": model.queue.count])

        case "shuffle":
            model.shuffleQueue()
            return encodeJSON(["ok": true, "action": "shuffle", "playlistCount": model.queue.count])

        case "deduplicate":
            var seenIDs = Set<String>()
            var seenKeys = Set<String>()
            var removeOffsets = IndexSet()
            for (i, item) in model.queue.enumerated() {
                let key = "\(item.track.artist.lowercased())|\(item.track.title.lowercased())"
                if !seenIDs.insert(item.track.id).inserted || !seenKeys.insert(key).inserted {
                    removeOffsets.insert(i)
                }
            }
            if !removeOffsets.isEmpty {
                model.removeQueue(removeOffsets)
            }
            return encodeJSON(["ok": true, "action": "deduplicate", "removedCount": removeOffsets.count, "playlistCount": model.queue.count])

        case "clear":
            model.clearQueue()
            return encodeJSON(["ok": true, "action": "clear", "playlistCount": model.queue.count])

        default:
            return encodeJSON(["error": "Unsupported action '\(action)'."])
        }
    }

    private static func executeManageSavedPlaylists(args: [String: Any], model: AppModel) async -> String {
        guard let action = args["action"] as? String else {
            return encodeJSON(["error": "Missing required 'action' parameter."])
        }
        switch action {
        case "list":
            let rows: [[String: Any]] = model.playlists.map { p in
                ["id": p.id, "name": p.name, "updatedAt": ISO8601DateFormatter().string(from: p.updatedAt)]
            }
            return encodeJSON(["count": rows.count, "playlists": rows])

        case "save_current":
            let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return encodeJSON(["error": "Playlist name is required."]) }
            guard !model.queue.isEmpty else { return encodeJSON(["error": "Active Playlist is empty."]) }
            let trackIDs = model.queue.map(\.track.id)
            do {
                model.playlists = try await model.performLibraryWork { store in
                    try store.savePlaylist(name: name, trackIDs: trackIDs)
                    return try store.playlists()
                }
                return encodeJSON(["ok": true, "name": name, "savedTrackCount": trackIDs.count])
            } catch {
                return encodeJSON(["error": error.localizedDescription])
            }

        case "create":
            let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let ids = args["trackIDs"] as? [String] ?? []
            guard !name.isEmpty, !ids.isEmpty else { return encodeJSON(["error": "name and non-empty trackIDs are required."]) }
            do {
                model.playlists = try await model.performLibraryWork { store in
                    try store.savePlaylist(name: name, trackIDs: ids)
                    return try store.playlists()
                }
                return encodeJSON(["ok": true, "name": name, "savedTrackCount": ids.count])
            } catch {
                return encodeJSON(["error": error.localizedDescription])
            }

        case "load":
            let id = args["playlistID"] as? String
            let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let target = model.playlists.first(where: { p in
                (id != nil && p.id == id) || (name != nil && p.name.localizedCaseInsensitiveCompare(name!) == .orderedSame)
            }) else {
                return encodeJSON(["error": "Saved playlist not found."])
            }
            do {
                let tracks = try await model.performLibraryWork { try $0.playlistTracks(id: target.id) }
                guard !tracks.isEmpty else { return encodeJSON(["error": "Saved playlist has no available tracks."]) }
                let replace = args["replace"] as? Bool ?? false
                let playNow = args["playNow"] as? Bool ?? false
                if replace {
                    let before = model.queueEditState()
                    model.queue = tracks.map(QueueItem.init)
                    model.registerQueueEdit(before, name: "Load \(target.name)")
                    if playNow, let first = model.queue.first { model.playQueueItem(first.id) }
                    else { model.saveQueue() }
                } else {
                    model.add(tracks, play: playNow)
                }
                return encodeJSON(["ok": true, "loadedName": target.name, "trackCount": tracks.count])
            } catch {
                return encodeJSON(["error": error.localizedDescription])
            }

        default:
            return encodeJSON(["error": "Unsupported action '\(action)'."])
        }
    }

    private static func executeControlPlayback(args: [String: Any], model: AppModel) -> String {
        guard let action = args["action"] as? String else {
            return encodeJSON(["error": "Missing required 'action' parameter."])
        }
        switch action {
        case "play":
            model.resumePlayback()
            return encodeJSON(["ok": true, "action": "play"])
        case "pause":
            model.pausePlayback()
            return encodeJSON(["ok": true, "action": "pause"])
        case "toggle":
            model.togglePlayback()
            return encodeJSON(["ok": true, "action": "toggle"])
        case "next":
            model.advance(manual: true)
            return encodeJSON(["ok": true, "action": "next"])
        case "previous":
            model.previous()
            return encodeJSON(["ok": true, "action": "previous"])
        case "stop":
            model.stopPlayback(clearCurrent: false)
            return encodeJSON(["ok": true, "action": "stop"])
        case "play_index":
            guard let idx1 = args["index"] as? Int else { return encodeJSON(["error": "1-based index is required."]) }
            let idx0 = idx1 - 1
            guard idx0 >= 0 && idx0 < model.queue.count else {
                return encodeJSON(["error": "Index \(idx1) is out of range (1..\(model.queue.count))."])
            }
            model.playQueueItem(model.queue[idx0].id)
            return encodeJSON(["ok": true, "action": "play_index", "index": idx1, "title": model.queue[idx0].track.title])
        case "seek":
            guard let seconds = args["seconds"] as? Double else { return encodeJSON(["error": "seconds is required."]) }
            model.seekPlayback(to: max(0, seconds))
            return encodeJSON(["ok": true, "action": "seek", "seconds": max(0, seconds)])
        default:
            return encodeJSON(["error": "Unsupported playback action '\(action)'."])
        }
    }

    private static func resolveLyricsTargetTrack(args: [String: Any], model: AppModel) -> TrackRecord? {
        if let id = (args["trackID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            if let match = model.tracks.first(where: { $0.id == id }) { return match }
            if let match = model.queue.first(where: { $0.track.id == id })?.track { return match }
            if model.currentTrack?.id == id { return model.currentTrack }
        }
        let requestedTitle = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let requestedArtist = (args["artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !requestedTitle.isEmpty {
            let foldedTitle = requestedTitle.lowercased()
            let foldedArtist = requestedArtist.lowercased()
            if let current = model.currentTrack,
               current.title.lowercased() == foldedTitle,
               foldedArtist.isEmpty || current.artist.lowercased().contains(foldedArtist) {
                return current
            }
            if let libraryMatch = model.tracks.first(where: { track in
                track.title.lowercased() == foldedTitle
                    && (foldedArtist.isEmpty || track.artist.lowercased().contains(foldedArtist))
            }) {
                return libraryMatch
            }
            return nil
        }
        return model.lyricsContextTrack ?? model.currentTrack
    }

    private static func executeGetLyrics(args: [String: Any], model: AppModel) async -> String {
        let targetTrack = resolveLyricsTargetTrack(args: args, model: model)
        let artist = (args["artist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? targetTrack?.artist ?? ""
        let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? targetTrack?.title ?? ""
        let album = (args["album"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? targetTrack?.album ?? ""

        // 1. Check Macarok's own library first (manual/pasted lyrics, embedded tags, .lrc sidecar, cache, OpenSubsonic, LRCLIB).
        if let track = targetTrack {
            if let result = try? await model.resolveLibraryLyrics(for: track, allowNetwork: true),
               let document = result.document, document.hasContent {
                let query = LyricsLookupQuery(track: track)
                let cachedLanguages = (try? await model.performLibraryWork {
                    try $0.cachedLyricsTranslationLanguages(for: query, sourceHash: document.translationSourceHash)
                }) ?? []
                var payload: [String: Any] = [
                    "found": true,
                    "trackID": track.id,
                    "artist": track.artist,
                    "title": track.title,
                    "source": document.source.rawValue,
                    "sourceTitle": document.source.title,
                    "isSynced": document.isSynced,
                    "isInstrumental": document.isInstrumental,
                    "lineCount": document.translationSourceLines.count,
                    "cachedTranslationLanguages": cachedLanguages,
                    "lyrics": String(document.plainText.prefix(8_000))
                ]
                if document.isSynced, let lrc = document.lrcText {
                    payload["lrcPreview"] = String(lrc.prefix(4_000))
                }
                return encodeJSON(payload)
            }
        }

        // 2. Fall back to multi-strategy advanced LRCLIB search.
        guard !title.isEmpty || !artist.isEmpty else {
            return encodeJSON(["error": "No track specified or playing."])
        }
        let lookupTrack = targetTrack ?? TrackRecord(id: "lyrics-lookup", sourceID: "lookup", title: title, artist: artist, album: album)
        let query = LyricsLookupQuery(
            sourceID: lookupTrack.sourceID,
            trackID: lookupTrack.id,
            title: title,
            artist: artist,
            album: album,
            duration: lookupTrack.duration
        )
        do {
            let candidates = try await model.lyricsResolver.searchAdvanced(query)
            guard let best = candidates.first else {
                return encodeJSON([
                    "found": false,
                    "artist": artist,
                    "title": title,
                    "trackID": targetTrack?.id ?? "",
                    "hint": "No lyrics were found in local files or LRCLIB. Use `web_search` + `fetch_web_page` to find the lyrics on the web, then call `save_lyrics` to inject them directly into Macarok's Lyrics pane."
                ])
            }
            var payload: [String: Any] = [
                "found": true,
                "artist": best.artist,
                "title": best.title,
                "album": best.album,
                "source": best.document.source.rawValue,
                "isSynced": best.document.isSynced,
                "candidateCount": candidates.count,
                "lyrics": String(best.document.plainText.prefix(8_000))
            ]
            if let trackID = targetTrack?.id { payload["trackID"] = trackID }
            if best.document.isSynced, let lrc = best.document.lrcText {
                payload["lrcPreview"] = String(lrc.prefix(4_000))
            }
            return encodeJSON(payload)
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeSaveLyrics(args: [String: Any], model: AppModel) async -> String {
        guard let lyricsText = (args["lyrics"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !lyricsText.isEmpty else {
            return encodeJSON(["error": "lyrics text is required."])
        }
        guard let track = resolveLyricsTargetTrack(args: args, model: model) else {
            return encodeJSON(["error": "No target track found in Macarok. Play or select a track, or specify trackID."])
        }
        let writeToFiles = args["writeToFiles"] as? Bool ?? false
        let openLyricsPane = args["openLyricsPane"] as? Bool ?? false
        do {
            let saved = try await model.saveManualLyrics(lyricsText, for: track, writeToFiles: writeToFiles)
            if openLyricsPane {
                model.contextMode = .lyrics
            }
            model.status = "Saved lyrics for “\(track.title)”."
            return encodeJSON([
                "ok": true,
                "trackID": track.id,
                "title": track.title,
                "artist": track.artist,
                "isSynced": saved.isSynced,
                "lineCount": saved.translationSourceLines.count,
                "writtenToFiles": writeToFiles,
                "source": saved.source.rawValue
            ])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeTranslateLyrics(args: [String: Any], model: AppModel) async -> String {
        guard let targetLanguage = (args["targetLanguage"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !targetLanguage.isEmpty else {
            return encodeJSON(["error": "targetLanguage is required (e.g. 'French', 'English', 'Spanish')."])
        }
        guard let track = resolveLyricsTargetTrack(args: args, model: model) else {
            return encodeJSON(["error": "No target track found in Macarok. Play or select a track, or specify trackID."])
        }
        let forceRetranslate = args["forceRetranslate"] as? Bool ?? false
        let modeRaw = (args["displayMode"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "bilingual"
        let displayMode = LyricsTranslationMode(rawValue: modeRaw) ?? .bilingual

        do {
            let result = try await model.resolveLibraryLyrics(for: track, allowNetwork: true)
            guard let document = result.document, document.hasContent, !document.isInstrumental else {
                return encodeJSON([
                    "error": "No lyrics are loaded for \"\(track.title)\" yet. Find and save lyrics first with `get_lyrics` or `web_search` + `fetch_web_page` + `save_lyrics`."
                ])
            }

            let query = LyricsLookupQuery(track: track)
            let sourceLines = document.translationSourceLines
            let sourceHash = document.translationSourceHash

            let translation: LyricsTranslationDocument
            if let providedLines = args["translatedLines"] as? [String], !providedLines.isEmpty {
                var aligned = Array(repeating: "", count: sourceLines.count)
                let nonEmpty = sourceLines.indices.filter { !sourceLines[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if providedLines.count == sourceLines.count {
                    aligned = providedLines
                } else if providedLines.count == nonEmpty.count {
                    for (offset, idx) in nonEmpty.enumerated() { aligned[idx] = providedLines[offset] }
                } else {
                    for (offset, idx) in nonEmpty.enumerated() {
                        aligned[idx] = offset < providedLines.count ? providedLines[offset] : sourceLines[idx]
                    }
                }
                translation = LyricsTranslationDocument(
                    targetLanguage: targetLanguage,
                    lines: aligned,
                    sourceHash: sourceHash,
                    providerName: "Macarok AI Assistant"
                )
            } else if !forceRetranslate,
                      let cached = try? await model.performLibraryWork({
                          try $0.cachedLyricsTranslation(for: query, targetLanguage: targetLanguage, sourceHash: sourceHash)
                      }) {
                translation = cached
            } else {
                translation = try await model.aiAssistant.translateLyricsDocument(
                    document,
                    targetLanguage: targetLanguage,
                    track: track,
                    model: model
                )
            }

            model.settings.lyricsTranslationLanguage = targetLanguage
            model.settings.lyricsTranslationMode = displayMode
            try await model.saveLyricsTranslation(translation, for: track)
            model.status = "Translated lyrics for “\(track.title)” to \(targetLanguage)."

            return encodeJSON([
                "ok": true,
                "trackID": track.id,
                "title": track.title,
                "artist": track.artist,
                "targetLanguage": translation.targetLanguage,
                "detectedSourceLanguage": translation.detectedSourceLanguage ?? "",
                "displayMode": displayMode.rawValue,
                "isSynced": document.isSynced,
                "lineCount": translation.lines.count,
                "translatedLyrics": String(translation.translatedText.prefix(6_000))
            ])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeSearchPodcasts(args: [String: Any]) async -> String {
        let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let country = (args["country"] as? String)?.uppercased() ?? "US"
        let limit = max(1, min(15, args["limit"] as? Int ?? 8))
        guard !query.isEmpty else { return encodeJSON(["error": "Empty podcast search query."]) }
        do {
            let shows = try await podcastCatalog.search(query, country: country)
            let rows: [[String: Any]] = shows.prefix(limit).map { s in
                [
                    "title": s.title,
                    "author": s.author,
                    "genre": s.genre,
                    "feedURL": s.feedURL?.absoluteString ?? ""
                ]
            }
            return encodeJSON(["count": rows.count, "shows": rows])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeSearchWebRadio(args: [String: Any]) async -> String {
        var filter = RadioSearchFilter()
        filter.query = (args["query"] as? String) ?? ""
        if let tag = args["tag"] as? String, !tag.isEmpty { filter.tags = RadioFacetSelection(selected: [tag]) }
        if let country = args["country"] as? String, !country.isEmpty { filter.countries = RadioFacetSelection(selected: [country]) }
        if let lang = args["language"] as? String, !lang.isEmpty { filter.languages = RadioFacetSelection(selected: [lang]) }
        if let codec = args["codec"] as? String, !codec.isEmpty { filter.formats = RadioFacetSelection(selected: [codec]) }
        let limit = max(1, min(15, args["limit"] as? Int ?? 8))
        do {
            let stations = try await radioBrowser.search(filter)
            var rows: [[String: Any]] = []
            for s in stations.prefix(limit) {
                rows.append([
                    "name": s.name,
                    "streamURL": s.streamURL,
                    "homepageURL": s.homepage ?? "",
                    "country": s.country,
                    "language": s.language,
                    "codec": s.codec,
                    "bitrate": s.bitrate,
                    "tags": s.tags
                ])
            }
            return encodeJSON(["count": rows.count, "stations": rows])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executePlayRadioStation(args: [String: Any], model: AppModel) async -> String {
        guard let name = args["name"] as? String, !name.isEmpty,
              let streamURL = args["streamURL"] as? String, !streamURL.isEmpty else {
            return encodeJSON(["error": "name and streamURL are required."])
        }
        let station = RadioStationRecord(
            name: name,
            streamURL: streamURL,
            homepage: args["homepageURL"] as? String,
            country: args["country"] as? String ?? "",
            tags: args["tags"] as? String ?? ""
        )
        let playNow = args["playNow"] as? Bool ?? true
        if playNow {
            await model.radio?.addToPlaylist(station, playNow: true)
        } else {
            await model.radio?.saveFavorite(station)
        }
        return encodeJSON(["ok": true, "station": name, "playing": playNow])
    }

    private static func executeSearchInternetArchive(args: [String: Any]) async -> String {
        let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let collectionName = args["collection"] as? String ?? "liveMusicArchive"
        let collection: ArchiveCollection = collectionName == "librivox" ? .librivox : .liveMusic
        let limit = max(1, min(15, args["limit"] as? Int ?? 8))
        guard !query.isEmpty else { return encodeJSON(["error": "Empty query."]) }
        let request: ArchiveBrowseRequest = collection == .librivox
            ? .books(search: query, language: nil, sort: .popular)
            : .artists(search: query, sort: .popular)
        do {
            let response = try await archiveClient.search(request, collection: collection, page: 1)
            let rows: [[String: Any]] = response.value.results.prefix(limit).map { item in
                ["id": item.id, "title": item.title, "creator": item.creator, "year": item.year ?? 0]
            }
            return encodeJSON(["count": rows.count, "collection": collectionName, "items": rows])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeWebSearch(args: [String: Any], configuration: AIConfiguration) async -> String {
        guard configuration.webSearchEnabled else { return encodeJSON(["error": "Web search is disabled in AI Parameters."]) }
        let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let limit = max(1, min(10, args["limit"] as? Int ?? 6))
        guard !query.isEmpty else { return encodeJSON(["error": "Empty search query."]) }
        do {
            let results = try await webSearchClient.search(
                query: query,
                limit: limit,
                provider: configuration.webSearchProvider,
                externalURL: configuration.externalSearchURL,
                language: configuration.voiceLanguage
            )
            let rows: [[String: Any]] = results.map { r in
                ["title": r.title, "url": r.url, "snippet": r.snippet, "engine": r.engine ?? ""]
            }
            return encodeJSON(["provider": configuration.webSearchProvider.title, "count": rows.count, "results": rows])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeFetchWebPage(args: [String: Any], configuration: AIConfiguration) async -> String {
        guard configuration.webSearchEnabled else { return encodeJSON(["error": "Web search is disabled in AI Parameters."]) }
        let rawURL = (args["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let maxChars = max(500, min(24_000, args["maxCharacters"] as? Int ?? 12_000))
        guard !rawURL.isEmpty else { return encodeJSON(["error": "url is required."]) }
        do {
            let page = try await webSearchClient.fetchPageText(urlString: rawURL, maxCharacters: maxChars)
            return encodeJSON([
                "url": page.url,
                "title": page.title,
                "truncated": page.truncated,
                "text": page.text
            ])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeCreateSmartPlaylist(args: [String: Any], model: AppModel) -> String {
        guard let name = args["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return encodeJSON(["error": "Smart playlist name is required."])
        }
        let matchMode = SmartPlaylistMatchMode(rawValue: args["matchMode"] as? String ?? "all") ?? .all
        let sort = SmartPlaylistSort(rawValue: args["sort"] as? String ?? "highestRated") ?? .highestRated
        let limit = max(1, min(500, args["limit"] as? Int ?? 50))
        let rawRules = args["rules"] as? [[String: Any]] ?? []
        let rules: [SmartPlaylistRule] = rawRules.compactMap { entry in
            guard let fieldRaw = entry["field"] as? String, let field = SmartPlaylistField(rawValue: fieldRaw),
                  let opRaw = entry["op"] as? String, let op = SmartPlaylistOperator(rawValue: opRaw) else { return nil }
            let val = entry["value"] as? String ?? ""
            return SmartPlaylistRule(field: field, op: op, value: val)
        }
        let record = SmartPlaylistRecord(name: name, matchMode: matchMode, rules: rules, sort: sort, limit: limit)
        model.saveSmartPlaylist(record)
        let matched = model.evaluateSmartPlaylist(record)
        let loadNow = args["loadNow"] as? Bool ?? false
        let playNow = args["playNow"] as? Bool ?? false
        if loadNow || playNow {
            model.loadSmartPlaylist(record, replace: true, play: playNow)
        }
        return encodeJSON([
            "saved": true,
            "id": record.id,
            "name": record.name,
            "matchedTrackCount": matched.count,
            "loaded": loadNow || playNow,
            "playing": playNow
        ])
    }

    private static func executePlayTracks(args: [String: Any], model: AppModel) -> String {
        let ids = args["trackIDs"] as? [String] ?? []
        let byID = Dictionary(model.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let resolved = ids.compactMap { byID[$0] }
        guard !resolved.isEmpty else { return encodeJSON(["error": "No matching tracks found for provided trackIDs."]) }
        let replace = args["replace"] as? Bool ?? true
        let playNow = args["playNow"] as? Bool ?? true
        let label = args["label"] as? String ?? "AI Smart Mix"
        if replace {
            let before = model.queueEditState()
            model.queue = resolved.map(QueueItem.init)
            model.registerQueueEdit(before, name: label)
            if playNow, let first = model.queue.first {
                model.playQueueItem(first.id)
            } else {
                model.saveQueue()
            }
        } else {
            model.add(resolved, play: playNow)
        }
        return encodeJSON(["ok": true, "queuedCount": resolved.count, "replace": replace, "playing": playNow])
    }

    private static func executeUpdateAudioSettings(args: [String: Any], model: AppModel) -> String {
        var applied: [String] = []
        if let raw = args["replayGainMode"] as? String, let mode = ReplayGainMode(rawValue: raw) {
            model.settings.replayGainMode = mode
            applied.append("replayGainMode=\(mode.rawValue)")
        }
        if let preamp = args["replayGainPreamp"] as? Double {
            model.settings.replayGainPreamp = Float(min(12, max(-12, preamp)))
            applied.append("replayGainPreamp=\(model.settings.replayGainPreamp)")
        }
        if let eqEnabled = args["equalizerEnabled"] as? Bool {
            model.settings.equalizer.isEnabled = eqEnabled
            applied.append("equalizerEnabled=\(eqEnabled)")
        }
        if let presetName = args["equalizerPreset"] as? String, !presetName.isEmpty {
            let allPresets = model.allEqualizerPresets
            if let preset = allPresets.first(where: { $0.name.localizedCaseInsensitiveCompare(presetName) == .orderedSame }) {
                model.settings.equalizer.apply(preset)
                applied.append("equalizerPreset=\(preset.name)")
            }
        }
        if let speed = args["playbackRate"] as? Double {
            model.activePlaybackRate = min(2.5, max(0.5, speed))
            applied.append("playbackRate=\(model.activePlaybackRate)")
        }
        if let minutes = args["sleepTimerMinutes"] as? Int, minutes > 0 {
            model.setSleepTimer(.minutes(minutes))
            applied.append("sleepTimer=\(minutes)m")
        } else if let modeStr = args["sleepTimerMode"] as? String {
            switch modeStr {
            case "off": model.cancelSleepTimer(); applied.append("sleepTimer=off")
            case "endOfTrack": model.setSleepTimer(.endOfTrack); applied.append("sleepTimer=endOfTrack")
            case "endOfAlbum": model.setSleepTimer(.endOfAlbum); applied.append("sleepTimer=endOfAlbum")
            default: break
            }
        }
        if let stopAfter = args["stopAfterCurrentTrack"] as? Bool {
            if stopAfter {
                if let currentID = model.currentQueueID { model.stopAfterQueueID = currentID }
            } else {
                model.stopAfterQueueID = nil
            }
            applied.append("stopAfterCurrentTrack=\(stopAfter)")
        }
        if let appearanceStr = args["appearance"] as? String, let appearance = Appearance(rawValue: appearanceStr) {
            model.settings.appearance = appearance
            applied.append("appearance=\(appearance.rawValue)")
        }
        return encodeJSON(["ok": true, "applied": applied])
    }

    // MARK: - Podcast subscription

    private static func executeSubscribePodcast(args: [String: Any], model: AppModel) async -> String {
        let feedURL = (args["feedURL"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !feedURL.isEmpty else { return encodeJSON(["error": "feedURL is required"]) }
        do {
            try await model.addPodcast(address: feedURL)
            return encodeJSON(["ok": true, "feedURL": feedURL, "title": args["title"] as? String ?? feedURL])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    // MARK: - Metadata Audit & AI Retagging

    private static func executeAuditLibraryMetadata(args: [String: Any], model: AppModel) -> String {
        let query = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artistFilter = (args["artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let albumFilter = (args["album"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let issueFilter = (args["issue"] as? String ?? "all").lowercased()
        let limit = max(1, min(40, args["limit"] as? Int ?? 20))

        let musicTracks = model.tracks.filter { track in
            guard track.isAvailable, let src = model.sourcesByID[track.sourceID] else { return false }
            guard src.kind == .local || src.kind == .openSubsonic else { return false }
            if !artistFilter.isEmpty && !track.artist.lowercased().contains(artistFilter) && !track.albumArtist.lowercased().contains(artistFilter) { return false }
            if !albumFilter.isEmpty && !track.album.lowercased().contains(albumFilter) { return false }
            if !query.isEmpty {
                let hay = "\(track.title) \(track.artist) \(track.album) \(track.genre ?? "")".lowercased()
                if !hay.contains(query) { return false }
            }
            return true
        }

        if issueFilter == "duplicates" {
            var groups: [String: [TrackRecord]] = [:]
            for t in musicTracks {
                let key = "\(t.artist.lowercased().trimmingCharacters(in: .whitespaces))|\(t.title.lowercased().trimmingCharacters(in: .whitespaces))"
                groups[key, default: []].append(t)
            }
            let dupes = groups.values.filter { $0.count > 1 }.prefix(limit).map { bucket -> [String: Any] in
                [
                    "artist": bucket[0].artist,
                    "title": bucket[0].title,
                    "count": bucket.count,
                    "tracks": bucket.map { ["id": $0.id, "album": $0.album, "format": $0.format, "duration": Int($0.duration)] }
                ]
            }
            return encodeJSON(["issue": "duplicates", "duplicateGroups": dupes, "totalMatchedTracks": musicTracks.count])
        }

        // Album-artist consistency check per album
        var albumArtistsByAlbum: [String: Set<String>] = [:]
        for t in musicTracks where !t.album.isEmpty {
            albumArtistsByAlbum[t.album.lowercased(), default: []].insert(t.albumArtist.trimmingCharacters(in: .whitespaces))
        }

        var findings: [[String: Any]] = []
        for t in musicTracks {
            var issues: [String] = []
            if (t.genre ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append("missing_genre")
            }
            if t.year == nil || (t.year ?? 0) <= 0 {
                issues.append("missing_year")
            }
            if t.trackNumber == nil || (t.trackNumber ?? 0) <= 0 {
                issues.append("missing_track_number")
            }
            if (albumArtistsByAlbum[t.album.lowercased()]?.count ?? 0) > 1 {
                issues.append("inconsistent_album_artist")
            }
            if issueFilter != "all" {
                guard issues.contains(issueFilter) else { continue }
            } else if issues.isEmpty {
                continue
            }
            findings.append([
                "id": t.id,
                "title": t.title,
                "artist": t.artist,
                "albumArtist": t.albumArtist,
                "album": t.album,
                "year": t.year ?? 0,
                "genre": t.genre ?? "",
                "trackNumber": t.trackNumber ?? 0,
                "discNumber": t.discNumber ?? 0,
                "sourceKind": model.sourcesByID[t.sourceID]?.kind.rawValue ?? "local",
                "issues": issues
            ])
            if findings.count >= limit { break }
        }

        return encodeJSON([
            "issueFilter": issueFilter,
            "scannedTracks": musicTracks.count,
            "findingsCount": findings.count,
            "findings": findings
        ])
    }

    private static func executeProposeMetadataEdits(args: [String: Any], model: AppModel) -> String {
        let title = (args["title"] as? String ?? "Metadata Cleanup Proposal").trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = (args["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let source = (args["source"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawEdits = args["edits"] as? [[String: Any]] ?? []
        guard !rawEdits.isEmpty else { return encodeJSON(["error": "edits array is required and must not be empty"]) }

        let tracksByID = Dictionary(uniqueKeysWithValues: model.tracks.map { ($0.id, $0) })
        var items: [AIMetadataTrackDiff] = []

        for edit in rawEdits {
            guard let trackID = edit["trackID"] as? String, let track = tracksByID[trackID] else { continue }
            var changes: [AIMetadataFieldDiff] = []

            func recordString(_ field: String, current: String, key: String) {
                if let newVal = edit[key] as? String {
                    let trimmed = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed != current {
                        changes.append(AIMetadataFieldDiff(field: field, before: current.isEmpty ? "—" : current, after: trimmed))
                    }
                }
            }
            func recordInt(_ field: String, current: Int?, key: String) {
                let parsed: Int?
                if let i = edit[key] as? Int { parsed = i }
                else if let s = edit[key] as? String, let i = Int(s) { parsed = i }
                else { parsed = nil }
                if let newVal = parsed, newVal != current {
                    changes.append(AIMetadataFieldDiff(field: field, before: current.map(String.init) ?? "—", after: String(newVal)))
                }
            }

            recordString("title", current: track.title, key: "title")
            recordString("artist", current: track.artist, key: "artist")
            recordString("albumArtist", current: track.albumArtist, key: "albumArtist")
            recordString("album", current: track.album, key: "album")
            recordString("genre", current: track.genre ?? "", key: "genre")
            recordInt("year", current: track.year, key: "year")
            recordInt("trackNumber", current: track.trackNumber, key: "trackNumber")
            recordInt("discNumber", current: track.discNumber, key: "discNumber")

            if !changes.isEmpty {
                items.append(AIMetadataTrackDiff(
                    trackID: track.id,
                    trackTitle: track.title,
                    trackArtist: track.artist,
                    trackAlbum: track.album,
                    changes: changes,
                    reason: edit["reason"] as? String
                ))
            }
        }

        guard !items.isEmpty else {
            return encodeJSON(["ok": false, "message": "No effective tag differences were found for the specified trackIDs."])
        }

        let proposal = AIMetadataDiffProposal(
            title: title.isEmpty ? "Metadata Cleanup Proposal" : title,
            summary: summary.isEmpty ? "\(items.count) track(s) ready for review. No files have been modified yet." : summary,
            source: source,
            items: items,
            status: "pending"
        )
        let encoder = JSONEncoder()
        let proposalJSON = (try? encoder.encode(proposal)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return encodeJSON([
            "ok": true,
            "proposalID": proposal.id,
            "trackCount": items.count,
            "message": "Interactive before/after diff card created in chat. Wait for the user to review and click Apply Selected.",
            "proposalJSON": proposalJSON
        ])
    }

    private static func executeApplyMetadataEdits(args: [String: Any], model: AppModel) async -> String {
        let rawEdits = args["edits"] as? [[String: Any]] ?? []
        guard !rawEdits.isEmpty else { return encodeJSON(["error": "edits array is required"]) }
        let tracksByID = Dictionary(uniqueKeysWithValues: model.tracks.map { ($0.id, $0) })

        var applied = 0
        var errors: [String] = []

        for edit in rawEdits {
            guard let trackID = edit["trackID"] as? String, let original = tracksByID[trackID] else {
                errors.append("Track not found: \(edit["trackID"] as? String ?? "?")")
                continue
            }
            var updated = original
            if let v = edit["title"] as? String { updated.title = v.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let v = edit["artist"] as? String { updated.artist = v.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let v = edit["albumArtist"] as? String { updated.albumArtist = v.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let v = edit["album"] as? String { updated.album = v.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let v = edit["genre"] as? String {
                let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
                updated.genre = trimmed.isEmpty ? nil : trimmed
            }
            if let y = edit["year"] as? Int { updated.year = y > 0 ? y : nil }
            else if let ys = edit["year"] as? String, let y = Int(ys) { updated.year = y > 0 ? y : nil }
            if let tn = edit["trackNumber"] as? Int { updated.trackNumber = tn > 0 ? tn : nil }
            if let dn = edit["discNumber"] as? Int { updated.discNumber = dn > 0 ? dn : nil }

            do {
                try await model.applyMetadataEdits(original: original, edited: updated, releaseID: nil, lockMetadata: false)
                applied += 1
            } catch {
                errors.append("\(original.title): \(error.localizedDescription)")
            }
        }

        return encodeJSON(["ok": errors.isEmpty, "appliedCount": applied, "errors": errors])
    }

    private static func executeIdentifyTrackAudio(args: [String: Any], model: AppModel) async -> String {
        guard let trackID = args["trackID"] as? String,
              let track = model.tracks.first(where: { $0.id == trackID }) else {
            return encodeJSON(["error": "Track not found for trackID."])
        }
        guard let clientKey = try? AcoustIDClientKeyStore.load(),
              !clientKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return encodeJSON([
                "error": "No AcoustID application client key saved yet. Ask the user to add a free key in Settings › Services › AcoustID, or call request_manual_identification so they can identify the track manually."
            ])
        }
        let chromaprint = ChromaprintClient()
        guard chromaprint.isAvailable else {
            return encodeJSON(["error": AudioIdentificationError.helperUnavailable.localizedDescription])
        }
        do {
            let prepared = try await model.prepareIdentificationAudio(for: track)
            defer {
                if prepared.isTemporary {
                    try? FileManager.default.removeItem(at: prepared.url.deletingLastPathComponent())
                }
            }
            let fp = try await chromaprint.fingerprint(url: prepared.url, isCUETrack: track.isCUETrack)
            let matches = try await MetadataServices.acoustID.lookup(fp, clientKey: clientKey)
            let rows: [[String: Any]] = matches.prefix(6).map { m in
                [
                    "recordingID": m.recordingID,
                    "title": m.title,
                    "artist": m.artist,
                    "albums": m.albums,
                    "score": Int((m.score * 100).rounded()),
                    "duration": Int(m.duration ?? 0)
                ]
            }
            return encodeJSON([
                "ok": true,
                "trackID": track.id,
                "currentTitle": track.title,
                "matchCount": rows.count,
                "matches": rows
            ])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeSearchMusicBrainz(args: [String: Any]) async -> String {
        do {
            if let releaseID = (args["releaseID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !releaseID.isEmpty {
                let detail = try await MetadataServices.musicBrainz.release(id: releaseID)
                return encodeJSON([
                    "release": [
                        "id": detail.release.id,
                        "title": detail.release.title,
                        "artist": detail.release.artist,
                        "year": detail.release.year ?? 0,
                        "country": detail.release.country ?? "",
                        "trackCount": detail.tracks.count
                    ],
                    "tracks": detail.tracks.prefix(40).map { t in
                        [
                            "trackNumber": t.position,
                            "discNumber": t.discNumber,
                            "title": t.title,
                            "artist": t.artist,
                            "duration": Int(t.duration ?? 0)
                        ]
                    }
                ])
            }
            let artist = (args["artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let album = (args["album"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !artist.isEmpty || !album.isEmpty else {
                return encodeJSON(["error": "Provide artist/album or a releaseID."])
            }
            let limit = max(1, min(10, args["limit"] as? Int ?? 6))
            let releases = try await MetadataServices.musicBrainz.searchReleases(artist: artist, album: album, limit: limit)
            return encodeJSON([
                "count": releases.count,
                "releases": releases.map { r in
                    [
                        "id": r.id,
                        "title": r.title,
                        "artist": r.artist,
                        "year": r.year ?? 0,
                        "country": r.country ?? "",
                        "trackCount": r.trackCount
                    ]
                }
            ])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeRequestManualIdentification(args: [String: Any], model: AppModel) -> String {
        let raw = args["tracks"] as? [[String: Any]] ?? []
        let tracksByID = Dictionary(uniqueKeysWithValues: model.tracks.map { ($0.id, $0) })
        var rows: [[String: Any]] = []
        for entry in raw {
            guard let id = entry["trackID"] as? String, let t = tracksByID[id] else { continue }
            rows.append([
                "id": t.id,
                "title": t.title,
                "artist": t.artist,
                "album": t.album,
                "source": model.sourcesByID[t.sourceID]?.name ?? "",
                "reason": (entry["reason"] as? String) ?? "Needs manual identification"
            ])
        }
        return encodeJSON(["ok": true, "manualTracks": rows, "count": rows.count])
    }

    // MARK: - OpenSubsonic / Navidrome Dedicated Tools

    private static func resolveSubsonicSource(named name: String?, model: AppModel) -> SourceRecord? {
        let sources = model.openSubsonicSources
        guard !sources.isEmpty else { return nil }
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let exact = sources.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) {
                return exact
            }
        }
        return sources.first
    }

    private static func executeSearchSubsonic(args: [String: Any], model: AppModel) async -> String {
        guard let source = resolveSubsonicSource(named: args["sourceName"] as? String, model: model) else {
            return encodeJSON(["error": "No OpenSubsonic / Navidrome server is connected in Macarok."])
        }
        let mode = (args["mode"] as? String ?? "search").lowercased()
        let query = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = max(1, min(30, args["limit"] as? Int ?? 15))

        do {
            let client = try await model.subsonicClient(source)
            switch mode {
            case "search":
                guard !query.isEmpty else { return encodeJSON(["error": "query is required for mode=search"]) }
                let results = try await client.searchDetailed(query, songCount: limit, albumCount: min(limit, 10), artistCount: min(limit, 10))
                return encodeJSON([
                    "server": source.name,
                    "mode": "search",
                    "songs": results.songs.prefix(limit).map { s -> [String: Any] in
                        [
                            "localTrackID": StableID.make(source.id, "opensubsonic", s.id),
                            "remoteID": s.id,
                            "title": s.title,
                            "artist": s.artist,
                            "album": s.album,
                            "year": s.year ?? 0,
                            "genre": s.genre ?? "",
                            "duration": Int(s.duration)
                        ]
                    },
                    "albums": results.albums.map { ["id": $0.id, "title": $0.title, "artist": $0.artist, "year": $0.year ?? 0, "songCount": $0.songCount] },
                    "artists": results.artists.map { ["id": $0.id, "name": $0.name, "albumCount": $0.albumCount] }
                ])

            case "starred":
                let songs = try await client.starredTracks()
                return encodeJSON([
                    "server": source.name,
                    "mode": "starred",
                    "count": songs.count,
                    "songs": songs.prefix(limit).map { s -> [String: Any] in
                        [
                            "localTrackID": StableID.make(source.id, "opensubsonic", s.id),
                            "remoteID": s.id,
                            "title": s.title,
                            "artist": s.artist,
                            "album": s.album,
                            "year": s.year ?? 0,
                            "genre": s.genre ?? ""
                        ]
                    }
                ])

            case "recent", "newest", "frequent", "highest", "random":
                let albums = try await client.albums(offset: 0, size: limit, type: mode)
                return encodeJSON([
                    "server": source.name,
                    "mode": mode,
                    "albums": albums.map { ["id": $0.id, "title": $0.title, "artist": $0.artist, "year": $0.year ?? 0, "songCount": $0.songCount] }
                ])

            default:
                return encodeJSON(["error": "Unsupported mode: \(mode)"])
            }
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeGetSubsonicGenres(args: [String: Any], model: AppModel) async -> String {
        guard let source = resolveSubsonicSource(named: args["sourceName"] as? String, model: model) else {
            return encodeJSON(["error": "No OpenSubsonic / Navidrome server is connected in Macarok."])
        }
        do {
            let client = try await model.subsonicClient(source)
            let genres = try await client.genres().sorted { $0.songCount > $1.songCount }
            return encodeJSON([
                "server": source.name,
                "totalGenres": genres.count,
                "genres": genres.prefix(40).map { ["name": $0.name, "songCount": $0.songCount, "albumCount": $0.albumCount] }
            ])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeSyncSubsonicPlaylists(args: [String: Any], model: AppModel) async -> String {
        guard let source = resolveSubsonicSource(named: args["sourceName"] as? String, model: model) else {
            return encodeJSON(["error": "No OpenSubsonic / Navidrome server is connected in Macarok."])
        }
        let action = (args["action"] as? String ?? "list").lowercased()
        do {
            let client = try await model.subsonicClient(source)
            switch action {
            case "list":
                let playlists = try await client.playlists()
                return encodeJSON([
                    "server": source.name,
                    "playlists": playlists.map {
                        ["id": $0.id, "name": $0.name, "songCount": $0.songCount, "duration": Int($0.duration), "owner": $0.owner ?? ""]
                    }
                ])

            case "import":
                let playlists = try await client.playlists()
                let pid = args["playlistID"] as? String
                let name = args["name"] as? String
                guard let target = playlists.first(where: {
                    (pid != nil && $0.id == pid) || (name != nil && $0.name.localizedCaseInsensitiveCompare(name!) == .orderedSame)
                }) else {
                    return encodeJSON(["error": "Remote playlist not found on \(source.name)."])
                }
                let playNow = args["playNow"] as? Bool ?? false
                let saveLocally = args["saveLocally"] as? Bool ?? true
                await model.importOpenSubsonicPlaylist(target, from: source, play: playNow, saveLocally: saveLocally)
                return encodeJSON(["ok": true, "server": source.name, "imported": target.name, "songCount": target.songCount, "playing": playNow])

            case "export_active":
                guard model.settings.ai.navidromeMCPAllowWrite else {
                    return encodeJSON(["error": "Navidrome write actions are disabled in Settings › AI."])
                }
                let name = (args["name"] as? String ?? "Macarok Mix").trimmingCharacters(in: .whitespacesAndNewlines)
                let count = try await model.exportActivePlaylistToOpenSubsonic(name: name, source: source)
                return encodeJSON(["ok": true, "server": source.name, "exportedName": name, "trackCount": count])

            case "create":
                guard model.settings.ai.navidromeMCPAllowWrite else {
                    return encodeJSON(["error": "Navidrome write actions are disabled in Settings › AI."])
                }
                let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let rawIDs = args["songIDs"] as? [String] ?? []
                guard !name.isEmpty, !rawIDs.isEmpty else {
                    return encodeJSON(["error": "name and songIDs are required for create"])
                }
                // Accept either Macarok trackIDs or raw remote songIDs
                let tracksByID = Dictionary(uniqueKeysWithValues: model.tracks.map { ($0.id, $0) })
                let remoteIDs = rawIDs.compactMap { id -> String? in
                    if let local = tracksByID[id], local.sourceID == source.id { return local.remoteID }
                    return id
                }
                let created = try await client.createPlaylist(name: name, songIDs: remoteIDs)
                return encodeJSON(["ok": true, "server": source.name, "playlistID": created?.id ?? "", "name": name, "songCount": remoteIDs.count])

            default:
                return encodeJSON(["error": "Unknown action: \(action)"])
            }
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    private static func executeStarOrRateSubsonic(args: [String: Any], model: AppModel) async -> String {
        guard model.settings.ai.navidromeMCPAllowWrite else {
            return encodeJSON(["error": "Navidrome write actions are disabled in Settings › AI."])
        }
        var remoteSongID = args["remoteSongID"] as? String
        var targetSource = resolveSubsonicSource(named: args["sourceName"] as? String, model: model)

        if let trackID = args["trackID"] as? String,
           let track = model.tracks.first(where: { $0.id == trackID }) {
            remoteSongID = track.remoteID
            if let src = model.sourcesByID[track.sourceID], src.kind == .openSubsonic {
                targetSource = src
            }
        }

        guard let source = targetSource, let songID = remoteSongID, !songID.isEmpty else {
            return encodeJSON(["error": "Could not resolve an OpenSubsonic server or remote song ID."])
        }

        do {
            let client = try await model.subsonicClient(source)
            var applied: [String] = []
            if let starred = args["starred"] as? Bool {
                if starred { try await client.star(songID: songID); applied.append("starred=true") }
                else { try await client.unstar(songID: songID); applied.append("starred=false") }
            }
            if let rating = args["rating"] as? Int {
                try await client.setRating(songID: songID, rating: rating)
                applied.append("rating=\(min(5, max(0, rating)))")
            }
            return encodeJSON(["ok": true, "server": source.name, "remoteSongID": songID, "applied": applied])
        } catch {
            return encodeJSON(["error": error.localizedDescription])
        }
    }

    // MARK: - AI Routines Tools

    private static func executeListRoutines(model: AppModel) -> String {
        let rows: [[String: Any]] = model.aiAssistant.routines.map { r in
            [
                "id": r.id,
                "name": r.name,
                "enabled": r.enabled,
                "triggerKind": r.triggerKind.rawValue,
                "schedule": r.scheduleSummary,
                "prompt": r.prompt,
                "lastRunAt": r.lastRunAt?.ISO8601Format() ?? "",
                "lastStatus": r.lastStatus ?? "",
                "lastSummary": r.lastSummary ?? ""
            ]
        }
        return encodeJSON(["count": rows.count, "routines": rows])
    }

    private static func executeManageRoutine(args: [String: Any], model: AppModel) -> String {
        let action = (args["action"] as? String ?? "").lowercased()
        let ai = model.aiAssistant
        switch action {
        case "create":
            let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = (args["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !prompt.isEmpty else {
                return encodeJSON(["error": "name and prompt are required to create a routine."])
            }
            let trigger = AIRoutineTriggerKind(rawValue: args["triggerKind"] as? String ?? "weekly") ?? .weekly
            let hour = args["hour"] as? Int ?? 9
            let minute = args["minute"] as? Int ?? 0
            let weekdays = args["weekdays"] as? [Int] ?? (trigger == .weekly ? [6] : [])
            let routine = AIRoutine(
                name: name,
                prompt: prompt,
                enabled: args["enabled"] as? Bool ?? true,
                triggerKind: trigger,
                hour: hour,
                minute: minute,
                weekdays: weekdays
            )
            ai.saveRoutine(routine)
            return encodeJSON(["ok": true, "action": "create", "routineID": routine.id, "name": routine.name, "schedule": routine.scheduleSummary])

        case "update":
            guard let id = args["routineID"] as? String,
                  var existing = ai.routines.first(where: { $0.id == id }) else {
                return encodeJSON(["error": "Routine not found."])
            }
            if let name = args["name"] as? String, !name.isEmpty { existing.name = name }
            if let prompt = args["prompt"] as? String, !prompt.isEmpty { existing.prompt = prompt }
            if let raw = args["triggerKind"] as? String, let tk = AIRoutineTriggerKind(rawValue: raw) { existing.triggerKind = tk }
            if let h = args["hour"] as? Int { existing.hour = max(0, min(23, h)) }
            if let m = args["minute"] as? Int { existing.minute = max(0, min(59, m)) }
            if let w = args["weekdays"] as? [Int] { existing.weekdays = w }
            if let en = args["enabled"] as? Bool { existing.enabled = en }
            ai.saveRoutine(existing)
            return encodeJSON(["ok": true, "action": "update", "routineID": existing.id, "name": existing.name, "schedule": existing.scheduleSummary])

        case "toggle":
            guard let id = args["routineID"] as? String,
                  var existing = ai.routines.first(where: { $0.id == id }) else {
                return encodeJSON(["error": "Routine not found."])
            }
            existing.enabled = args["enabled"] as? Bool ?? !existing.enabled
            ai.saveRoutine(existing)
            return encodeJSON(["ok": true, "action": "toggle", "routineID": existing.id, "enabled": existing.enabled])

        case "delete":
            guard let id = args["routineID"] as? String else { return encodeJSON(["error": "routineID is required"]) }
            ai.deleteRoutine(id: id)
            return encodeJSON(["ok": true, "action": "delete", "routineID": id])

        case "run_now":
            guard let id = args["routineID"] as? String,
                  let existing = ai.routines.first(where: { $0.id == id }) else {
                return encodeJSON(["error": "Routine not found."])
            }
            ai.runRoutineNow(existing, model: model)
            return encodeJSON(["ok": true, "action": "run_now", "routineID": existing.id, "name": existing.name])

        case "stop_running":
            let wasRunning = ai.runningRoutineID != nil
            ai.stopRunningRoutine()
            return encodeJSON(["ok": true, "action": "stop_running", "stopped": wasRunning])

        default:
            return encodeJSON(["error": "Unknown routine action: \(action)"])
        }
    }

    // MARK: - Rich Action Card & Metadata Proposal Extraction

    static func extractMetadataProposal(fromToolName toolName: String, outputJSON: String) -> AIMetadataDiffProposal? {
        guard toolName == "propose_metadata_edits" else { return nil }
        let obj = parseJSONObject(outputJSON)
        guard let proposalString = obj["proposalJSON"] as? String,
              let data = proposalString.data(using: .utf8),
              let proposal = try? JSONDecoder().decode(AIMetadataDiffProposal.self, from: data) else {
            return nil
        }
        return proposal
    }

    static func extractActionCards(fromToolName toolName: String, outputJSON: String, model: AppModel) -> [AIActionCard] {
        let obj = parseJSONObject(outputJSON)
        var cards: [AIActionCard] = []

        switch toolName {
        case "search_library":
            if let rows = obj["tracks"] as? [[String: Any]] {
                for row in rows.prefix(4) {
                    guard let id = row["id"] as? String, let title = row["title"] as? String else { continue }
                    let artist = row["artist"] as? String ?? ""
                    let album = row["album"] as? String ?? ""
                    let format = row["format"] as? String
                    cards.append(AIActionCard(
                        id: "track-\(id)",
                        kind: "track",
                        title: title,
                        subtitle: [artist, album].filter { !$0.isEmpty }.joined(separator: " — "),
                        badge: format,
                        trackIDs: [id]
                    ))
                }
            }

        case "search_web_radio":
            if let stations = obj["stations"] as? [[String: Any]] {
                for s in stations.prefix(4) {
                    guard let name = s["name"] as? String, let url = s["streamURL"] as? String, !url.isEmpty else { continue }
                    let country = s["country"] as? String ?? ""
                    let codec = s["codec"] as? String ?? ""
                    let bitrate = s["bitrate"] as? Int ?? 0
                    let badge = bitrate > 0 ? "\(codec) \(bitrate)k" : codec
                    cards.append(AIActionCard(
                        id: "radio-\(url)",
                        kind: "radio",
                        title: name,
                        subtitle: [country, s["tags"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
                        badge: badge.isEmpty ? nil : badge,
                        streamURL: url
                    ))
                }
            }

        case "search_podcasts":
            if let shows = obj["shows"] as? [[String: Any]] {
                for show in shows.prefix(3) {
                    guard let title = show["title"] as? String, let feed = show["feedURL"] as? String, !feed.isEmpty else { continue }
                    cards.append(AIActionCard(
                        id: "podcast-\(feed)",
                        kind: "podcast",
                        title: title,
                        subtitle: show["author"] as? String ?? "",
                        badge: "Podcast",
                        feedURL: feed
                    ))
                }
            }

        case "create_smart_playlist":
            if obj["ok"] as? Bool == true,
               let id = obj["id"] as? String,
               let name = obj["name"] as? String {
                let count = obj["matchedTracks"] as? Int ?? 0
                cards.append(AIActionCard(
                    id: "smart-\(id)",
                    kind: "smart_playlist",
                    title: name,
                    subtitle: "\(count) matching track\(count == 1 ? "" : "s")",
                    badge: "Smart Playlist",
                    smartPlaylistID: id
                ))
            }

        case "manage_ai_routine":
            if obj["ok"] as? Bool == true,
               let id = obj["routineID"] as? String,
               let name = obj["name"] as? String,
               (obj["action"] as? String) != "delete" {
                cards.append(AIActionCard(
                    id: "routine-\(id)",
                    kind: "routine",
                    title: name,
                    subtitle: obj["schedule"] as? String ?? "AI Routine",
                    badge: "Routine",
                    routineID: id
                ))
            }

        case "search_subsonic":
            if let songs = obj["songs"] as? [[String: Any]] {
                for s in songs.prefix(4) {
                    guard let id = s["localTrackID"] as? String, let title = s["title"] as? String else { continue }
                    let artist = s["artist"] as? String ?? ""
                    let album = s["album"] as? String ?? ""
                    cards.append(AIActionCard(
                        id: "track-\(id)",
                        kind: "track",
                        title: title,
                        subtitle: [artist, album].filter { !$0.isEmpty }.joined(separator: " — "),
                        badge: obj["server"] as? String ?? "Subsonic",
                        trackIDs: [id]
                    ))
                }
            }

        case "request_manual_identification":
            if let rows = obj["manualTracks"] as? [[String: Any]] {
                for r in rows.prefix(6) {
                    guard let id = r["id"] as? String, let title = r["title"] as? String else { continue }
                    let artist = r["artist"] as? String ?? ""
                    let reason = r["reason"] as? String ?? "Needs manual identification"
                    cards.append(AIActionCard(
                        id: "identify-\(id)",
                        kind: "identify",
                        title: title,
                        subtitle: [artist, reason].filter { !$0.isEmpty }.joined(separator: " · "),
                        badge: "Identify",
                        trackIDs: [id]
                    ))
                }
            }

        default:
            break
        }

        return cards
    }

    // MARK: - Helpers

    private static func parseJSONObject(_ raw: String) -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    private static func encodeJSON(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }
}

extension AppModel {
    func askAI(about track: TrackRecord, prompt: String = "") {
        guard settings.ai.enabled else { return }
        let attachment = AIChatAttachment(
            id: "track-\(track.id)",
            kind: "track",
            title: track.title,
            subtitle: "\(track.artist) — \(track.album)",
            payload: "id=\(track.id), artist=\(track.artist), album=\(track.album), year=\(track.year ?? 0), genre=\(track.genre ?? ""), format=\(track.format), rating=\(track.rating)"
        )
        aiAssistant.attach(attachment)
        if !prompt.isEmpty { aiAssistant.draftMessage = prompt }
        selectCenterPage(.ai)
    }

    func askAI(aboutAlbum album: AlbumRecord, prompt: String = "") {
        guard settings.ai.enabled else { return }
        let tracks = tracksForAlbum(album)
        let trackIDs = tracks.prefix(25).map(\.id).joined(separator: ",")
        let attachment = AIChatAttachment(
            id: "album-\(album.id)",
            kind: "album",
            title: album.title,
            subtitle: "\(album.artist)\(album.year.map { " (\($0))" } ?? "") · \(tracks.count) tracks",
            payload: "album=\(album.title), artist=\(album.artist), year=\(album.year ?? 0), trackCount=\(tracks.count), trackIDs=[\(trackIDs)]"
        )
        aiAssistant.attach(attachment)
        if !prompt.isEmpty { aiAssistant.draftMessage = prompt }
        selectCenterPage(.ai)
    }

    func askAI(aboutArtist name: String, prompt: String = "") {
        guard settings.ai.enabled else { return }
        let albums = albumsForArtist(name)
        let albumList = albums.prefix(10).map(\.title).joined(separator: ", ")
        let trackCount = albums.reduce(0) { $0 + $1.tracks.count }
        let attachment = AIChatAttachment(
            id: "artist-\(name.lowercased())",
            kind: "artist",
            title: name,
            subtitle: "\(albums.count) album\(albums.count == 1 ? "" : "s") · \(trackCount) tracks",
            payload: "artist=\(name), albumCount=\(albums.count), trackCount=\(trackCount), albums=[\(albumList)]"
        )
        aiAssistant.attach(attachment)
        if !prompt.isEmpty { aiAssistant.draftMessage = prompt }
        selectCenterPage(.ai)
    }

    func askAI(aboutRadio station: RadioStationRecord) {
        guard settings.ai.enabled else { return }
        let attachment = AIChatAttachment(
            id: "radio-\(station.id)",
            kind: "radio",
            title: station.name,
            subtitle: station.country,
            payload: "name=\(station.name), streamURL=\(station.streamURL), tags=\(station.tags), country=\(station.country)"
        )
        aiAssistant.attach(attachment)
        selectCenterPage(.ai)
    }

    func askAI(aboutPodcastEpisode track: TrackRecord, prompt: String = "") {
        guard settings.ai.enabled else { return }
        let attachment = AIChatAttachment(
            id: "podcast-\(track.id)",
            kind: "podcast",
            title: track.title,
            subtitle: track.album.isEmpty ? track.artist : track.album,
            payload: "episodeID=\(track.id), show=\(track.album), author=\(track.artist), duration=\(Int(track.duration))s, year=\(track.year ?? 0)"
        )
        aiAssistant.attach(attachment)
        if !prompt.isEmpty { aiAssistant.draftMessage = prompt }
        selectCenterPage(.ai)
    }

    func askAIForListeningInsights() {
        guard settings.ai.enabled else { return }
        aiAssistant.draftMessage = "Analyze my Macarok listening stats, top genres, decades, and forgotten favorites, and suggest a fresh Smart Playlist or listening queue for me."
        selectCenterPage(.ai)
    }

    /// Resolves dragged `LibraryItemID` items into structured `AIChatAttachment` chips for the AI composer.
    func attachDroppedLibraryItems(_ items: [LibraryItemID]) {
        guard settings.ai.enabled else { return }
        let tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        let albumsByID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })

        for item in items {
            switch item {
            case .track(let id):
                if let track = tracksByID[id] {
                    if isPodcastTrack(track) {
                        let att = AIChatAttachment(
                            id: "podcast-\(track.id)",
                            kind: "podcast",
                            title: track.title,
                            subtitle: track.album,
                            payload: "episodeID=\(track.id), show=\(track.album), duration=\(Int(track.duration))s"
                        )
                        aiAssistant.attach(att)
                    } else {
                        let att = AIChatAttachment(
                            id: "track-\(track.id)",
                            kind: "track",
                            title: track.title,
                            subtitle: "\(track.artist) — \(track.album)",
                            payload: "id=\(track.id), artist=\(track.artist), album=\(track.album), year=\(track.year ?? 0), genre=\(track.genre ?? "")"
                        )
                        aiAssistant.attach(att)
                    }
                }
            case .album(let id):
                if let album = albumsByID[id] {
                    let albumTracks = tracksForAlbum(album)
                    let att = AIChatAttachment(
                        id: "album-\(album.id)",
                        kind: "album",
                        title: album.title,
                        subtitle: "\(album.artist) · \(albumTracks.count) tracks",
                        payload: "album=\(album.title), artist=\(album.artist), year=\(album.year ?? 0), trackIDs=[\(albumTracks.prefix(25).map(\.id).joined(separator: ","))]"
                    )
                    aiAssistant.attach(att)
                }
            case .artist(let name):
                let artistAlbums = albumsForArtist(name)
                let att = AIChatAttachment(
                    id: "artist-\(name.lowercased())",
                    kind: "artist",
                    title: name,
                    subtitle: "\(artistAlbums.count) album\(artistAlbums.count == 1 ? "" : "s")",
                    payload: "artist=\(name), albums=[\(artistAlbums.prefix(10).map(\.title).joined(separator: ", "))]"
                )
                aiAssistant.attach(att)
            case .folder(let folderID):
                let folderTracks = tracksInFolder(folderID)
                let att = AIChatAttachment(
                    id: "folder-\(folderID)",
                    kind: "playlist",
                    title: URL(fileURLWithPath: folderID).lastPathComponent,
                    subtitle: "\(folderTracks.count) tracks",
                    payload: "folder=\(folderID), trackCount=\(folderTracks.count), trackIDs=[\(folderTracks.prefix(25).map(\.id).joined(separator: ","))]"
                )
                aiAssistant.attach(att)
            }
        }
    }

    /// Applies user-approved items from an interactive `AIMetadataDiffProposal` card in chat.
    func applyMetadataDiffProposal(_ proposal: AIMetadataDiffProposal) async -> (applied: Int, errors: [String]) {
        let tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        var applied = 0
        var errors: [String] = []

        for item in proposal.items where item.selected {
            guard let original = tracksByID[item.trackID] else {
                errors.append("Track \(item.trackTitle) is no longer in library.")
                continue
            }
            var edited = original
            for change in item.changes {
                switch change.field {
                case "title": edited.title = change.after
                case "artist": edited.artist = change.after
                case "albumArtist": edited.albumArtist = change.after
                case "album": edited.album = change.after
                case "genre": edited.genre = change.after.isEmpty ? nil : change.after
                case "year": edited.year = Int(change.after)
                case "trackNumber": edited.trackNumber = Int(change.after)
                case "discNumber": edited.discNumber = Int(change.after)
                default: break
                }
            }
            do {
                try await applyMetadataEdits(original: original, edited: edited, releaseID: nil, lockMetadata: false)
                applied += 1
            } catch {
                errors.append("\(original.title): \(error.localizedDescription)")
            }
        }
        return (applied, errors)
    }
}
