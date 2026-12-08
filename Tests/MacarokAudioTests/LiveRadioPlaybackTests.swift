import Foundation
import MacarokAudio
import Network
import XCTest

@MainActor
final class LiveRadioPlaybackTests: XCTestCase {
    func testLiveHLSPlaybackPlaysWithoutSeekingAndPauseClosesTheBroadcastConnection() async throws {
        let segment = silentMP3(frames: 80)
        let playlist = Data("""
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:3
        #EXT-X-MEDIA-SEQUENCE:0
        #EXTINF:2.09,
        /seg-0.mp3
        #EXTINF:2.09,
        /seg-1.mp3
        #EXTINF:2.09,
        /seg-2.mp3
        #EXTINF:2.09,
        /seg-3.mp3
        """.utf8)
        let server = try LocalHLSServer(routes: [
            "/live.m3u8": (contentType: "application/vnd.apple.mpegurl", body: playlist),
            "/seg-0.mp3": (contentType: "audio/mpeg", body: segment),
            "/seg-1.mp3": (contentType: "audio/mpeg", body: segment),
            "/seg-2.mp3": (contentType: "audio/mpeg", body: segment),
            "/seg-3.mp3": (contentType: "audio/mpeg", body: segment)
        ])
        defer { server.stop() }
        let player = VLCPlaybackEngine()
        player.volume = 0
        var completions = 0
        player.onCompletion = { completions += 1 }
        defer { player.stop() }

        player.load(url: server.url("/live.m3u8"), bufferSeconds: 1, live: true)
        try await eventually(player) {
            player.state == .playing && (player.healthSnapshot.playedAudioBuffers ?? 0) > 0
        }
        XCTAssertTrue(server.requestedPaths.contains("/live.m3u8"))
        XCTAssertTrue(server.requestedPaths.contains { $0.hasPrefix("/seg-") })
        XCTAssertFalse(player.isSeekable, "Live HLS radio must stay unseekable even when the playlist window is finite.")
        XCTAssertEqual(player.duration, 0)
        let beforeSeek = player.position
        player.seek(to: 10)
        XCTAssertEqual(player.position, beforeSeek, accuracy: 0.001)

        player.pauseLive()
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.position, 0)
        XCTAssertEqual(player.duration, 0)
        XCTAssertFalse(player.isSeekable)
        XCTAssertEqual(completions, 0)

        player.load(url: server.url("/live.m3u8"), bufferSeconds: 1, live: true)
        try await eventually(player) {
            player.state == .playing && (player.healthSnapshot.playedAudioBuffers ?? 0) > 0
        }
        XCTAssertFalse(player.isSeekable)
        XCTAssertEqual(player.duration, 0)
        XCTAssertEqual(completions, 0)
        XCTAssertNil(player.lastError)
    }

    func testLivePlaybackDisablesFileSeekingAndPauseClosesTheBroadcastConnection() async throws {
        let first = RadioTrackingInputStream(data: wave(seconds: 20))
        let second = RadioTrackingInputStream(data: wave(seconds: 20))
        let player = VLCPlaybackEngine()
        player.volume = 0
        var completions = 0
        player.onCompletion = { completions += 1 }
        defer { player.stop(); first.close(); second.close() }
        player.load(stream: first, bufferSeconds: 1, durationHint: 20, live: true)
        try await eventually(player) { player.state == .playing && player.position > 0.1 }
        XCTAssertFalse(player.isSeekable, "Live mode stays unseekable even when the synthetic WAV exposes file offsets.")
        XCTAssertEqual(player.duration, 0)
        let beforeSeek = player.position
        player.seek(to: 15)
        XCTAssertEqual(player.position, beforeSeek, accuracy: 0.001)
        let previousCloses = first.closeCount
        player.pauseLive()
        XCTAssertGreaterThan(first.closeCount, previousCloses)
        XCTAssertEqual(player.state, .paused)
        XCTAssertEqual(player.position, 0)
        XCTAssertEqual(player.duration, 0)
        XCTAssertFalse(player.isSeekable)
        XCTAssertEqual(completions, 0, "Pausing radio must not advance the queue as if a finite track ended.")

        // Reconnection installs a fresh input. Old VLC stop callbacks must not change the new session.
        player.load(stream: second, bufferSeconds: 1, live: true)
        try await eventually(player) { player.state == .playing && player.position > 0.1 }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(player.state, .playing)
        XCTAssertFalse(player.isSeekable)
        XCTAssertEqual(player.duration, 0)
        XCTAssertEqual(completions, 0)
        XCTAssertNil(player.lastError)
    }

    private func eventually(_ player: VLCPlaybackEngine, _ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while ContinuousClock.now < deadline {
            if condition() { return }
            if player.state == .failed { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Live VLC playback did not reach the expected state: \(player.state), \(player.lastError ?? "no error")")
        throw URLError(.timedOut)
    }

    private func wave(seconds: Int) -> Data {
        let sampleRate = 16_000, byteCount = seconds * sampleRate * 2
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + byteCount)); data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1)); append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(Data("data".utf8)); append(UInt32(byteCount)); data.append(Data(repeating: 0, count: byteCount))
        return data
    }

    private func silentMP3(frames: Int) -> Data {
        // MPEG-1 Layer III, 128 kbps, 44.1 kHz, Stereo, no CRC/padding => 417 bytes/frame (~26.12 ms).
        var frame = Data([0xFF, 0xFB, 0x90, 0x00])
        frame.append(Data(repeating: 0, count: 413))
        var data = Data(capacity: frame.count * frames)
        for _ in 0..<frames { data.append(frame) }
        return data
    }
}

