import Foundation
import Security

public enum AIProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case acp
    case local
    case anthropic
    case openai

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .acp: "ACP (Agent Client Protocol)"
        case .local: "Local (Ollama / LM Studio)"
        case .anthropic: "Anthropic (Claude)"
        case .openai: "OpenAI"
        }
    }

    public var shortTitle: String {
        switch self {
        case .acp: "ACP"
        case .local: "Local"
        case .anthropic: "Anthropic"
        case .openai: "OpenAI"
        }
    }

    public var isCloud: Bool {
        self == .anthropic || self == .openai
    }

    public var requiresAPIKey: Bool {
        isCloud
    }

    public var defaultModels: [String] {
        switch self {
        case .acp: ["default"]
        case .local: ["qwen3:14b", "llama3.3:8b", "mistral-nemo", "gemma3:12b"]
        case .anthropic: ["claude-sonnet-4-5", "claude-opus-4-5", "claude-haiku-4-5"]
        case .openai: ["gpt-5.4", "gpt-4.1", "o4-mini"]
        }
    }
}

public enum AIThinkingLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case low
    case medium
    case high

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: "Off"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }

    /// Anthropic extended thinking budget in tokens (`nil` when `.off`).
    public var anthropicBudgetTokens: Int? {
        switch self {
        case .off: nil
        case .low: 2_048
        case .medium: 6_144
        case .high: 16_384
        }
    }

    /// OpenAI reasoning effort parameter (`nil` when `.off`).
    public var openAIReasoningEffort: String? {
        switch self {
        case .off: nil
        case .low: "low"
        case .medium: "medium"
        case .high: "high"
        }
    }
}

public enum AIThinkingDisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case collapsed
    case expanded
    case hidden

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .collapsed: "Collapsed by default"
        case .expanded: "Always show"
        case .hidden: "Always hide"
        }
    }
}

public enum AIContextScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case track
    case library
    case full

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .track: "Current Track & Queue"
        case .library: "Library & MCP"
        case .full: "Full (+ Stats, Last.fm & Lyrics)"
        }
    }
}

public enum AIVoiceEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    case appleOnDevice
    case whisperLocal
    case openAIWhisper

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appleOnDevice: "Apple Speech (On-Device)"
        case .whisperLocal: "Whisper Local"
        case .openAIWhisper: "OpenAI Transcription"
        }
    }
}

public enum AIToolRisk: String, Codable, Hashable, Sendable {
    case readOnly
    case interactive
    case mutating
    case destructive
}

public enum AIToolApprovalPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case autoAllow
    case askOncePerSession
    case askEveryTime
    case disabled

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .autoAllow: "Auto-allow"
        case .askOncePerSession: "Ask once per session"
        case .askEveryTime: "Ask every time"
        case .disabled: "Disabled"
        }
    }
}

public enum AIToolApprovalDecision: String, Codable, Sendable {
    case allowOnce
    case allowForSession
    case deny
}

public struct AIParameterPreset: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var temperature: Double
    public var topP: Double
    public var frequencyPenalty: Double
    public var presencePenalty: Double
    public var maxContextTokens: Int?
    public var maxOutputTokens: Int?
    public var stopSequences: [String]
    public var thinkingLevel: AIThinkingLevel
    public var contextScope: AIContextScope
    public var webSearchEnabled: Bool
    public var disableStreaming: Bool

    public init(id: String = UUID().uuidString,
                name: String,
                temperature: Double = 1.0,
                topP: Double = 1.0,
                frequencyPenalty: Double = 0.0,
                presencePenalty: Double = 0.0,
                maxContextTokens: Int? = nil,
                maxOutputTokens: Int? = nil,
                stopSequences: [String] = [],
                thinkingLevel: AIThinkingLevel = .low,
                contextScope: AIContextScope = .full,
                webSearchEnabled: Bool = false,
                disableStreaming: Bool = false) {
        self.id = id
        self.name = name
        self.temperature = temperature
        self.topP = topP
        self.frequencyPenalty = frequencyPenalty
        self.presencePenalty = presencePenalty
        self.maxContextTokens = maxContextTokens
        self.maxOutputTokens = maxOutputTokens
        self.stopSequences = stopSequences
        self.thinkingLevel = thinkingLevel
        self.contextScope = contextScope
        self.webSearchEnabled = webSearchEnabled
        self.disableStreaming = disableStreaming
    }
}

