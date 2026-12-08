import Foundation
import MacarokCore
import Observation
import SwiftUI

private actor ListenBrainzWorker {
    let store: LibraryStore
    let credentials: any ListenBrainzCredentialStorage
    init(store: LibraryStore, credentials: any ListenBrainzCredentialStorage) {
        self.store = store
        self.credentials = credentials
    }
    func load() throws -> (ListenBrainzPreferences, ListenBrainzCredentials?) {
        (try store.listenBrainzPreferences(), try credentials.load())
    }
    func saveCredentials(_ value: ListenBrainzCredentials) throws { try credentials.save(value) }
    func deleteCredentials() throws { try credentials.delete() }
    func savePreferences(_ value: ListenBrainzPreferences) throws { try store.saveListenBrainzPreferences(value) }
    func perform<Value: Sendable>(_ body: @Sendable (LibraryStore) throws -> Value) throws -> Value { try body(store) }
}

@MainActor @Observable
final class ListenBrainzController {
    @ObservationIgnored private let worker: ListenBrainzWorker
    @ObservationIgnored private let client: ListenBrainzScrobbleClient
    @ObservationIgnored private let monotonic: @Sendable () -> TimeInterval
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var credentials: ListenBrainzCredentials?
    @ObservationIgnored private var preferences = ListenBrainzPreferences()
    @ObservationIgnored private var listening: ListeningSession?
    @ObservationIgnored private var currentTrack: TrackRecord?
    @ObservationIgnored private var currentSource: SourceRecord?
    @ObservationIgnored private var currentOccurrenceID = UUID().uuidString
    @ObservationIgnored private var pendingStartedAt: Date?
    @ObservationIgnored private var drainTask: Task<Void, Never>?
    @ObservationIgnored private var nowPlayingTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    var tokenInput = ""
    private(set) var isLoading = false
    private(set) var isWorking = false
    private(set) var isEnabled = false
    private(set) var sharesNowPlaying = true
    private(set) var excludedSourceIDs: Set<String> = []
    private(set) var username: String?
    private(set) var pendingCount = 0
    private(set) var failedCount = 0
    private(set) var isSubmitting = false
    private(set) var errorMessage: String?
    private(set) var notice: String?

    init(store: LibraryStore,
         credentials: any ListenBrainzCredentialStorage = ListenBrainzKeychainStore(),
         transport: ListenBrainzScrobbleClient.Transport? = nil,
         monotonic: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.worker = ListenBrainzWorker(store: store, credentials: credentials)
        self.client = ListenBrainzScrobbleClient(transport: transport)
        self.monotonic = monotonic
        self.now = now
    }

    var isConnected: Bool { credentials?.isValid == true && username != nil }
    var apiClient: ListenBrainzScrobbleClient { client }
    var apiToken: String? { credentials?.isValid == true ? credentials?.token : nil }

