import Foundation
import MacarokAI
import MacarokCore
import Observation

@Observable @MainActor
final class AIAssistantController {
    private(set) var threads: [AIChatThread] = []
    var selectedThreadID: String?
    private(set) var messages: [AIChatMessage] = []
    var draftMessage = ""
    var pendingAttachments: [AIChatAttachment] = []
    var threadSearch = ""

    private(set) var isStreaming = false
    private(set) var streamingText = ""
    private(set) var streamingThinking = ""
    private(set) var streamingToolCalls: [AIToolCallTrace] = []
    private(set) var streamingActionCards: [AIActionCard] = []
    private(set) var streamingProposals: [AIMetadataDiffProposal] = []
    private(set) var pendingApproval: PendingToolApproval?
    var errorMessage: String?

    private(set) var routines: [AIRoutine] = []
    private(set) var runningRoutineID: String?

    /// True while the assistant page is on screen in the key window: replies landing in the selected thread count as read.
    private(set) var isAssistantVisible = false
    private var isAssistantPageShown = false
    private var isAssistantWindowActive = true

    private(set) var discoveredModels: [AIDiscoveredModel] = []
    private(set) var discoveredModelsProvider: AIProviderKind?
    private(set) var isDiscoveringModels = false
    private(set) var modelDiscoveryError: String?

    let voice = AIVoiceInputController()

    private let storeURL: URL
    private let keyStore: AIAPIKeyStoring
    private let discoveryClient = AIModelDiscoveryClient()
    private var chatStore: AIChatStore?
    private var streamTask: Task<Void, Never>?
    private var discoveryTask: Task<Void, Never>?
    private var routineSchedulerTask: Task<Void, Never>?
    private var routineRunTask: Task<Void, Never>?
    private var hasRunLaunchRoutines = false

    var runningRoutine: AIRoutine? {
        guard let id = runningRoutineID else { return nil }
        return routines.first { $0.id == id }
    }
    private var lastPromptWasVoice = false
    private var approvalContinuation: CheckedContinuation<AIToolApprovalDecision, Never>?
    private var sessionApprovedToolNames: Set<String> = []

    init(storeURL: URL = AIChatStore.defaultURL(), keyStore: AIAPIKeyStoring = AIKeychainStore()) {
        self.storeURL = storeURL
        self.keyStore = keyStore
    }

