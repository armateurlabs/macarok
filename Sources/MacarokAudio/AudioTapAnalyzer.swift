import Accelerate
import CoreAudio
import Foundation
import os

public enum AudioTapStatus: Equatable, Sendable {
    case idle
    case waitingForPlayback
    case active
    case permissionRequired
    case unavailable(String)

    public var isLive: Bool {
        if case .active = self { return true }
        return false
    }

    public var shortLabel: String {
        switch self {
        case .idle: "Idle"
        case .waitingForPlayback: "Waiting for audio…"
        case .active: "Live Audio"
        case .permissionRequired: "Audio Permission Needed"
        case .unavailable: "Fallback Mode"
        }
    }
}

public struct AudioVisualizationFrame: Sendable {
    public var spectrum: [Float]          // 64 log-spaced bands in 0...1
    public var leftWaveform: [Float]      // 512 samples in -1...1
    public var rightWaveform: [Float]     // 512 samples in -1...1
    public var bass: Float                // 0...1
    public var mid: Float                 // 0...1
    public var treble: Float              // 0...1
    public var rms: Float                 // 0...1
    public var peakLeft: Float            // 0...1
    public var peakRight: Float           // 0...1
    public var beat: Float                // 0...1 transient beat energy
    public var isLiveAudio: Bool

    public init(
        spectrum: [Float],
        leftWaveform: [Float],
        rightWaveform: [Float],
        bass: Float,
        mid: Float,
        treble: Float,
        rms: Float,
        peakLeft: Float,
        peakRight: Float,
        beat: Float,
        isLiveAudio: Bool
    ) {
        self.spectrum = spectrum
        self.leftWaveform = leftWaveform
        self.rightWaveform = rightWaveform
        self.bass = bass
        self.mid = mid
        self.treble = treble
        self.rms = rms
        self.peakLeft = peakLeft
        self.peakRight = peakRight
        self.beat = beat
        self.isLiveAudio = isLiveAudio
    }

    /// True once every band, peak and beat has decayed below what any visualizer can draw.
    public var isSilent: Bool {
        rms < 0.001 && peakLeft < 0.002 && peakRight < 0.002 && beat < 0.002 && !spectrum.contains { $0 >= 0.002 }
    }

    public static let silent = AudioVisualizationFrame(
        spectrum: Array(repeating: 0, count: 64),
        leftWaveform: Array(repeating: 0, count: 512),
        rightWaveform: Array(repeating: 0, count: 512),
        bass: 0, mid: 0, treble: 0, rms: 0, peakLeft: 0, peakRight: 0, beat: 0,
        isLiveAudio: false
    )

    /// Encodes 512 stereo waveform samples as 8-bit unsigned PCM centered at 128 for Butterchurn/WebAudio AnalyserNode.
    public func encodedStereoBase64() -> (left: String, right: String) {
        let count = min(leftWaveform.count, rightWaveform.count)
        var lBytes = [UInt8](repeating: 128, count: count)
        var rBytes = [UInt8](repeating: 128, count: count)
        for i in 0..<count {
            let l = Int((max(-1, min(1, leftWaveform[i])) * 127.0 + 128.0).rounded())
            let r = Int((max(-1, min(1, rightWaveform[i])) * 127.0 + 128.0).rounded())
            lBytes[i] = UInt8(clamping: l)
            rBytes[i] = UInt8(clamping: r)
        }
        return (Data(lBytes).base64EncodedString(), Data(rBytes).base64EncodedString())
    }
}

/// Captures only Macarok's own audio output via macOS 14.2+ Core Audio Process Tap and performs
/// real-time 1024-point vDSP FFT analysis. Falls back gracefully if permission is not yet granted.
public final class AudioTapAnalyzer: @unchecked Sendable {
    private static let ringCapacity = 2048
    private static let fftLength = 1024
    private static let bandCount = 64