    func start() async {
        guard !started else { return }
        started = true
        isLoading = true
        defer { isLoading = false }
        do {
            let (prefs, creds) = try await worker.load()
            preferences = prefs
            credentials = creds
            tokenInput = creds?.token ?? ""
            username = creds?.username
            applyPreferences()
            await refreshSummary()
            if isEnabled && isConnected { scheduleDrain() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func connect() async {
        guard !isWorking else { return }
        let cleaned = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 16 else {
            errorMessage = ListenBrainzError.invalidToken.localizedDescription
            return
        }
        isWorking = true
        errorMessage = nil
        notice = nil
        defer { isWorking = false }
        do {
            let user = try await client.validateToken(cleaned)
            let record = ListenBrainzCredentials(token: cleaned, username: user)
            try await worker.saveCredentials(record)
            credentials = record
            username = user
            preferences.enabled = true
            try await worker.savePreferences(preferences)
            applyPreferences()
            notice = "Connected to ListenBrainz as \(user)."
            await refreshSummary()
            scheduleDrain()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func disconnect() async {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        notice = nil
        defer { isWorking = false }
        drainTask?.cancel(); drainTask = nil
        nowPlayingTask?.cancel(); nowPlayingTask = nil
        listening = nil
        do {
            try await worker.deleteCredentials()
            credentials = nil
            username = nil
            tokenInput = ""
            preferences.enabled = false
            try await worker.savePreferences(preferences)
            applyPreferences()
            pendingCount = 0
            failedCount = 0
            notice = "Disconnected from ListenBrainz."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setEnabled(_ enabled: Bool) {
        preferences.enabled = enabled && isConnected
        applyPreferences()
        let prefs = preferences
        Task { try? await worker.savePreferences(prefs) }
        if preferences.enabled { scheduleDrain() }
    }

    func setSharesNowPlaying(_ value: Bool) {
        preferences.sharesNowPlaying = value
        applyPreferences()
        let prefs = preferences
        Task { try? await worker.savePreferences(prefs) }
    }

    func setSourceExcluded(_ sourceID: String, excluded: Bool) {
        if excluded { preferences.excludedSourceIDs.insert(sourceID) }
        else { preferences.excludedSourceIDs.remove(sourceID) }
        applyPreferences()
        let prefs = preferences
        Task { try? await worker.savePreferences(prefs) }
    }

    func retryPendingNow() {
        guard isEnabled && isConnected else { return }
        scheduleDrain()
    }

    // MARK: - Playback lifecycle hooks

    func begin(track: TrackRecord, source: SourceRecord?, occurrenceID: UUID, startedAt: Date? = nil) {
        end()
        currentTrack = track
        currentSource = source
        currentOccurrenceID = occurrenceID.uuidString
        pendingStartedAt = startedAt.flatMap { $0.timeIntervalSince1970.isFinite ? $0 : nil }
        resetListeningSession()
    }

    func update(isPlaying: Bool, isBuffering: Bool, position: Double, duration: Double) {
        guard isEnabled, var session = listening else { return }
        let firstActive = isPlaying && !isBuffering && session.startedAt == nil
        let date = firstActive ? pendingStartedAt ?? now() : now()
        let action = session.sample(isPlaying: isPlaying, isBuffering: isBuffering, position: position, duration: duration, monotonic: monotonic(), date: date)
        listening = session
        if action.beganPlaying {
            pendingStartedAt = nil
            if preferences.sharesNowPlaying, let token = credentials?.token {
                let snapshot = session.track
                nowPlayingTask?.cancel()
                nowPlayingTask = Task {
                    try? await client.submitPlayingNow(track: snapshot, token: token)
                }
            }
            scheduleDrain()
        }
        if let submission = action.submission {
            enqueue(submission)
        }
    }

    func seek() {
        guard var session = listening else { return }
        let submission = session.seek(monotonic: monotonic(), date: now())
        listening = session
        if let submission { enqueue(submission) }
    }

    func suspend() {
        guard var session = listening else { return }
        let submission = session.suspend(monotonic: monotonic(), date: now())
        listening = session
        if let submission { enqueue(submission) }
    }

    func end(discardUnsampledTime: Bool = false, atMonotonic: TimeInterval? = nil, at date: Date? = nil) {
        let boundary = atMonotonic.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        if discardUnsampledTime && boundary == nil { listening?.suspend() }
        nowPlayingTask?.cancel(); nowPlayingTask = nil
        let finishedAt = date.flatMap { $0.timeIntervalSince1970.isFinite ? $0 : nil } ?? now()
        if isEnabled, var session = listening, let submission = session.finish(monotonic: boundary ?? monotonic(), date: finishedAt) {
            enqueue(submission)
        }
        listening = nil
        currentTrack = nil
        currentSource = nil
        pendingStartedAt = nil
    }

    // MARK: - Internal helpers

    private func applyPreferences() {
        isEnabled = preferences.enabled && isConnected
        sharesNowPlaying = preferences.sharesNowPlaying
        excludedSourceIDs = preferences.excludedSourceIDs
    }

    private func isEligible(source: SourceRecord?, track: TrackRecord) -> Bool {
        guard isEnabled, isConnected, let source else { return false }
        guard source.kind == .local || source.kind == .openSubsonic else { return false }
        guard !preferences.excludedSourceIDs.contains(source.id) else { return false }
        return LastFMTrackSnapshot(track: track).isEligible
    }

    private func resetListeningSession() {
        guard let track = currentTrack, isEligible(source: currentSource, track: track) else {
            listening = nil
            return
        }
        listening = ListeningSession(track: LastFMTrackSnapshot(track: track), occurrenceID: currentOccurrenceID)
    }

    private func enqueue(_ submission: LastFMSubmission) {
        guard let accountID = credentials?.accountID else { return }
        Task {
            do {
                try await worker.perform { try $0.enqueueListenBrainz(submission, accountID: accountID) }
                await refreshSummary()
                scheduleDrain()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func refreshSummary() async {
        guard let accountID = credentials?.accountID else {
            pendingCount = 0; failedCount = 0
            return
        }
        if let summary = try? await worker.perform({ try $0.listenBrainzSummary(accountID: accountID) }) {
            pendingCount = summary.pending
            failedCount = summary.failed
        }
    }

    private func scheduleDrain() {
        guard isEnabled, let creds = credentials, creds.isValid else { return }
        guard drainTask == nil else { return }
        let accountID = creds.accountID
        let token = creds.token
        drainTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isSubmitting = true
            defer { self.isSubmitting = false; self.drainTask = nil }
            while !Task.isCancelled && self.isEnabled {
                let batch = (try? await self.worker.perform { try $0.listenBrainzBatch(accountID: accountID, at: self.now(), limit: 50) }) ?? []
                guard !batch.isEmpty else { break }
                let submissions = batch.map(\.submission)
                let ids = submissions.map(\.id)
                do {
                    try await self.client.submitListens(submissions, token: token)
                    try? await self.worker.perform { try $0.markListenBrainzAccepted(ids: ids, accountID: accountID) }
                    self.errorMessage = nil
                    await self.refreshSummary()
                } catch let error as ListenBrainzError {
                    if error.isTransient {
                        let delay: TimeInterval = {
                            if case .throttled(let seconds) = error { return TimeInterval(seconds) }
                            return 120
                        }()
                        let nextAttempt = self.now().addingTimeInterval(delay)
                        try? await self.worker.perform { try $0.markListenBrainzRetry(ids: ids, accountID: accountID, nextAttemptAt: nextAttempt, message: error.localizedDescription) }
                    } else {
                        try? await self.worker.perform { try $0.markListenBrainzFailed(ids: ids, accountID: accountID, message: error.localizedDescription) }
                    }
                    self.errorMessage = error.localizedDescription
                    await self.refreshSummary()
                    break
                } catch {
                    let nextAttempt = self.now().addingTimeInterval(120)
                    try? await self.worker.perform { try $0.markListenBrainzRetry(ids: ids, accountID: accountID, nextAttemptAt: nextAttempt, message: error.localizedDescription) }
                    self.errorMessage = error.localizedDescription
                    await self.refreshSummary()
                    break
                }
            }
        }
    }
}

struct ListenBrainzSettingsView: View {
    @Bindable var controller: ListenBrainzController
    let sources: [SourceRecord]

    private var musicSources: [SourceRecord] {
        sources.filter { $0.kind == .local || $0.kind == .openSubsonic }
    }

    var body: some View {
        Form {
            Section("Personal User Token") {
                SecureField("ListenBrainz User Token", text: $controller.tokenInput)
                HStack(spacing: 10) {
                    Button(controller.isConnected ? "Reconnect" : "Connect") {
                        Task { await controller.connect() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.isWorking || controller.tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).count < 16)
                    if controller.isConnected {
                        Button("Disconnect", role: .destructive) {
                            Task { await controller.disconnect() }
                        }
                        .disabled(controller.isWorking)
                    }
                    if controller.isWorking { ProgressView().controlSize(.small) }
                    Spacer()
                    Link("Get Token…", destination: URL(string: "https://listenbrainz.org/settings/")!)
                        .font(.caption)
                }
                if let username = controller.username {
                    Label("Connected as \(username)", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                }
                if let notice = controller.notice {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
                if let error = controller.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
                }
                Text("Your token is stored in macOS Keychain. Similar-artist recommendations work without a token.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Scrobbling") {
                Toggle("Submit listens to ListenBrainz", isOn: Binding(
                    get: { controller.isEnabled },
                    set: { controller.setEnabled($0) }
                ))
                .disabled(!controller.isConnected)
                Toggle("Share Now Playing", isOn: Binding(
                    get: { controller.sharesNowPlaying },
                    set: { controller.setSharesNowPlaying($0) }
                ))
                .disabled(!controller.isEnabled)
                HStack {
                    Text("Queue: \(controller.pendingCount) pending · \(controller.failedCount) failed")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if controller.pendingCount > 0 {
                        Button("Submit Now") { controller.retryPendingNow() }
                            .controlSize(.small)
                            .disabled(controller.isSubmitting || !controller.isEnabled)
                    }
                }
            }

            if !musicSources.isEmpty {
                Section("Sources") {
                    ForEach(musicSources) { source in
                        Toggle(source.name, isOn: Binding(
                            get: { !controller.excludedSourceIDs.contains(source.id) },
                            set: { controller.setSourceExcluded(source.id, excluded: !$0) }
                        ))
                    }
                    Text("Podcasts, audiobooks, and Internet Radio are never submitted.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .task { await controller.start() }
    }
}
