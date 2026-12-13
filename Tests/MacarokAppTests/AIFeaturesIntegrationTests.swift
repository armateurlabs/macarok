import Foundation
import XCTest
@testable import MacarokAI
@testable import MacarokApp
@testable import MacarokCore

@MainActor
final class AIFeaturesIntegrationTests: XCTestCase {
    func testSubsonicAndMetadataToolDefinitionsAndRiskGating() {
        var config = AIConfiguration()
        config.navidromeMCPEnabled = true
        config.navidromeMCPAllowWrite = false

        let readOnlyTools = MacarokAIToolKit.toolDefinitions(for: config)
        let names = Set(readOnlyTools.map(\.name))
        XCTAssertTrue(names.contains("search_subsonic"))
        XCTAssertTrue(names.contains("get_subsonic_genres"))
        XCTAssertTrue(names.contains("sync_subsonic_playlists"))
        XCTAssertFalse(names.contains("star_or_rate_subsonic"))
        XCTAssertTrue(names.contains("audit_library_metadata"))
        XCTAssertTrue(names.contains("propose_metadata_edits"))
        XCTAssertTrue(names.contains("apply_metadata_edits"))
        XCTAssertTrue(names.contains("identify_track_audio"))
        XCTAssertTrue(names.contains("search_musicbrainz"))
        XCTAssertTrue(names.contains("request_manual_identification"))
        XCTAssertTrue(names.contains("list_ai_routines"))
        XCTAssertTrue(names.contains("manage_ai_routine"))
        XCTAssertTrue(names.contains("subscribe_podcast"))

        // Dynamic risk for sync_subsonic_playlists
        XCTAssertEqual(MacarokAIToolKit.risk(for: "sync_subsonic_playlists", in: readOnlyTools, argumentsJSON: #"{"action":"list"}"#), .readOnly)
        XCTAssertEqual(MacarokAIToolKit.risk(for: "sync_subsonic_playlists", in: readOnlyTools, argumentsJSON: #"{"action":"import"}"#), .interactive)
        XCTAssertEqual(MacarokAIToolKit.risk(for: "sync_subsonic_playlists", in: readOnlyTools, argumentsJSON: #"{"action":"export_active"}"#), .destructive)

        // Enabling write exposes star_or_rate_subsonic as destructive
        config.navidromeMCPAllowWrite = true
        let writeTools = MacarokAIToolKit.toolDefinitions(for: config)
        XCTAssertEqual(MacarokAIToolKit.risk(for: "star_or_rate_subsonic", in: writeTools), .destructive)
    }

    func testMetadataAuditProposalAndActionCardExtraction() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AIFeatures-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(url: dir.appendingPathComponent("library.sqlite"))
        let source = SourceRecord(id: "src-local", kind: .local, name: "Music", location: dir.absoluteString)
        let track1 = TrackRecord(
            id: "t-1",
            sourceID: source.id,
            albumID: "alb-1",
            title: "Blue in Green",
            artist: "Miles Davis",
            albumArtist: "Miles Davis",
            album: "Kind of Blue",
            year: nil,
            genre: nil,
            trackNumber: nil,
            duration: 337,
            format: "FLAC"
        )
        try store.saveSource(source)
        try store.upsertTracks([track1])

        let model = AppModel(store: store, preferences: AppPreferences(), registerSystemControls: false)
        await model.start()
        defer {
            model.aiAssistant.stopRoutineScheduler()
            model.stopPlayback(clearCurrent: true)
        }

        // 1. Audit finds missing genre, year, track number
        let auditOut = await MacarokAIToolKit.execute(
            toolName: "audit_library_metadata",
            argumentsJSON: #"{"issue":"all","limit":10}"#,
            model: model
        )
        XCTAssertTrue(auditOut.contains("missing_genre"))
        XCTAssertTrue(auditOut.contains("missing_year"))
        XCTAssertTrue(auditOut.contains("t-1"))

        // 2. Propose edits generates a structured diff card without mutating library
        let proposeArgs = #"{"title":"Fix Kind of Blue tags","source":"MusicBrainz","edits":[{"trackID":"t-1","year":1959,"genre":"Jazz","trackNumber":3,"reason":"Standard release metadata"}]}"#
        let proposeOut = await MacarokAIToolKit.execute(
            toolName: "propose_metadata_edits",
            argumentsJSON: proposeArgs,
            model: model
        )
        let proposal = MacarokAIToolKit.extractMetadataProposal(fromToolName: "propose_metadata_edits", outputJSON: proposeOut)
        XCTAssertEqual(proposal?.title, "Fix Kind of Blue tags")
        XCTAssertEqual(proposal?.items.count, 1)
        XCTAssertEqual(proposal?.items.first?.changes.count, 3)
        XCTAssertEqual(proposal?.status, "pending")
        // Verify original track was NOT mutated yet
        XCTAssertNil(model.tracks.first?.genre)

        // 3. Action cards extracted from search_library
        let searchOut = await MacarokAIToolKit.execute(
            toolName: "search_library",
            argumentsJSON: #"{"query":"Blue in Green"}"#,
            model: model
        )
        let cards = MacarokAIToolKit.extractActionCards(fromToolName: "search_library", outputJSON: searchOut, model: model)
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards.first?.kind, "track")
        XCTAssertEqual(cards.first?.trackIDs, ["t-1"])

        // 4. Manual identification card extraction
        let manualOut = await MacarokAIToolKit.execute(
            toolName: "request_manual_identification",
            argumentsJSON: #"{"tracks":[{"trackID":"t-1","reason":"Unknown track title"}]}"#,
            model: model
        )
        let manualCards = MacarokAIToolKit.extractActionCards(fromToolName: "request_manual_identification", outputJSON: manualOut, model: model)
        XCTAssertEqual(manualCards.count, 1)
        XCTAssertEqual(manualCards.first?.kind, "identify")
        XCTAssertEqual(manualCards.first?.trackIDs, ["t-1"])

        // 5. Drag-and-drop attachment resolution
        model.attachDroppedLibraryItems([LibraryItemID.track("t-1")])
        XCTAssertEqual(model.aiAssistant.pendingAttachments.count, 1)
        XCTAssertEqual(model.aiAssistant.pendingAttachments.first?.kind, "track")
        XCTAssertEqual(model.aiAssistant.pendingAttachments.first?.title, "Blue in Green")
    }

    func testVoiceAutoDuckingPreservesSavedVolume() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AIDucking-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(url: dir.appendingPathComponent("library.sqlite"))
        let model = AppModel(store: store, preferences: AppPreferences(), registerSystemControls: false)
        await model.start()
        defer {
            model.aiAssistant.stopRoutineScheduler()
            model.stopPlayback(clearCurrent: true)
        }

        model.settings.volume = 0.8
        model.player.volume = 0.8

        model.beginVoiceDucking(factor: 0.15)
        XCTAssertTrue(model.isVoiceDucked)
        let duckDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ContinuousClock.now < duckDeadline && abs(model.player.volume - 0.12) > 0.03 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(model.settings.volume, 0.8, accuracy: 0.001, "settings.volume must never be overwritten by ducking")
        XCTAssertEqual(model.player.volume, 0.12, accuracy: 0.03)

        model.endVoiceDucking()
        XCTAssertFalse(model.isVoiceDucked)
        let restoreDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while ContinuousClock.now < restoreDeadline && abs(model.player.volume - 0.8) > 0.03 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(model.player.volume, 0.8, accuracy: 0.03)
    }

    func testAIAssistantShortcutAndToggleNavigation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AIShortcut-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(url: dir.appendingPathComponent("library.sqlite"))
        let model = AppModel(store: store, preferences: AppPreferences(), registerSystemControls: false)
        await model.start()
        defer { model.aiAssistant.stopRoutineScheduler() }

        XCTAssertNotNil(model.localShortcut("showAIAssistant"))
        XCTAssertNotNil(model.aiAssistantShortcutDisplay)

        model.selectCenterPage(.playing)
        XCTAssertEqual(model.centerPage, .playing)

        // Toggling opens AI Assistant and remembers previous non-AI page
        model.toggleAIAssistant()
        XCTAssertEqual(model.centerPage, .ai)

        // Toggling again returns to previous non-AI page
        model.toggleAIAssistant()
        XCTAssertEqual(model.centerPage, .playing)

        // Local shortcut invokes showAIAssistant()
        model.performLocalShortcut("showAIAssistant")
        XCTAssertEqual(model.centerPage, .ai)
    }

    func testAILyricsSaveReadTranslateAndOutputParsing() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AILyrics-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(url: dir.appendingPathComponent("library.sqlite"))
        let source = SourceRecord(kind: .openSubsonic, name: "Navidrome", location: "https://music.example.invalid")
        let track = TrackRecord(sourceID: source.id, title: "Нюркина песня", artist: "Янка Дягилева", album: "Домой!", duration: 190)
        try store.saveSource(source)
        try store.upsertTracks([track])

        let model = AppModel(store: store, preferences: AppPreferences(), registerSystemControls: false)
        await model.start()
        defer { model.aiAssistant.stopRoutineScheduler() }

        // Verify tool risk gating: save_lyrics is interactive for Macarok library, mutating when writing to local files.
        var config = AIConfiguration()
        config.lyricsAccessEnabled = true
        config.webSearchEnabled = true
        let tools = MacarokAIToolKit.toolDefinitions(for: config)
        XCTAssertTrue(tools.contains { $0.name == "save_lyrics" })
        XCTAssertTrue(tools.contains { $0.name == "translate_lyrics" })
        XCTAssertTrue(tools.contains { $0.name == "fetch_web_page" })
        XCTAssertEqual(MacarokAIToolKit.risk(for: "save_lyrics", in: tools, argumentsJSON: #"{"lyrics":"Hello"}"#), .interactive)
        XCTAssertEqual(MacarokAIToolKit.risk(for: "save_lyrics", in: tools, argumentsJSON: #"{"lyrics":"Hello","writeToFiles":true}"#), .mutating)

        // 1. Inject lyrics directly via save_lyrics tool
        let initialRev = model.lyricsRevision
        let saveOut = await MacarokAIToolKit.execute(
            toolName: "save_lyrics",
            argumentsJSON: #"{"trackID":"\#(track.id)","lyrics":"[00:05.00]От большого ума\n[00:10.00]Лишь сума да тюрьма"}"#,
            model: model
        )
        XCTAssertTrue(saveOut.contains("\"ok\":true"), saveOut)
        XCTAssertTrue(saveOut.contains("\"isSynced\":true"), saveOut)
        XCTAssertGreaterThan(model.lyricsRevision, initialRev)

        // 2. get_lyrics must now read the manually saved lyrics immediately!
        let readOut = await MacarokAIToolKit.execute(
            toolName: "get_lyrics",
            argumentsJSON: #"{"trackID":"\#(track.id)"}"#,
            model: model
        )
        XCTAssertTrue(readOut.contains("\"found\":true"), readOut)
        XCTAssertTrue(readOut.contains("\"source\":\"manual\""), readOut)
        XCTAssertTrue(readOut.contains("От большого ума"), readOut)

        // 3. translate_lyrics with supplied lines persists to SQLite & activates bilingual display
        let translateOut = await MacarokAIToolKit.execute(
            toolName: "translate_lyrics",
            argumentsJSON: #"{"trackID":"\#(track.id)","targetLanguage":"French","translatedLines":["De trop d'esprit","Ne viennent que besace et prison"],"displayMode":"bilingual"}"#,
            model: model
        )
        XCTAssertTrue(translateOut.contains("\"ok\":true"), translateOut)
        XCTAssertTrue(translateOut.contains("De trop d'esprit"), translateOut)
        XCTAssertEqual(model.settings.lyricsTranslationLanguage, "French")
        XCTAssertEqual(model.settings.lyricsTranslationMode, .bilingual)

        // 4. Translation parser handles JSON map and fallback formats
        let parsedJSON = AIAssistantController.parseLyricsTranslationOutput(
            "```json\n{\"detectedLanguage\":\"Russian\",\"translations\":{\"0\":\"Line A\",\"2\":\"Line B\"}}\n```",
            sourceLines: ["A", "", "B"],
            nonEmptyIndices: [0, 2]
        )
        XCTAssertEqual(parsedJSON.detectedLanguage, "Russian")
        XCTAssertEqual(parsedJSON.lines, ["Line A", "", "Line B"])

        let parsedFallback = AIAssistantController.parseLyricsTranslationOutput(
            "0|Ligne A\n2|Ligne B",
            sourceLines: ["A", "", "B"],
            nonEmptyIndices: [0, 2]
        )
        XCTAssertEqual(parsedFallback.lines, ["Ligne A", "", "Ligne B"])
    }

    func testUnreadRepliesFollowAssistantVisibilityAndSelection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AIUnread-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ai-assistant.sqlite")
        let seed = try AIChatStore(url: url)
        let older = AIChatThread(title: "Routine: Digest", updatedAt: Date(timeIntervalSinceNow: -60))
        let newer = AIChatThread(title: "Jazz mix")
        try seed.saveThread(older)
        try seed.saveThread(newer)

        var config = AIConfiguration()
        config.enabled = true
        let ai = AIAssistantController(storeURL: url)
        ai.activateIfNeeded(configuration: config)
        XCTAssertEqual(ai.selectedThreadID, newer.id)
        XCTAssertNil(ai.unreadState)

        // Page hidden: every reply is unread, and a failure outranks a reply.
        ai.noteNewReply(threadID: older.id, failed: false)
        XCTAssertEqual(ai.unreadState, .reply)
        ai.noteNewReply(threadID: newer.id, failed: true)
        XCTAssertEqual(ai.unreadState, .failed)
        XCTAssertEqual(try AIChatStore(url: url).threads().first { $0.id == newer.id }?.unread, .failed)

        // Opening the page keeps the unread selected thread and marks it read.
        ai.assistantPageDidAppear()
        XCTAssertEqual(ai.selectedThreadID, newer.id)
        XCTAssertEqual(ai.unreadState, .reply)

        // A reply in the visible thread is read at once; the older thread stays unread.
        ai.noteNewReply(threadID: newer.id, failed: false)
        XCTAssertEqual(ai.unreadState, .reply)

        // Inactive window: replies stay unread until the window is active again.
        ai.selectThread(older.id)
        XCTAssertNil(ai.unreadState)
        ai.setAssistantWindowActive(false)
        ai.noteNewReply(threadID: older.id, failed: false)
        XCTAssertEqual(ai.unreadState, .reply)
        ai.setAssistantWindowActive(true)
        XCTAssertNil(ai.unreadState)

        // Reopening the page jumps to the unread thread when the selected one is read.
        ai.assistantPageDidDisappear()
        ai.noteNewReply(threadID: newer.id, failed: false)
        ai.assistantPageDidAppear()
        XCTAssertEqual(ai.selectedThreadID, newer.id)
        XCTAssertNil(ai.unreadState)
    }
}
