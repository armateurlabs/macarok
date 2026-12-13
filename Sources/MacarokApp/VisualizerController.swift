import AppKit
import Foundation
import MacarokAudio
import MacarokCore
import Observation
import SwiftUI

enum VisualizerEngineKind: String, Codable, CaseIterable, Identifiable {
    case native
    case milkdrop

    var id: String { rawValue }
    var title: String {
        switch self {
        case .native: "Native"
        case .milkdrop: "MilkDrop"
        }
    }
}

enum NativeVisualizerStyle: String, CaseIterable, Identifiable, Codable {
    case winampSpectrum = "winamp-spectrum"
    case phosphorOscilloscope = "phosphor-oscilloscope"
    case albumCoverHalo = "album-cover-halo"
    case analogVUMeters = "analog-vu-meters"
    case synthwaveHorizon = "synthwave-horizon"
    case radialMirrorWaves = "radial-mirror-waves"
    case starfieldWarp = "starfield-warp"
    case auroraPlasma = "aurora-plasma"

    var id: String { rawValue }
    var presetID: String { "native:\(rawValue)" }

    var displayName: String {
        switch self {
        case .winampSpectrum: L10n.tr("Winamp Classic Spectrum")
        case .phosphorOscilloscope: L10n.tr("Phosphor Oscilloscope")
        case .albumCoverHalo: L10n.tr("Album Cover Halo")
        case .analogVUMeters: L10n.tr("Analog VU Meters")
        case .synthwaveHorizon: L10n.tr("Synthwave Horizon")
        case .radialMirrorWaves: L10n.tr("Radial Mirror Waves")
        case .starfieldWarp: L10n.tr("Starfield Warp")
        case .auroraPlasma: L10n.tr("Aurora Plasma")
        }
    }

    var subtitle: String {
        switch self {
        case .winampSpectrum: "64-band retro LED analyzer with falling peak caps"
        case .phosphorOscilloscope: "Dual-beam stereo CRT waveform with glow trail"
        case .albumCoverHalo: "Beat-reactive cover art surrounded by radial spectrum"
        case .analogVUMeters: "Warm vintage stereo needle meters & peak lamps"
        case .synthwaveHorizon: "Outrun perspective grid, pulsing sun & frequency peaks"
        case .radialMirrorWaves: "Symmetrical circular neon spectrum & energy rings"
        case .starfieldWarp: "Hyperspace stars accelerating on bass transients"
        case .auroraPlasma: "Flowing northern-lights ribbons driven by spectrum bands"
        }
    }
}

struct VisualizerPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let engine: VisualizerEngineKind
    let nativeStyle: NativeVisualizerStyle?
    let milkdropName: String?
    let subtitle: String?

    static func native(_ style: NativeVisualizerStyle) -> VisualizerPreset {
        VisualizerPreset(
            id: style.presetID,
            name: style.displayName,
            engine: .native,
            nativeStyle: style,
            milkdropName: nil,
            subtitle: style.subtitle
        )
    }

    static func milkdrop(_ name: String) -> VisualizerPreset {
        VisualizerPreset(
            id: "milkdrop:\(name)",
            name: name,
            engine: .milkdrop,
            nativeStyle: nil,
            milkdropName: name,
            subtitle: "MilkDrop / Butterchurn WebGL2"
        )
    }
}

/// Receives analysis frames directly from the tick, outside SwiftUI, such as the MilkDrop web view.
@MainActor
protocol VisualizerFrameReceiver: AnyObject {
    func receive(_ frame: AudioVisualizationFrame, framesPerSecond: Double)
}

@MainActor @Observable
final class VisualizerController {
    let analyzer = AudioTapAnalyzer()

    /// Read only by the views that draw it: every view reading `frame` or `elapsedTime` redraws at the frame rate.
    private(set) var frame: AudioVisualizationFrame = .silent
    private(set) var tapStatus: AudioTapStatus = .idle
    /// Changes only when live capture starts or stops, so controls can show it without redrawing per frame.
    private(set) var isLiveAudio = false
    private(set) var elapsedTime: TimeInterval = 0
    private(set) var milkdropPresetNames: [String] = []
    private(set) var milkdropReady = false
    private(set) var milkdropLoadError: String?