public struct AIConfiguration: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    public var provider: AIProviderKind = .anthropic
    public var acpCommand: String = "claude --acp"
    public var localBaseURL: String = "http://127.0.0.1:11434/v1"
    public var openAIBaseURL: String = "https://api.openai.com/v1"
    public var anthropicBaseURL: String = "https://api.anthropic.com/v1"
    public var model: String = "claude-sonnet-4-5"

    // Standard Sampling parameters
    public var temperature: Double = 1.0
    public var topP: Double = 1.0
    public var frequencyPenalty: Double = 0.0
    public var presencePenalty: Double = 0.0

    // Limits
    public var maxContextTokens: Int? = nil
    public var maxOutputTokens: Int? = nil
    public var stopSequences: [String] = []
    public var maxToolSteps: Int = 15

    // Reasoning & Context
    public var thinkingLevel: AIThinkingLevel = .low
    public var thinkingDisplayMode: AIThinkingDisplayMode = .collapsed
    public var contextScope: AIContextScope = .full
    public var redactLocalPathsForCloud: Bool = true

    // Embedded Web Search (Built-in default / External URL)
    public var webSearchEnabled: Bool = true
    public var webSearchProvider: AIWebSearchProvider = .builtIn
    public var externalSearchURL: String = ""

    // Advanced
    public var disableStreaming: Bool = false
    public var parameterPresets: [AIParameterPreset] = []

    // Sources & MCP toggles
    public var navidromeMCPEnabled: Bool = true
    public var navidromeMCPAllowWrite: Bool = false
    public var lastFMReadEnabled: Bool = true
    public var listenBrainzReadEnabled: Bool = true
    public var searchAllLibrariesEnabled: Bool = true
    public var lyricsAccessEnabled: Bool = true
    public var customMCPServers: [AIMCPServerConfig] = []

    // Voice transcription & advanced controls
    public var voiceEngine: AIVoiceEngine = .appleOnDevice
    public var voiceLanguage: String = "fr-FR"
    public var voiceAutoSend: Bool = false
    public var voiceAutoDucking: Bool = true
    public var voiceDuckingFactor: Double = 0.15
    public var voiceAutoReadAloud: Bool = false
    public var voicePushToTalkEnabled: Bool = true

    // Default approval policies per risk class
    public var mutatingPolicy: AIToolApprovalPolicy = .askOncePerSession
    public var destructivePolicy: AIToolApprovalPolicy = .askEveryTime

    public init() {}

    public var clampedTemperature: Double { min(max(temperature, 0.0), 2.0) }
    public var clampedTopP: Double { min(max(topP, 0.0), 1.0) }
    public var clampedFrequencyPenalty: Double { min(max(frequencyPenalty, -2.0), 2.0) }
    public var clampedPresencePenalty: Double { min(max(presencePenalty, -2.0), 2.0) }
    public var clampedVoiceDuckingFactor: Double { min(max(voiceDuckingFactor, 0.0), 0.8) }

    public mutating func resetGenerationParameters() {
        temperature = 1.0
        topP = 1.0
        frequencyPenalty = 0.0
        presencePenalty = 0.0
        maxContextTokens = nil
        maxOutputTokens = nil
        stopSequences = []
        thinkingLevel = .low
        contextScope = .full
        disableStreaming = false
    }

    public mutating func apply(preset: AIParameterPreset) {
        temperature = preset.temperature
        topP = preset.topP
        frequencyPenalty = preset.frequencyPenalty
        presencePenalty = preset.presencePenalty
        maxContextTokens = preset.maxContextTokens
        maxOutputTokens = preset.maxOutputTokens
        stopSequences = preset.stopSequences
        thinkingLevel = preset.thinkingLevel
        contextScope = preset.contextScope
        webSearchEnabled = preset.webSearchEnabled
        disableStreaming = preset.disableStreaming
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        provider = try c.decodeIfPresent(AIProviderKind.self, forKey: .provider) ?? .anthropic
        acpCommand = try c.decodeIfPresent(String.self, forKey: .acpCommand) ?? "claude --acp"
        localBaseURL = try c.decodeIfPresent(String.self, forKey: .localBaseURL) ?? "http://127.0.0.1:11434/v1"
        openAIBaseURL = try c.decodeIfPresent(String.self, forKey: .openAIBaseURL) ?? "https://api.openai.com/v1"
        anthropicBaseURL = try c.decodeIfPresent(String.self, forKey: .anthropicBaseURL) ?? "https://api.anthropic.com/v1"
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? provider.defaultModels.first ?? "claude-sonnet-4-5"
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 1.0
        topP = try c.decodeIfPresent(Double.self, forKey: .topP) ?? 1.0
        frequencyPenalty = try c.decodeIfPresent(Double.self, forKey: .frequencyPenalty) ?? 0.0
        presencePenalty = try c.decodeIfPresent(Double.self, forKey: .presencePenalty) ?? 0.0
        maxContextTokens = try c.decodeIfPresent(Int.self, forKey: .maxContextTokens)
        maxOutputTokens = try c.decodeIfPresent(Int.self, forKey: .maxOutputTokens)
        stopSequences = try c.decodeIfPresent([String].self, forKey: .stopSequences) ?? []
        maxToolSteps = max(1, min(50, try c.decodeIfPresent(Int.self, forKey: .maxToolSteps) ?? 15))
        thinkingLevel = try c.decodeIfPresent(AIThinkingLevel.self, forKey: .thinkingLevel) ?? .low
        thinkingDisplayMode = try c.decodeIfPresent(AIThinkingDisplayMode.self, forKey: .thinkingDisplayMode) ?? .collapsed
        contextScope = try c.decodeIfPresent(AIContextScope.self, forKey: .contextScope) ?? .full
        redactLocalPathsForCloud = try c.decodeIfPresent(Bool.self, forKey: .redactLocalPathsForCloud) ?? true
        webSearchEnabled = try c.decodeIfPresent(Bool.self, forKey: .webSearchEnabled) ?? true
        webSearchProvider = try c.decodeIfPresent(AIWebSearchProvider.self, forKey: .webSearchProvider) ?? .builtIn
        externalSearchURL = try c.decodeIfPresent(String.self, forKey: .externalSearchURL) ?? ""
        disableStreaming = try c.decodeIfPresent(Bool.self, forKey: .disableStreaming) ?? false
        parameterPresets = try c.decodeIfPresent([AIParameterPreset].self, forKey: .parameterPresets) ?? []
        navidromeMCPEnabled = try c.decodeIfPresent(Bool.self, forKey: .navidromeMCPEnabled) ?? true
        navidromeMCPAllowWrite = try c.decodeIfPresent(Bool.self, forKey: .navidromeMCPAllowWrite) ?? false
        lastFMReadEnabled = try c.decodeIfPresent(Bool.self, forKey: .lastFMReadEnabled) ?? true
        listenBrainzReadEnabled = try c.decodeIfPresent(Bool.self, forKey: .listenBrainzReadEnabled) ?? true
        searchAllLibrariesEnabled = try c.decodeIfPresent(Bool.self, forKey: .searchAllLibrariesEnabled) ?? true
        lyricsAccessEnabled = try c.decodeIfPresent(Bool.self, forKey: .lyricsAccessEnabled) ?? true
        customMCPServers = (try? c.decodeIfPresent([AIMCPServerConfig].self, forKey: .customMCPServers)) ?? []
        voiceEngine = try c.decodeIfPresent(AIVoiceEngine.self, forKey: .voiceEngine) ?? .appleOnDevice
        voiceLanguage = try c.decodeIfPresent(String.self, forKey: .voiceLanguage) ?? "fr-FR"
        voiceAutoSend = try c.decodeIfPresent(Bool.self, forKey: .voiceAutoSend) ?? false
        voiceAutoDucking = try c.decodeIfPresent(Bool.self, forKey: .voiceAutoDucking) ?? true
        voiceDuckingFactor = try c.decodeIfPresent(Double.self, forKey: .voiceDuckingFactor) ?? 0.15
        voiceAutoReadAloud = try c.decodeIfPresent(Bool.self, forKey: .voiceAutoReadAloud) ?? false
        voicePushToTalkEnabled = try c.decodeIfPresent(Bool.self, forKey: .voicePushToTalkEnabled) ?? true
        mutatingPolicy = try c.decodeIfPresent(AIToolApprovalPolicy.self, forKey: .mutatingPolicy) ?? .askOncePerSession
        destructivePolicy = try c.decodeIfPresent(AIToolApprovalPolicy.self, forKey: .destructivePolicy) ?? .askEveryTime
    }
}