private final class LocalHLSServer: @unchecked Sendable {
    typealias Route = (contentType: String, body: Data)
    private let listener: NWListener
    private let queue = DispatchQueue(label: "MacarokTests.LocalHLSServer")
    private let routes: [String: Route]
    private let lock = NSLock()
    private var paths: [String] = []
    private var port: UInt16 = 0

    init(routes: [String: Route]) throws {
        self.routes = routes
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        var startError: Error?
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error): startError = error; ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        listener.start(queue: queue)
        if ready.wait(timeout: .now() + 5) == .timedOut { listener.cancel(); throw URLError(.timedOut) }
        if let startError { listener.cancel(); throw startError }
        guard let boundPort = listener.port?.rawValue else { listener.cancel(); throw URLError(.cannotConnectToHost) }
        port = boundPort
    }

    var requestedPaths: [String] { lock.lock(); defer { lock.unlock() }; return paths }
    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }
    func stop() { listener.cancel() }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8),
                  let firstLine = request.split(separator: "\r\n").first else {
                connection.cancel(); return
            }
            let parts = firstLine.split(separator: " ")
            let rawPath = parts.count >= 2 ? String(parts[1]) : "/"
            let path = rawPath.split(separator: "?").first.map(String.init) ?? "/"
            self.lock.lock(); self.paths.append(path); self.lock.unlock()
            let response: Data
            if let route = self.routes[path] {
                let header = "HTTP/1.1 200 OK\r\nContent-Type: \(route.contentType)\r\nContent-Length: \(route.body.count)\r\nConnection: close\r\n\r\n"
                response = Data(header.utf8) + route.body
            } else {
                response = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            }
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

private final class RadioTrackingInputStream: InputStream, @unchecked Sendable {
    private let backing: InputStream
    private let length: Int
    private let lock = NSLock()
    private var closes = 0
    override init(data: Data) { backing = InputStream(data: data); length = data.count; super.init(data: Data()) }
    var closeCount: Int { lock.lock(); defer { lock.unlock() }; return closes }
    override func open() { backing.open() }
    override func close() { lock.lock(); closes += 1; lock.unlock(); backing.close() }
    override var streamStatus: Stream.Status { backing.streamStatus }
    override var streamError: Error? { backing.streamError }
    override var hasBytesAvailable: Bool { backing.hasBytesAvailable }
    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int { backing.read(buffer, maxLength: len) }
    override func getBuffer(_ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, length len: UnsafeMutablePointer<Int>) -> Bool { false }
    override func property(forKey key: Stream.PropertyKey) -> Any? {
        if key.rawValue == "NSStreamFileSizeKey" { return NSNumber(value: length) }
        return backing.property(forKey: key)
    }
    override func setProperty(_ property: Any?, forKey key: Stream.PropertyKey) -> Bool { backing.setProperty(property, forKey: key) }
    override func schedule(in aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {}
    override func remove(from aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {}
}