    private let lock = OSAllocatedUnfairLock()
    private var leftRing = [Float](repeating: 0, count: ringCapacity)
    private var rightRing = [Float](repeating: 0, count: ringCapacity)
    private var writeIndex = 0
    private var totalWrittenFrames: UInt64 = 0
    private var lastNonZeroTimestamp: TimeInterval = 0
    private var tapStartedTimestamp: TimeInterval = 0
    private var sampleRate: Double = 44_100

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "com.armateurlabs.Macarok.audio-tap", qos: .userInteractive)

    private let fftSetup: FFTSetup?
    private let hannWindow: [Float]
    private var smoothedBands = [Float](repeating: 0, count: bandCount)
    private var smoothedPeakL: Float = 0
    private var smoothedPeakR: Float = 0
    private var avgBass: Float = 0.05
    private var beatEnvelope: Float = 0

    public private(set) var status: AudioTapStatus = .idle

    public init() {
        let log2n = vDSP_Length(log2(Double(Self.fftLength)))
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        var window = [Float](repeating: 0, count: Self.fftLength)
        vDSP_hann_window(&window, vDSP_Length(Self.fftLength), Int32(vDSP_HANN_NORM))
        self.hannWindow = window
    }

    deinit {
        stop()
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
        }
    }

    /// Attempts to start a Core Audio Process Tap targeting strictly Macarok's own PID.
    @discardableResult
    public func start() -> AudioTapStatus {
        guard #available(macOS 14.2, *) else {
            status = .unavailable("Core Audio Process Tap requires macOS 14.2 or later.")
            return status
        }
        if case .active = status, ioProcID != nil {
            return status
        }
        stop()

        guard let processObjectID = Self.translateCurrentPIDToProcessObject() else {
            status = .waitingForPlayback
            return status
        }

        let tapDescription = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        tapDescription.name = "Macarok Visualizer Tap"
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .unmuted

        var createdTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
        guard tapStatus == noErr, createdTapID != AudioObjectID(kAudioObjectUnknown) else {
            status = Self.classifyTapError(tapStatus)
            return status
        }
        self.tapID = createdTapID

        // Query tap stream format so we know the sample rate.
        var format = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(createdTapID, &formatAddress, 0, nil, &formatSize, &format) == noErr,
           format.mSampleRate.isFinite, format.mSampleRate >= 8000 {
            let detectedRate = format.mSampleRate
            lock.withLock { self.sampleRate = detectedRate }
        }

        let aggregateUID = "com.armateurlabs.Macarok.visualizer-tap.\(UUID().uuidString)"
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Macarok Visualizer Aggregate",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]

        var createdAggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &createdAggregateID)
        guard aggStatus == noErr, createdAggregateID != AudioObjectID(kAudioObjectUnknown) else {
            teardownTapOnly()
            status = Self.classifyTapError(aggStatus)
            return status
        }
        self.aggregateDeviceID = createdAggregateID

        var procID: AudioDeviceIOProcID?
        let createIOStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, createdAggregateID, ioQueue) { [weak self] _, inInputData, _, _, _ in
            self?.ingestAudioBufferList(inInputData)
        }
        guard createIOStatus == noErr, let procID else {
            stop()
            status = Self.classifyTapError(createIOStatus)
            return status
        }
        self.ioProcID = procID

        let startStatus = AudioDeviceStart(createdAggregateID, procID)
        guard startStatus == noErr else {
            stop()
            status = Self.classifyTapError(startStatus)
            return status
        }

        lock.withLock {
            self.tapStartedTimestamp = ProcessInfo.processInfo.systemUptime
            self.lastNonZeroTimestamp = 0
            self.totalWrittenFrames = 0
        }
        status = .active
        return status
    }

    public func stop() {
        if aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            if let procID = ioProcID {
                _ = AudioDeviceStop(aggregateDeviceID, procID)
                _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, procID)
                ioProcID = nil
            }
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }
        teardownTapOnly()
        lock.withLock {
            leftRing = [Float](repeating: 0, count: Self.ringCapacity)
            rightRing = [Float](repeating: 0, count: Self.ringCapacity)
            writeIndex = 0
            totalWrittenFrames = 0
        }
        status = .idle
    }

    private func teardownTapOnly() {
        if #available(macOS 14.2, *), tapID != AudioObjectID(kAudioObjectUnknown) {
            _ = AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private static func translateCurrentPIDToProcessObject() -> AudioObjectID? {
        var pid = getpid()
        var processObjectID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let err = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &processObjectID
        )
        guard err == noErr, processObjectID != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return processObjectID
    }

    private static func classifyTapError(_ code: OSStatus) -> AudioTapStatus {
        // macOS TCC returns -66748 / kAudioHardwareIllegalOperationError when System Audio Recording is not granted.
        if code == -66748 || code == kAudioHardwareIllegalOperationError || code == kAudioHardwareNotRunningError {
            return .permissionRequired
        }
        return .unavailable("Core Audio error (\(code))")
    }

    /// Real-time audio callback: copies incoming Float32 stereo/mono samples into the ring buffer without heap allocation.
    private func ingestAudioBufferList(_ bufferListPtr: UnsafePointer<AudioBufferList>) {
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferListPtr))
        guard !abl.isEmpty else { return }

        let nowUptime = ProcessInfo.processInfo.systemUptime

        lock.withLock {
            var maxAbs: Float = 0
            if abl.count >= 2,
               let lRaw = abl[0].mData?.assumingMemoryBound(to: Float.self),
               let rRaw = abl[1].mData?.assumingMemoryBound(to: Float.self) {
                // Non-interleaved stereo
                let frames = min(Int(abl[0].mDataByteSize), Int(abl[1].mDataByteSize)) / MemoryLayout<Float>.size
                guard frames > 0 else { return }
                var idx = writeIndex
                let cap = Self.ringCapacity
                for i in 0..<frames {
                    let l = lRaw[i]
                    let r = rRaw[i]
                    leftRing[idx] = l
                    rightRing[idx] = r
                    let a = max(abs(l), abs(r))
                    if a > maxAbs { maxAbs = a }
                    idx = (idx + 1) % cap
                }
                writeIndex = idx
                totalWrittenFrames &+= UInt64(frames)
            } else if let raw = abl[0].mData?.assumingMemoryBound(to: Float.self) {
                let channels = max(1, Int(abl[0].mNumberChannels))
                let totalSamples = Int(abl[0].mDataByteSize) / MemoryLayout<Float>.size
                let frames = totalSamples / channels
                guard frames > 0 else { return }
                var idx = writeIndex
                let cap = Self.ringCapacity
                if channels >= 2 {
                    // Interleaved stereo
                    for i in 0..<frames {
                        let l = raw[i * channels]
                        let r = raw[i * channels + 1]
                        leftRing[idx] = l
                        rightRing[idx] = r
                        let a = max(abs(l), abs(r))
                        if a > maxAbs { maxAbs = a }
                        idx = (idx + 1) % cap
                    }
                } else {
                    // Mono
                    for i in 0..<frames {
                        let m = raw[i]
                        leftRing[idx] = m
                        rightRing[idx] = m
                        let a = abs(m)
                        if a > maxAbs { maxAbs = a }
                        idx = (idx + 1) % cap
                    }
                }
                writeIndex = idx
                totalWrittenFrames &+= UInt64(frames)
            }

            if maxAbs > 0.000_05 {
                lastNonZeroTimestamp = nowUptime
            }
        }
    }

    /// Reads the latest audio analysis frame (60 FPS safe). If live audio is not active yet or macOS
    /// is delivering zeroed frames due to missing System Audio Recording permission while playing,
    /// returns a smooth reactive fallback so visuals remain fluid and responsive.
    public func nextFrame(isPlaying: Bool, sensitivity: Float = 1.0, time: TimeInterval) -> AudioVisualizationFrame {
        let clampedSensitivity = max(0.3, min(2.5, sensitivity))
        let nowUptime = ProcessInfo.processInfo.systemUptime

        let snapshot: (left: [Float], right: [Float], hasLive: Bool, elapsed: TimeInterval, sr: Double) = lock.withLock {
            var leftBuf = [Float](repeating: 0, count: Self.fftLength)
            var rightBuf = [Float](repeating: 0, count: Self.fftLength)
            let elapsed = tapStartedTimestamp > 0 ? (nowUptime - tapStartedTimestamp) : 0
            let hasLive = (lastNonZeroTimestamp > 0) && ((nowUptime - lastNonZeroTimestamp) < 1.5)
            let cap = Self.ringCapacity
            let start = (writeIndex - Self.fftLength + cap) % cap
            for i in 0..<Self.fftLength {
                let pos = (start + i) % cap
                leftBuf[i] = leftRing[pos]
                rightBuf[i] = rightRing[pos]
            }
            return (leftBuf, rightBuf, hasLive, elapsed, sampleRate)
        }

        // Detect silent zero-filled tap caused by denied System Audio Recording permission while audio is playing.
        if case .active = status, isPlaying, !snapshot.hasLive, snapshot.elapsed > 3.0 {
            status = .permissionRequired
        }

        if snapshot.hasLive {
            return analyzePCM(left: snapshot.left, right: snapshot.right, sampleRate: snapshot.sr, sensitivity: clampedSensitivity, isLive: true)
        }

        if isPlaying {
            let (simL, simR) = Self.synthesizeReactivePCM(count: Self.fftLength, time: time, sensitivity: clampedSensitivity)
            return analyzePCM(left: simL, right: simR, sampleRate: 44_100, sensitivity: 1.0, isLive: false)
        }

        // Decay gracefully to silence when paused/stopped.
        for i in 0..<Self.bandCount {
            smoothedBands[i] *= 0.84
        }
        smoothedPeakL *= 0.84
        smoothedPeakR *= 0.84
        beatEnvelope *= 0.82
        return AudioVisualizationFrame(
            spectrum: smoothedBands,
            leftWaveform: [Float](repeating: 0, count: 512),
            rightWaveform: [Float](repeating: 0, count: 512),
            bass: smoothedBands.prefix(6).reduce(0, +) / 6,
            mid: smoothedBands.dropFirst(6).prefix(20).reduce(0, +) / 20,
            treble: smoothedBands.dropFirst(26).reduce(0, +) / 38,
            rms: 0,
            peakLeft: smoothedPeakL,
            peakRight: smoothedPeakR,
            beat: beatEnvelope,
            isLiveAudio: false
        )
    }

    private func analyzePCM(
        left: [Float],
        right: [Float],
        sampleRate: Double,
        sensitivity: Float,
        isLive: Bool
    ) -> AudioVisualizationFrame {
        let n = Self.fftLength
        var mono = [Float](repeating: 0, count: n)
        var peakL: Float = 0
        var peakR: Float = 0
        var sumSq: Float = 0

        for i in 0..<n {
            let l = max(-1, min(1, left[i] * sensitivity))
            let r = max(-1, min(1, right[i] * sensitivity))
            let m = 0.5 * (l + r)
            mono[i] = m
            let al = abs(l)
            let ar = abs(r)
            if al > peakL { peakL = al }
            if ar > peakR { peakR = ar }
            sumSq += m * m
        }

        let rms = min(1, sqrt(sumSq / Float(n)) * 1.8)
        smoothedPeakL = peakL > smoothedPeakL ? peakL : (smoothedPeakL * 0.88 + peakL * 0.12)
        smoothedPeakR = peakR > smoothedPeakR ? peakR : (smoothedPeakR * 0.88 + peakR * 0.12)

        // Compute real 1024-point FFT via Accelerate vDSP.
        var magnitudes = [Float](repeating: 0, count: n / 2)
        if let fftSetup {
            var windowed = [Float](repeating: 0, count: n)
            vDSP_vmul(mono, 1, hannWindow, 1, &windowed, 1, vDSP_Length(n))

            var real = [Float](repeating: 0, count: n / 2)
            var imag = [Float](repeating: 0, count: n / 2)
            real.withUnsafeMutableBufferPointer { realBuf in
                imag.withUnsafeMutableBufferPointer { imagBuf in
                    var split = DSPSplitComplex(realp: realBuf.baseAddress!, imagp: imagBuf.baseAddress!)
                    windowed.withUnsafeBufferPointer { winBuf in
                        winBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { complexPtr in
                            vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(n / 2))
                        }
                    }
                    let log2n = vDSP_Length(log2(Double(n)))
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(n / 2))
                }
            }
        }

        // Map FFT bins logarithmically from ~35 Hz to ~18 kHz into 64 perceptual bands.
        let minFreq = 35.0
        let maxFreq = min(18_000.0, sampleRate * 0.45)
        let binHz = sampleRate / Double(n)
        let halfN = n / 2

        for band in 0..<Self.bandCount {
            let f0 = minFreq * pow(maxFreq / minFreq, Double(band) / Double(Self.bandCount))
            let f1 = minFreq * pow(maxFreq / minFreq, Double(band + 1) / Double(Self.bandCount))
            let b0 = max(1, min(halfN - 1, Int(floor(f0 / binHz))))
            let b1 = max(b0, min(halfN - 1, Int(ceil(f1 / binHz))))
            var sum: Float = 0
            for b in b0...b1 { sum += magnitudes[b] }
            let avgPower = sum / Float(b1 - b0 + 1)
            let db = 10.0 * log10(max(avgPower, 1e-10))
            // Perceptual tilt (+ slight boost on higher frequencies so treble dances nicely like Winamp).
            let tilt = Float(band) / Float(Self.bandCount) * 8.0
            let normalized = max(0, min(1, (db + 46.0 + tilt) / 56.0))
            let prev = smoothedBands[band]
            smoothedBands[band] = normalized > prev
                ? (prev * 0.35 + normalized * 0.65)
                : (prev * 0.82 + normalized * 0.18)
        }

        let bass = smoothedBands[0..<6].reduce(0, +) / 6.0
        let mid = smoothedBands[6..<28].reduce(0, +) / 22.0
        let treble = smoothedBands[28..<64].reduce(0, +) / 36.0

        avgBass = avgBass * 0.94 + bass * 0.06
        let instantBeat = max(0, min(1, (bass - avgBass * 1.15) * 3.8))
        beatEnvelope = instantBeat > beatEnvelope ? instantBeat : beatEnvelope * 0.86

        // Downsample 1024 -> 512 waveform points for display and Butterchurn.
        var wfL = [Float](repeating: 0, count: 512)
        var wfR = [Float](repeating: 0, count: 512)
        for i in 0..<512 {
            wfL[i] = max(-1, min(1, left[i * 2] * sensitivity))
            wfR[i] = max(-1, min(1, right[i * 2] * sensitivity))
        }

        return AudioVisualizationFrame(
            spectrum: smoothedBands,
            leftWaveform: wfL,
            rightWaveform: wfR,
            bass: bass,
            mid: mid,
            treble: treble,
            rms: rms,
            peakLeft: smoothedPeakL,
            peakRight: smoothedPeakR,
            beat: beatEnvelope,
            isLiveAudio: isLive
        )
    }

    /// Musical reactive waveform used only when playing before Core Audio Process Tap permission is granted.
    private static func synthesizeReactivePCM(count: Int, time: TimeInterval, sensitivity: Float) -> ([Float], [Float]) {
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        let beatPhase = time * 2.05 * .pi
        let kick = Float(pow(max(0, sin(beatPhase)), 4))
        let sway = Float(0.65 + 0.35 * sin(time * 0.7))
        let gain = min(1.0, 0.55 * sensitivity * sway)

        for i in 0..<count {
            let t = Double(i) / 44_100.0 + time
            let sub = Float(sin(2 * .pi * 62.0 * t)) * (0.35 + 0.55 * kick)
            let mid1 = Float(sin(2 * .pi * (240.0 + 90.0 * sin(time * 0.5)) * t)) * 0.25
            let mid2 = Float(sin(2 * .pi * (620.0 + 180.0 * cos(time * 0.8)) * t)) * 0.18
            let hi = Float(sin(2 * .pi * (2600.0 + 900.0 * sin(time * 1.3)) * t)) * 0.10
            let stereoOffset = Float(sin(2 * .pi * 340.0 * t + 0.7)) * 0.12
            left[i] = max(-1, min(1, (sub + mid1 + mid2 + hi + stereoOffset) * gain))
            right[i] = max(-1, min(1, (sub + mid1 + mid2 + hi - stereoOffset) * gain))
        }
        return (left, right)
    }
}
