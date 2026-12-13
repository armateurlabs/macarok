import MacarokAudio
import MacarokCore
import SwiftUI

struct VisualizerPane: View {
    @Bindable var model: AppModel
    var isPopout: Bool = false

    @State private var showsPresetBrowser = false
    @State private var showsOptionsPopover = false
    @State private var browserFilter: VisualizerPresetScope = .all
    @State private var browserSearch = ""
    @State private var isHoveringCanvas = false

    private var vis: VisualizerController { model.visualizer }
    private var settings: VisualizerSettings { model.settings.visualizer }
    private var activePreset: VisualizerPreset { vis.currentPreset(in: settings) }

    var body: some View {
        VStack(spacing: 0) {
            controlsBar
            Divider()
            visualizerStage
        }
        .background(Color.black)
        .onAppear {
            vis.attachSurface(model: model)
        }
        .onDisappear {
            vis.detachSurface()
        }
        .onChange(of: model.settings.visualizer.autoCycleEnabled) { _, _ in
            vis.resetAutoCycleTimer(model: model)
        }
        .onChange(of: model.settings.visualizer.autoCycleIntervalSeconds) { _, _ in
            vis.resetAutoCycleTimer(model: model)
        }
        .onChange(of: model.currentTrack?.id) { _, _ in
            vis.handleTrackChangeIfNeeded(model: model, forceOSD: false)
        }
    }

    // MARK: - Top Controls Bar