    var filteredThreads: [AIChatThread] {
        let query = threadSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return threads }
        return threads.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.model.localizedCaseInsensitiveContains(query) }
    }

    var selectedThread: AIChatThread? {
        guard let selectedThreadID else { return nil }
        return threads.first { $0.id == selectedThreadID }
    }

    /// Drives the toolbar badge: `.failed` wins over `.reply` so a failed routine is never hidden behind an ordinary reply.
    var unreadState: AIThreadUnreadState? {
        if threads.contains(where: { $0.unread == .failed }) { return .failed }
        return threads.contains(where: { $0.unread != nil }) ? .reply : nil
    }

    // MARK: - Unread replies

    /// Opening the page jumps to the most recent unread thread, unless the selected one is unread or a reply is streaming.
    func assistantPageDidAppear() {
        isAssistantPageShown = true
        if !isStreaming, selectedThread?.unread == nil,
           let unread = threads.first(where: { $0.unread != nil }) {
            selectThread(unread.id)
        }
        updateAssistantVisibility()
    }

    func assistantPageDidDisappear() {
        isAssistantPageShown = false
        updateAssistantVisibility()
    }

    func setAssistantWindowActive(_ active: Bool) {
        isAssistantWindowActive = active
        updateAssistantVisibility()
    }

    private func updateAssistantVisibility() {
        isAssistantVisible = isAssistantPageShown && isAssistantWindowActive
        if isAssistantVisible, let selectedThreadID {
            setUnread(nil, forThreadID: selectedThreadID)
        }
    }

    func noteNewReply(threadID: String, failed: Bool) {
        let seen = isAssistantVisible && selectedThreadID == threadID
        setUnread(seen ? nil : (failed ? .failed : .reply), forThreadID: threadID)
    }

    private func setUnread(_ state: AIThreadUnreadState?, forThreadID id: String) {
        guard let index = threads.firstIndex(where: { $0.id == id }), threads[index].unread != state else { return }
        threads[index].unread = state
        try? chatStore?.setUnread(state, forThreadID: id)
    }

    // MARK: - Lifecycle (lazy initialization, zero cost when disabled)

    func activateIfNeeded(configuration: AIConfiguration, model: AppModel? = nil) {
        guard configuration.enabled else { return }
        ensureStoreLoaded()
        reloadThreads()
        reloadRoutines()
        if selectedThreadID == nil, let first = threads.first {
            selectThread(first.id)
        }
        if let model {
            startRoutineScheduler(model: model)
        }
    }

    func deactivate() {
        stopGenerating()
        stopRoutineScheduler()
        voice.cancelRecording()
        voice.stopSpeaking()
        discoveryTask?.cancel(); discoveryTask = nil
        sessionApprovedToolNames.removeAll()
        chatStore = nil
        threads = []
        messages = []
        routines = []
        selectedThreadID = nil
        pendingAttachments = []
        discoveredModels = []
        discoveredModelsProvider = nil
        modelDiscoveryError = nil
        errorMessage = nil
    }

    func resolveApproval(_ decision: AIToolApprovalDecision) {
        guard let pending = pendingApproval else { return }
        if decision == .allowForSession {
            sessionApprovedToolNames.insert(pending.toolName)
        }
        pendingApproval = nil
        let cont = approvalContinuation
        approvalContinuation = nil
        cont?.resume(returning: decision)
    }

    func selectableModels(for configuration: AIConfiguration) -> [AIDiscoveredModel] {
        var result: [AIDiscoveredModel] = []
        var seen = Set<String>()
        if discoveredModelsProvider == configuration.provider {
            for model in discoveredModels where seen.insert(model.id).inserted {
                result.append(model)
            }
        }
        if result.isEmpty {
            for id in configuration.provider.defaultModels where seen.insert(id).inserted {
                result.append(AIDiscoveredModel(id: id))
            }
        }
        let current = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty, seen.insert(current).inserted {
            result.insert(AIDiscoveredModel(id: current), at: 0)
        }
        return result
    }

    func discoverModels(model appModel: AppModel, autoSelectFirstIfMissing: Bool = false) {
        let config = appModel.settings.ai
        guard config.enabled else { return }
        discoveryTask?.cancel()
        isDiscoveringModels = true
        modelDiscoveryError = nil
        let provider = config.provider
        discoveryTask = Task { [weak self] in
            guard let self else { return }
            do {
                let found = try await discoveryClient.discoverModels(configuration: config, keyStore: keyStore)
                if Task.isCancelled { return }
                discoveredModels = found
                discoveredModelsProvider = provider
                if autoSelectFirstIfMissing, let first = found.first,
                   !found.contains(where: { $0.id == appModel.settings.ai.model }) {
                    appModel.settings.ai.model = first.id
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled {
                    modelDiscoveryError = error.localizedDescription
                }
            }
            isDiscoveringModels = false
        }
    }

    private func ensureStoreLoaded() {
        guard chatStore == nil else { return }
        do {
            chatStore = try AIChatStore(url: storeURL)
        } catch {
            errorMessage = "Could not open AI chat history: \(error.localizedDescription)"
        }
    }

    func reloadThreads() {
        guard let chatStore else { return }
        do {
            threads = try chatStore.threads()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectThread(_ id: String?) {
        stopGenerating()
        selectedThreadID = id
        errorMessage = nil
        guard let id, let chatStore else {
            messages = []
            return
        }
        if isAssistantVisible {
            setUnread(nil, forThreadID: id)
        }
        do {
            messages = try chatStore.messages(forThreadID: id)
        } catch {
            errorMessage = error.localizedDescription
            messages = []
        }
    }

    @discardableResult
    func createNewThread(configuration: AIConfiguration, title: String = "New Conversation") -> AIChatThread {
        stopGenerating()
        ensureStoreLoaded()
        let thread = AIChatThread(title: title, provider: configuration.provider, model: configuration.model)
        if let chatStore {
            try? chatStore.saveThread(thread)
        }
        threads.insert(thread, at: 0)
        selectedThreadID = thread.id
        messages = []
        errorMessage = nil
        return thread
    }

    func renameThread(_ id: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var thread = threads.first(where: { $0.id == id }) else { return }
        thread.title = trimmed
        thread.updatedAt = Date()
        try? chatStore?.saveThread(thread)
        reloadThreads()
    }

    func deleteThread(_ id: String) {
        if selectedThreadID == id { stopGenerating() }
        try? chatStore?.deleteThread(id: id)
        reloadThreads()
        if selectedThreadID == id {
            selectThread(threads.first?.id)
        }
    }

    func attach(_ attachment: AIChatAttachment) {
        guard !pendingAttachments.contains(where: { $0.id == attachment.id || ($0.kind == attachment.kind && $0.payload == attachment.payload) }) else { return }
        pendingAttachments.append(attachment)
    }

    func removeAttachment(id: String) {
        pendingAttachments.removeAll { $0.id == id }
    }

    // MARK: - Voice Input & Read Aloud (with Auto-Ducking)

    func toggleVoiceRecording(model: AppModel) {
        let config = model.settings.ai
        guard config.enabled else { return }
        if voice.isRecording {
            stopVoiceRecording(model: model, sendImmediately: config.voiceAutoSend)
        } else {
            if config.voiceAutoDucking {
                model.beginVoiceDucking(factor: config.clampedVoiceDuckingFactor)
            }
            Task { [weak self] in
                guard let self else { return }
                await voice.startRecording(configuration: config)
                if !voice.isRecording {
                    model.endVoiceDucking()
                }
                if let err = voice.voiceError {
                    errorMessage = err
                }
            }
        }
    }

    func stopVoiceRecording(model: AppModel, sendImmediately: Bool) {
        let config = model.settings.ai
        model.endVoiceDucking()
        Task { [weak self] in
            guard let self else { return }
            let transcript = await voice.stopRecording(configuration: config, keyStore: keyStore)
            if let err = voice.voiceError {
                errorMessage = err
            }
            let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draftMessage = trimmed
            } else {
                draftMessage += " " + trimmed
            }
            if sendImmediately {
                lastPromptWasVoice = true
                sendCurrentDraft(model: model)
            }
        }
    }

    func cancelVoiceRecording(model: AppModel? = nil) {
        voice.cancelRecording()
        model?.endVoiceDucking()
    }

    // MARK: - Keychain API keys

    func hasAPIKey(for provider: AIProviderKind) -> Bool {
        guard provider.requiresAPIKey else { return true }
        return !(keyStore.apiKey(for: provider) ?? "").isEmpty
    }

    func saveAPIKey(_ key: String, for provider: AIProviderKind) {
        do {
            try keyStore.saveAPIKey(key, for: provider)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteAPIKey(for provider: AIProviderKind) {
        do {
            try keyStore.deleteAPIKey(for: provider)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Streaming conversation

    func stopGenerating() {
        if let cont = approvalContinuation {
            approvalContinuation = nil
            pendingApproval = nil
            cont.resume(returning: .deny)
        }
        streamTask?.cancel()
        streamTask = nil
        if isStreaming {
            finalizePartialResponseIfNeeded()
        }
        isStreaming = false
    }

    func sendCurrentDraft(model: AppModel) {
        let text = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming else { return }
        let config = model.settings.ai
        guard config.enabled else { return }

        ensureStoreLoaded()
        let thread = selectedThread ?? createNewThread(configuration: config, title: Self.suggestedTitle(from: text))
        var updatedThread = thread
        if updatedThread.title == "New Conversation", messages.isEmpty {
            updatedThread.title = Self.suggestedTitle(from: text)
        }
        updatedThread.provider = config.provider
        updatedThread.model = config.model
        updatedThread.updatedAt = Date()

        let attachments = pendingAttachments
        pendingAttachments = []
        draftMessage = ""
        errorMessage = nil

        let userMessage = AIChatMessage(
            threadID: updatedThread.id,
            role: .user,
            content: text,
            attachments: attachments
        )
        messages.append(userMessage)
        try? chatStore?.saveThread(updatedThread)
        try? chatStore?.saveMessage(userMessage)
        reloadThreads()

        let systemPrompt = buildSystemPrompt(model: model, configuration: config)
        var conversationHistory: [AIRequestMessage] = messages.map { msg in
            var content = msg.content
            if !msg.attachments.isEmpty {
                let attachSummary = msg.attachments.map { "[\($0.kind): \($0.title) — \($0.subtitle)]\n\($0.payload)" }.joined(separator: "\n")
                content += "\n\nAttached context:\n\(attachSummary)"
            }
            if config.provider.isCloud && config.redactLocalPathsForCloud {
                content = AIPrivacyRedactor.redactLocalPaths(in: content)
            }
            return AIRequestMessage(role: msg.role, content: content)
        }

        let nativeTools = MacarokAIToolKit.toolDefinitions(for: config)
        isStreaming = true
        streamingText = ""
        streamingThinking = ""
        streamingToolCalls = []
        streamingActionCards = []
        streamingProposals = []

        let threadID = updatedThread.id
        let triggeredByVoice = lastPromptWasVoice
        lastPromptWasVoice = false

        streamTask = Task { [weak self] in
            guard let self else { return }
            var totalIn = 0
            var totalOut = 0
            var localMCPBridge: AILocalMCPBridge?
            defer { localMCPBridge?.stop() }

            do {
                let mcpTools: [AIMCPDiscoveredTool]
                let transport: any AIAgentTransport

                if config.provider == .acp {
                    // Start loopback MCP HTTP bridge so the ACP CLI agent can natively invoke Macarok's tools!
                    let bridge = AILocalMCPBridge(tools: nativeTools) { [weak self] name, argsJSON in
                        await MainActor.run {
                            let risk = MacarokAIToolKit.risk(for: name, in: nativeTools, argumentsJSON: argsJSON)
                            if risk == .destructive && config.destructivePolicy == .disabled {
                                return #"{"denied":true,"reason":"Destructive tools are disabled in Settings › AI."}"#
                            }
                            return ""
                        }.isEmpty ? await {
                            guard let self else { return #"{"error":"Controller released"}"# }
                            return await self.executeBridgedACPTool(name: name, argumentsJSON: argsJSON, nativeTools: nativeTools, config: config, model: model)
                        }() : #"{"denied":true,"reason":"Destructive tools are disabled in Settings › AI."}"#
                    }
                    var acpServers: [ACPMCPServerDescriptor] = []
                    if let started = try? await bridge.start() {
                        localMCPBridge = bridge
                        acpServers.append(ACPMCPServerDescriptor(
                            name: "macarok",
                            kind: .http(url: started.url.absoluteString, headers: ["Authorization": "Bearer \(started.bearerToken)"])
                        ))
                    }
                    for server in config.customMCPServers where server.enabled {
                        if server.transport == .http, !server.url.isEmpty {
                            acpServers.append(ACPMCPServerDescriptor(name: server.name, kind: .http(url: server.url, headers: [:])))
                        } else if server.transport == .stdio, !server.command.isEmpty {
                            let parts = ACPTransport.parseCommandLine(server.command)
                            if let cmd = parts.first {
                                acpServers.append(ACPMCPServerDescriptor(name: server.name, kind: .stdio(command: cmd, args: Array(parts.dropFirst()), env: [:])))
                            }
                        }
                    }
                    let permMode: ACPPermissionMode = (config.mutatingPolicy == .autoAllow && config.destructivePolicy == .autoAllow)
                        ? .allowAll
                        : .allowReadAndInteractive
                    transport = AITransportFactory.make(
                        configuration: config,
                        keyStore: keyStore,
                        mcpServersForACP: acpServers,
                        acpPermissionMode: permMode
                    )
                    mcpTools = []
                } else {
                    transport = AITransportFactory.make(configuration: config, keyStore: keyStore)
                    mcpTools = await MacarokAIToolKit.discoverMCPTools(for: config)
                }

                let mcpToolsByName = Dictionary(mcpTools.map { ($0.exposedName, $0) }, uniquingKeysWith: { first, _ in first })
                let mcpServersByID = Dictionary(config.customMCPServers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let tools = nativeTools + mcpTools.map(\.definition)

                let maxSteps = config.provider == .acp ? 1 : max(1, config.maxToolSteps)
                for _ in 0..<maxSteps {
                    if Task.isCancelled { break }
                    let request = AIRequest(
                        model: config.model,
                        systemPrompt: systemPrompt,
                        messages: conversationHistory,
                        tools: tools,
                        temperature: config.clampedTemperature,
                        topP: config.clampedTopP,
                        frequencyPenalty: config.clampedFrequencyPenalty,
                        presencePenalty: config.clampedPresencePenalty,
                        thinkingLevel: config.thinkingLevel,
                        maxOutputTokens: config.maxOutputTokens,
                        stopSequences: config.stopSequences,
                        disableStreaming: config.disableStreaming
                    )

                    var turnText = ""
                    var turnCalls: [AIToolCallTrace] = []
                    var turnThinkingBlocks: [AIThinkingBlock] = []

                    for try await event in transport.stream(request) {
                        if Task.isCancelled { break }
                        switch event {
                        case .thinkingDelta(let delta):
                            streamingThinking += delta
                        case .thinkingBlockComplete(let thinking, let signature):
                            turnThinkingBlocks.append(AIThinkingBlock(thinking: thinking, signature: signature))
                        case .textDelta(let delta):
                            turnText += delta
                            streamingText += delta
                        case .toolCall(let id, let name, let args):
                            let trace = AIToolCallTrace(id: id, name: name, argumentsJSON: args, status: "pending")
                            turnCalls.append(trace)
                            streamingToolCalls.append(trace)
                        case .agentToolTrace(let trace):
                            if let idx = streamingToolCalls.firstIndex(where: { $0.id == trace.id }) {
                                streamingToolCalls[idx] = trace
                            } else {
                                streamingToolCalls.append(trace)
                            }
                        case .usage(let inp, let out):
                            totalIn += inp
                            totalOut += out
                        case .finished:
                            break
                        }
                    }

                    guard !turnCalls.isEmpty, !Task.isCancelled else { break }

                    conversationHistory.append(
                        AIRequestMessage(
                            role: .assistant,
                            content: turnText,
                            toolCalls: turnCalls,
                            thinkingBlocks: turnThinkingBlocks
                        )
                    )

                    for call in turnCalls {
                        if Task.isCancelled { break }
                        let risk = MacarokAIToolKit.risk(for: call.name, in: tools, argumentsJSON: call.argumentsJSON)
                        let approved = await checkApproval(toolCall: call, risk: risk, configuration: config)
                        let output: String
                        let status: String
                        if approved {
                            if let mcpTool = mcpToolsByName[call.name], let server = mcpServersByID[mcpTool.serverID] {
                                output = await MacarokAIToolKit.executeMCPTool(mcpTool, server: server, argumentsJSON: call.argumentsJSON)
                            } else {
                                output = await MacarokAIToolKit.execute(toolName: call.name, argumentsJSON: call.argumentsJSON, model: model)
                            }
                            status = "completed"
                            collectArtifacts(fromToolName: call.name, outputJSON: output, model: model)
                        } else {
                            output = #"{"denied":true,"reason":"User denied permission for this tool call."}"#
                            status = "denied"
                        }
                        if let idx = streamingToolCalls.lastIndex(where: { $0.id == call.id }) {
                            streamingToolCalls[idx].status = status
                            streamingToolCalls[idx].outputPreview = String(output.prefix(400))
                        }
                        let safeOutput = (config.provider.isCloud && config.redactLocalPathsForCloud)
                            ? AIPrivacyRedactor.redactLocalPaths(in: output)
                            : output
                        conversationHistory.append(AIRequestMessage(role: .tool, content: safeOutput, toolCallID: call.id, toolName: call.name))
                    }
                    if !streamingText.isEmpty && !streamingText.hasSuffix("\n") {
                        streamingText += "\n\n"
                    }
                }
                let committed = commitAssistantMessage(threadID: threadID, inputTokens: totalIn, outputTokens: totalOut)
                if triggeredByVoice, config.voiceAutoReadAloud, let committed, !committed.content.isEmpty {
                    voice.toggleSpeak(messageID: committed.id, text: committed.content, language: config.voiceLanguage)
                }
            } catch is CancellationError {
                finalizePartialResponseIfNeeded()
            } catch {
                errorMessage = error.localizedDescription
                finalizePartialResponseIfNeeded()
                noteNewReply(threadID: threadID, failed: true)
            }
            isStreaming = false
            streamTask = nil
        }
    }

    private func executeBridgedACPTool(
        name: String,
        argumentsJSON: String,
        nativeTools: [AIToolDefinition],
        config: AIConfiguration,
        model: AppModel
    ) async -> String {
        let trace = AIToolCallTrace(name: name, argumentsJSON: argumentsJSON, status: "pending")
        streamingToolCalls.append(trace)
        let risk = MacarokAIToolKit.risk(for: name, in: nativeTools, argumentsJSON: argumentsJSON)
        let approved = await checkApproval(toolCall: trace, risk: risk, configuration: config)
        guard approved else {
            if let idx = streamingToolCalls.lastIndex(where: { $0.id == trace.id }) {
                streamingToolCalls[idx].status = "denied"
            }
            return #"{"denied":true,"reason":"User denied permission for this tool call."}"#
        }
        let output = await MacarokAIToolKit.execute(toolName: name, argumentsJSON: argumentsJSON, model: model)
        if let idx = streamingToolCalls.lastIndex(where: { $0.id == trace.id }) {
            streamingToolCalls[idx].status = "completed"
            streamingToolCalls[idx].outputPreview = String(output.prefix(400))
        }
        collectArtifacts(fromToolName: name, outputJSON: output, model: model)
        return output
    }

    private func collectArtifacts(fromToolName toolName: String, outputJSON: String, model: AppModel) {
        if let proposal = MacarokAIToolKit.extractMetadataProposal(fromToolName: toolName, outputJSON: outputJSON) {
            streamingProposals.append(proposal)
        }
        let newCards = MacarokAIToolKit.extractActionCards(fromToolName: toolName, outputJSON: outputJSON, model: model)
        for card in newCards where !streamingActionCards.contains(where: { $0.id == card.id }) {
            if streamingActionCards.count < 8 {
                streamingActionCards.append(card)
            }
        }
    }

    private func checkApproval(toolCall: AIToolCallTrace, risk: AIToolRisk, configuration: AIConfiguration) async -> Bool {
        switch risk {
        case .readOnly, .interactive:
            return true
        case .mutating:
            return await evaluatePolicy(configuration.mutatingPolicy, toolCall: toolCall, risk: risk)
        case .destructive:
            return await evaluatePolicy(configuration.destructivePolicy, toolCall: toolCall, risk: risk)
        }
    }

    private func evaluatePolicy(_ policy: AIToolApprovalPolicy, toolCall: AIToolCallTrace, risk: AIToolRisk) async -> Bool {
        switch policy {
        case .autoAllow:
            return true
        case .disabled:
            return false
        case .askOncePerSession:
            if sessionApprovedToolNames.contains(toolCall.name) { return true }
            return await requestUserApproval(toolCall: toolCall, risk: risk)
        case .askEveryTime:
            if sessionApprovedToolNames.contains(toolCall.name) { return true }
            return await requestUserApproval(toolCall: toolCall, risk: risk)
        }
    }

    private func requestUserApproval(toolCall: AIToolCallTrace, risk: AIToolRisk) async -> Bool {
        let details = MacarokAIToolKit.approvalSummary(toolName: toolCall.name, argumentsJSON: toolCall.argumentsJSON)
        let decision: AIToolApprovalDecision = await withCheckedContinuation { continuation in
            self.approvalContinuation = continuation
            self.pendingApproval = PendingToolApproval(
                id: toolCall.id,
                toolName: toolCall.name,
                title: details.title,
                summary: details.summary,
                risk: risk,
                argumentsJSON: toolCall.argumentsJSON
            )
        }
        return decision == .allowOnce || decision == .allowForSession
    }

    private func finalizePartialResponseIfNeeded() {
        guard let threadID = selectedThreadID, (!streamingText.isEmpty || !streamingThinking.isEmpty || !streamingProposals.isEmpty) else {
            streamingText = ""; streamingThinking = ""; streamingToolCalls = []; streamingActionCards = []; streamingProposals = []
            return
        }
        _ = commitAssistantMessage(threadID: threadID, inputTokens: 0, outputTokens: 0, marksUnread: false)
    }

    @discardableResult
    private func commitAssistantMessage(threadID: String, inputTokens: Int, outputTokens: Int, marksUnread: Bool = true) -> AIChatMessage? {
        guard !streamingText.isEmpty || !streamingThinking.isEmpty || !streamingToolCalls.isEmpty || !streamingProposals.isEmpty else { return nil }
        let assistant = AIChatMessage(
            threadID: threadID,
            role: .assistant,
            content: streamingText,
            thinking: streamingThinking.isEmpty ? nil : streamingThinking,
            toolCalls: streamingToolCalls,
            actionCards: streamingActionCards,
            metadataProposals: streamingProposals,
            inputTokens: inputTokens,
            outputTokens: outputTokens
        )
        messages.append(assistant)
        try? chatStore?.saveMessage(assistant)
        if var thread = threads.first(where: { $0.id == threadID }) {
            thread.updatedAt = Date()
            thread.totalInputTokens += inputTokens
            thread.totalOutputTokens += outputTokens
            try? chatStore?.saveThread(thread)
            reloadThreads()
        }
        if marksUnread {
            noteNewReply(threadID: threadID, failed: false)
        }
        streamingText = ""
        streamingThinking = ""
        streamingToolCalls = []
        streamingActionCards = []
        streamingProposals = []
        return assistant
    }

    // MARK: - Interactive Metadata Diff Proposals & Action Cards

    func toggleProposalTrack(messageID: String, proposalID: String, trackID: String) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let pIdx = messages[mIdx].metadataProposals.firstIndex(where: { $0.id == proposalID }),
              let tIdx = messages[mIdx].metadataProposals[pIdx].items.firstIndex(where: { $0.trackID == trackID }) else { return }
        messages[mIdx].metadataProposals[pIdx].items[tIdx].selected.toggle()
        try? chatStore?.saveMessage(messages[mIdx])
    }

    func setAllProposalTracksSelected(messageID: String, proposalID: String, selected: Bool) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let pIdx = messages[mIdx].metadataProposals.firstIndex(where: { $0.id == proposalID }) else { return }
        for idx in messages[mIdx].metadataProposals[pIdx].items.indices {
            messages[mIdx].metadataProposals[pIdx].items[idx].selected = selected
        }
        try? chatStore?.saveMessage(messages[mIdx])
    }

    func applyProposal(messageID: String, proposalID: String, model: AppModel) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let pIdx = messages[mIdx].metadataProposals.firstIndex(where: { $0.id == proposalID }) else { return }
        let proposal = messages[mIdx].metadataProposals[pIdx]
        guard proposal.status == "pending" else { return }
        Task { [weak self] in
            guard let self else { return }
            let result = await model.applyMetadataDiffProposal(proposal)
            if let mIdx2 = messages.firstIndex(where: { $0.id == messageID }),
               let pIdx2 = messages[mIdx2].metadataProposals.firstIndex(where: { $0.id == proposalID }) {
                messages[mIdx2].metadataProposals[pIdx2].status = "applied"
                messages[mIdx2].metadataProposals[pIdx2].appliedCount = result.applied
                try? chatStore?.saveMessage(messages[mIdx2])
            }
            if !result.errors.isEmpty {
                errorMessage = "Applied \(result.applied) track(s), with errors: \(result.errors.prefix(2).joined(separator: "; "))"
            } else {
                model.status = "Applied AI metadata edits to \(result.applied) track\(result.applied == 1 ? "" : "s")."
            }
        }
    }

    func discardProposal(messageID: String, proposalID: String) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let pIdx = messages[mIdx].metadataProposals.firstIndex(where: { $0.id == proposalID }) else { return }
        messages[mIdx].metadataProposals[pIdx].status = "discarded"
        try? chatStore?.saveMessage(messages[mIdx])
    }

    func openMetadataEditor(trackID: String, model: AppModel) {
        guard let track = model.tracks.first(where: { $0.id == trackID }) else { return }
        model.beginMetadataEditing(track)
    }

    func triggerActionCard(_ card: AIActionCard, queueOnly: Bool = false, model: AppModel) {
        switch card.kind {
        case "track":
            let tracksByID = Dictionary(uniqueKeysWithValues: model.tracks.map { ($0.id, $0) })
            let resolved = card.trackIDs.compactMap { tracksByID[$0] }
            guard !resolved.isEmpty else { return }
            model.add(resolved, play: !queueOnly)

        case "identify":
            guard let id = card.trackIDs.first,
                  let track = model.tracks.first(where: { $0.id == id }) else { return }
            if queueOnly {
                model.add([track], play: true)
            } else {
                model.beginMetadataEditing(track)
            }

        case "radio":
            guard let url = card.streamURL, !url.isEmpty else { return }
            let record = RadioStationRecord(
                id: StableID.make("ai-radio", url),
                name: card.title,
                streamURL: url,
                tags: card.subtitle
            )
            Task {
                await model.radio?.addToPlaylist(record, playNow: true)
            }

        case "podcast":
            guard let feed = card.feedURL, !feed.isEmpty else { return }
            Task {
                do {
                    try await model.addPodcast(address: feed)
                    model.status = "Subscribed to “\(card.title)”."
                } catch {
                    errorMessage = "Could not subscribe to podcast: \(error.localizedDescription)"
                }
            }

        case "smart_playlist":
            guard let id = card.smartPlaylistID,
                  let playlist = model.smartPlaylists.first(where: { $0.id == id }) else { return }
            model.loadSmartPlaylist(playlist, play: !queueOnly)

        case "routine":
            guard let id = card.routineID,
                  let routine = routines.first(where: { $0.id == id }) else { return }
            runRoutineNow(routine, model: model)

        default:
            break
        }
    }

    // MARK: - AI Routines & Background Scheduler

    func reloadRoutines() {
        guard let chatStore else { return }
        routines = (try? chatStore.routines()) ?? []
    }

    func saveRoutine(_ routine: AIRoutine) {
        ensureStoreLoaded()
        try? chatStore?.saveRoutine(routine)
        reloadRoutines()
    }

    func deleteRoutine(id: String) {
        if runningRoutineID == id {
            stopRunningRoutine()
        }
        ensureStoreLoaded()
        try? chatStore?.deleteRoutine(id: id)
        reloadRoutines()
    }

    func toggleRoutine(id: String) {
        guard var r = routines.first(where: { $0.id == id }) else { return }
        r.enabled.toggle()
        saveRoutine(r)
    }

    func addBuiltInRoutinePreset(_ preset: AIRoutine) {
        var copy = preset
        copy.id = UUID().uuidString
        copy.createdAt = Date()
        saveRoutine(copy)
    }

    func startRoutineScheduler(model: AppModel) {
        guard routineSchedulerTask == nil else { return }
        routineSchedulerTask = Task { [weak self, weak model] in
            // Allow startup catalog load to finish before evaluating onLaunch routines
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                guard let self, let model else { break }
                if model.settings.ai.enabled {
                    await self.evaluateDueRoutines(model: model)
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func stopRoutineScheduler() {
        routineSchedulerTask?.cancel()
        routineSchedulerTask = nil
        stopRunningRoutine()
    }

    func stopRunningRoutine() {
        routineRunTask?.cancel()
        routineRunTask = nil
        runningRoutineID = nil
    }

    private func evaluateDueRoutines(model: AppModel) async {
        guard runningRoutineID == nil && !isStreaming else { return }
        ensureStoreLoaded()
        reloadRoutines()
        let now = Date()

        if !hasRunLaunchRoutines {
            hasRunLaunchRoutines = true
            for routine in routines where routine.enabled && routine.triggerKind == .onLaunch {
                if Task.isCancelled { return }
                await launchRoutineTask(routine, model: model)
            }
        }

        for routine in routines where routine.isDue(at: now) {
            if Task.isCancelled { return }
            await launchRoutineTask(routine, model: model)
        }
    }

    func runRoutineNow(_ routine: AIRoutine, model: AppModel) {
        guard runningRoutineID == nil else { return }
        Task { [weak self] in
            guard let self else { return }
            await launchRoutineTask(routine, model: model)
        }
    }

    private func launchRoutineTask(_ routine: AIRoutine, model: AppModel) async {
        guard runningRoutineID == nil else { return }
        runningRoutineID = routine.id
        let task = Task { [weak self] in
            guard let self else { return }
            await executeRoutine(routine, model: model)
        }
        routineRunTask = task
        await task.value
    }

    private func executeRoutine(_ routine: AIRoutine, model: AppModel) async {
        let config = model.settings.ai
        guard config.enabled, hasAPIKey(for: config.provider) else {
            if runningRoutineID == routine.id { runningRoutineID = nil }
            routineRunTask = nil
            return
        }
        ensureStoreLoaded()

        runningRoutineID = routine.id
        defer {
            if runningRoutineID == routine.id { runningRoutineID = nil }
            routineRunTask = nil
        }

        // Reuse or create a dedicated thread for this routine
        let threadID: String
        if let existingID = routine.threadID, threads.contains(where: { $0.id == existingID }) {
            threadID = existingID
        } else {
            let thread = AIChatThread(title: "Routine: \(routine.name)", provider: config.provider, model: config.model)
            try? chatStore?.saveThread(thread)
            reloadThreads()
            threadID = thread.id
        }

        let userMsg = AIChatMessage(threadID: threadID, role: .user, content: "[Scheduled Routine: \(routine.name)]\n\(routine.prompt)")
        try? chatStore?.saveMessage(userMsg)
        if selectedThreadID == threadID {
            messages.append(userMsg)
        }

        let systemPrompt = buildSystemPrompt(model: model, configuration: config)
        var history: [AIRequestMessage] = [AIRequestMessage(role: .user, content: userMsg.content)]
        let nativeTools = MacarokAIToolKit.toolDefinitions(for: config)
        let transport = AITransportFactory.make(configuration: config, keyStore: keyStore)

        var replyText = ""
        var replyThinking = ""
        var traces: [AIToolCallTrace] = []
        var cards: [AIActionCard] = []
        var proposals: [AIMetadataDiffProposal] = []
        var totalIn = 0
        var totalOut = 0
        var statusLabel = "ok"

        do {
            let maxSteps = config.provider == .acp ? 1 : min(8, max(1, config.maxToolSteps))
            for _ in 0..<maxSteps {
                if Task.isCancelled { statusLabel = "stopped"; break }
                let request = AIRequest(
                    model: config.model,
                    systemPrompt: systemPrompt,
                    messages: history,
                    tools: nativeTools,
                    temperature: config.clampedTemperature,
                    topP: config.clampedTopP,
                    thinkingLevel: config.thinkingLevel,
                    maxOutputTokens: config.maxOutputTokens,
                    disableStreaming: config.disableStreaming
                )
                var turnText = ""
                var turnCalls: [AIToolCallTrace] = []
                var turnThinkingBlocks: [AIThinkingBlock] = []
                for try await event in transport.stream(request) {
                    if Task.isCancelled { statusLabel = "stopped"; break }
                    switch event {
                    case .thinkingDelta(let d): replyThinking += d
                    case .thinkingBlockComplete(let t, let s): turnThinkingBlocks.append(AIThinkingBlock(thinking: t, signature: s))
                    case .textDelta(let d): turnText += d; replyText += d
                    case .toolCall(let id, let name, let args):
                        let trace = AIToolCallTrace(id: id, name: name, argumentsJSON: args, status: "pending")
                        turnCalls.append(trace)
                        traces.append(trace)
                    case .agentToolTrace(let trace): traces.append(trace)
                    case .usage(let inp, let out): totalIn += inp; totalOut += out
                    case .finished: break
                    }
                }
                if Task.isCancelled { statusLabel = "stopped"; break }
                guard !turnCalls.isEmpty else { break }
                history.append(AIRequestMessage(role: .assistant, content: turnText, toolCalls: turnCalls, thinkingBlocks: turnThinkingBlocks))
                for call in turnCalls {
                    if Task.isCancelled { statusLabel = "stopped"; break }
                    let risk = MacarokAIToolKit.risk(for: call.name, in: nativeTools, argumentsJSON: call.argumentsJSON)
                    // Safety: unattended routines allow read/interactive (and mutating if policy == .autoAllow), NEVER destructive!
                    let allowed: Bool
                    switch risk {
                    case .readOnly, .interactive: allowed = true
                    case .mutating: allowed = (config.mutatingPolicy == .autoAllow) || call.name == "update_audio_settings"
                    case .destructive: allowed = false
                    }
                    let output: String
                    if allowed {
                        output = await MacarokAIToolKit.execute(toolName: call.name, argumentsJSON: call.argumentsJSON, model: model)
                        if let prop = MacarokAIToolKit.extractMetadataProposal(fromToolName: call.name, outputJSON: output) {
                            proposals.append(prop)
                        }
                        cards.append(contentsOf: MacarokAIToolKit.extractActionCards(fromToolName: call.name, outputJSON: output, model: model))
                    } else {
                        output = #"{"denied":true,"reason":"Destructive tools cannot run unattended in a background routine. Use propose_metadata_edits instead."}"#
                    }
                    if let idx = traces.lastIndex(where: { $0.id == call.id }) {
                        traces[idx].status = allowed ? "completed" : "denied"
                        traces[idx].outputPreview = String(output.prefix(400))
                    }
                    let safeOut = (config.provider.isCloud && config.redactLocalPathsForCloud)
                        ? AIPrivacyRedactor.redactLocalPaths(in: output)
                        : output
                    history.append(AIRequestMessage(role: .tool, content: safeOut, toolCallID: call.id, toolName: call.name))
                }
                if !replyText.isEmpty && !replyText.hasSuffix("\n") { replyText += "\n\n" }
            }
        } catch is CancellationError {
            statusLabel = "stopped"
        } catch {
            if Task.isCancelled {
                statusLabel = "stopped"
            } else {
                statusLabel = "error"
                replyText = "Routine failed: \(error.localizedDescription)"
            }
        }

        if statusLabel == "stopped" {
            if replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                replyText = "Routine stopped by user."
            } else {
                replyText += "\n\n*(Stopped by user)*"
            }
        }

        let assistantMsg = AIChatMessage(
            threadID: threadID,
            role: .assistant,
            content: replyText.isEmpty ? "Routine completed." : replyText,
            thinking: replyThinking.isEmpty ? nil : replyThinking,
            toolCalls: traces,
            actionCards: Array(cards.prefix(6)),
            metadataProposals: proposals,
            inputTokens: totalIn,
            outputTokens: totalOut
        )
        try? chatStore?.saveMessage(assistantMsg)
        if selectedThreadID == threadID {
            messages.append(assistantMsg)
        }
        if var thread = threads.first(where: { $0.id == threadID }) {
            thread.updatedAt = Date()
            thread.totalInputTokens += totalIn
            thread.totalOutputTokens += totalOut
            try? chatStore?.saveThread(thread)
            reloadThreads()
        }
        if statusLabel != "stopped" {
            noteNewReply(threadID: threadID, failed: statusLabel == "error")
        }

        var updatedRoutine = routine
        updatedRoutine.threadID = threadID
        updatedRoutine.lastRunAt = Date()
        updatedRoutine.lastStatus = statusLabel
        updatedRoutine.lastSummary = String(assistantMsg.content.replacingOccurrences(of: "\n", with: " ").prefix(160))
        saveRoutine(updatedRoutine)
    }

    private func buildSystemPrompt(model: AppModel, configuration: AIConfiguration) -> String {
        var lines: [String] = [
            "You are the built-in AI music assistant inside Macarok, a native macOS music, podcast, Internet radio, and archive player.",
            "Respond concisely and helpfully in the user's language.",
            "You HAVE direct read AND write access to Macarok through your native tools: you can read and edit the Active Playlist (`get_active_playlist`, `edit_active_playlist`, `play_tracks` — add, replace, remove, move, reorder, sort, shuffle, deduplicate, clear with Cmd-Z Undo), manage Saved Playlists (`manage_saved_playlists`), create Smart Playlists (`create_smart_playlist`), control playback (`control_playback`), modify audio/playback settings (`update_audio_settings`), search all libraries, podcasts (`search_podcasts`, `subscribe_podcast`), web radio (`search_web_radio`, `play_radio_station`), Internet Archive, lyrics (`get_lyrics` reads manually saved/embedded/sidecar/server/LRCLIB lyrics, `save_lyrics` injects lyrics directly into Macarok's Lyrics pane, `translate_lyrics` translates and displays lyrics directly in the Lyrics pane in bilingual or translation-only mode), and the web (`web_search` + `fetch_web_page` to read full pages such as lyrics sites). When lyrics are not found via `get_lyrics`, proactively search with `web_search`, read candidate pages with `fetch_web_page`, and call `save_lyrics` to inject clean lyrics directly into Macarok. You can also audit & clean metadata (`audit_library_metadata`, `search_musicbrainz`, `identify_track_audio` via local Chromaprint/AcoustID for local AND Navidrome tracks, `propose_metadata_edits` — interactive before/after Diff Card with checkboxes — `request_manual_identification` for tracks needing manual listening/editing, and `apply_metadata_edits`), query or sync connected OpenSubsonic/Navidrome servers (`search_subsonic`, `get_subsonic_genres`, `sync_subsonic_playlists`, `star_or_rate_subsonic`), and create or run scheduled AI Routines (`list_ai_routines`, `manage_ai_routine`). Whenever the user asks you to perform any of these actions, invoke your tools directly rather than telling them to do it manually."
        ]

        if let track = model.currentTrack {
            lines.append("Currently playing: \"\(track.title)\" by \(track.artist) from \"\(track.album)\" (rating: \(track.rating)/5, format: \(track.format)).")
        } else {
            lines.append("Playback is currently idle.")
        }

        if !model.queue.isEmpty {
            let preview = model.queue.prefix(12).enumerated().map { idx, item in
                "\(idx + 1). \(item.track.artist) — \(item.track.title) [\(item.track.album)]"
            }.joined(separator: "\n")
            lines.append("Active Playlist (\(model.queue.count) tracks total, showing first \(min(12, model.queue.count))):\n\(preview)")
        }

        if configuration.contextScope == .library || configuration.contextScope == .full {
            let sourceSummary = model.sources.map { "\($0.name) (\($0.kind.rawValue))" }.joined(separator: ", ")
            lines.append("Configured sources: \(sourceSummary.isEmpty ? "None" : sourceSummary).")
            lines.append("Visible catalog scope: \(model.tracks.count) tracks, \(model.smartPlaylists.count) smart playlists, \(model.playlists.count) saved playlists.")
        }

        if configuration.contextScope == .full {
            lines.append("Audio controls: ReplayGain=\(model.settings.replayGainMode.title), Equalizer=\(model.settings.equalizer.isEnabled ? model.settings.equalizer.presetName : "Off"), Speed=\(String(format: "%.2gx", model.activePlaybackRate)).")
        }

        var connectedServices: [String] = []
        if let scrobbling = model.scrobbling, scrobbling.isConfigured {
            if let user = scrobbling.username, !user.isEmpty {
                connectedServices.append("Last.fm connected as '@\(user)' (use `get_lastfm_data` to query profile, recent scrobbles, top artists/albums/tracks, loved tracks, and similar artists/tracks)")
            } else {
                connectedServices.append("Last.fm API configured (use `get_lastfm_data` for similar artists/tracks or public username lookup)")
            }
        }
        if let lb = model.listenBrainz, lb.isConnected, let user = lb.username, !user.isEmpty {
            connectedServices.append("ListenBrainz connected as '@\(user)' (use `get_listenbrainz_data` to query profile, recent listens, playing now, top artists/albums/tracks, loved tracks, listening activity, and similar artists)")
        } else {
            connectedServices.append("ListenBrainz public API available (`get_listenbrainz_data` supports `similar_artists` with no account, or public username lookups)")
        }
        if !connectedServices.isEmpty {
            lines.append("Connected scrobbling & stats services: " + connectedServices.joined(separator: "; ") + ".")
        }

        let prompt = lines.joined(separator: "\n\n")
        return (configuration.provider.isCloud && configuration.redactLocalPathsForCloud)
            ? AIPrivacyRedactor.redactLocalPaths(in: prompt)
            : prompt
    }

    private static func suggestedTitle(from prompt: String) -> String {
        let singleLine = prompt.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if singleLine.count <= 42 { return singleLine }
        return String(singleLine.prefix(40)) + "…"
    }

    // MARK: - Native Lyrics Translation

    func translateLyricsDocument(
        _ document: LyricsDocument,
        targetLanguage: String,
        track: TrackRecord?,
        model: AppModel
    ) async throws -> LyricsTranslationDocument {
        let cleanedLanguage = targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedLanguage.isEmpty else {
            throw LyricsError.invalidQuery("Choose a target language before translating lyrics.")
        }
        let config = model.settings.ai
        guard config.enabled else {
            throw LyricsError.invalidQuery("Enable the AI Assistant in Settings › AI Assistant to translate lyrics.")
        }
        if config.provider.requiresAPIKey && !hasAPIKey(for: config.provider) {
            throw LyricsError.invalidQuery("Add an API key for \(config.provider.title) in Settings › AI Assistant to translate lyrics.")
        }

        let sourceLines = document.translationSourceLines
        let nonEmptyIndices = sourceLines.indices.filter { !sourceLines[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !nonEmptyIndices.isEmpty else {
            throw LyricsError.invalidDocument("There are no lyrics lines to translate.")
        }

        let numberedInput = nonEmptyIndices.map { "\($0)|\(sourceLines[$0])" }.joined(separator: "\n")
        let songContext = track.map { "Song: \"\($0.title)\" by \($0.artist)" } ?? "Song lyrics"
        let systemPrompt = """
        You are an expert literary song-lyrics translator. Translate every numbered lyric line faithfully and naturally into \(cleanedLanguage), preserving emotional tone, imagery, and poetic rhythm.
        Return ONLY valid JSON with no markdown fences and no extra commentary, using this exact schema:
        {"detectedLanguage":"<source language name in English>","translations":{"<index>":"<translated line>"}}
        Rules:
        - Include EVERY input index key verbatim (as a string key matching the number before `|`).
        - Do not merge, split, or omit lines.
        - Do not include timestamps, indices, or notes inside the translated line values.
        - If a line is already in \(cleanedLanguage) or is an untranslatable vocalization (e.g. "oh", "la la"), keep it natural.
        """
        let userPrompt = "\(songContext)\nTarget language: \(cleanedLanguage)\n\nLines:\n\(numberedInput)"

        let transport = AITransportFactory.make(configuration: config, keyStore: keyStore)
        let request = AIRequest(
            model: config.model,
            systemPrompt: systemPrompt,
            messages: [AIRequestMessage(role: .user, content: userPrompt)],
            tools: [],
            temperature: 0.2,
            topP: config.clampedTopP,
            thinkingLevel: .off,
            maxOutputTokens: max(2048, min(8192, config.maxOutputTokens ?? 4096)),
            disableStreaming: true
        )

        var collected = ""
        for try await event in transport.stream(request) {
            try Task.checkCancellation()
            if case .textDelta(let delta) = event {
                collected += delta
            }
        }

        let parsed = Self.parseLyricsTranslationOutput(
            collected,
            sourceLines: sourceLines,
            nonEmptyIndices: nonEmptyIndices
        )
        guard parsed.lines.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw LyricsError.invalidResponse
        }

        return LyricsTranslationDocument(
            targetLanguage: cleanedLanguage,
            detectedSourceLanguage: parsed.detectedLanguage,
            lines: parsed.lines,
            sourceHash: document.translationSourceHash,
            providerName: "\(config.provider.title) (\(config.model))"
        )
    }

    static func parseLyricsTranslationOutput(
        _ rawOutput: String,
        sourceLines: [String],
        nonEmptyIndices: [Int]
    ) -> (detectedLanguage: String?, lines: [String]) {
        var cleaned = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let parts = cleaned.components(separatedBy: "\n")
            let body = parts.dropFirst().dropLast(parts.last?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true ? 1 : 0)
            cleaned = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Extract outermost JSON object if the model added brief prose around it.
        var jsonCandidate = cleaned
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}"), start < end {
            jsonCandidate = String(cleaned[start...end])
        }

        if let data = jsonCandidate.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let detected = (object["detectedLanguage"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let map = object["translations"] as? [String: Any] {
                var result = Array(repeating: "", count: sourceLines.count)
                for idx in nonEmptyIndices {
                    if let translated = map[String(idx)] as? String {
                        result[idx] = translated.trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        result[idx] = sourceLines[idx]
                    }
                }
                return (detected, result)
            }
            if let array = object["lines"] as? [String] {
                var result = Array(repeating: "", count: sourceLines.count)
                if array.count == sourceLines.count {
                    for i in sourceLines.indices {
                        result[i] = sourceLines[i].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : array[i].trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    return (detected, result)
                }
                if array.count == nonEmptyIndices.count {
                    for (offset, idx) in nonEmptyIndices.enumerated() {
                        result[idx] = array[offset].trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    return (detected, result)
                }
            }
        }

        // Fallback: parse `index|text` or plain line-by-line output.
        let outputLines = cleaned
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var result = Array(repeating: "", count: sourceLines.count)
        var indexedMap: [Int: String] = [:]
        for line in outputLines {
            if let sep = line.firstIndex(of: "|"),
               let idx = Int(line[..<sep].trimmingCharacters(in: .whitespaces)) {
                indexedMap[idx] = String(line[line.index(after: sep)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        if !indexedMap.isEmpty {
            for idx in nonEmptyIndices {
                result[idx] = indexedMap[idx] ?? sourceLines[idx]
            }
            return (nil, result)
        }

        for (offset, idx) in nonEmptyIndices.enumerated() {
            if offset < outputLines.count {
                result[idx] = outputLines[offset]
            } else {
                result[idx] = sourceLines[idx]
            }
        }
        return (nil, result)
    }
}