public enum AIRole: String, Codable, Sendable {
    case system
    case user
    case assistant
    case tool
}

public struct AIToolCallTrace: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var argumentsJSON: String
    public var outputPreview: String?
    public var status: String // "pending" | "completed" | "denied" | "error"

    public init(id: String = UUID().uuidString,
                name: String,
                argumentsJSON: String,
                outputPreview: String? = nil,
                status: String = "completed") {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
        self.outputPreview = outputPreview
        self.status = status
    }
}

public struct AIChatAttachment: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: String // "track" | "album" | "artist" | "radio" | "podcast" | "playlist"
    public var title: String
    public var subtitle: String
    public var payload: String

    public init(id: String = UUID().uuidString, kind: String, title: String, subtitle: String = "", payload: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.payload = payload
    }
}

public struct AIMetadataFieldDiff: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var field: String // "title" | "artist" | "albumArtist" | "album" | "year" | "genre" | "trackNumber" | "discNumber"
    public var before: String
    public var after: String

    public init(id: String = UUID().uuidString, field: String, before: String, after: String) {
        self.id = id
        self.field = field
        self.before = before
        self.after = after
    }
}

public struct AIMetadataTrackDiff: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var trackID: String
    public var trackTitle: String
    public var trackArtist: String
    public var trackAlbum: String
    public var changes: [AIMetadataFieldDiff]
    public var reason: String?
    public var selected: Bool

    public init(id: String = UUID().uuidString,
                trackID: String,
                trackTitle: String,
                trackArtist: String,
                trackAlbum: String,
                changes: [AIMetadataFieldDiff],
                reason: String? = nil,
                selected: Bool = true) {
        self.id = id
        self.trackID = trackID
        self.trackTitle = trackTitle
        self.trackArtist = trackArtist
        self.trackAlbum = trackAlbum
        self.changes = changes
        self.reason = reason
        self.selected = selected
    }
}