    private var controlsBar: some View {
        HStack(spacing: 8) {
            // Engine badge + Prev / Random / Next transport for presets
            HStack(spacing: 4) {
                Button {
                    vis.selectPreviousPreset(on: model, scope: .all)
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("Previous Preset")

                Button {
                    vis.selectRandomPreset(on: model)
                } label: {
                    Image(systemName: "shuffle")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("Random Preset")

                Button {
                    vis.selectNextPreset(on: model, scope: .all)
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help("Next Preset")
            }

            // Preset selector button opening searchable browser popover
            Button {
                showsPresetBrowser.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(activePreset.engine == .milkdrop ? "MD" : "NATIVE")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(activePreset.engine == .milkdrop
                                           ? Color.purple.opacity(0.24)
                                           : Color.accentColor.opacity(0.22))
                        )
                        .foregroundStyle(activePreset.engine == .milkdrop ? Color.purple : Color.accentColor)

                    Text(activePreset.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showsPresetBrowser, arrowEdge: .bottom) {
                presetBrowserPopover
            }
            .help("Browse all \(vis.presetCount) presets (8 Native + \(vis.milkdropPresetNames.count) MilkDrop)")

            // Favorite toggle
            let fav = vis.isFavorite(activePreset.id, in: settings)
            Button {
                vis.toggleFavorite(activePreset.id, on: model)
            } label: {
                Image(systemName: fav ? "star.fill" : "star")
                    .foregroundStyle(fav ? Color.yellow : Color.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .help(fav ? "Remove from Favorites" : "Add to Favorites")

            Spacer(minLength: 4)

            // Live Audio Tap status pill
            audioTapStatusPill

            // Quick Auto-Cycle toggle
            Button {
                model.settings.visualizer.autoCycleEnabled.toggle()
            } label: {
                Image(systemName: settings.autoCycleEnabled ? "arrow.trianglehead.2.clockwise.rotate.90.circle.fill" : "arrow.trianglehead.2.clockwise.rotate.90")
                    .foregroundStyle(settings.autoCycleEnabled ? Color.accentColor : Color.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .help(settings.autoCycleEnabled
                  ? "Auto-Cycle On (every \(settings.autoCycleIntervalSeconds)s)"
                  : "Enable Auto-Cycle")

            // Options popover
            Button {
                showsOptionsPopover.toggle()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .popover(isPresented: $showsOptionsPopover, arrowEdge: .bottom) {
                optionsPopover
            }
            .help("Visualization Options")

            // Pop-out / Fullscreen button
            if !isPopout {
                Button {
                    vis.togglePopoutWindow(model: model)
                } label: {
                    Image(systemName: vis.isPoppedOut ? "rectangle.inset.filled.and.person.filled" : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .help(vis.isPoppedOut ? "Close Pop-Out Visualizer Window" : "Open Pop-Out / Fullscreen Visualizer Window")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var audioTapStatusPill: some View {
        switch vis.tapStatus {
        case .active where vis.isLiveAudio:
            HStack(spacing: 4) {
                Circle().fill(Color.green).frame(width: 6, height: 6)
                Text("Live Tap")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.green.opacity(0.12)))
            .help("Real-time Core Audio Process Tap capturing Macarok's audio output")

        case .permissionRequired:
            Button {
                vis.openAudioCapturePrivacySettings()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 10))
                    Text("Enable Live Audio")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(Color.orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.orange.opacity(0.16)))
            }
            .buttonStyle(.plain)
            .help("Grant Macarok permission in System Settings › Privacy & Security › System Audio Recording Only for real-time FFT reaction.")

        default:
            EmptyView()
        }
    }

    // MARK: - Live Visualizer Stage

    private var visualizerStage: some View {
        ZStack(alignment: .bottomLeading) {
            if activePreset.engine == .milkdrop, let mdName = activePreset.milkdropName {
                MilkDropWebView(
                    presetName: mdName,
                    loadRequestID: vis.milkdropLoadRequestID,
                    blendSeconds: settings.blendSeconds,
                    controller: vis,
                    songTitleSplash: vis.pendingSongTitleSplash,
                    onReady: { presets in vis.milkdropDidBecomeReady(presets: presets) },
                    onError: { err in vis.milkdropDidFail(message: err) }
                )

                if let err = vis.milkdropLoadError {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 26))
                            .foregroundStyle(.yellow)
                        Text("MilkDrop WebGL2 Unavailable")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                        Button("Switch to Native Spectrum") {
                            vis.selectPreset(.native(.winampSpectrum), on: model)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.85))
                }
            } else {
                NativeVisualizerStage(
                    vis: vis,
                    style: activePreset.nativeStyle ?? .winampSpectrum,
                    track: model.currentTrack,
                    model: model
                )
            }

            // Permission nudge overlay if denied & currently playing
            if vis.tapStatus == .permissionRequired && model.player.state == .playing {
                VStack {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform.badge.exclamationmark")
                            .foregroundStyle(.orange)
                        Text("Using reactive fallback — allow System Audio Recording for real-time audio spectrum.")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.9))
                        Spacer()
                        Button("Retry") {
                            vis.startAudioTap()
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                        Button("Open Settings") {
                            vis.openAudioCapturePrivacySettings()
                        }
                        .controlSize(.mini)
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .padding(12)
                    Spacer()
                }
                .environment(\.colorScheme, .dark)
            }

            // Track Title OSD Overlay
            if shouldShowTrackOSD, let track = model.currentTrack {
                trackTitleOSDOverlay(track: track)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onHover { hovering in
            isHoveringCanvas = hovering
        }
        .onTapGesture(count: 2) {
            if isPopout {
                vis.enterPopoutFullscreen(model: model)
            } else {
                vis.togglePopoutWindow(model: model)
            }
        }
        .contextMenu {
            Button("Next Preset") { vis.selectNextPreset(on: model, scope: .all) }
            Button("Previous Preset") { vis.selectPreviousPreset(on: model, scope: .all) }
            Button("Random Preset") { vis.selectRandomPreset(on: model) }
            Divider()
            Button(vis.isFavorite(activePreset.id, in: settings) ? "Remove Favorite" : "Favorite Current Preset") {
                vis.toggleFavorite(activePreset.id, on: model)
            }
            if activePreset.engine == .milkdrop, let track = model.currentTrack {
                Button("Show MilkDrop Song Title") {
                    vis.handleTrackChangeIfNeeded(model: model, forceOSD: true)
                    _ = track
                }
            }
            Divider()
            Button(isPopout ? "Toggle Full Screen" : "Open Pop-Out Window") {
                if isPopout {
                    vis.enterPopoutFullscreen(model: model)
                } else {
                    vis.togglePopoutWindow(model: model)
                }
            }
        }
    }

    private var shouldShowTrackOSD: Bool {
        guard model.currentTrack != nil else { return false }
        switch settings.titleOverlayMode {
        case .always: return true
        case .onTrackChange: return vis.showsTrackChangeOSD || isHoveringCanvas
        case .never: return false
        }
    }

    private func trackTitleOSDOverlay(track: TrackRecord) -> some View {
        HStack(spacing: 10) {
            if settings.titleOverlayShowArtwork {
                ArtworkView(track: track, model: model, cornerRadius: 6)
                    .frame(width: 44, height: 44)
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                let subtitle = [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " — ")
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(.black.opacity(0.58))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(.white.opacity(0.14), lineWidth: 1)
                )
        )
        .padding(16)
        .allowsHitTesting(false)
    }

    // MARK: - Searchable Preset Browser Popover

    private var filteredBrowserPresets: [VisualizerPreset] {
        let base: [VisualizerPreset]
        switch browserFilter {
        case .all: base = vis.allPresets
        case .native: base = vis.nativePresets
        case .milkdrop: base = vis.milkdropPresets
        case .favorites:
            let favs = Set(settings.favoritePresetIDs)
            base = vis.allPresets.filter { favs.contains($0.id) }
        }
        let q = browserSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || ($0.subtitle?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private var presetBrowserPopover: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search \(vis.allPresets.count) presets…", text: $browserSearch)
                        .textFieldStyle(.plain)
                    if !browserSearch.isEmpty {
                        Button { browserSearch = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)))

                Picker("Category", selection: $browserFilter) {
                    Text("All (\(vis.allPresets.count))").tag(VisualizerPresetScope.all)
                    Text("Native (\(vis.nativePresets.count))").tag(VisualizerPresetScope.native)
                    Text("MilkDrop (\(vis.milkdropPresetNames.count))").tag(VisualizerPresetScope.milkdrop)
                    Text("Favorites (\(settings.favoritePresetIDs.count))").tag(VisualizerPresetScope.favorites)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }
            .padding(10)

            Divider()

            let items = filteredBrowserPresets
            if items.isEmpty {
                ContentUnavailableView(
                    browserFilter == .favorites ? "No Favorites Yet" : "No Matching Presets",
                    systemImage: browserFilter == .favorites ? "star" : "sparkles",
                    description: Text(browserFilter == .favorites
                                      ? "Click the star next to any preset to bookmark it here."
                                      : "Try another search term or switch categories.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { preset in
                            presetRow(preset)
                        }
                    }
                    .padding(6)
                }
            }
        }
        .frame(width: 380, height: 420)
    }

    private func presetRow(_ preset: VisualizerPreset) -> some View {
        let selected = preset.id == settings.selectedPresetID
        let favorite = vis.isFavorite(preset.id, in: settings)

        return HStack(spacing: 8) {
            Button {
                vis.selectPreset(preset, on: model)
            } label: {
                HStack(spacing: 8) {
                    Text(preset.engine == .milkdrop ? "MD" : "NAT")
                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                        .frame(width: 28)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(preset.engine == .milkdrop
                                           ? Color.purple.opacity(0.20)
                                           : Color.accentColor.opacity(0.20))
                        )
                        .foregroundStyle(preset.engine == .milkdrop ? Color.purple : Color.accentColor)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(preset.name)
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let sub = preset.subtitle, preset.engine == .native {
                            Text(sub)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                vis.toggleFavorite(preset.id, on: model)
            } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(.system(size: 11))
                    .foregroundStyle(favorite ? Color.yellow : Color.secondary.opacity(0.55))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? Color.accentColor.opacity(0.14) : Color.clear)
        )
    }

    // MARK: - Visualization Options Popover

    private var optionsPopover: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Auto-Cycle Section
                VStack(alignment: .leading, spacing: 8) {
                    Text("Preset Cycling")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Toggle("Auto-cycle presets during playback", isOn: $model.settings.visualizer.autoCycleEnabled)
                        .controlSize(.small)

                    HStack {
                        Text("Interval")
                        Spacer()
                        Picker("", selection: $model.settings.visualizer.autoCycleIntervalSeconds) {
                            Text("10 sec").tag(10)
                            Text("15 sec").tag(15)
                            Text("25 sec").tag(25)
                            Text("45 sec").tag(45)
                            Text("1 min").tag(60)
                            Text("2 min").tag(120)
                        }
                        .labelsHidden()
                        .frame(width: 110)
                    }
                    .disabled(!settings.autoCycleEnabled)

                    HStack {
                        Text("Cycle pool")
                        Spacer()
                        Picker("", selection: $model.settings.visualizer.autoCycleScope) {
                            ForEach(VisualizerPresetScope.allCases) { scope in
                                Text(scope.title).tag(scope)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }

                    Toggle("Random order (shuffle)", isOn: $model.settings.visualizer.shuffleCycle)
                        .controlSize(.small)

                    HStack {
                        Text("MilkDrop blend")
                        Spacer()
                        Picker("", selection: $model.settings.visualizer.blendSeconds) {
                            Text("Instant").tag(0.0)
                            Text("1.5 sec").tag(1.5)
                            Text("2.5 sec").tag(2.5)
                            Text("4.0 sec").tag(4.0)
                            Text("6.0 sec").tag(6.0)
                        }
                        .labelsHidden()
                        .frame(width: 110)
                    }
                }

                Divider()

                // Title Overlay & OSD Section
                VStack(alignment: .leading, spacing: 8) {
                    Text("Track Info Overlay (OSD)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    HStack {
                        Text("Display title")
                        Spacer()
                        Picker("", selection: $model.settings.visualizer.titleOverlayMode) {
                            ForEach(VisualizerTitleOverlayMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 145)
                    }

                    Toggle("Show album artwork in overlay", isOn: $model.settings.visualizer.titleOverlayShowArtwork)
                        .controlSize(.small)
                        .disabled(settings.titleOverlayMode == .never)

                    Toggle("MilkDrop animated 3D title splash", isOn: $model.settings.visualizer.milkdropTitleSplash)
                        .controlSize(.small)
                }

                Divider()

                // Audio Reactivity & Process Tap Section
                VStack(alignment: .leading, spacing: 8) {
                    Text("Audio Analysis")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Sensitivity")
                            Spacer()
                            Text("\(Int((settings.sensitivity * 100).rounded()))%")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $model.settings.visualizer.sensitivity, in: 0.4...2.2, step: 0.05)
                    }

                    HStack(spacing: 8) {
                        Circle()
                            .fill(vis.tapStatus.isLive && vis.isLiveAudio ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text("Core Audio Tap: \(vis.tapStatus.shortLabel)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Reconnect") {
                            vis.startAudioTap()
                        }
                        .controlSize(.mini)
                    }

                    if vis.tapStatus == .permissionRequired {
                        Button("Open System Audio Recording Settings…") {
                            vis.openAudioCapturePrivacySettings()
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(14)
        }
        .font(.system(size: 12))
        .frame(width: 310, height: 390)
    }
}

/// The only native view that reads the per-frame state, so each frame redraws the canvas alone
/// instead of the whole pane with its controls and popovers.
private struct NativeVisualizerStage: View {
    let vis: VisualizerController
    let style: NativeVisualizerStyle
    let track: TrackRecord?
    let model: AppModel

    var body: some View {
        NativeVisualizersView(style: style, frame: vis.frame, time: vis.elapsedTime, track: track, model: model)
    }
}
