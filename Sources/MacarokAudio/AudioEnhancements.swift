import CoreAudio
import Foundation
import VLCKit

public enum ReplayGainMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case off
    case track
    case album

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: "Off"
        case .track: "Track"
        case .album: "Album"
        }
    }

    var vlcOption: String {
        switch self {
        case .off: "none"
        case .track: "track"
        case .album: "album"
        }
    }
}

public struct AudioEqualizerPreset: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let preamp: Float
    public let bands: [Float]
    public let isCustom: Bool

    public init(name: String, preamp: Float, bands: [Float], isCustom: Bool = false) {
        self.name = name
        self.preamp = Self.clamp(preamp)
        let padded = (bands + Array(repeating: Float(0), count: max(0, 10 - bands.count))).prefix(10)
        self.bands = padded.map(Self.clamp)
        self.isCustom = isCustom
    }

    public static func clamp(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return min(20, max(-20, value))
    }
}

public struct AudioEqualizerState: Codable, Equatable, Hashable, Sendable {
    public static let frequencies: [Int] = [60, 170, 310, 600, 1_000, 3_000, 6_000, 12_000, 14_000, 16_000]
    public static let bandLabels: [String] = ["60", "170", "310", "600", "1k", "3k", "6k", "12k", "14k", "16k"]

    public var isEnabled: Bool
    public var presetName: String
    public var preamp: Float
    public var bands: [Float]

    public init(isEnabled: Bool = false, presetName: String = "Flat", preamp: Float = 0, bands: [Float] = Array(repeating: 0, count: 10)) {
        self.isEnabled = isEnabled
        self.presetName = presetName
        self.preamp = AudioEqualizerPreset.clamp(preamp)
        let padded = (bands + Array(repeating: Float(0), count: max(0, 10 - bands.count))).prefix(10)
        self.bands = padded.map(AudioEqualizerPreset.clamp)
    }

    public mutating func apply(_ preset: AudioEqualizerPreset) {
        presetName = preset.name
        preamp = preset.preamp
        bands = preset.bands
    }

    public mutating func reset() {
        presetName = "Flat"
        preamp = 0
        bands = Array(repeating: 0, count: 10)
    }

    func makeVLCEqualizer() -> VLCAudioEqualizer {
        let eq = VLCAudioEqualizer()
        eq.preAmplification = AudioEqualizerPreset.clamp(preamp)
        let vlcBands = eq.bands
        for (index, band) in vlcBands.enumerated() where index < bands.count {
            band.amplification = AudioEqualizerPreset.clamp(bands[index])
        }
        return eq
    }

    public static func builtInPresets() -> [AudioEqualizerPreset] {
        let presets = VLCAudioEqualizer.presets
        guard !presets.isEmpty else {
            return [AudioEqualizerPreset(name: "Flat", preamp: 0, bands: Array(repeating: 0, count: 10))]
        }
        return presets.map { preset in
            let eq = VLCAudioEqualizer(preset: preset)
            let values = eq.bands.prefix(10).map(\.amplification)
            return AudioEqualizerPreset(name: preset.name, preamp: eq.preAmplification, bands: values, isCustom: false)
        }
    }
}

public struct AudioOutputDevice: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let coreAudioID: UInt32
    public let name: String
    public let isDefault: Bool

    public init(id: String, coreAudioID: UInt32, name: String, isDefault: Bool) {
        self.id = id
        self.coreAudioID = coreAudioID
        self.name = name
        self.isDefault = isDefault
    }
}

public enum AudioOutputDevices {
    public static func list() -> [AudioOutputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return [] }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &ids) == noErr else {
            return []
        }

        let defaultID = defaultOutputDeviceID()
        var devices: [AudioOutputDevice] = []
        for id in ids {
            guard outputChannelCount(for: id) > 0,
                  let uid = stringProperty(kAudioDevicePropertyDeviceUID, for: id), !uid.isEmpty,
                  let name = stringProperty(kAudioDevicePropertyDeviceNameCFString, for: id), !name.isEmpty else {
                continue
            }
            devices.append(AudioOutputDevice(id: uid, coreAudioID: id, name: name, isDefault: id == defaultID))
        }
        return devices.sorted {
            if $0.isDefault != $1.isDefault { return $0.isDefault }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public static func coreAudioID(forUID uid: String) -> UInt32? {
        list().first(where: { $0.id == uid })?.coreAudioID
    }

    private static func defaultOutputDeviceID() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr else {
            return 0
        }
        return deviceID
    }

    private static func outputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let rawPointer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPointer.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, rawPointer) == noErr else { return 0 }
        let bufferList = UnsafeMutableAudioBufferListPointer(rawPointer.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, for deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
              let cfString = value?.takeRetainedValue() else { return nil }
        return cfString as String
    }
}
