import AppKit
import MacarokAudio
import MacarokCore
import Observation
import SwiftUI

/// Manages a compact, frameless floating Mini-Player window ("Always on Top" Winamp Windowshade style)
/// complete with real-time mini spectrum bars driven by `AudioTapAnalyzer`.
@MainActor @Observable
final class MiniPlayerWindowController {
    private(set) var isVisible = false
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?

    func toggle(model: AppModel) {
        if isVisible {
            close()
        } else {
            show(model: model)
        }
    }

    func show(model: AppModel) {
        if let existing = panel {
            updateWindowLevel(alwaysOnTop: model.settings.miniPlayerAlwaysOnTop)
            existing.orderFrontRegardless()
            isVisible = true
            return
        }

        let rect = NSRect(x: 0, y: 0, width: 372, height: 108)
        let panel = NSPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.level = model.settings.miniPlayerAlwaysOnTop ? .floating : .normal

        // Position neatly at bottom-right of main screen on first launch
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            let origin = NSPoint(x: visible.maxX - rect.width - 24, y: visible.minY + 24)
            panel.setFrameOrigin(origin)
        }

        panel.contentView = NSHostingView(rootView: FloatingMiniPlayerView(model: model, controller: self)
            .environment(\.locale, model.settings.language.locale))

        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let observer = self.closeObserver {
                    NotificationCenter.default.removeObserver(observer)
                    self.closeObserver = nil
                }
                self.panel = nil
                self.isVisible = false
            }
        }

        self.panel = panel
        self.isVisible = true
        panel.orderFrontRegardless()
    }

    func close() {
        panel?.close()
    }

    func updateWindowLevel(alwaysOnTop: Bool) {
        panel?.level = alwaysOnTop ? .floating : .normal
    }
}

struct FloatingMiniPlayerView: View {
    @Bindable var model: AppModel
    let controller: MiniPlayerWindowController
    @ObservedObject private var player: VLCPlaybackEngine

    init(model: AppModel, controller: MiniPlayerWindowController) {
        self.model = model
        self.controller = controller
        self._player = ObservedObject(wrappedValue: model.player)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Real-time 28-bar subtle mini-spectrum glowing along the bottom edge
            MiniSpectrumView(visualizer: model.visualizer)
                .allowsHitTesting(false)

            VStack(spacing: 7) {
                HStack(spacing: 10) {
                    // Artwork (click brings main window forward)
                    ArtworkView(track: model.currentTrack, model: model, cornerRadius: 7)
                        .frame(width: 56, height: 56)
                        .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
                        .onTapGesture { model.showMainWindow() }
                        .help("Show Macarok main window")

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(model.currentTrack?.title ?? "Not Playing")
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            // Pin Always-on-Top
                            Button {
                                model.settings.miniPlayerAlwaysOnTop.toggle()
                                controller.updateWindowLevel(alwaysOnTop: model.settings.miniPlayerAlwaysOnTop)
                            } label: {
                                Image(systemName: model.settings.miniPlayerAlwaysOnTop ? "pin.fill" : "pin")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(model.settings.miniPlayerAlwaysOnTop ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(model.settings.miniPlayerAlwaysOnTop ? "Pinned Always on Top" : "Pin Always on Top")

                            // Open Visualizer Pop-out
                            Button {
                                model.visualizer.togglePopoutWindow(model: model)
                            } label: {
                                Image(systemName: "sparkles.tv")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Open Pop-Out Visualizer")

                            // Close Mini-Player
                            Button {
                                controller.close()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Close Mini-Player")
                        }

                        Text(subtitleText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        // Transport controls + Volume
                        HStack(spacing: 10) {
                            Button(action: model.previous) {
                                Image(systemName: "backward.end.fill").font(.system(size: 12))
                            }
                            .buttonStyle(.plain)

                            Button(action: model.togglePlayback) {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 15, weight: .semibold))
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)

                            Button { model.advance() } label: {
                                Image(systemName: "forward.end.fill").font(.system(size: 12))
                            }
                            .buttonStyle(.plain)

                            Spacer(minLength: 4)

                            Button(action: model.toggleMute) {
                                Image(systemName: model.settings.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.1.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)

                            Slider(value: $model.settings.volume, in: 0...1)
                                .controlSize(.mini)
                                .frame(width: 64)
                        }
                        .padding(.top, 2)
                    }
                }

                // Compact scrubbable progress bar
                if !model.currentIsRadio, model.displayedPlaybackDuration > 0 {
                    HStack(spacing: 6) {
                        Text(model.displayedPlaybackPosition.playbackTime)
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                        GeometryReader { geo in
                            let frac = max(0, min(1, model.displayedPlaybackPosition / max(1, model.displayedPlaybackDuration)))
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.14))
                                Capsule().fill(Color.accentColor).frame(width: geo.size.width * frac)
                            }
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        let ratio = max(0, min(1, value.location.x / max(1, geo.size.width)))
                                        model.seekPlayback(to: ratio * model.displayedPlaybackDuration)
                                    }
                            )
                        }
                        .frame(height: 5)
                        Text(model.displayedPlaybackDuration.playbackTime)
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .frame(width: 372, height: 108)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.16), lineWidth: 1)
        )
        .onAppear {
            model.visualizer.attachSurface(model: model)
        }
        .onDisappear {
            model.visualizer.detachSurface()
        }
    }

    private var isPlaying: Bool {
        [.playing, .opening, .buffering].contains(player.state) || model.playbackIntentQueueID != nil
    }

    private var subtitleText: String {
        if model.currentIsRadio {
            return model.radioBroadcastTitle ?? model.currentTrack?.artist ?? "Internet Radio"
        }
        guard let track = model.currentTrack else { return "Select a track in Macarok" }
        return [track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " — ")
    }
}

/// Reads the per-frame spectrum in its own body, so a frame redraws these bars and not the player.
private struct MiniSpectrumView: View {
    let visualizer: VisualizerController

    var body: some View {
        let spectrum = visualizer.frame.spectrum
        Canvas { ctx, size in
            let barCount = 28
            let gap: CGFloat = 2
            let barW = max(2, (size.width - gap * CGFloat(barCount - 1)) / CGFloat(barCount))
            let maxH = size.height * 0.42

            for i in 0..<barCount {
                let idx = min(spectrum.count - 1, i * spectrum.count / barCount)
                let level = CGFloat(spectrum[idx])
                let h = max(2, level * maxH)
                let x = CGFloat(i) * (barW + gap)
                let rect = CGRect(x: x, y: size.height - h, width: barW, height: h)
                let hue = 0.56 + Double(i) / Double(barCount) * 0.24
                ctx.fill(
                    Path(roundedRect: rect, cornerRadius: 1.5),
                    with: .color(Color(hue: hue, saturation: 0.72, brightness: 0.95).opacity(0.22 + Double(level) * 0.28))
                )
            }
        }
    }
}