public struct AIMetadataDiffProposal: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var summary: String
    public var source: String?
    public var items: [AIMetadataTrackDiff]
    public var status: String // "pending" | "applied" | "discarded"
    public var appliedCount: Int?

    public init(id: String = UUID().uuidString,
                title: String,
                summary: String = "",
                source: String? = nil,
                items: [AIMetadataTrackDiff],
                status: String = "pending",
                appliedCount: Int? = nil) {
        self.id = id
        self.title = title
        self.summary = summary
        self.source = source
        self.items = items
        self.status = status
        self.appliedCount = appliedCount
    }
}

public struct AIActionCard: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: String // "track" | "album" | "radio" | "podcast" | "smart_playlist" | "routine"
    public var title: String
    public var subtitle: String
    public var badge: String?
    public var trackIDs: [String]
    public var streamURL: String?
    public var feedURL: String?
    public var smartPlaylistID: String?
    public var routineID: String?

    public init(id: String = UUID().uuidString,
                kind: String,
                title: String,
                subtitle: String = "",
                badge: String? = nil,
                trackIDs: [String] = [],
                streamURL: String? = nil,
                feedURL: String? = nil,
                smartPlaylistID: String? = nil,
                routineID: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.trackIDs = trackIDs
        self.streamURL = streamURL
        self.feedURL = feedURL
        self.smartPlaylistID = smartPlaylistID
        self.routineID = routineID
    }
}

public enum AIRoutineTriggerKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case daily
    case weekly
    case onLaunch
    case manual

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .daily: "Daily"
        case .weekly: "Weekly"
        case .onLaunch: "On App Launch"
        case .manual: "Manual Only"
        }
    }
}