    /// Transient OSD overlay visibility for `.onTrackChange` mode.
    private(set) var showsTrackChangeOSD = false
    /// Incrementing counter that tells `MilkDropWebView` to launch an animated song title splash.
    private(set) var pendingSongTitleSplash: (id: Int, text: String)?
    /// Incrementing counter that forces a MilkDrop preset reload with blend duration.
    private(set) var milkdropLoadRequestID = 0

    /// Pop-out window state.
    private(set) var isPoppedOut = false
    @ObservationIgnored private var popoutWindow: NSWindow?
    var activePopoutWindow: NSWindow? { popoutWindow }
    @ObservationIgnored private var popoutCloseObserver: NSObjectProtocol?

    @ObservationIgnored private var activeViewCount = 0
    @ObservationIgnored private var isPreviewLocked = false
    @ObservationIgnored private var frameTimer: Timer?
    @ObservationIgnored private var autoCycleTimer: Timer?
    @ObservationIgnored private var osdHideTask: Task<Void, Never>?
    @ObservationIgnored private var lastTickUptime: TimeInterval = 0
    @ObservationIgnored private var lastTrackIdentity: String?
    @ObservationIgnored private var lastWasPlaying = false
    @ObservationIgnored private var lastTapRetryUptime: TimeInterval = 0
    @ObservationIgnored private var songTitleCounter = 0

    @ObservationIgnored weak var attachedModel: AppModel?
    /// Analysis frames produced since launch; read by diagnostics and benchmarks only.
    @ObservationIgnored private(set) var producedFrameCount = 0
    @ObservationIgnored private var pacer = VisualizerFramePacer()
    /// Weak: a pop-out and the main window may each host a MilkDrop view.
    @ObservationIgnored private let frameReceivers = NSHashTable<AnyObject>.weakObjects()
    @ObservationIgnored private var publishedSilence = false
    @ObservationIgnored private var idleTicks = 0
    @ObservationIgnored private var idleTime: TimeInterval = 0
    static let idleDivisor = 6
    /// Benchmarks turn the Core Audio tap off so they never raise the System Audio Recording prompt.
    @ObservationIgnored var allowsAudioCapture = true
    /// Whether any window of the app can be seen; nothing is drawn otherwise.
    @ObservationIgnored var isAppVisible: @MainActor () -> Bool = { NSApp?.occlusionState.contains(.visible) ?? true }

    init() {
        self.milkdropPresetNames = Self.loadBundledMilkDropPresetIndex()
    }

    /// Injects a deterministic audio frame for offscreen screenshot/preview rendering.
    func seedPreviewFrame(_ previewFrame: AudioVisualizationFrame, elapsedTime: TimeInterval = 4.2, tapStatus: AudioTapStatus = .active) {
        self.isPreviewLocked = true
        self.frame = previewFrame
        self.elapsedTime = elapsedTime
        self.tapStatus = tapStatus
    }

    // MARK: - Preset Catalog

    var nativePresets: [VisualizerPreset] {
        NativeVisualizerStyle.allCases.map(VisualizerPreset.native)
    }

    var milkdropPresets: [VisualizerPreset] {
        milkdropPresetNames.map(VisualizerPreset.milkdrop)
    }

    var allPresets: [VisualizerPreset] {
        nativePresets + milkdropPresets
    }

    var presetCount: Int { NativeVisualizerStyle.allCases.count + milkdropPresetNames.count }

    /// Frames per second the visualizer currently publishes; lower while playback needs the machine.
    var framesPerSecond: Double { pacer.framesPerSecond }

    func addFrameReceiver(_ receiver: VisualizerFrameReceiver) { frameReceivers.add(receiver) }
    func removeFrameReceiver(_ receiver: VisualizerFrameReceiver) { frameReceivers.remove(receiver) }

    private func deliver(_ frame: AudioVisualizationFrame) {
        guard frameReceivers.count > 0 else { return }
        for case let receiver as VisualizerFrameReceiver in frameReceivers.allObjects {
            receiver.receive(frame, framesPerSecond: pacer.framesPerSecond)
        }
    }

