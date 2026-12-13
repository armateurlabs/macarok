import MacarokAI
import SwiftUI
import UniformTypeIdentifiers

struct AIAssistantView: View {
    @Bindable var model: AppModel
    @State private var showParametersPopover = false
    @State private var showRoutinesPopover = false
    @State private var isDropTargeted = false
    private static let bottomAnchorID = "ai-chat-bottom-anchor"

    @State private var renamingThread: AIChatThread?
    @State private var renameDraft = ""
    @State private var settledScrollTask: Task<Void, Never>?
    @FocusState private var searchFocused: Bool
    @FocusState private var composerFocused: Bool
    @Environment(\.controlActiveState) private var controlActiveState

    private var ai: AIAssistantController { model.aiAssistant }

    var body: some View {
        HSplitView {
            if model.settings.showAIChatListPanel {
                chatListColumn
                    .frame(minWidth: 185, idealWidth: 220, maxWidth: 290, maxHeight: .infinity)
            }
            discussionColumn
                .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            ai.activateIfNeeded(configuration: model.settings.ai, model: model)
            ai.assistantPageDidAppear()
            if ai.discoveredModelsProvider != model.settings.ai.provider,
               ai.hasAPIKey(for: model.settings.ai.provider) {
                ai.discoverModels(model: model)
            }
        }
        .onDisappear { ai.assistantPageDidDisappear() }
        .onChange(of: controlActiveState, initial: true) { _, state in
            ai.setAssistantWindowActive(state != .inactive)
        }
        .alert("Rename Conversation", isPresented: Binding(get: { renamingThread != nil }, set: { if !$0 { renamingThread = nil } })) {
            TextField("Title", text: $renameDraft)
            Button("Save") {
                if let thread = renamingThread { ai.renameThread(thread.id, title: renameDraft) }
                renamingThread = nil
            }
            Button("Cancel", role: .cancel) { renamingThread = nil }
        }
    }

    // MARK: - Column 1: Conversations list

