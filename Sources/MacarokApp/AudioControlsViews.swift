import AVKit
import MacarokAudio
import MacarokCore
import SwiftUI

struct AudioControlsPopover: View {
    @Bindable var model: AppModel
    @ObservedObject var player: VLCPlaybackEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Playback Speed
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label(model.activePlaybackRateCategoryTitle, systemImage: "gauge.with.dots.needle.67percent")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text(formatSpeed(model.activePlaybackRate))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(abs(model.activePlaybackRate - 1.0) > 0.01 ? Color.accentColor : Color.secondary)
                }
                HStack(spacing: 4) {
                    ForEach(AppModel.playbackSpeedPresets, id: \.self) { rate in
                        let selected = abs(model.activePlaybackRate - rate) < 0.01
                        Button {
                            model.activePlaybackRate = rate
                        } label: {
                            Text(formatSpeed(rate))
                                .font(.system(size: 10, weight: selected ? .semibold : .regular).monospacedDigit())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(selected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .disabled(model.currentIsRadio)
                if model.currentIsRadio {
                    Text("Speed control is unavailable for live radio.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Podcast/audiobook speed and music speed are remembered separately.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            // Audio Output Device
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Label("Audio Output", systemImage: "hifispeaker")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    AirPlayRoutePickerButton()
                        .frame(width: 20, height: 18)
                        .help("Stream via AirPlay (HomePod, Apple TV, AirPlay 2 speakers)")
                    Button { model.refreshAudioOutputDevices() } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10))
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh output devices")
                }
                Picker("Output Device", selection: Binding(
                    get: { model.settings.audioOutputDeviceUID ?? "" },
                    set: { model.selectAudioOutputDevice($0.isEmpty ? nil : $0) }
                )) {
                    Text("System Default").tag("")
                    ForEach(model.availableAudioOutputDevices) { device in
                        Text(device.isDefault ? "\(device.name) (System Default)" : device.name).tag(device.id)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }

            Divider()

            // ReplayGain & Equalizer
            HStack {
                Label("ReplayGain", systemImage: "waveform.path.ecg")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Picker("ReplayGain", selection: $model.settings.replayGainMode) {
                    ForEach(ReplayGainMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 150)
            }

            HStack {
                Toggle(isOn: $model.settings.equalizer.isEnabled) {
                    Label("Equalizer", systemImage: "slider.vertical.3")
                        .font(.system(size: 11, weight: .semibold))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                Spacer()
                Button("Configure…") {
                    model.showsEqualizer = true
                }
                .controlSize(.small)
            }

            Divider()

            // Sleep Timer & Stop After Current Track
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Sleep Timer", systemImage: "moon.zzz")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    if let badge = model.sleepTimerBadgeText {
                        Text(badge)
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                }
                HStack(spacing: 4) {
                    ForEach([15, 30, 45, 60], id: \.self) { minutes in
                        let active = model.sleepTimerMode == .minutes(minutes)
                        Button {
                            model.setSleepTimer(active ? .off : .minutes(minutes))
                        } label: {
                            Text("\(minutes)m")
                                .font(.system(size: 10, weight: active ? .semibold : .regular).monospacedDigit())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(active ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                                .foregroundStyle(active ? Color.accentColor : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack(spacing: 6) {
                    Button {
                        model.setSleepTimer(model.sleepTimerMode == .endOfTrack ? .off : .endOfTrack)
                    } label: {
                        Text("End of Track").font(.system(size: 10)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(model.sleepTimerMode == .endOfTrack ? .accentColor : nil)
                    .controlSize(.small)

                    Button {
                        model.setSleepTimer(model.sleepTimerMode == .endOfAlbum ? .off : .endOfAlbum)
                    } label: {
                        Text("End of Album").font(.system(size: 10)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(model.sleepTimerMode == .endOfAlbum ? .accentColor : nil)
                    .controlSize(.small)

                    if model.sleepTimerMode.isActive {
                        Button("Off") { model.cancelSleepTimer() }
                            .buttonStyle(.borderless)
                            .font(.system(size: 10))
                    }
                }
                Toggle(isOn: Binding(
                    get: { model.currentQueueID != nil && model.stopAfterQueueID == model.currentQueueID },
                    set: { enabled in
                        if enabled {
                            if let id = model.currentQueueID { model.stopAfterQueueID = id; model.prepareNextPlayback() }
                        } else if model.stopAfterQueueID == model.currentQueueID {
                            model.stopAfterQueueID = nil; model.prepareNextPlayback()
                        }
                    }
                )) {
                    Text("Stop after current track").font(.system(size: 11))
                }
                .disabled(model.currentQueueID == nil)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { model.refreshAudioOutputDevices() }
    }

    private func formatSpeed(_ rate: Double) -> String {
        if abs(rate - rate.rounded()) < 0.01 { return "\(Int(rate.rounded()))×" }
        let hundredths = Int((rate * 100).rounded())
        if hundredths % 10 == 0 { return String(format: "%.1f×", rate) }
        return String(format: "%.2f×", rate)
    }
}

struct EqualizerSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var presetNameDraft = ""
    @State private var showsSavePrompt = false

    private var builtInPresets: [AudioEqualizerPreset] { AudioEqualizerState.builtInPresets() }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("10-Band Equalizer").font(.title2.weight(.semibold))
                Spacer()
                Toggle("Enabled", isOn: $model.settings.equalizer.isEnabled)
                    .toggleStyle(.switch)
            }

            HStack(spacing: 10) {
                Picker("Preset", selection: Binding(
                    get: { model.settings.equalizer.presetName },
                    set: { name in
                        if let preset = model.allEqualizerPresets.first(where: { $0.name == name }) {
                            model.settings.equalizer.apply(preset)
                        }
                    }
                )) {
                    if !model.allEqualizerPresets.contains(where: { $0.name == model.settings.equalizer.presetName }) {
                        Text(model.settings.equalizer.presetName).tag(model.settings.equalizer.presetName)
                    }
                    Section("Built-in") {
                        ForEach(builtInPresets) { Text($0.name).tag($0.name) }
                    }
                    if !model.settings.customEqualizerPresets.isEmpty {
                        Section("Custom") {
                            ForEach(model.settings.customEqualizerPresets) { Text($0.name).tag($0.name) }
                        }
                    }
                }
                .frame(width: 210)

                Button("Save Preset…") {
                    presetNameDraft = ""
                    showsSavePrompt = true
                }
                if model.settings.customEqualizerPresets.contains(where: { $0.name == model.settings.equalizer.presetName }) {
                    Button("Delete", role: .destructive) {
                        model.deleteCustomEqualizerPreset(named: model.settings.equalizer.presetName)
                    }
                }
                Spacer()
                Button("Reset") {
                    model.settings.equalizer.reset()
                }
            }

            // Preamp + 10 frequency bands
            HStack(alignment: .bottom, spacing: 10) {
                EqualizerBandSlider(
                    label: "Preamp",
                    value: Binding(
                        get: { Double(model.settings.equalizer.preamp) },
                        set: {
                            model.settings.equalizer.preamp = Float($0)
                            model.settings.equalizer.presetName = "Custom"
                        }
                    )
                )
                Divider().frame(height: 175)
                ForEach(0..<10, id: \.self) { index in
                    EqualizerBandSlider(
                        label: AudioEqualizerState.bandLabels[index],
                        value: Binding(
                            get: { Double(model.settings.equalizer.bands[index]) },
                            set: {
                                model.settings.equalizer.bands[index] = Float($0)
                                model.settings.equalizer.presetName = "Custom"
                            }
                        )
                    )
                }
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
            .disabled(!model.settings.equalizer.isEnabled)
            .opacity(model.settings.equalizer.isEnabled ? 1 : 0.55)

            HStack {
                Text("Range: −20 dB to +20 dB · Applied live through libVLC.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 640)
        .alert("Save Equalizer Preset", isPresented: $showsSavePrompt) {
            TextField("Preset name", text: $presetNameDraft)
            Button("Save") { model.saveCustomEqualizerPreset(named: presetNameDraft) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Save the current preamp and 10-band curve as a reusable preset.")
        }
    }
}

private struct EqualizerBandSlider: View {
    let label: String
    @Binding var value: Double

    var body: some View {
        VStack(spacing: 6) {
            Text(String(format: "%+.0f", value))
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34)
            VerticalSlider(value: $value, range: -20...20)
                .frame(width: 28, height: 136)
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct VerticalSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>

    func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.isVertical = true
        slider.controlSize = .small
        slider.isContinuous = true
        slider.numberOfTickMarks = 5
        slider.allowsTickMarkValuesOnly = false
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.value = $value
        if abs(slider.doubleValue - value) > 0.01 { slider.doubleValue = value }
    }

    final class Coordinator: NSObject {
        var value: Binding<Double>
        init(value: Binding<Double>) { self.value = value }
        @objc func changed(_ sender: NSSlider) { value.wrappedValue = sender.doubleValue }
    }
}

/// Native macOS AirPlay route picker for streaming directly to HomePod, Apple TV, and AirPlay 2 speakers.
struct AirPlayRoutePickerButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        picker.setRoutePickerButtonColor(.secondaryLabelColor, for: .normal)
        picker.setRoutePickerButtonColor(.controlAccentColor, for: .active)
        return picker
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}