    func preset(for id: String) -> VisualizerPreset {
        if id.hasPrefix("native:") {
            let raw = String(id.dropFirst("native:".count))
            if let style = NativeVisualizerStyle(rawValue: raw) {
                return .native(style)
            }
        } else if id.hasPrefix("milkdrop:") {
            let name = String(id.dropFirst("milkdrop:".count))
            if milkdropPresetNames.contains(name) || milkdropPresetNames.isEmpty {
                return .milkdrop(name)
            }
        }
        return .native(.winampSpectrum)
    }

    func currentPreset(in settings: VisualizerSettings) -> VisualizerPreset {
        preset(for: settings.selectedPresetID)
    }

    func presets(matching scope: VisualizerPresetScope, favorites: [String]) -> [VisualizerPreset] {
        switch scope {
        case .all:
            return allPresets
        case .native:
            return nativePresets
        case .milkdrop:
            return milkdropPresets
        case .favorites:
            let favSet = Set(favorites)
            let matches = allPresets.filter { favSet.contains($0.id) }
            return matches.isEmpty ? allPresets : matches
        }
    }

    func selectPreset(_ preset: VisualizerPreset, on model: AppModel) {
        model.settings.visualizer.selectedPresetID = preset.id
        if preset.engine == .milkdrop {
            milkdropLoadRequestID &+= 1
        }
        resetAutoCycleTimer(model: model)
    }

    func selectNextPreset(on model: AppModel, scope: VisualizerPresetScope? = nil) {
        let effectiveScope = scope ?? model.settings.visualizer.autoCycleScope
        let pool = presets(matching: effectiveScope, favorites: model.settings.visualizer.favoritePresetIDs)
        guard !pool.isEmpty else { return }
        if let idx = pool.firstIndex(where: { $0.id == model.settings.visualizer.selectedPresetID }) {
            let next = pool[(idx + 1) % pool.count]
            selectPreset(next, on: model)
        } else {
            selectPreset(pool[0], on: model)
        }
    }

    func selectPreviousPreset(on model: AppModel, scope: VisualizerPresetScope? = nil) {
        let effectiveScope = scope ?? model.settings.visualizer.autoCycleScope
        let pool = presets(matching: effectiveScope, favorites: model.settings.visualizer.favoritePresetIDs)
        guard !pool.isEmpty else { return }
        if let idx = pool.firstIndex(where: { $0.id == model.settings.visualizer.selectedPresetID }) {
            let prev = pool[(idx - 1 + pool.count) % pool.count]
            selectPreset(prev, on: model)
        } else {
            selectPreset(pool[0], on: model)
        }
    }

    func selectRandomPreset(on model: AppModel, scope: VisualizerPresetScope? = nil) {
        let effectiveScope = scope ?? model.settings.visualizer.autoCycleScope
        let pool = presets(matching: effectiveScope, favorites: model.settings.visualizer.favoritePresetIDs)
        guard !pool.isEmpty else { return }
        let currentID = model.settings.visualizer.selectedPresetID
        let candidates = pool.count > 1 ? pool.filter { $0.id != currentID } : pool
        if let chosen = candidates.randomElement() {
            selectPreset(chosen, on: model)
        }
    }

    func isFavorite(_ presetID: String, in settings: VisualizerSettings) -> Bool {
        settings.favoritePresetIDs.contains(presetID)
    }

    func toggleFavorite(_ presetID: String, on model: AppModel) {
        if let idx = model.settings.visualizer.favoritePresetIDs.firstIndex(of: presetID) {
            model.settings.visualizer.favoritePresetIDs.remove(at: idx)
        } else {
            model.settings.visualizer.favoritePresetIDs.append(presetID)
        }
    }

    // MARK: - MilkDrop Bridge Callbacks

    func milkdropDidBecomeReady(presets: [String]) {
        if !presets.isEmpty {
            milkdropPresetNames = presets
        }
        milkdropReady = true
        milkdropLoadError = nil
        milkdropLoadRequestID &+= 1
    }

    func milkdropDidFail(message: String) {
        milkdropLoadError = message
        milkdropReady = false
    }

