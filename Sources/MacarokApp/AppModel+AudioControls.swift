import Foundation
import MacarokAudio
import MacarokCore

enum SleepTimerMode: Equatable, Hashable, Sendable {
    case off
    case minutes(Int)
    case endOfTrack
    case endOfAlbum

    var title: String {
        switch self {
        case .off: "Off"
        case .minutes(let m): "\(m) minutes"
        case .endOfTrack: "End of Current Track"
        case .endOfAlbum: "End of Current Album"
        }
    }

    var shortLabel: String {
        switch self {
        case .off: ""
        case .minutes(let m): "\(m)m"
        case .endOfTrack: "Track"
        case .endOfAlbum: "Album"
        }
    }

    var isActive: Bool { self != .off }
}

extension AppModel {
    static let playbackSpeedPresets: [Double] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5]

    func isSpokenWordTrack(_ track: TrackRecord?) -> Bool {
        guard let track, let source = sourcesByID[track.sourceID] else { return false }
        return source.kind.isPodcast || source.archiveCollection == .librivox
    }

    var currentIsSpokenWord: Bool { isSpokenWordTrack(currentTrack) }

    var activePlaybackRate: Double {
        get {
            if currentIsRadio { return 1.0 }
            return currentIsSpokenWord ? settings.spokenPlaybackRate : settings.musicPlaybackRate
        }
        set {
            let clamped = min(3.0, max(0.5, newValue.isFinite ? newValue : 1.0))
            if currentIsSpokenWord { settings.spokenPlaybackRate = clamped }
            else { settings.musicPlaybackRate = clamped }
            applyPlaybackRateForCurrentTrack()
        }
    }

    var activePlaybackRateCategoryTitle: String {
        currentIsSpokenWord ? "Podcast & Audiobook Speed" : "Music Speed"
    }

    func applyAudioSettingsToPlayer() {
        player.volume = settings.volume
        player.replayGainMode = settings.replayGainMode
        player.replayGainPreamp = settings.replayGainPreamp
        player.equalizerState = settings.equalizer
        player.audioOutputDeviceUID = settings.audioOutputDeviceUID
        applyPlaybackRateForCurrentTrack()
    }

    func applyPlaybackRateForCurrentTrack() {
        player.playbackRate = currentIsRadio ? 1.0 : activePlaybackRate
    }

    func refreshAudioOutputDevices() {
        availableAudioOutputDevices = AudioOutputDevices.list()
    }

    func selectAudioOutputDevice(_ uid: String?) {
        guard settings.audioOutputDeviceUID != uid else { return }
        settings.audioOutputDeviceUID = uid
        player.audioOutputDeviceUID = uid
        prepareNextPlayback()
        if let id = currentQueueID, [.playing, .opening, .buffering].contains(player.state) {
            let position = currentIsRadio ? 0 : player.heardPosition
            if !currentIsRadio { restorePosition = position }
            playQueueItem(id, origin: .resumption)
        }
    }

    var selectedAudioOutputDeviceName: String {
        guard let uid = settings.audioOutputDeviceUID else { return "System Default" }
        return availableAudioOutputDevices.first(where: { $0.id == uid })?.name ?? "System Default"
    }

    // MARK: - Equalizer presets

    var allEqualizerPresets: [AudioEqualizerPreset] {
        AudioEqualizerState.builtInPresets() + settings.customEqualizerPresets
    }

    func saveCustomEqualizerPreset(named rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let preset = AudioEqualizerPreset(name: name, preamp: settings.equalizer.preamp, bands: settings.equalizer.bands, isCustom: true)
        settings.customEqualizerPresets.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        settings.customEqualizerPresets.append(preset)
        settings.customEqualizerPresets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        settings.equalizer.presetName = name
    }

    func deleteCustomEqualizerPreset(named name: String) {
        settings.customEqualizerPresets.removeAll { $0.name == name }
        if settings.equalizer.presetName == name {
            settings.equalizer.presetName = "Custom"
        }
    }

    // MARK: - Stop After Current Track & Sleep Timer

    func toggleStopAfterTrack(_ queueID: UUID) {
        if stopAfterQueueID == queueID {
            stopAfterQueueID = nil
            status = "Stop after track cancelled."
        } else {
            stopAfterQueueID = queueID
            if let item = queue.first(where: { $0.id == queueID }) {
                status = "Will stop after “\(item.track.title)”."
            }
        }
        prepareNextPlayback()
    }

    func toggleStopAfterCurrentTrack() {
        guard let id = currentQueueID else { return }
        toggleStopAfterTrack(id)
    }

    func setSleepTimer(_ mode: SleepTimerMode) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerMode = mode
        sleepTimerEndsAt = nil
        sleepTimerRemaining = nil

        switch mode {
        case .off:
            status = "Sleep timer off."
        case .endOfTrack:
            status = "Sleep timer: stop after current track."
        case .endOfAlbum:
            status = "Sleep timer: stop after current album."
        case .minutes(let minutes):
            let seconds = TimeInterval(max(1, minutes) * 60)
            let endsAt = Date().addingTimeInterval(seconds)
            sleepTimerEndsAt = endsAt
            sleepTimerRemaining = seconds
            status = "Sleep timer set for \(minutes) minutes."
            sleepTimerTask = Task { @MainActor [weak self] in
                while let self, !Task.isCancelled {
                    guard let target = self.sleepTimerEndsAt else { return }
                    let remaining = target.timeIntervalSinceNow
                    if remaining <= 0 {
                        self.triggerSleepTimerExpiration()
                        return
                    }
                    self.sleepTimerRemaining = remaining
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        prepareNextPlayback()
    }

    func cancelSleepTimer() {
        setSleepTimer(.off)
    }

    func triggerSleepTimerExpiration() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerMode = .off
        sleepTimerEndsAt = nil
        sleepTimerRemaining = nil
        stopAfterQueueID = nil
        if [.playing, .opening, .buffering].contains(player.state) || playbackIntentQueueID != nil {
            stopPlayback(clearCurrent: false)
        }
        status = "Sleep timer finished."
        updateNowPlaying()
    }

    /// True if playback must halt at the end of the currently playing track rather than advancing.
    func shouldStopAfterCurrentTrack(nextIndex: Int?) -> Bool {
        if let currentQueueID, stopAfterQueueID == currentQueueID { return true }
        switch sleepTimerMode {
        case .off, .minutes:
            return false
        case .endOfTrack:
            return true
        case .endOfAlbum:
            guard let current = currentTrack else { return true }
            guard let nextIndex, queue.indices.contains(nextIndex) else { return true }
            let next = queue[nextIndex].track
            return next.sourceID != current.sourceID || next.albumID != current.albumID
        }
    }

    /// Consumes a one-shot stop-after-track or end-of-track/album sleep timer when a track completes.
    func consumeAutomaticStopAfterTrack(nextIndex: Int?) -> Bool {
        guard shouldStopAfterCurrentTrack(nextIndex: nextIndex) else { return false }
        let wasSleep = sleepTimerMode == .endOfTrack || sleepTimerMode == .endOfAlbum
        if stopAfterQueueID == currentQueueID { stopAfterQueueID = nil }
        if wasSleep {
            sleepTimerTask?.cancel()
            sleepTimerTask = nil
            sleepTimerMode = .off
            sleepTimerEndsAt = nil
            sleepTimerRemaining = nil
        }
        stopPlayback(clearCurrent: false)
        status = wasSleep ? "Sleep timer finished." : "Stopped after track."
        saveQueue()
        updateNowPlaying()
        return true
    }

    var sleepTimerBadgeText: String? {
        switch sleepTimerMode {
        case .off: return nil
        case .endOfTrack: return "Track"
        case .endOfAlbum: return "Album"
        case .minutes:
            guard let remaining = sleepTimerRemaining else { return nil }
            return max(0, remaining).playbackTime
        }
    }

    // MARK: - Voice Assistant Auto-Ducking

    /// Smoothly lowers playback volume while the AI voice microphone is active,
    /// without mutating `settings.volume` so the user's preferred level is always preserved.
    func beginVoiceDucking(factor: Double) {
        let clampedFactor = min(max(factor, 0.0), 0.9)
        let target = settings.volume * clampedFactor
        let start = player.volume
        isVoiceDucked = true
        voiceDuckingTask?.cancel()
        if abs(start - target) < 0.01 {
            player.volume = target
            return
        }
        voiceDuckingTask = Task { @MainActor [weak self] in
            let steps = 8
            for step in 1...steps {
                if Task.isCancelled { return }
                guard let self else { return }
                let t = Double(step) / Double(steps)
                self.player.volume = start + (target - start) * t
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    /// Smoothly restores playback volume to `settings.volume` after voice dictation ends.
    func endVoiceDucking() {
        guard isVoiceDucked else { return }
        isVoiceDucked = false
        voiceDuckingTask?.cancel()
        let start = player.volume
        let target = settings.volume
        if abs(start - target) < 0.01 {
            player.volume = target
            return
        }
        voiceDuckingTask = Task { @MainActor [weak self] in
            let steps = 10
            for step in 1...steps {
                if Task.isCancelled { return }
                guard let self else { return }
                let t = Double(step) / Double(steps)
                self.player.volume = start + (target - start) * t
                try? await Task.sleep(for: .milliseconds(25))
            }
            self?.player.volume = target
        }
    }

    func adjustVolume(by delta: Double) {
        let updated = min(1.0, max(0.0, settings.volume + delta))
        if updated > 0.001 { volumeBeforeMute = updated }
        settings.volume = updated
    }

    func toggleMute() {
        if settings.volume > 0.001 {
            volumeBeforeMute = settings.volume
            settings.volume = 0
        } else {
            settings.volume = max(0.15, min(1.0, volumeBeforeMute))
        }
    }
}
