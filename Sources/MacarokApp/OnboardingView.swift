import AppKit
import MacarokAI
import MacarokCore
import SwiftUI

enum OnboardingStep: Int, CaseIterable, Identifiable {
    case appearance
    case sources
    case services
    case ai
    case ready

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .appearance: "Appearance"
        case .sources: "Sources"
        case .services: "Services"
        case .ai: "AI Assistant"
        case .ready: "Ready"
        }
    }

    var symbol: String {
        switch self {
        case .appearance: "circle.lefthalf.filled"
        case .sources: "externaldrive.connected.to.line.below"
        case .services: "network"
        case .ai: "sparkles"
        case .ready: "checkmark.seal.fill"
        }
    }
}

struct OnboardingView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var step: OnboardingStep = .appearance
    @State private var showServerForm = false
    @State private var serverName = ""
    @State private var serverURL = ""
    @State private var serverUsername = ""
    @State private var serverPassword = ""
    @State private var serverError: String?
    @State private var isConnectingServer = false

    @State private var aiKeyDraft = ""
    @State private var aiKeySavedNotice: String?

    @State private var mcpNameDraft = ""
    @State private var mcpTransportDraft: AIMCPTransportKind = .http
    @State private var mcpEndpointDraft = ""

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            stepProgressBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch step {
                    case .appearance: appearanceStep
                    case .sources: sourcesStep
                    case .services: servicesStep
                    case .ai: aiStep
                    case .ready: readyStep
                    }
                }
                .padding(24)
            }

            Divider()
            footerBar
        }
        .frame(width: 680, height: 540)
        .onAppear {
            if model.settings.ai.enabled {
                model.aiAssistant.activateIfNeeded(configuration: model.settings.ai)
            }
        }
    }

    // MARK: - Header & Progress

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                .resizable()
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text("Welcome to Macarok")
                    .font(.system(size: 16, weight: .bold))
                Text("Set up your theme, music sources, scrobbling services, and AI assistant in a minute.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Skip") { finishOnboarding() }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }

    private var stepProgressBar: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases) { item in
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { step = item }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 11))
                        Text(item.title)
                            .font(.system(size: 11.5, weight: item == step ? .semibold : .regular))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .background(
                        item == step ? Color.accentColor.opacity(0.16) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7)
                    )
                    .foregroundStyle(item == step ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Step 1: Appearance & Dark Mode

    private var appearanceStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepIntro(
                title: "Choose Your Appearance",
                subtitle: "Pick Light, Dark, or follow your macOS system preference. You can also toggle it anytime from the toolbar."
            )

            HStack(spacing: 14) {
                ForEach(Appearance.allCases) { mode in
                    appearanceCard(mode)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("Workspace Layout")
                    .font(.system(size: 12.5, weight: .semibold))
                Toggle("Show Library panel on the left (⌘⌥1)", isOn: $model.settings.showLibraryPanel)
                Toggle("Show Active Playlist on the right (⌘⌥3)", isOn: $model.settings.showPlaylistPanel)
                Toggle("Show Macarok mini player in the menu bar", isOn: $model.settings.showMenuBar)
            }
            .font(.system(size: 12.5))
        }
    }

    private func appearanceCard(_ mode: Appearance) -> some View {
        let selected = model.settings.appearance == mode
        return Button {
            model.settings.appearance = mode
        } label: {
            VStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(previewBackground(for: mode))
                        .frame(height: 82)
                        .overlay(
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(previewPanel(for: mode))
                                    .frame(width: 34)
                                VStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(Color.accentColor.opacity(0.8))
                                        .frame(height: 16)
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(previewPanel(for: mode))
                                }
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(previewPanel(for: mode))
                                    .frame(width: 34)
                            }
                            .padding(8)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 2.5 : 1)
                        )
                }
                HStack(spacing: 5) {
                    Image(systemName: mode == .dark ? "moon.fill" : (mode == .light ? "sun.max.fill" : "circle.lefthalf.filled"))
                        .font(.caption)
                    Text(mode.title)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                }
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    private func previewBackground(for mode: Appearance) -> Color {
        switch mode {
        case .light: Color(white: 0.95)
        case .dark: Color(white: 0.13)
        case .system: Color(nsColor: .windowBackgroundColor)
        }
    }

    private func previewPanel(for mode: Appearance) -> Color {
        switch mode {
        case .light: Color(white: 0.84)
        case .dark: Color(white: 0.24)
        case .system: Color.primary.opacity(0.14)
        }
    }

    // MARK: - Step 2: Sources

    private var sourcesStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepIntro(
                title: "Connect Your Music Sources",
                subtitle: "Index local folders (FLAC, MP3, ALAC, CUE…) or connect an OpenSubsonic / Navidrome server. Podcasts, Internet Radio, and Internet Archive are already ready."
            )

            HStack(spacing: 10) {
                Button {
                    model.pickFolder()
                } label: {
                    Label("Add Local Music Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    withAnimation { showServerForm.toggle() }
                } label: {
                    Label("Add OpenSubsonic / Navidrome…", systemImage: "server.rack")
                }
                .buttonStyle(.bordered)
            }

            if showServerForm {
                VStack(alignment: .leading, spacing: 8) {
                    Text("OpenSubsonic / Navidrome Server").font(.system(size: 12, weight: .semibold))
                    TextField("Server Name (e.g. Home Navidrome)", text: $serverName)
                        .textFieldStyle(.roundedBorder)
                    TextField("Server URL (e.g. https://music.example.com)", text: $serverURL)
                        .textFieldStyle(.roundedBorder)
                    HStack(spacing: 8) {
                        TextField("Username", text: $serverUsername)
                            .textFieldStyle(.roundedBorder)
                        SecureField("Password", text: $serverPassword)
                            .textFieldStyle(.roundedBorder)
                    }
                    if let serverError {
                        Text(serverError).font(.caption).foregroundStyle(.red)
                    }
                    HStack {
                        Button(isConnectingServer ? "Connecting…" : "Connect Server") {
                            connectOpenSubsonicServer()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isConnectingServer || serverURL.trimmingCharacters(in: .whitespaces).isEmpty || serverUsername.isEmpty)

                        Button("Cancel") { showServerForm = false; serverError = nil }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(12)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Configured Sources (\(model.sources.count))")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                if model.sources.isEmpty {
                    Text("No sources added yet. You can add local folders or servers now or later in Settings › Sources.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.sources) { source in
                        HStack(spacing: 8) {
                            Image(systemName: iconForSource(source.kind))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 18)
                            Text(source.name).font(.system(size: 12.5, weight: .medium))
                            Spacer()
                            Text(source.kind.rawValue)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private func connectOpenSubsonicServer() {
        let name = serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        let addr = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let creds = SourceCredentials(username: serverUsername.trimmingCharacters(in: .whitespacesAndNewlines), password: serverPassword)
        isConnectingServer = true
        serverError = nil
        Task {
            do {
                try await model.addServer(name: name.isEmpty ? "OpenSubsonic" : name, address: addr, credentials: creds)
                showServerForm = false
                serverName = ""; serverURL = ""; serverUsername = ""; serverPassword = ""
            } catch {
                serverError = error.localizedDescription
            }
            isConnectingServer = false
        }
    }

    private func iconForSource(_ kind: SourceKind) -> String {
        switch kind {
        case .local: "folder.fill"
        case .openSubsonic: "server.rack"
        case .podcasts, .podcastDirectory: "mic.fill"
        case .radio: "antenna.radiowaves.left.and.right"
        case .internetArchive: "archivebox.fill"
        }
    }

    // MARK: - Step 3: Services & Scrobbling

    private var servicesStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepIntro(
                title: "Connect Listening Services",
                subtitle: "Optional: connect Last.fm or ListenBrainz to scrobble tracks, unlock similarity mixes, and let the AI Assistant inspect your charts."
            )

            // Last.fm card
            if let scrobbling = model.scrobbling {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Last.fm", systemImage: "waveform.path.ecg")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if let user = scrobbling.username, !user.isEmpty {
                            Label("Connected as @\(user)", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        } else if scrobbling.isConfigured {
                            Text("API key saved — ready to connect")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 8) {
                        TextField("Last.fm API Key", text: Bindable(scrobbling).apiKeyInput)
                            .textFieldStyle(.roundedBorder)
                        SecureField("Shared Secret", text: Bindable(scrobbling).apiSecretInput)
                            .textFieldStyle(.roundedBorder)
                    }
                    HStack(spacing: 8) {
                        Button("Save Keys") { Task { await scrobbling.saveAPIKeys() } }
                            .buttonStyle(.bordered)
                            .disabled(scrobbling.isWorking)
                        if scrobbling.isConfigured && scrobbling.username == nil {
                            Button("Connect in Browser…") { Task { await scrobbling.connect() } }
                                .buttonStyle(.borderedProminent)
                                .disabled(scrobbling.isWorking)
                        }
                        if scrobbling.needsAuthorizationCompletion {
                            Button("Finish Authorization") { Task { await scrobbling.completeAuthorization() } }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    if let err = scrobbling.errorMessage {
                        Text(err).font(.caption).foregroundStyle(.red)
                    } else if let notice = scrobbling.notice {
                        Text(notice).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            }

            // ListenBrainz card
            if let lb = model.listenBrainz {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("ListenBrainz", systemImage: "brain.head.profile")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if lb.isConnected, let user = lb.username {
                            Label("Connected as @\(user)", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                    HStack(spacing: 8) {
                        SecureField("ListenBrainz User Token", text: Bindable(lb).tokenInput)
                            .textFieldStyle(.roundedBorder)
                        Button(lb.isConnected ? "Reconnect" : "Connect") {
                            Task { await lb.connect() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(lb.isWorking || lb.tokenInput.trimmingCharacters(in: .whitespaces).count < 16)
                    }
                    if let err = lb.errorMessage {
                        Text(err).font(.caption).foregroundStyle(.red)
                    } else if let notice = lb.notice {
                        Text(notice).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    // MARK: - Step 4: AI Assistant, Web Search & MCP

    private var aiStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepIntro(
                title: "AI Music Assistant, Web Search & MCP",
                subtitle: "Enabled by default with Built-in Web Search. Connect Anthropic, OpenAI, or a local Ollama / LM Studio server, and add optional MCP tools."
            )

            Toggle("Enable Macarok AI Assistant", isOn: $model.settings.ai.enabled)
                .font(.system(size: 13, weight: .semibold))

            if model.settings.ai.enabled {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Provider", selection: $model.settings.ai.provider) {
                        ForEach(AIProviderKind.allCases) { Text($0.title).tag($0) }
                    }

                    if model.settings.ai.provider == .local {
                        TextField("Local Server URL", text: $model.settings.ai.localBaseURL, prompt: Text("http://127.0.0.1:11434/v1"))
                            .textFieldStyle(.roundedBorder)
                    } else if model.settings.ai.provider == .acp {
                        TextField("ACP Command", text: $model.settings.ai.acpCommand, prompt: Text("claude --acp"))
                            .textFieldStyle(.roundedBorder)
                    } else if model.settings.ai.provider.requiresAPIKey {
                        HStack(spacing: 8) {
                            SecureField(
                                model.aiAssistant.hasAPIKey(for: model.settings.ai.provider)
                                    ? "API key saved in Keychain (enter new key to replace)"
                                    : "Enter \(model.settings.ai.provider.shortTitle) API key",
                                text: $aiKeyDraft
                            )
                            .textFieldStyle(.roundedBorder)
                            Button("Save Key") {
                                let trimmed = aiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty else { return }
                                model.aiAssistant.saveAPIKey(trimmed, for: model.settings.ai.provider)
                                aiKeyDraft = ""
                                aiKeySavedNotice = "Saved in Keychain."
                                model.aiAssistant.discoverModels(model: model, autoSelectFirstIfMissing: true)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(aiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if let aiKeySavedNotice {
                            Text(aiKeySavedNotice).font(.caption).foregroundStyle(.green)
                        }
                    }

                    Divider()

                    Toggle("Web Search (enabled by default)", isOn: $model.settings.ai.webSearchEnabled)
                    if model.settings.ai.webSearchEnabled {
                        HStack(spacing: 10) {
                            Picker("Search Engine", selection: $model.settings.ai.webSearchProvider) {
                                ForEach(AIWebSearchProvider.allCases) { Text($0.title).tag($0) }
                            }
                            .frame(maxWidth: 260)
                            if model.settings.ai.webSearchProvider == .external {
                                TextField("External URL", text: $model.settings.ai.externalSearchURL, prompt: Text("https://search.example.com"))
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                    }

                    Divider()

                    Text("Optional MCP Server").font(.system(size: 12, weight: .semibold))
                    HStack(spacing: 8) {
                        TextField("Name", text: $mcpNameDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 130)
                        Picker("Type", selection: $mcpTransportDraft) {
                            Text("HTTP").tag(AIMCPTransportKind.http)
                            Text("stdio").tag(AIMCPTransportKind.stdio)
                        }
                        .labelsHidden()
                        .frame(width: 80)
                        TextField(mcpTransportDraft == .http ? "http://127.0.0.1:3000/mcp" : "npx -y …", text: $mcpEndpointDraft)
                            .textFieldStyle(.roundedBorder)
                        Button("Add") {
                            let n = mcpNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            let e = mcpEndpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !n.isEmpty, !e.isEmpty else { return }
                            model.settings.ai.customMCPServers.append(
                                AIMCPServerConfig(
                                    name: n,
                                    transport: mcpTransportDraft,
                                    url: mcpTransportDraft == .http ? e : "",
                                    command: mcpTransportDraft == .stdio ? e : "",
                                    enabled: true
                                )
                            )
                            mcpNameDraft = ""; mcpEndpointDraft = ""
                        }
                        .disabled(mcpNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || mcpEndpointDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if !model.settings.ai.customMCPServers.isEmpty {
                        ForEach($model.settings.ai.customMCPServers) { $server in
                            Toggle("\(server.name) (\(server.transport == .http ? "HTTP" : "stdio"))", isOn: $server.enabled)
                                .font(.caption)
                        }
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    // MARK: - Step 5: Ready

    private var readyStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepIntro(
                title: "You’re All Set!",
                subtitle: "Here is your Macarok setup. You can adjust any option later in Settings or replay this onboarding from Settings › About."
            )

            VStack(alignment: .leading, spacing: 10) {
                summaryRow("circle.lefthalf.filled", "Appearance", model.settings.appearance.title)
                summaryRow("externaldrive.connected.to.line.below", "Music Sources", "\(model.sources.count) configured")
                summaryRow("network", "Services", servicesSummary)
                summaryRow(
                    "sparkles",
                    "AI Assistant",
                    model.settings.ai.enabled
                        ? "\(model.settings.ai.provider.shortTitle) · Web Search: \(model.settings.ai.webSearchEnabled ? model.settings.ai.webSearchProvider.title : "Off") · MCPs: \(model.settings.ai.customMCPServers.filter(\.enabled).count)"
                        : "Disabled"
                )
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var servicesSummary: String {
        var parts: [String] = []
        if let u = model.scrobbling?.username, !u.isEmpty { parts.append("Last.fm (@\(u))") }
        if let u = model.listenBrainz?.username, !u.isEmpty { parts.append("ListenBrainz (@\(u))") }
        return parts.isEmpty ? "None connected yet" : parts.joined(separator: " · ")
    }

    private func summaryRow(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(Color.accentColor)
                .frame(width: 20)
            Text(title).font(.system(size: 12.5, weight: .semibold))
            Spacer()
            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private func stepIntro(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 15, weight: .bold))
            Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            if let prev = OnboardingStep(rawValue: step.rawValue - 1) {
                Button("Back") {
                    withAnimation(.easeInOut(duration: 0.15)) { step = prev }
                }
                .buttonStyle(.bordered)
            }
            Spacer()
            if let next = OnboardingStep(rawValue: step.rawValue + 1) {
                Button("Continue") {
                    withAnimation(.easeInOut(duration: 0.15)) { step = next }
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Start Using Macarok") {
                    finishOnboarding()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func finishOnboarding() {
        model.settings.hasCompletedOnboarding = true
        model.showsOnboarding = false
        dismiss()
    }
}