public struct AIRoutine: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var prompt: String
    public var enabled: Bool
    public var triggerKind: AIRoutineTriggerKind
    public var hour: Int
    public var minute: Int
    /// Calendar weekday numbers: 1 = Sunday, 2 = Monday, ..., 6 = Friday, 7 = Saturday.
    public var weekdays: [Int]
    public var lastRunAt: Date?
    public var lastStatus: String?
    public var lastSummary: String?
    public var threadID: String?
    public var createdAt: Date

    public init(id: String = UUID().uuidString,
                name: String,
                prompt: String,
                enabled: Bool = true,
                triggerKind: AIRoutineTriggerKind = .weekly,
                hour: Int = 9,
                minute: Int = 0,
                weekdays: [Int] = [6],
                lastRunAt: Date? = nil,
                lastStatus: String? = nil,
                lastSummary: String? = nil,
                threadID: String? = nil,
                createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.enabled = enabled
        self.triggerKind = triggerKind
        self.hour = max(0, min(23, hour))
        self.minute = max(0, min(59, minute))
        self.weekdays = weekdays
        self.lastRunAt = lastRunAt
        self.lastStatus = lastStatus
        self.lastSummary = lastSummary
        self.threadID = threadID
        self.createdAt = createdAt
    }

    public var scheduleSummary: String {
        let time = String(format: "%02d:%02d", hour, minute)
        switch triggerKind {
        case .manual:
            return "Manual"
        case .onLaunch:
            return "On launch"
        case .daily:
            return "Daily at \(time)"
        case .weekly:
            let names = [1: "Sun", 2: "Mon", 3: "Tue", 4: "Wed", 5: "Thu", 6: "Fri", 7: "Sat"]
            let days = weekdays.sorted().compactMap { names[$0] }.joined(separator: ", ")
            return "Weekly (\(days.isEmpty ? "Fri" : days)) at \(time)"
        }
    }

    /// Returns true if this routine should execute at `now` based on its trigger schedule and `lastRunAt`.
    public func isDue(at now: Date, calendar: Calendar = .current) -> Bool {
        guard enabled else { return false }
        switch triggerKind {
        case .manual, .onLaunch:
            return false
        case .daily, .weekly:
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: now)
            guard let nowHour = comps.hour, let nowMinute = comps.minute else { return false }
            if triggerKind == .weekly {
                let effectiveDays = weekdays.isEmpty ? [6] : weekdays
                guard let weekday = comps.weekday, effectiveDays.contains(weekday) else { return false }
            }
            // Must be at or past the scheduled HH:MM today (within a 15-minute catch-up window).
            let scheduledMinutes = hour * 60 + minute
            let currentMinutes = nowHour * 60 + nowMinute
            guard currentMinutes >= scheduledMinutes && currentMinutes < scheduledMinutes + 15 else {
                return false
            }
            if let lastRunAt, calendar.isDate(lastRunAt, inSameDayAs: now) {
                return false
            }
            return true
        }
    }

    public static func builtInPresets() -> [AIRoutine] {
        [
            AIRoutine(
                name: "Friday Forgotten Gems",
                prompt: "Inspect my listening stats and library, then create or refresh a Smart Playlist called 'Friday Forgotten Gems' with high-rated tracks I haven't played in over 45 days. Summarize the selection.",
                enabled: true,
                triggerKind: .weekly,
                hour: 9,
                minute: 0,
                weekdays: [6]
            ),
            AIRoutine(
                name: "Late-Night Calm Mix + Sleep Timer",
                prompt: "Build a calm, mellow 8-track Active Playlist suited for late-night listening (ambient, acoustic, jazz, or chill from my library), start playback gently, and set the sleep timer to 30 minutes.",
                enabled: true,
                triggerKind: .daily,
                hour: 23,
                minute: 0,
                weekdays: []
            ),
            AIRoutine(
                name: "Weekly Metadata Audit",
                prompt: "Audit my library metadata for missing genres, missing release years, or inconsistent album artists (up to 15 tracks). Use search_musicbrainz or identify_track_audio when needed, propose clean before/after metadata edits with propose_metadata_edits for safe fixes, and call request_manual_identification for any tracks that require manual identification.",
                enabled: true,
                triggerKind: .weekly,
                hour: 10,
                minute: 0,
                weekdays: [1]
            )
        ]
    }
}

