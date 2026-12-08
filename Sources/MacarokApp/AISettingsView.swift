import KeyboardShortcuts
import MacarokAI
import SwiftUI

struct AISettingsView: View {
    @Bindable var model: AppModel
    @State private var apiKeyDraft = ""
    @State private var keySavedNotice: String?
    @State private var showAddMCP = false
    @State private var mcpNameDraft = ""
    @State private var mcpTransportDraft: AIMCPTransportKind = .http
    @State private var mcpEndpointDraft = ""
    @State private var mcpAllowWriteDraft = false
    @State private var mcpTestStatus: [String: String] = [:]

    // AI Routine creation drafts
    @State private var showAddRoutine = false
    @State private var routineNameDraft = ""
    @State private var routinePromptDraft = ""
    @State private var routineTriggerDraft: AIRoutineTriggerKind = .weekly
    @State private var routineHourDraft = 9
    @State private var routineMinuteDraft = 0
    @State private var routineWeekdayDraft = 6

    private var ai: AIConfiguration { model.settings.ai }

    var body: some View {
        Form {
            Section("AI Assistant") {
                Toggle("Enable AI Assistant", isOn: $model.settings.ai.enabled)
                Text("Adds an AI Assistant tab beside Playing. When turned off, no AI provider, ACP agent, or MCP server runs and no history database is opened.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if model.settings.ai.enabled {
                Section("Provider & Protocol") {
                    Picker("Backend", selection: $model.settings.ai.provider) {
                        ForEach(AIProviderKind.allCases) { Text($0.title).tag($0) }
                    }
                    .onChange(of: model.settings.ai.provider) { _, newProvider in
                        if !newProvider.defaultModels.contains(model.settings.ai.model),
                           let fallback = newProvider.defaultModels.first {
                            model.settings.ai.model = fallback
                        }
                        apiKeyDraft = ""
                        keySavedNotice = nil
                        if model.aiAssistant.hasAPIKey(for: newProvider) {
                            model.aiAssistant.discoverModels(model: model, autoSelectFirstIfMissing: true)
                        }
                    }

                    switch model.settings.ai.provider {
                    case .acp:
                        TextField("ACP Command", text: $model.settings.ai.acpCommand, prompt: Text("claude --acp"))
                        Text("Spawns an Agent Client Protocol CLI (e.g. Claude Code, Codex, Gemini CLI) over stdio JSON-RPC 2.0 using your resolved login shell PATH.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                    case .local:
                        TextField("Local Base URL", text: $model.settings.ai.localBaseURL, prompt: Text("http://127.0.0.1:11434/v1"))
                        modelPickerRow
                        Text("Works completely offline with Ollama, LM Studio, or llama.cpp OpenAI-compatible endpoints. Click Discover to list installed local models.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                    case .anthropic, .openai:
                        HStack {
                            SecureField(
                                model.aiAssistant.hasAPIKey(for: model.settings.ai.provider)
                                    ? "API key saved in Keychain (enter to replace)"
                                    : "Enter \(model.settings.ai.provider.shortTitle) API key",
                                text: $apiKeyDraft
                            )
                            Button("Save") {
                                model.aiAssistant.saveAPIKey(apiKeyDraft, for: model.settings.ai.provider)
                                apiKeyDraft = ""
                                keySavedNotice = "Saved to macOS Keychain."
                                model.aiAssistant.discoverModels(model: model, autoSelectFirstIfMissing: true)
                            }
                            .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            if model.aiAssistant.hasAPIKey(for: model.settings.ai.provider) {
                                Button("Remove", role: .destructive) {
                                    model.aiAssistant.deleteAPIKey(for: model.settings.ai.provider)
                                    keySavedNotice = "Removed from Keychain."
                                }
                            }
                        }
                        if let keySavedNotice {
                            Text(keySavedNotice).font(.caption).foregroundStyle(.secondary)
                        }
                        modelPickerRow
                        Toggle("Redact local file paths for cloud providers", isOn: $model.settings.ai.redactLocalPathsForCloud)
                    }
                }

                Section("Sampling & Limits") {
                    HStack {
                        Text("Temperature")
                        Spacer()
                        Slider(value: $model.settings.ai.temperature, in: 0.0...2.0, step: 0.05)
                            .frame(width: 150)
                        Text(String(format: "%.2f", model.settings.ai.clampedTemperature))
                            .monospacedDigit()
                            .frame(width: 38, alignment: .trailing)
                    }
                    HStack {
                        Text("Top P")
                        Spacer()
                        Slider(value: $model.settings.ai.topP, in: 0.0...1.0, step: 0.05)
                            .frame(width: 150)
                        Text(String(format: "%.2f", model.settings.ai.clampedTopP))
                            .monospacedDigit()
                            .frame(width: 38, alignment: .trailing)
                    }
                    HStack {
                        Text("Frequency Penalty")
                        Spacer()
                        Slider(value: $model.settings.ai.frequencyPenalty, in: -2.0...2.0, step: 0.1)
                            .frame(width: 150)
                        Text(String(format: "%.2f", model.settings.ai.clampedFrequencyPenalty))
                            .monospacedDigit()
                            .frame(width: 38, alignment: .trailing)
                    }
                    HStack {
                        Text("Presence Penalty")
                        Spacer()
                        Slider(value: $model.settings.ai.presencePenalty, in: -2.0...2.0, step: 0.1)
                            .frame(width: 150)
                        Text(String(format: "%.2f", model.settings.ai.clampedPresencePenalty))
                            .monospacedDigit()
                            .frame(width: 38, alignment: .trailing)
                    }
                    Picker("Reasoning Effort", selection: $model.settings.ai.thinkingLevel) {
                        ForEach(AIThinkingLevel.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Thinking Display", selection: $model.settings.ai.thinkingDisplayMode) {
                        ForEach(AIThinkingDisplayMode.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Default Context", selection: $model.settings.ai.contextScope) {
                        ForEach(AIContextScope.allCases) { Text($0.title).tag($0) }
                    }
                    Stepper("Max tool steps per turn: \(model.settings.ai.maxToolSteps)",
                            value: $model.settings.ai.maxToolSteps, in: 1...50)
                    Toggle("Disable Streaming", isOn: $model.settings.ai.disableStreaming)
                    Button("Reset Generation Parameters") {
                        model.settings.ai.resetGenerationParameters()
                    }
                }

                Section("Web Search") {
                    Toggle("Enable Web Search", isOn: $model.settings.ai.webSearchEnabled)
                    if model.settings.ai.webSearchEnabled {
                        Picker("Search Engine", selection: $model.settings.ai.webSearchProvider) {
                            ForEach(AIWebSearchProvider.allCases) { Text($0.title).tag($0) }
                        }
                        if model.settings.ai.webSearchProvider == .external {
                            TextField("External Search URL", text: $model.settings.ai.externalSearchURL, prompt: Text("https://search.example.com or http://127.0.0.1:8080"))
                            Text("Supports SearXNG base URLs (/search?format=json) or custom JSON URLs with a {query} placeholder.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("MCP Servers") {
                    if model.settings.ai.customMCPServers.isEmpty {
                        Text("Add Model Context Protocol (MCP) servers to give the assistant extra tools (HTTP or local stdio commands).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach($model.settings.ai.customMCPServers) { $server in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Toggle(isOn: $server.enabled) {
                                        Text(server.name).fontWeight(.medium)
                                    }
                                    Spacer()
                                    Text(server.transport == .http ? "HTTP" : "stdio")
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                    Button("Test") {
                                        let target = server
                                        mcpTestStatus[target.id] = "Testing…"
                                        Task {
                                            do {
                                                let tools = try await MacarokAIToolKit.testMCPServer(target)
                                                mcpTestStatus[target.id] = "\(tools.count) tool(s) discovered"
                                            } catch {
                                                mcpTestStatus[target.id] = error.localizedDescription
                                            }
                                        }
                                    }
                                    .controlSize(.small)
                                    Button(role: .destructive) {
                                        let id = server.id
                                        model.settings.ai.customMCPServers.removeAll { $0.id == id }
                                        mcpTestStatus.removeValue(forKey: id)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                }
                                Text(server.transport == .http ? server.url : server.command)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if let status = mcpTestStatus[server.id] {
                                    Text(status)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if showAddMCP {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Server Name (e.g. MusicBrainz, Filesystem)", text: $mcpNameDraft)
                            Picker("Transport", selection: $mcpTransportDraft) {
                                ForEach(AIMCPTransportKind.allCases) { Text($0.title).tag($0) }
                            }
                            TextField(
                                mcpTransportDraft == .http ? "Endpoint URL (e.g. http://127.0.0.1:3000/mcp)" : "Command (e.g. npx -y @modelcontextprotocol/server-filesystem /path)",
                                text: $mcpEndpointDraft
                            )
                            Toggle("Allow write actions (requires approval)", isOn: $mcpAllowWriteDraft)
                            HStack {
                                Button("Add Server") {
                                    let name = mcpNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    let endpoint = mcpEndpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !name.isEmpty, !endpoint.isEmpty else { return }
                                    let server = AIMCPServerConfig(
                                        name: name,
                                        transport: mcpTransportDraft,
                                        url: mcpTransportDraft == .http ? endpoint : "",
                                        command: mcpTransportDraft == .stdio ? endpoint : "",
                                        enabled: true,
                                        allowWrite: mcpAllowWriteDraft
                                    )
                                    model.settings.ai.customMCPServers.append(server)
                                    mcpNameDraft = ""
                                    mcpEndpointDraft = ""
                                    mcpAllowWriteDraft = false
                                    showAddMCP = false
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(mcpNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || mcpEndpointDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                Button("Cancel") {
                                    showAddMCP = false
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        Button {
                            showAddMCP = true
                        } label: {
                            Label("Add MCP Server…", systemImage: "plus.circle")
                        }
                    }
                }

                Section("Libraries, MCP & External Services") {
                    Toggle("Navidrome MCP (OpenSubsonic)", isOn: $model.settings.ai.navidromeMCPEnabled)
                    Toggle("Allow Navidrome write actions (with approval)", isOn: $model.settings.ai.navidromeMCPAllowWrite)
                        .disabled(!model.settings.ai.navidromeMCPEnabled)
                    Toggle("Search all libraries (Local, Podcasts, Web Radio, Internet Archive)", isOn: $model.settings.ai.searchAllLibrariesEnabled)
                    Toggle("Read Last.fm profile & similar artists (when connected)", isOn: $model.settings.ai.lastFMReadEnabled)
                    Toggle("Read ListenBrainz profile, charts & listens (when connected)", isOn: $model.settings.ai.listenBrainzReadEnabled)
                    Toggle("Allow reading song lyrics", isOn: $model.settings.ai.lyricsAccessEnabled)
                }

                Section("AI Routines (Scheduled Tasks)") {
                    if model.aiAssistant.routines.isEmpty {
                        Text("Schedule recurring AI actions — e.g. a Friday morning Forgotten Gems Smart Playlist, a 23:00 calm mix with Sleep Timer, or a weekly metadata audit.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.aiAssistant.routines) { routine in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Toggle(routine.name, isOn: Binding(
                                        get: { routine.enabled },
                                        set: { _ in model.aiAssistant.toggleRoutine(id: routine.id) }
                                    ))
                                    Spacer()
                                    Text(routine.scheduleSummary)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                    if model.aiAssistant.runningRoutineID == routine.id {
                                        HStack(spacing: 6) {
                                            ProgressView().controlSize(.mini)
                                            Button("Stop") {
                                                model.aiAssistant.stopRunningRoutine()
                                            }
                                            .buttonStyle(.bordered)
                                            .tint(.red)
                                            .controlSize(.small)
                                        }
                                    } else {
                                        Button("Run") {
                                            model.aiAssistant.runRoutineNow(routine, model: model)
                                        }
                                        .controlSize(.small)
                                        .disabled(model.aiAssistant.runningRoutineID != nil)
                                    }
                                    Button(role: .destructive) {
                                        model.aiAssistant.deleteRoutine(id: routine.id)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                }
                                Text(routine.prompt)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                if let last = routine.lastRunAt {
                                    Text("Last run: \(last.formatted(date: .abbreviated, time: .shortened)) (\(routine.lastStatus ?? "ok"))")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if showAddRoutine {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Routine Name (e.g. Friday Forgotten Gems)", text: $routineNameDraft)
                            TextField("AI Prompt", text: $routinePromptDraft, axis: .vertical)
                                .lineLimit(2...4)
                            Picker("Trigger", selection: $routineTriggerDraft) {
                                ForEach(AIRoutineTriggerKind.allCases) { Text($0.title).tag($0) }
                            }
                            if routineTriggerDraft == .daily || routineTriggerDraft == .weekly {
                                HStack(spacing: 10) {
                                    if routineTriggerDraft == .weekly {
                                        Picker("Day", selection: $routineWeekdayDraft) {
                                            Text("Sunday").tag(1)
                                            Text("Monday").tag(2)
                                            Text("Tuesday").tag(3)
                                            Text("Wednesday").tag(4)
                                            Text("Thursday").tag(5)
                                            Text("Friday").tag(6)
                                            Text("Saturday").tag(7)
                                        }
                                        .frame(maxWidth: 160)
                                    }
                                    Stepper("Hour: \(String(format: "%02d", routineHourDraft))", value: $routineHourDraft, in: 0...23)
                                    Stepper("Min: \(String(format: "%02d", routineMinuteDraft))", value: $routineMinuteDraft, in: 0...59, step: 5)
                                }
                            }
                            HStack {
                                Button("Save Routine") {
                                    let name = routineNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    let prompt = routinePromptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !name.isEmpty, !prompt.isEmpty else { return }
                                    let r = AIRoutine(
                                        name: name,
                                        prompt: prompt,
                                        enabled: true,
                                        triggerKind: routineTriggerDraft,
                                        hour: routineHourDraft,
                                        minute: routineMinuteDraft,
                                        weekdays: routineTriggerDraft == .weekly ? [routineWeekdayDraft] : []
                                    )
                                    model.aiAssistant.saveRoutine(r)
                                    routineNameDraft = ""
                                    routinePromptDraft = ""
                                    showAddRoutine = false
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(routineNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || routinePromptDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                Button("Cancel") { showAddRoutine = false }
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        HStack(spacing: 10) {
                            Button {
                                showAddRoutine = true
                            } label: {
                                Label("Add Custom Routine…", systemImage: "plus.circle")
                            }
                            Menu("Add Preset…") {
                                ForEach(AIRoutine.builtInPresets()) { preset in
                                    Button(preset.name) {
                                        model.aiAssistant.addBuiltInRoutinePreset(preset)
                                    }
                                }
                            }
                        }
                    }
                }

                Section("Safety & Approvals") {
                    Picker("Settings & scheduling changes", selection: $model.settings.ai.mutatingPolicy) {
                        ForEach(AIToolApprovalPolicy.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Destructive edits (Retagging, server writes)", selection: $model.settings.ai.destructivePolicy) {
                        ForEach(AIToolApprovalPolicy.allCases) { Text($0.title).tag($0) }
                    }
                }

                Section("Shortcuts") {
                    KeyboardShortcuts.Recorder("Show AI Assistant (Global)", name: .showAIAssistant)
                    Text("You can also customize the in-app shortcut (default ⇧⌘A) in Settings › Shortcuts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Voice, Push-to-Talk & Auto-Ducking") {
                    Picker("Speech Engine", selection: $model.settings.ai.voiceEngine) {
                        ForEach(AIVoiceEngine.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Language", selection: $model.settings.ai.voiceLanguage) {
                        Text("Français (fr-FR)").tag("fr-FR")
                        Text("English (en-US)").tag("en-US")
                        Text("Automatic").tag("auto")
                    }
                    Toggle("Enable global Push-to-Talk shortcut", isOn: $model.settings.ai.voicePushToTalkEnabled)
                    if model.settings.ai.voicePushToTalkEnabled {
                        KeyboardShortcuts.Recorder("Push-to-Talk Shortcut", name: .aiPushToTalk)
                    }
                    Toggle("Auto-duck music volume while listening", isOn: $model.settings.ai.voiceAutoDucking)
                    if model.settings.ai.voiceAutoDucking {
                        HStack {
                            Text("Ducking level")
                            Spacer()
                            Slider(value: $model.settings.ai.voiceDuckingFactor, in: 0.0...0.6, step: 0.05)
                                .frame(width: 150)
                            Text("\(Int(round(model.settings.ai.clampedVoiceDuckingFactor * 100)))%")
                                .monospacedDigit()
                                .frame(width: 38, alignment: .trailing)
                        }
                    }
                    Toggle("Auto-send after stopping voice recording", isOn: $model.settings.ai.voiceAutoSend)
                    Toggle("Auto-read aloud replies to voice prompts", isOn: $model.settings.ai.voiceAutoReadAloud)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if model.settings.ai.enabled,
               model.aiAssistant.discoveredModelsProvider != model.settings.ai.provider,
               model.aiAssistant.hasAPIKey(for: model.settings.ai.provider) {
                model.aiAssistant.discoverModels(model: model)
            }
        }
    }

    @ViewBuilder
    private var modelPickerRow: some View {
        let options = model.aiAssistant.selectableModels(for: model.settings.ai)
        HStack(spacing: 8) {
            Picker("Model", selection: $model.settings.ai.model) {
                ForEach(options) { item in
                    Text(item.displayName == item.id ? item.id : "\(item.displayName) (\(item.id))")
                        .tag(item.id)
                }
            }
            if model.aiAssistant.isDiscoveringModels {
                ProgressView().controlSize(.small)
            } else {
                Button("Discover") {
                    model.aiAssistant.discoverModels(model: model, autoSelectFirstIfMissing: true)
                }
                .help("Query the configured provider for available models")
            }
        }
        if let err = model.aiAssistant.modelDiscoveryError {
            Text(err).font(.caption).foregroundStyle(.orange)
        } else if model.aiAssistant.discoveredModelsProvider == model.settings.ai.provider,
                  !model.aiAssistant.discoveredModels.isEmpty {
            Text("\(model.aiAssistant.discoveredModels.count) models discovered from \(model.settings.ai.provider.shortTitle).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        TextField("Custom Model ID", text: $model.settings.ai.model, prompt: Text("Type any model ID…"))
            .font(.caption)
    }
}