    private var chatListColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Conversations").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button {
                    ai.createNewThread(configuration: model.settings.ai)
                } label: {
                    Image(systemName: "square.and.pencil")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(HoverIconButtonStyle(cornerRadius: 5, horizontalPadding: 2, verticalPadding: 2))
                .help("New Conversation")

                Button {
                    model.settings.showAIChatListPanel = false
                } label: {
                    Image(systemName: "sidebar.left")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(HoverIconButtonStyle(cornerRadius: 5, horizontalPadding: 2, verticalPadding: 2))
                .help("Hide Conversations (⌘⌥2)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.bar)

            SearchField(prompt: "Filter chats", text: Binding(get: { ai.threadSearch }, set: { ai.threadSearch = $0 }), focus: $searchFocused)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)

            Divider()

            if ai.filteredThreads.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Text(ai.threads.isEmpty ? "No conversations yet" : "No matching chats")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if ai.threads.isEmpty {
                        Button("Start a Chat") { ai.createNewThread(configuration: model.settings.ai) }
                            .controlSize(.small)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List(selection: Binding(get: { ai.selectedThreadID }, set: { ai.selectThread($0) })) {
                    ForEach(ai.filteredThreads) { thread in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(thread.title)
                                    .font(.system(size: 12.5, weight: ai.selectedThreadID == thread.id || thread.unread != nil ? .semibold : .regular))
                                    .lineLimit(1)
                                if let unread = thread.unread {
                                    Spacer(minLength: 0)
                                    AIUnreadDot(state: unread, diameter: 7)
                                }
                            }
                            HStack(spacing: 4) {
                                Text(thread.provider.shortTitle)
                                Text("·")
                                Text(Self.formatThreadTimestamp(thread.updatedAt))
                            }
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                        .padding(.vertical, 2)
                        .tag(thread.id)
                        .contextMenu {
                            Button("Rename…") {
                                renamingThread = thread
                                renameDraft = thread.title
                            }
                            Divider()
                            Button("Delete", role: .destructive) {
                                ai.deleteThread(thread.id)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }

            Divider()

            HStack(spacing: 6) {
                Circle()
                    .fill(ai.hasAPIKey(for: model.settings.ai.provider) ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text("\(model.settings.ai.provider.shortTitle) · \(model.settings.ai.model)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                SettingsLink {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(HoverIconButtonStyle(cornerRadius: 5, horizontalPadding: 2, verticalPadding: 2))
                .simultaneousGesture(TapGesture().onEnded { model.requestedSettingsTab = .ai })
                .help("AI Settings")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }

    private static func formatThreadTimestamp(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    // MARK: - Column 2: Discussion

    private var discussionColumn: some View {
        ZStack {
            VStack(spacing: 0) {
                discussionHeader
                Divider()

                if let activeRoutine = ai.runningRoutine {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Running routine: \(activeRoutine.name)")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Button {
                            ai.stopRunningRoutine()
                        } label: {
                            Label("Stop", systemImage: "stop.fill")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .controlSize(.small)
                        .accessibilityIdentifier("aiStopRoutineBannerButton")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.1))
                    Divider()
                }

                if let error = ai.errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(error).font(.caption).lineLimit(3)
                        Spacer()
                        Button("Dismiss") { ai.errorMessage = nil }.buttonStyle(.borderless).font(.caption)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.orange.opacity(0.12))
                    Divider()
                }

                messagesScrollView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                if let approval = ai.pendingApproval {
                    Divider()
                    toolApprovalBanner(approval)
                }

                Divider()
                composerBar
                    .zIndex(1)
            }

            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        VStack(spacing: 6) {
                            Image(systemName: "tray.and.arrow.down.fill")
                                .font(.title2)
                                .foregroundStyle(Color.accentColor)
                            Text("Drop tracks, albums, or artists to attach to chat")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                        }
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.macarokLibraryItems, .fileURL, .plainText], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let hasLibrary = providers.contains { $0.hasItemConformingToTypeIdentifier(UTType.macarokLibraryItems.identifier) }
        if hasLibrary {
            Task { @MainActor in
                let items = await LibraryItemID.load(from: providers)
                if !items.isEmpty {
                    model.attachDroppedLibraryItems(items)
                }
            }
            return true
        }
        let hasFile = providers.contains { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        if hasFile {
            for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                    else if let direct = item as? URL { url = direct }
                    else { url = nil }
                    guard let fileURL = url else { return }
                    Task { @MainActor in
                        if let track = model.tracks.first(where: { $0.url == fileURL }) {
                            model.askAI(about: track)
                        } else {
                            let att = AIChatAttachment(
                                id: "file-\(fileURL.path)",
                                kind: "file",
                                title: fileURL.lastPathComponent,
                                subtitle: fileURL.deletingLastPathComponent().lastPathComponent,
                                payload: "file=\(fileURL.lastPathComponent)"
                            )
                            ai.attach(att)
                        }
                    }
                }
            }
            return true
        }
        return false
    }

    private var discussionHeader: some View {
        HStack(spacing: 8) {
            if !model.settings.showAIChatListPanel {
                Button {
                    model.settings.showAIChatListPanel = true
                } label: {
                    Image(systemName: "sidebar.left")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(HoverIconButtonStyle(cornerRadius: 5, horizontalPadding: 2, verticalPadding: 2))
                .help("Show Conversations (⌘⌥2)")
            }

            Text(ai.selectedThread?.title ?? "AI Assistant")
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)

            if let thread = ai.selectedThread, (thread.totalInputTokens + thread.totalOutputTokens) > 0 {
                Text("\(thread.totalInputTokens + thread.totalOutputTokens) tok")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }

            Spacer()

            if model.settings.ai.provider != .acp {
                let options = ai.selectableModels(for: model.settings.ai)
                HStack(spacing: 4) {
                    Picker("Model", selection: $model.settings.ai.model) {
                        ForEach(options) { item in
                            Text(item.displayName).tag(item.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 170)

                    Button {
                        ai.discoverModels(model: model)
                    } label: {
                        if ai.isDiscoveringModels {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5))
                                .frame(width: 18, height: 18)
                        }
                    }
                    .buttonStyle(HoverIconButtonStyle(cornerRadius: 5, horizontalPadding: 2, verticalPadding: 2))
                    .help("Discover available models")
                }
            }

            Button {
                showRoutinesPopover.toggle()
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(ai.routines.contains(where: \.enabled) ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("AI Routines (Scheduled Tasks)")
            .popover(isPresented: $showRoutinesPopover, arrowEdge: .bottom) {
                AIRoutinesPopover(model: model)
            }

            Button {
                model.settings.ai.webSearchEnabled.toggle()
            } label: {
                Image(systemName: "globe")
                    .foregroundStyle(model.settings.ai.webSearchEnabled ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(model.settings.ai.webSearchEnabled ? "Web Search enabled (\(model.settings.ai.webSearchProvider.title))" : "Enable Web Search")

            Button {
                showParametersPopover.toggle()
            } label: {
                Label("Parameters", systemImage: "slider.horizontal.3")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Model and generation parameters")
            .popover(isPresented: $showParametersPopover, arrowEdge: .bottom) {
                AIParametersPopover(model: model)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private func toolApprovalBanner(_ approval: PendingToolApproval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(approval.risk == .destructive ? Color.red : Color.orange)
                Text(approval.title)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(approval.toolName)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Text(approval.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            HStack(spacing: 8) {
                Button("Allow Once") { ai.resolveApproval(.allowOnce) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button("Always Allow in Session") { ai.resolveApproval(.allowForSession) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Deny", role: .cancel) { ai.resolveApproval(.deny) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .background((approval.risk == .destructive ? Color.red : Color.orange).opacity(0.08))
    }

    private var messagesScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if ai.messages.isEmpty && !ai.isStreaming {
                    emptyConversationView
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(ai.messages) { msg in
                            AIMessageBubble(
                                message: msg,
                                thinkingDisplayMode: model.settings.ai.thinkingDisplayMode,
                                isSpeaking: ai.voice.speakingMessageID == msg.id,
                                onToggleSpeak: {
                                    ai.voice.toggleSpeak(
                                        messageID: msg.id,
                                        text: msg.content,
                                        language: model.settings.ai.voiceLanguage
                                    )
                                },
                                onActionCard: { card, queueOnly in
                                    ai.triggerActionCard(card, queueOnly: queueOnly, model: model)
                                },
                                onToggleProposalTrack: { proposalID, trackID in
                                    ai.toggleProposalTrack(messageID: msg.id, proposalID: proposalID, trackID: trackID)
                                },
                                onSetAllProposalTracks: { proposalID, selected in
                                    ai.setAllProposalTracksSelected(messageID: msg.id, proposalID: proposalID, selected: selected)
                                },
                                onApplyProposal: { proposalID in
                                    ai.applyProposal(messageID: msg.id, proposalID: proposalID, model: model)
                                },
                                onDiscardProposal: { proposalID in
                                    ai.discardProposal(messageID: msg.id, proposalID: proposalID)
                                },
                                onEditTrack: { trackID in
                                    ai.openMetadataEditor(trackID: trackID, model: model)
                                }
                            )
                            .id(msg.id)
                        }
                        if ai.isStreaming {
                            AIStreamingBubble(
                                text: ai.streamingText,
                                thinking: ai.streamingThinking,
                                toolCalls: ai.streamingToolCalls,
                                thinkingDisplayMode: model.settings.ai.thinkingDisplayMode
                            )
                            .id("streaming-tail")
                        }
                        Color.clear
                            .frame(height: 20)
                            .id(Self.bottomAnchorID)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                    .padding(.bottom, 8)
                }
            }
            .onAppear {
                scrollToBottom(proxy: proxy, settleFollowUp: true)
            }
            .onChange(of: ai.selectedThreadID) { _, _ in
                scrollToBottom(proxy: proxy, settleFollowUp: true)
            }
            .onChange(of: ai.messages.count) { _, _ in
                scrollToBottom(proxy: proxy, settleFollowUp: true)
            }
            .onChange(of: ai.isStreaming) { _, _ in
                scrollToBottom(proxy: proxy, settleFollowUp: true)
            }
            .onChange(of: ai.streamingText) { _, _ in
                scrollToBottom(proxy: proxy, settleFollowUp: false)
            }
            .onChange(of: ai.streamingThinking) { _, _ in
                scrollToBottom(proxy: proxy, settleFollowUp: false)
            }
            .onChange(of: ai.streamingToolCalls.count) { _, _ in
                scrollToBottom(proxy: proxy, settleFollowUp: true)
            }
            .onChange(of: ai.pendingApproval?.id) { _, _ in
                scrollToBottom(proxy: proxy, settleFollowUp: true)
            }
            .onDisappear {
                settledScrollTask?.cancel()
                settledScrollTask = nil
            }
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy, settleFollowUp: Bool) {
        DispatchQueue.main.async {
            proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
        }
        guard settleFollowUp else { return }
        settledScrollTask?.cancel()
        settledScrollTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
        }
    }

    private var emptyConversationView: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 44)
            Image(systemName: "sparkles")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("Macarok AI Assistant")
                .font(.headline)
            Text("Search across all libraries, podcasts, web radio, Internet Archive, and the web; build Smart Playlists & Smart Mixes; or control playback settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            HStack(spacing: 8) {
                quickPrompt("Create a top-rated late-night Smart Playlist")
                quickPrompt("Find jazz web radio stations")
            }
            if !ai.hasAPIKey(for: model.settings.ai.provider) {
                Text("Configure your \(model.settings.ai.provider.shortTitle) API key in Settings › AI, or switch to a Local Ollama / LM Studio server.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.top, 6)
            }
            Spacer(minLength: 44)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }

    private func quickPrompt(_ text: String) -> some View {
        Button(text) {
            ai.draftMessage = text
            ai.sendCurrentDraft(model: model)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var composerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !ai.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ai.pendingAttachments) { item in
                            HStack(spacing: 4) {
                                Text("\(item.kind): \(item.title)").font(.caption2).lineLimit(1)
                                Button { ai.removeAttachment(id: item.id) } label: {
                                    Image(systemName: "xmark.circle.fill").font(.caption2)
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                }
            }

            if ai.voice.isRecording || ai.voice.isTranscribing {
                HStack(spacing: 10) {
                    if ai.voice.isTranscribing {
                        ProgressView().controlSize(.small)
                        Text("Transcribing voice (\(model.settings.ai.voiceEngine.title))…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8, height: 8)
                        AIVoiceLevelBars(level: ai.voice.audioLevel)
                        Text(ai.voice.liveTranscript.isEmpty ? "Listening (\(model.settings.ai.voiceEngine.title))…" : ai.voice.liveTranscript)
                            .font(.caption)
                            .lineLimit(2)
                            .foregroundStyle(ai.voice.liveTranscript.isEmpty ? .secondary : .primary)
                    }
                    Spacer()
                    if ai.voice.isRecording {
                        Button("Insert") {
                            ai.stopVoiceRecording(model: model, sendImmediately: false)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Send") {
                            ai.stopVoiceRecording(model: model, sendImmediately: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button {
                            ai.cancelVoiceRecording(model: model)
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.borderless)
                        .help("Cancel voice recording")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.red.opacity(0.25), lineWidth: 1)
                )
            }

            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    ai.toggleVoiceRecording(model: model)
                } label: {
                    Image(systemName: ai.voice.isRecording ? "stop.circle.fill" : "mic.fill")
                        .foregroundStyle(ai.voice.isRecording ? Color.red : Color.primary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(ai.voice.isTranscribing)
                .help(ai.voice.isRecording
                      ? "Stop Voice Recording"
                      : "Speak to Assistant (\(model.settings.ai.voiceEngine.title))")

                TextField("Ask Macarok AI or click the mic to speak…", text: Binding(get: { ai.draftMessage }, set: { ai.draftMessage = $0 }), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .focused($composerFocused)
                    .lineLimit(1...5)
                    .onSubmit {
                        if !NSEvent.modifierFlags.contains(.shift) {
                            ai.sendCurrentDraft(model: model)
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .macarokFocusAIComposer)) { _ in
                        composerFocused = true
                    }

                if ai.isStreaming {
                    Button {
                        ai.stopGenerating()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .help("Stop generating response")
                } else {
                    Button {
                        ai.sendCurrentDraft(model: model)
                    } label: {
                        Label("Send", systemImage: "arrow.up.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(ai.draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Send message (Return)")
                }
            }
        }
        .padding(10)
        .background(.bar)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - Standard Model Parameters Popover

struct AIParametersPopover: View {
    @Bindable var model: AppModel
    @State private var maxContextText = ""
    @State private var maxOutputText = ""
    @State private var stopSequenceDraft = ""
    @State private var showSavePresetPrompt = false
    @State private var presetNameDraft = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Presets row if any
                if !model.settings.ai.parameterPresets.isEmpty {
                    HStack {
                        Text("PRESET").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Menu("Load Preset") {
                            ForEach(model.settings.ai.parameterPresets) { preset in
                                Button(preset.name) {
                                    model.settings.ai.apply(preset: preset)
                                    syncFieldsFromConfig()
                                }
                            }
                            Divider()
                            Menu("Delete Preset") {
                                ForEach(model.settings.ai.parameterPresets) { preset in
                                    Button(preset.name, role: .destructive) {
                                        model.settings.ai.parameterPresets.removeAll { $0.id == preset.id }
                                    }
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                    Divider()
                }

                // SAMPLING
                sectionTitle("SAMPLING")
                Grid(horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        sliderControl(title: "Temperature", value: $model.settings.ai.temperature, range: 0.0...2.0, step: 0.05)
                        sliderControl(title: "Top P", value: $model.settings.ai.topP, range: 0.0...1.0, step: 0.05)
                    }
                    GridRow {
                        sliderControl(title: "Frequency Penalty", value: $model.settings.ai.frequencyPenalty, range: -2.0...2.0, step: 0.1)
                        sliderControl(title: "Presence Penalty", value: $model.settings.ai.presencePenalty, range: -2.0...2.0, step: 0.1)
                    }
                }

                Divider()

                // LIMITS
                sectionTitle("LIMITS")
                Grid(horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Max Context Tokens").font(.system(size: 11.5, weight: .medium))
                            TextField("default", text: $maxContextText)
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: maxContextText) { _, val in
                                    model.settings.ai.maxContextTokens = Int(val.trimmingCharacters(in: .whitespaces))
                                }
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Max Output Tokens").font(.system(size: 11.5, weight: .medium))
                            TextField("default", text: $maxOutputText)
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: maxOutputText) { _, val in
                                    model.settings.ai.maxOutputTokens = Int(val.trimmingCharacters(in: .whitespaces))
                                }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Stop Sequences").font(.system(size: 11.5, weight: .medium))
                    TextField("Add sequence and press Enter", text: $stopSequenceDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            let trimmed = stopSequenceDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            if !model.settings.ai.stopSequences.contains(trimmed) {
                                model.settings.ai.stopSequences.append(trimmed)
                            }
                            stopSequenceDraft = ""
                        }
                    if !model.settings.ai.stopSequences.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(model.settings.ai.stopSequences, id: \.self) { seq in
                                    HStack(spacing: 4) {
                                        Text(seq).font(.caption2.monospaced())
                                        Button {
                                            model.settings.ai.stopSequences.removeAll { $0 == seq }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill").font(.caption2)
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08), in: Capsule())
                                }
                            }
                        }
                    }
                }

                Divider()

                // REASONING
                sectionTitle("REASONING")
                HStack {
                    Text("Reasoning Effort").font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Picker("Reasoning Effort", selection: $model.settings.ai.thinkingLevel) {
                        ForEach(AIThinkingLevel.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
                HStack {
                    Text("Thinking Display").font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Picker("Thinking Display", selection: $model.settings.ai.thinkingDisplayMode) {
                        ForEach(AIThinkingDisplayMode.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                Divider()

                // CONTEXT & WEB SEARCH
                sectionTitle("CONTEXT & WEB SEARCH")
                HStack {
                    Text("Library Context").font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Picker("Library Context", selection: $model.settings.ai.contextScope) {
                        ForEach(AIContextScope.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }

                Toggle("Web Search", isOn: $model.settings.ai.webSearchEnabled)
                    .font(.system(size: 11.5, weight: .medium))

                if model.settings.ai.webSearchEnabled {
                    HStack {
                        Text("Search Engine").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Picker("Search Engine", selection: $model.settings.ai.webSearchProvider) {
                            ForEach(AIWebSearchProvider.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 170)
                    }
                    if model.settings.ai.webSearchProvider == .external {
                        TextField("External search URL (e.g. https://search.example.com)", text: $model.settings.ai.externalSearchURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                    }
                }

                if !model.settings.ai.customMCPServers.isEmpty {
                    Divider()
                    sectionTitle("MCP SERVERS")
                    ForEach($model.settings.ai.customMCPServers) { $server in
                        Toggle(isOn: $server.enabled) {
                            HStack(spacing: 6) {
                                Text(server.name).font(.system(size: 11.5, weight: .medium))
                                Text(server.transport == .http ? "HTTP" : "stdio")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Divider()

                // ADVANCED
                sectionTitle("ADVANCED")
                Toggle("Disable Streaming", isOn: $model.settings.ai.disableStreaming)
                    .font(.system(size: 11.5, weight: .medium))

                HStack(spacing: 10) {
                    Button {
                        model.settings.ai.resetGenerationParameters()
                        syncFieldsFromConfig()
                    } label: {
                        Label("Reset", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        presetNameDraft = ""
                        showSavePresetPrompt = true
                    } label: {
                        Text("Save As Preset")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.top, 4)
            }
            .padding(16)
        }
        .frame(width: 440, height: 500)
        .onAppear(perform: syncFieldsFromConfig)
        .alert("Save Parameter Preset", isPresented: $showSavePresetPrompt) {
            TextField("Preset name", text: $presetNameDraft)
            Button("Save") {
                let name = presetNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                let cfg = model.settings.ai
                let preset = AIParameterPreset(
                    name: name,
                    temperature: cfg.temperature,
                    topP: cfg.topP,
                    frequencyPenalty: cfg.frequencyPenalty,
                    presencePenalty: cfg.presencePenalty,
                    maxContextTokens: cfg.maxContextTokens,
                    maxOutputTokens: cfg.maxOutputTokens,
                    stopSequences: cfg.stopSequences,
                    thinkingLevel: cfg.thinkingLevel,
                    contextScope: cfg.contextScope,
                    webSearchEnabled: cfg.webSearchEnabled,
                    disableStreaming: cfg.disableStreaming
                )
                model.settings.ai.parameterPresets.removeAll { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
                model.settings.ai.parameterPresets.append(preset)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func syncFieldsFromConfig() {
        maxContextText = model.settings.ai.maxContextTokens.map(String.init) ?? ""
        maxOutputText = model.settings.ai.maxOutputTokens.map(String.init) ?? ""
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func sliderControl(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 11.5, weight: .medium))
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
        }
    }
}

private struct AIVoiceLevelBars: View {
    let level: Float
    private let weights: [Float] = [0.45, 0.85, 1.0, 0.7, 0.5]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(weights.enumerated()), id: \.offset) { _, w in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.red.opacity(0.85))
                    .frame(width: 3, height: CGFloat(max(4, min(16, level * w * 18))))
            }
        }
        .frame(height: 16)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}

private struct AIThinkingDisclosure: View {
    let thinking: String
    let isLive: Bool
    let displayMode: AIThinkingDisplayMode
    @State private var isExpanded = false

    var body: some View {
        if displayMode != .hidden, !thinking.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .frame(width: 10)
                        Text(isLive ? "Thinking…" : "Thinking")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.05), in: Capsule())
                }
                .buttonStyle(.plain)

                if isExpanded {
                    Text(thinking)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .onAppear {
                isExpanded = (displayMode == .expanded)
            }
            .onChange(of: displayMode) { _, mode in
                isExpanded = (mode == .expanded)
            }
        }
    }
}

private struct AIMessageBubble: View {
    let message: AIChatMessage
    let thinkingDisplayMode: AIThinkingDisplayMode
    let isSpeaking: Bool
    let onToggleSpeak: () -> Void
    let onActionCard: (AIActionCard, Bool) -> Void
    let onToggleProposalTrack: (String, String) -> Void
    let onSetAllProposalTracks: (String, Bool) -> Void
    let onApplyProposal: (String) -> Void
    let onDiscardProposal: (String) -> Void
    let onEditTrack: (String) -> Void
    @State private var showTools = false
    @State private var copied = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 6) {
            if let thinking = message.thinking, !thinking.isEmpty {
                AIThinkingDisclosure(thinking: thinking, isLive: false, displayMode: thinkingDisplayMode)
            }

            if !message.toolCalls.isEmpty {
                DisclosureGroup("Tool calls (\(message.toolCalls.count))", isExpanded: $showTools) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(message.toolCalls) { call in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(call.name).font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    Text(call.status)
                                        .font(.caption2)
                                        .foregroundStyle(call.status == "denied" ? .red : .secondary)
                                }
                                Text(call.argumentsJSON)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if message.role == .user && !message.attachments.isEmpty {
                HStack(spacing: 5) {
                    ForEach(message.attachments) { att in
                        Label("\(att.kind): \(att.title)", systemImage: attachmentIcon(for: att.kind))
                            .font(.caption2)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                }
            }

            if !message.content.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if message.role == .assistant {
                        AIMarkdownView(markdown: message.content)
                        HStack(spacing: 8) {
                            Button {
                                onToggleSpeak()
                            } label: {
                                Label(isSpeaking ? "Stop" : "Read Aloud", systemImage: isSpeaking ? "stop.circle.fill" : "speaker.wave.2")
                                    .font(.caption2)
                            }
                            .buttonStyle(HoverIconButtonStyle(isActive: isSpeaking, cornerRadius: 4, horizontalPadding: 5, verticalPadding: 2))
                            .foregroundStyle(isSpeaking ? Color.accentColor : Color.secondary)
                            .help(isSpeaking ? "Stop reading aloud" : "Read message aloud")

                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(message.content, forType: .string)
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    copied = true
                                }
                                copyResetTask?.cancel()
                                copyResetTask = Task { @MainActor in
                                    try? await Task.sleep(for: .seconds(1.5))
                                    guard !Task.isCancelled else { return }
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        copied = false
                                    }
                                }
                            } label: {
                                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                                    .font(.caption2)
                            }
                            .buttonStyle(HoverIconButtonStyle(cornerRadius: 4, horizontalPadding: 5, verticalPadding: 2))
                            .foregroundStyle(copied ? Color.green : Color.secondary)
                            .help("Copy message to clipboard")
                            .onDisappear {
                                copyResetTask?.cancel()
                                copyResetTask = nil
                            }
                        }
                        .padding(.top, 2)
                    } else {
                        Text(message.content)
                            .font(.system(size: 13))
                            .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    message.role == .user
                        ? Color.accentColor.opacity(0.16)
                        : Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 10)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }

            // Interactive before/after Metadata Retagging Diff cards
            ForEach(message.metadataProposals) { proposal in
                AIMetadataDiffCardView(
                    proposal: proposal,
                    onToggleTrack: { trackID in onToggleProposalTrack(proposal.id, trackID) },
                    onSetAll: { selected in onSetAllProposalTracks(proposal.id, selected) },
                    onApply: { onApplyProposal(proposal.id) },
                    onDiscard: { onDiscardProposal(proposal.id) },
                    onEditTrack: onEditTrack
                )
            }

            // Clickable inline action cards (Play / Queue / Subscribe / Load Smart Playlist / Identify / Run Routine)
            if !message.actionCards.isEmpty {
                AIActionCardsSection(cards: message.actionCards, onTrigger: onActionCard, onEditTrack: onEditTrack)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
    }

    private func attachmentIcon(for kind: String) -> String {
        switch kind {
        case "track": "music.note"
        case "album": "square.stack"
        case "artist": "person.2"
        case "radio": "dot.radiowaves.left.and.right"
        case "podcast": "mic"
        case "playlist": "music.note.list"
        default: "paperclip"
        }
    }
}

// MARK: - Interactive Metadata Diff Proposal Card

private struct AIMetadataDiffCardView: View {
    let proposal: AIMetadataDiffProposal
    let onToggleTrack: (String) -> Void
    let onSetAll: (Bool) -> Void
    let onApply: () -> Void
    let onDiscard: () -> Void
    let onEditTrack: (String) -> Void

    private var selectedCount: Int {
        proposal.items.filter(\.selected).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "tag.fill")
                    .foregroundStyle(Color.accentColor)
                Text(proposal.title)
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if let source = proposal.source, !source.isEmpty {
                    Text(source)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                statusBadge
            }

            if !proposal.summary.isEmpty {
                Text(proposal.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                ForEach(proposal.items) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Toggle("", isOn: Binding(
                            get: { item.selected },
                            set: { _ in onToggleTrack(item.trackID) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .disabled(proposal.status != "pending")
                        .padding(.top, 1)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("\(item.trackArtist) — \(item.trackTitle)")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Button {
                                    onEditTrack(item.trackID)
                                } label: {
                                    Image(systemName: "waveform.badge.magnifyingglass")
                                        .font(.caption2)
                                }
                                .buttonStyle(.borderless)
                                .help("Open Metadata Editor / Identify Recording…")
                            }
                            ForEach(item.changes) { diff in
                                HStack(spacing: 5) {
                                    Text(diff.field)
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 78, alignment: .leading)
                                    Text(diff.before)
                                        .font(.system(size: 11))
                                        .strikethrough()
                                        .foregroundStyle(.red.opacity(0.85))
                                        .lineLimit(1)
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                    Text(diff.after)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.green)
                                        .lineLimit(1)
                                }
                            }
                            if let reason = item.reason, !reason.isEmpty {
                                Text(reason)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if proposal.status == "pending" {
                Divider()
                HStack(spacing: 8) {
                    Button("All") { onSetAll(true) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    Button("None") { onSetAll(false) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    Spacer()
                    Button("Discard", role: .cancel) { onDiscard() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("Apply Selected (\(selectedCount))") { onApply() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(selectedCount == 0)
                }
            }
        }
        .padding(11)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.accentColor.opacity(0.3), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch proposal.status {
        case "applied":
            Text("Applied (\(proposal.appliedCount ?? selectedCount))")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.green)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.green.opacity(0.14), in: Capsule())
        case "discarded":
            Text("Discarded")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.06), in: Capsule())
        default:
            Text("Review")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.14), in: Capsule())
        }
    }
}

// MARK: - Rich Inline Action Cards

private struct AIActionCardsSection: View {
    let cards: [AIActionCard]
    let onTrigger: (AIActionCard, Bool) -> Void
    let onEditTrack: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(cards) { card in
                HStack(spacing: 8) {
                    Image(systemName: icon(for: card.kind))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 20)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(card.title)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            if let badge = card.badge, !badge.isEmpty {
                                Text(badge)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                        }
                        if !card.subtitle.isEmpty {
                            Text(card.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 6)

                    switch card.kind {
                    case "track":
                        Button {
                            onTrigger(card, false)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)

                        Button {
                            onTrigger(card, true)
                        } label: {
                            Label("Queue", systemImage: "text.badge.plus")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        if let firstID = card.trackIDs.first {
                            Button {
                                onEditTrack(firstID)
                            } label: {
                                Image(systemName: "square.and.pencil")
                                    .font(.caption2)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .help("Edit / Identify Metadata…")
                        }

                    case "identify":
                        Button {
                            onTrigger(card, true)
                        } label: {
                            Label("Listen", systemImage: "play.fill")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button {
                            onTrigger(card, false)
                        } label: {
                            Label("Identify / Edit…", systemImage: "waveform.badge.magnifyingglass")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)

                    case "radio":
                        Button {
                            onTrigger(card, false)
                        } label: {
                            Label("Tune In", systemImage: "play.fill")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)

                    case "podcast":
                        Button {
                            onTrigger(card, false)
                        } label: {
                            Label("Subscribe", systemImage: "plus")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                    case "smart_playlist":
                        Button {
                            onTrigger(card, false)
                        } label: {
                            Label("Play Mix", systemImage: "play.fill")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)

                    case "routine":
                        Button {
                            onTrigger(card, false)
                        } label: {
                            Label("Run Now", systemImage: "bolt.fill")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                    default:
                        EmptyView()
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
        }
    }

    private func icon(for kind: String) -> String {
        switch kind {
        case "track": "music.note"
        case "identify": "waveform.badge.magnifyingglass"
        case "radio": "dot.radiowaves.left.and.right"
        case "podcast": "mic.fill"
        case "smart_playlist": "sparkles.rectangle.stack"
        case "routine": "clock.arrow.circlepath"
        default: "sparkles"
        }
    }
}

// MARK: - AI Routines Quick Popover

private struct AIRoutinesPopover: View {
    @Bindable var model: AppModel

    private var ai: AIAssistantController { model.aiAssistant }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("AI Routines", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Menu {
                    ForEach(AIRoutine.builtInPresets()) { preset in
                        Button(preset.name) {
                            ai.addBuiltInRoutinePreset(preset)
                        }
                    }
                } label: {
                    Label("Add Preset", systemImage: "plus")
                        .font(.caption)
                }
                .controlSize(.small)
            }

            Divider()

            if ai.routines.isEmpty {
                Text("No scheduled AI routines yet. Add a preset or ask the assistant to schedule one (e.g. Friday morning Smart Playlist or 23:00 calm mix + sleep timer).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(ai.routines) { routine in
                            HStack(alignment: .top, spacing: 8) {
                                Toggle("", isOn: Binding(
                                    get: { routine.enabled },
                                    set: { _ in ai.toggleRoutine(id: routine.id) }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(routine.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Text(routine.scheduleSummary)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if let last = routine.lastRunAt {
                                        Text("Last run: \(last.formatted(date: .abbreviated, time: .shortened)) (\(routine.lastStatus ?? "ok"))")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                Spacer()
                                if ai.runningRoutineID == routine.id {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.mini)
                                        Button {
                                            ai.stopRunningRoutine()
                                        } label: {
                                            Label("Stop", systemImage: "stop.fill")
                                                .font(.caption2)
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(.red)
                                        .controlSize(.mini)
                                        .help("Stop Running Routine")
                                    }
                                } else {
                                    Button {
                                        ai.runRoutineNow(routine, model: model)
                                    } label: {
                                        Image(systemName: "play.fill")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    .disabled(ai.runningRoutineID != nil)
                                    .help("Run Routine Now")
                                }
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
                .frame(maxHeight: 240)
            }

            Divider()

            HStack {
                Text("Manage schedules & custom prompts in Settings › AI.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                SettingsLink {
                    Text("Settings…").font(.caption)
                }
                .simultaneousGesture(TapGesture().onEnded { model.requestedSettingsTab = .ai })
            }
        }
        .padding(12)
        .frame(width: 340)
    }
}

private struct AIStreamingBubble: View {
    let text: String
    let thinking: String
    let toolCalls: [AIToolCallTrace]
    let thinkingDisplayMode: AIThinkingDisplayMode

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !thinking.isEmpty {
                AIThinkingDisclosure(thinking: thinking, isLive: true, displayMode: thinkingDisplayMode)
            }
            if !toolCalls.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "wrench.and.screwdriver").font(.caption2).foregroundStyle(.secondary)
                    Text(toolCalls.map(\.name).joined(separator: ", "))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            HStack(alignment: .top, spacing: 8) {
                ProgressView().controlSize(.small).padding(.top, 2)
                if text.isEmpty {
                    Text("Thinking…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                } else {
                    AIMarkdownView(markdown: text)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