    // MARK: - Lifecycle & Audio Tap

    func attachSurface(model: AppModel) {
        attachedModel = model
        activeViewCount += 1
        if activeViewCount == 1 {
            startEngine(model: model)
        }
        handleTrackChangeIfNeeded(model: model, forceOSD: false)
    }

    func detachSurface() {
        activeViewCount = max(0, activeViewCount - 1)
        if activeViewCount == 0 {
            stopEngine()
        }
    }

    func startAudioTap() {
        guard allowsAudioCapture else { return }
        tapStatus = analyzer.start()
        lastTapRetryUptime = ProcessInfo.processInfo.systemUptime
    }

    func openAudioCapturePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func startEngine(model: AppModel) {
        lastTickUptime = ProcessInfo.processInfo.systemUptime
        if allowsAudioCapture { tapStatus = analyzer.start() }
        lastTapRetryUptime = lastTickUptime

        frameTimer?.invalidate()
        pacer = VisualizerFramePacer()
        let timer = Timer(timeInterval: VisualizerFramePacer.tickInterval, repeats: true) { [weak self] _ in
            // The main run loop fires this timer, so no extra main-actor job is queued per frame.
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer

        resetAutoCycleTimer(model: model)
    }

    private func stopEngine() {
        frameTimer?.invalidate()
        frameTimer = nil
        autoCycleTimer?.invalidate()
        autoCycleTimer = nil
        osdHideTask?.cancel()
        osdHideTask = nil
        analyzer.stop()
        if !isPreviewLocked {
            tapStatus = .idle
            frame = .silent
            if isLiveAudio { isLiveAudio = false }
            publishedSilence = false
        }
    }

    func resetAutoCycleTimer(model: AppModel) {
        autoCycleTimer?.invalidate()
        autoCycleTimer = nil
        guard activeViewCount > 0, model.settings.visualizer.autoCycleEnabled else { return }
        let interval = TimeInterval(max(5, model.settings.visualizer.autoCycleIntervalSeconds))
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self, weak model] _ in
            Task { @MainActor [weak self, weak model] in
                guard let self, let model else { return }
                guard model.player.state == .playing else { return }
                if model.settings.visualizer.shuffleCycle {
                    self.selectRandomPreset(on: model)
                } else {
                    self.selectNextPreset(on: model)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoCycleTimer = timer
    }

    func tick(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !isPreviewLocked else { return }
        guard let model = attachedModel else { return }
        // Playback first: a buffering stream or a congested main thread lowers the frame rate.
        let underPressure = model.player.state == .buffering || model.streamingBufferFraction != nil
        let previousRate = pacer.framesPerSecond
        let publish = pacer.shouldPublish(at: now, playbackUnderPressure: underPressure)
        if pacer.framesPerSecond != previousRate {
            VisualizerSignposts.signposter.emitEvent("Frame Rate", "\(Int(self.pacer.framesPerSecond)) fps, pressure \(underPressure), lateness \(Int(self.pacer.lateness * 1000)) ms")
        }
        guard publish else { return }
        // Nothing to draw while the app is hidden or every window is covered.
        guard isAppVisible() else { lastTickUptime = now; return }
        let dt = min(0.1, max(0, now - lastTickUptime))
        lastTickUptime = now

        let isPlaying = model.player.state == .playing
        // Paused visuals keep drifting slowly; once the audio has decayed to silence they are
        // redrawn at a sixth of the rate (10 fps), since only that drift still changes.
        if !isPlaying && publishedSilence {
            idleTicks &+= 1
            idleTime += dt
            guard idleTicks % Self.idleDivisor == 0 else { return }
            elapsedTime += idleTime * 0.15
            idleTime = 0
            producedFrameCount += 1
            deliver(frame)
            return
        }
        idleTicks = 0; idleTime = 0
        if isPlaying {
            elapsedTime += dt
        } else {
            elapsedTime += dt * 0.15
        }

        // Automatically attach Process Tap once audio actually begins playing.
        if isPlaying {
            let shouldRetry = (!lastWasPlaying && !tapStatus.isLive)
                || (tapStatus == .waitingForPlayback && (now - lastTapRetryUptime) > 1.5)
            if shouldRetry, allowsAudioCapture {
                lastTapRetryUptime = now
                tapStatus = analyzer.start()
            }
        }
        lastWasPlaying = isPlaying

        let sensitivity = Float(model.settings.visualizer.sensitivity)
        let signpost = VisualizerSignposts.signposter.beginInterval("Frame")
        defer { VisualizerSignposts.signposter.endInterval("Frame", signpost) }
        let next = analyzer.nextFrame(isPlaying: isPlaying, sensitivity: sensitivity, time: elapsedTime)
        if tapStatus != analyzer.status {
            tapStatus = analyzer.status
        }
        if isLiveAudio != next.isLiveAudio { isLiveAudio = next.isLiveAudio }
        publishedSilence = !isPlaying && next.isSilent
        producedFrameCount += 1
        frame = next
        deliver(next)

        handleTrackChangeIfNeeded(model: model, forceOSD: false)
    }

    func handleTrackChangeIfNeeded(model: AppModel, forceOSD: Bool) {
        let track = model.currentTrack
        let identity = track.map { "\($0.id)|\($0.title)|\($0.artist)" } ?? ""
        let changed = identity != lastTrackIdentity && !identity.isEmpty
        if changed {
            lastTrackIdentity = identity
        }
        guard changed || forceOSD, let track else { return }

        if model.settings.visualizer.titleOverlayMode == .onTrackChange {
            triggerTransientOSD()
        }
        if model.settings.visualizer.milkdropTitleSplash,
           currentPreset(in: model.settings.visualizer).engine == .milkdrop {
            let label = track.artist.isEmpty ? track.title : "\(track.artist) — \(track.title)"
            songTitleCounter &+= 1
            pendingSongTitleSplash = (songTitleCounter, label)
        }
    }

    func triggerTransientOSD() {
        osdHideTask?.cancel()
        withAnimation(.easeOut(duration: 0.28)) {
            showsTrackChangeOSD = true
        }
        osdHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5.0))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeInOut(duration: 0.6)) {
                self.showsTrackChangeOSD = false
            }
        }
    }

    // MARK: - Pop-Out / Fullscreen Window

    func togglePopoutWindow(model: AppModel) {
        if let existing = popoutWindow {
            existing.close()
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Macarok Visualizations"
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .black
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.minSize = NSSize(width: 480, height: 320)
        window.center()

        let hosting = NSHostingView(rootView: VisualizerPane(model: model, isPopout: true)
            .environment(\.locale, model.settings.language.locale))
        window.contentView = hosting

        popoutCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let observer = self.popoutCloseObserver {
                    NotificationCenter.default.removeObserver(observer)
                    self.popoutCloseObserver = nil
                }
                self.popoutWindow = nil
                self.isPoppedOut = false
            }
        }

        popoutWindow = window
        isPoppedOut = true
        window.makeKeyAndOrderFront(nil)
    }

    func enterPopoutFullscreen(model: AppModel) {
        if popoutWindow == nil {
            togglePopoutWindow(model: model)
        }
        if let win = popoutWindow, !win.styleMask.contains(.fullScreen) {
            win.toggleFullScreen(nil)
        }
    }

    // MARK: - Bundled Resources Locator

    static func visualizerResourcesDirectory() -> URL? {
        if let res = Bundle.main.resourceURL?.appendingPathComponent("Visualizer", isDirectory: true),
           FileManager.default.fileExists(atPath: res.appendingPathComponent("host.html").path) {
            return res
        }
        // Development / `swift test` / `swift run` fallback relative to source tree.
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let devDir = sourceRoot.appendingPathComponent("Support/Visualizer", isDirectory: true)
        if FileManager.default.fileExists(atPath: devDir.appendingPathComponent("host.html").path) {
            return devDir
        }
        return nil
    }

    private static func loadBundledMilkDropPresetIndex() -> [String] {
        guard let dir = visualizerResourcesDirectory() else { return [] }
        let indexURL = dir.appendingPathComponent("presets-index.json")
        guard let data = try? Data(contentsOf: indexURL),
              let names = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return names
    }
}