public struct AIChatMessage: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var threadID: String
    public var role: AIRole
    public var content: String
    public var thinking: String?
    public var toolCalls: [AIToolCallTrace]
    public var attachments: [AIChatAttachment]
    public var actionCards: [AIActionCard]
    public var metadataProposals: [AIMetadataDiffProposal]
    public var inputTokens: Int
    public var outputTokens: Int
    public var createdAt: Date

    public init(id: String = UUID().uuidString,
                threadID: String,
                role: AIRole,
                content: String,
                thinking: String? = nil,
                toolCalls: [AIToolCallTrace] = [],
                attachments: [AIChatAttachment] = [],
                actionCards: [AIActionCard] = [],
                metadataProposals: [AIMetadataDiffProposal] = [],
                inputTokens: Int = 0,
                outputTokens: Int = 0,
                createdAt: Date = Date()) {
        self.id = id
        self.threadID = threadID
        self.role = role
        self.content = content
        self.thinking = thinking
        self.toolCalls = toolCalls
        self.attachments = attachments
        self.actionCards = actionCards
        self.metadataProposals = metadataProposals
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.createdAt = createdAt
    }
}

/// Why a conversation is waiting to be read: a new reply, or a background routine that failed.
public enum AIThreadUnreadState: String, Codable, Hashable, Sendable {
    case reply
    case failed
}

public struct AIChatThread: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var provider: AIProviderKind
    public var model: String
    public var createdAt: Date
    public var updatedAt: Date
    public var totalInputTokens: Int
    public var totalOutputTokens: Int
    public var unread: AIThreadUnreadState?

    public init(id: String = UUID().uuidString,
                title: String = "New Conversation",
                provider: AIProviderKind = .anthropic,
                model: String = "claude-sonnet-4-5",
                createdAt: Date = Date(),
                updatedAt: Date = Date(),
                totalInputTokens: Int = 0,
                totalOutputTokens: Int = 0,
                unread: AIThreadUnreadState? = nil) {
        self.id = id
        self.title = title
        self.provider = provider
        self.model = model
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.totalInputTokens = totalInputTokens
        self.totalOutputTokens = totalOutputTokens
        self.unread = unread
    }
}

/// Redacts local filesystem paths before sending metadata to cloud LLM providers.
public enum AIPrivacyRedactor {
    public static func redactLocalPaths(in text: String) -> String {
        guard !text.isEmpty else { return text }
        let patterns = [
            #"file:///[^\s"'\)\]]+"#,
            #"/Users/[^\s"'\)\]]+"#,
            #"/Volumes/[^\s"'\)\]]+"#
        ]
        var output = text
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(output.startIndex..<output.endIndex, in: output)
                output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: "[local-path]")
            }
        }
        return output
    }
}

/// Resolves the user's login shell PATH so GUI-launched Macarok can locate `claude`, `codex`, `npx`, `uvx`, etc.
public enum ShellPathResolver {
    public static func resolvedPATH(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        var entries: [String] = []
        if let existing = environment["PATH"] {
            entries.append(contentsOf: existing.split(separator: ":").map(String.init))
        }
        let home = NSHomeDirectory()
        let common = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.cargo/bin",
            "\(home)/.volta/bin",
            "/usr/bin",
            "/bin"
        ]
        for dir in common where !entries.contains(dir) {
            entries.append(dir)
        }
        return entries.joined(separator: ":")
    }

    public static func resolveExecutable(_ name: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let fm = FileManager.default
        if name.contains("/") {
            return fm.isExecutableFile(atPath: name) ? name : nil
        }
        for dir in resolvedPATH(environment: environment).split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}

/// Keychain storage for cloud AI provider API keys (OpenAI, Anthropic).
public protocol AIAPIKeyStoring: Sendable {
    func apiKey(for provider: AIProviderKind) -> String?
    func saveAPIKey(_ key: String, for provider: AIProviderKind) throws
    func deleteAPIKey(for provider: AIProviderKind) throws
}

public struct AIKeychainStore: AIAPIKeyStoring {
    private let service: String

    public init(service: String = "com.armateurlabs.Macarok.ai") {
        self.service = service
    }

    public func apiKey(for provider: AIProviderKind) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    public func saveAPIKey(_ key: String, for provider: AIProviderKind) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try deleteAPIKey(for: provider)
            return
        }
        try? deleteAPIKey(for: provider)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecValueData as String: Data(trimmed.utf8)
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Could not save \(provider.shortTitle) API key to Keychain (status \(status))."
            ])
        }
    }

    public func deleteAPIKey(for provider: AIProviderKind) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Could not delete \(provider.shortTitle) API key from Keychain (status \(status))."
            ])
        }
    }
}
