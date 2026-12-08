import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Darwin
import Foundation
import MacarokCore
import Network
import Observation
import SwiftUI

/// Lightweight local-network HTTP server (`Network.framework`) allowing iPhone/mobile web remote
/// control of Macarok playback, queue, and visualizers with QR-code pairing and token authentication.
@MainActor @Observable
final class LANRemoteServer {
    private(set) var isRunning = false
    private(set) var localIPAddress: String?
    private(set) var activePort: Int = 8742
    private(set) var lastError: String?

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private let queue = DispatchQueue(label: "com.armateurlabs.Macarok.lan-remote", qos: .userInitiated)
    @ObservationIgnored weak var attachedModel: AppModel?

    var connectionURL: String? {
        guard isRunning, let ip = localIPAddress, let token = attachedModel?.settings.lanRemoteToken else { return nil }
        return "http://\(ip):\(activePort)/?token=\(token)"
    }

    func sync(with model: AppModel) {
        attachedModel = model
        let desiredEnabled = model.settings.lanRemoteEnabled
        let desiredPort = min(65_535, max(1024, model.settings.lanRemotePort))

        if !desiredEnabled {
            stop()
            return
        }
        if isRunning && activePort == desiredPort {
            if localIPAddress == nil { localIPAddress = Self.detectLocalIPv4Address() }
            return
        }
        start(port: desiredPort)
    }

    func start(port: Int) {
        stop()
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            lastError = "Invalid port number (\(port))."
            return
        }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let newListener = try NWListener(using: params, on: nwPort)
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.activePort = port
                        self.localIPAddress = Self.detectLocalIPv4Address() ?? "127.0.0.1"
                        self.lastError = nil
                    case .failed(let error):
                        self.isRunning = false
                        self.lastError = error.localizedDescription
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            listener = newListener
            newListener.start(queue: queue)
        } catch {
            lastError = error.localizedDescription
            isRunning = false
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        lastError = nil
    }

    // MARK: - HTTP Connection Handling

    private nonisolated func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] data, _, _, error in
            guard let self, let data, !data.isEmpty, error == nil else {
                connection.cancel()
                return
            }
            let raw = String(decoding: data, as: UTF8.self)
            Task { @MainActor [weak self] in
                guard let self else { connection.cancel(); return }
                let response = self.routeHTTPRequest(raw)
                self.sendResponse(response, over: connection)
            }
        }
    }

    private nonisolated func sendResponse(_ data: Data, over connection: NWConnection) {
        connection.send(content: data, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func routeHTTPRequest(_ raw: String) -> Data {
        let parts = raw.components(separatedBy: "\r\n\r\n")
        let headerLines = (parts.first ?? "").components(separatedBy: "\r\n")
        let bodyString = parts.count > 1 ? parts.dropFirst().joined(separator: "\r\n\r\n") : ""
        guard let requestLine = headerLines.first else {
            return httpResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
        }
        let tokens = requestLine.split(separator: " ")
        guard tokens.count >= 2 else {
            return httpResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
        }
        let method = String(tokens[0])
        let rawTarget = String(tokens[1])

        var headers: [String: String] = [:]
        for line in headerLines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        let comps = URLComponents(string: "http://localhost" + rawTarget)
        let path = comps?.path ?? "/"
        let queryToken = comps?.queryItems?.first(where: { $0.name == "token" })?.value
        let suppliedToken = headers["x-macarok-token"] ?? queryToken ?? ""

        guard let model = attachedModel else {
            return httpResponse(status: "503 Service Unavailable", contentType: "text/plain", body: Data("Unavailable".utf8))
        }

        let expectedToken = model.settings.lanRemoteToken
        let authorized = Self.constantTimeEquals(suppliedToken, expectedToken)

        // Serve mobile remote HTML at "/" (requests token via query or prompts if missing)
        if method == "GET" && (path == "/" || path == "/index.html") {
            return httpResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(Self.remoteWebAppHTML.utf8))
        }

        // All API endpoints require valid token
        guard authorized else {
            return httpResponse(status: "401 Unauthorized", contentType: "application/json", body: Data(#"{"error":"unauthorized"}"#.utf8))
        }

        if method == "GET" && path == "/api/state" {
            let payload = buildStateJSON(model: model)
            return httpResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: payload)
        }

        if method == "GET" && path == "/api/artwork" {
            if let artPath = model.currentTrack?.artworkPath,
               let imageData = try? Data(contentsOf: URL(fileURLWithPath: artPath)) {
                let mime = artPath.lowercased().hasSuffix(".png") ? "image/png" : "image/jpeg"
                return httpResponse(status: "200 OK", contentType: mime, body: imageData)
            }
            return httpResponse(status: "404 Not Found", contentType: "text/plain", body: Data())
        }

        if method == "POST" && path == "/api/command" {
            handleCommand(body: bodyString, model: model)
            let payload = buildStateJSON(model: model)
            return httpResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: payload)
        }

        return httpResponse(status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
    }

    private func buildStateJSON(model: AppModel) -> Data {
        let track = model.currentTrack
        let activePreset = model.visualizer.currentPreset(in: model.settings.visualizer)
        let favSet = Set(model.settings.visualizer.favoritePresetIDs)

        let queueSlice: [[String: Any]] = model.queue.prefix(80).map { item in
            [
                "id": item.id.uuidString,
                "title": item.track.title,
                "artist": item.track.artist,
                "album": item.track.album,
                "duration": item.track.duration,
                "isCurrent": item.id == model.currentQueueID
            ]
        }

        let presetsPayload: [[String: Any]] = model.visualizer.allPresets.map { p in
            [
                "id": p.id,
                "name": p.name,
                "engine": p.engine.rawValue,
                "favorite": favSet.contains(p.id)
            ]
        }

        let dict: [String: Any] = [
            "isPlaying": [.playing, .opening, .buffering].contains(model.player.state),
            "isRadio": model.currentIsRadio,
            "title": track?.title ?? "Not Playing",
            "artist": model.currentIsRadio ? (model.radioBroadcastTitle ?? track?.artist ?? "Internet Radio") : (track?.artist ?? ""),
            "album": track?.album ?? "",
            "hasArtwork": track?.artworkPath != nil,
            "artworkRevision": "\(track?.id ?? "none")-\(model.artworkRevision)",
            "position": model.displayedPlaybackPosition,
            "duration": model.displayedPlaybackDuration,
            "volume": model.settings.volume,
            "repeatMode": model.settings.repeatMode.rawValue,
            "stopAfterCurrent": model.currentQueueID != nil && model.stopAfterQueueID == model.currentQueueID,
            "queue": queueSlice,
            "visualizer": [
                "presetID": activePreset.id,
                "presetName": activePreset.name,
                "engine": activePreset.engine.rawValue,
                "favorite": favSet.contains(activePreset.id),
                "autoCycle": model.settings.visualizer.autoCycleEnabled
            ],
            "presets": presetsPayload
        ]

        return (try? JSONSerialization.data(withJSONObject: dict)) ?? Data("{}".utf8)
    }

    private func handleCommand(body: String, model: AppModel) {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let action = json["action"] as? String else { return }

        switch action {
        case "playPause":
            model.togglePlayback()
        case "next":
            model.advance()
        case "previous":
            model.previous()
        case "seek":
            if let seconds = json["seconds"] as? Double {
                model.seekPlayback(to: seconds)
            }
        case "volume":
            if let value = json["value"] as? Double {
                model.settings.volume = min(1.0, max(0.0, value))
            }
        case "mute":
            model.toggleMute()
        case "cycleRepeat":
            model.cycleRepeat()
        case "stopAfterCurrent":
            model.toggleStopAfterCurrentTrack()
        case "playQueueItem":
            if let idStr = json["id"] as? String, let uuid = UUID(uuidString: idStr) {
                model.playQueueItem(uuid)
            }
        case "visPrev":
            model.selectCenterPage(.visualizations)
            model.visualizer.selectPreviousPreset(on: model, scope: .all)
        case "visNext":
            model.selectCenterPage(.visualizations)
            model.visualizer.selectNextPreset(on: model, scope: .all)
        case "visRandom":
            model.selectCenterPage(.visualizations)
            model.visualizer.selectRandomPreset(on: model)
        case "visSelect":
            if let presetID = json["presetID"] as? String {
                let preset = model.visualizer.preset(for: presetID)
                model.selectCenterPage(.visualizations)
                model.visualizer.selectPreset(preset, on: model)
            }
        case "visToggleFavorite":
            model.visualizer.toggleFavorite(model.settings.visualizer.selectedPresetID, on: model)
        case "visToggleAutoCycle":
            model.settings.visualizer.autoCycleEnabled.toggle()
        default:
            break
        }
    }

    private func httpResponse(status: String, contentType: String, body: Data) -> Data {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        return response
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count, !aBytes.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count { diff |= aBytes[i] ^ bBytes[i] }
        return diff == 0
    }

    // MARK: - Local LAN IPv4 Detection & QR Code

    static func detectLocalIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                let name = String(cString: current.pointee.ifa_name)
                if name == "en0" || name == "en1" { return ip }
                if fallback == nil { fallback = ip }
            }
        }
        return fallback
    }

    static func generateQRCodeImage(from string: String, size: CGFloat = 180) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = max(1, size / max(1, output.extent.width))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }

    // MARK: - Embedded Mobile Web Remote App (100% Offline, Responsive iPhone/Android PWA)

    private static let remoteWebAppHTML = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,viewport-fit=cover">
    <meta name="apple-mobile-web-app-capable" content="yes">
    <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
    <title>Macarok Remote</title>
    <style>
      :root { --bg:#0d0e12; --card:#171922; --accent:#5e9cff; --text:#f3f4f8; --muted:#9196a8; --border:rgba(255,255,255,0.09); }
      * { box-sizing:border-box; -webkit-tap-highlight-color:transparent; }
      body { margin:0; font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif; background:var(--bg); color:var(--text); min-height:100dvh; padding:env(safe-area-inset-top) 16px env(safe-area-inset-bottom); }
      .wrap { max-width:460px; margin:0 auto; padding:14px 0 32px; }
      header { display:flex; align-items:center; justify-content:space-between; margin-bottom:14px; }
      header h1 { font-size:17px; margin:0; letter-spacing:-0.01em; }
      .tabs { display:grid; grid-template-columns:repeat(3,1fr); gap:6px; background:var(--card); padding:4px; border-radius:12px; border:1px solid var(--border); margin-bottom:16px; }
      .tab { border:0; background:transparent; color:var(--muted); padding:8px; border-radius:9px; font-weight:600; font-size:13px; cursor:pointer; }
      .tab.active { background:var(--accent); color:#fff; }
      .card { background:var(--card); border:1px solid var(--border); border-radius:18px; padding:18px; margin-bottom:14px; }
      .art { width:100%; aspect-ratio:1/1; border-radius:14px; background:#232634; object-fit:cover; display:block; margin-bottom:16px; box-shadow:0 14px 36px rgba(0,0,0,0.45); }
      .title { font-size:20px; font-weight:700; margin:0 0 4px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
      .sub { font-size:14px; color:var(--muted); margin:0 0 14px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
      input[type=range] { width:100%; accent-color:var(--accent); }
      .times { display:flex; justify-content:space-between; font-size:11px; color:var(--muted); font-variant-numeric:tabular-nums; margin-top:2px; }
      .controls { display:flex; align-items:center; justify-content:center; gap:26px; margin:18px 0 14px; }
      .btn { border:0; background:rgba(255,255,255,0.08); color:#fff; border-radius:999px; width:48px; height:48px; font-size:18px; cursor:pointer; display:flex; align-items:center; justify-content:center; }
      .btn.play { width:64px; height:64px; font-size:24px; background:var(--accent); }
      .btn.small { width:auto; height:36px; padding:0 14px; font-size:13px; font-weight:600; }
      .btn.active { background:rgba(94,156,255,0.28); color:var(--accent); }
      .row { display:flex; align-items:center; gap:10px; }
      .list { display:flex; flex-direction:column; gap:6px; max-height:62dvh; overflow-y:auto; }
      .item { background:rgba(255,255,255,0.04); border:1px solid var(--border); border-radius:12px; padding:10px 12px; display:flex; align-items:center; justify-content:space-between; gap:10px; cursor:pointer; text-align:left; color:var(--text); }
      .item.current { border-color:var(--accent); background:rgba(94,156,255,0.14); }
      .item .it-title { font-size:14px; font-weight:600; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
      .item .it-sub { font-size:12px; color:var(--muted); white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
      .badge { font-size:10px; font-weight:700; padding:2px 7px; border-radius:99px; background:rgba(255,255,255,0.1); color:var(--muted); flex-shrink:0; }
      .search { width:100%; padding:10px 12px; border-radius:10px; border:1px solid var(--border); background:#11131a; color:#fff; font-size:14px; margin-bottom:10px; }
      .hidden { display:none !important; }
    </style>
    </head>
    <body>
    <div class="wrap">
      <header>
        <h1>Macarok Remote</h1>
        <span id="statusDot" style="font-size:12px;color:#52d273">● Connected</span>
      </header>
      <div class="tabs">
        <button class="tab active" onclick="showTab('now',this)">Now Playing</button>
        <button class="tab" onclick="showTab('queue',this)">Queue</button>
        <button class="tab" onclick="showTab('vis',this)">Visuals</button>
      </div>

      <section id="tab-now">
        <div class="card">
          <img id="art" class="art hidden" alt="Artwork">
          <div id="title" class="title">Not Playing</div>
          <div id="sub" class="sub">Connect to Macarok</div>
          <input id="seek" type="range" min="0" max="100" value="0" onchange="cmd('seek',{seconds:parseFloat(this.value)})">
          <div class="times"><span id="pos">0:00</span><span id="dur">0:00</span></div>
          <div class="controls">
            <button class="btn" onclick="cmd('previous')">⏮</button>
            <button id="playBtn" class="btn play" onclick="cmd('playPause')">▶</button>
            <button class="btn" onclick="cmd('next')">⏭</button>
          </div>
          <div class="row" style="margin-bottom:12px">
            <button class="btn small" onclick="cmd('mute')">🔇</button>
            <input id="vol" type="range" min="0" max="1" step="0.02" value="0.75" oninput="cmd('volume',{value:parseFloat(this.value)})">
          </div>
          <div class="row" style="justify-content:space-between">
            <button id="repeatBtn" class="btn small" onclick="cmd('cycleRepeat')">Repeat: None</button>
            <button id="stopAfterBtn" class="btn small" onclick="cmd('stopAfterCurrent')">Stop After Track</button>
          </div>
        </div>
      </section>

      <section id="tab-queue" class="hidden">
        <div class="card">
          <div id="queueList" class="list"></div>
        </div>
      </section>

      <section id="tab-vis" class="hidden">
        <div class="card">
          <div style="font-size:12px;color:var(--muted);margin-bottom:4px">CURRENT PRESET</div>
          <div id="visName" style="font-size:16px;font-weight:700;margin-bottom:12px">—</div>
          <div class="row" style="margin-bottom:12px;justify-content:space-between">
            <button class="btn small" onclick="cmd('visPrev')">◀ Prev</button>
            <button class="btn small" onclick="cmd('visRandom')">🎲 Random</button>
            <button class="btn small" onclick="cmd('visNext')">Next ▶</button>
            <button id="visFavBtn" class="btn small" onclick="cmd('visToggleFavorite')">★</button>
          </div>
          <input id="visSearch" class="search" placeholder="Search 308 presets (Native + MilkDrop)…" oninput="renderPresets()">
          <div id="presetList" class="list"></div>
        </div>
      </section>
    </div>

    <script>
      const params = new URLSearchParams(location.search);
      let token = params.get("token") || localStorage.getItem("macarok_token") || "";
      if (token) localStorage.setItem("macarok_token", token);
      if (!token) {
        token = prompt("Enter Macarok Remote Token:") || "";
        if (token) localStorage.setItem("macarok_token", token);
      }

      let state = null;
      let lastArtRev = "";

      function fmt(s) {
        s = Math.max(0, Math.floor(s || 0));
        const m = Math.floor(s / 60), r = s % 60;
        return m + ":" + (r < 10 ? "0" : "") + r;
      }

      function showTab(id, el) {
        document.querySelectorAll(".tab").forEach(t => t.classList.remove("active"));
        el.classList.add("active");
        ["now","queue","vis"].forEach(k => document.getElementById("tab-" + k).classList.toggle("hidden", k !== id));
      }

      async function cmd(action, extra) {
        try {
          const res = await fetch("/api/command", {
            method: "POST",
            headers: { "Content-Type": "application/json", "X-Macarok-Token": token },
            body: JSON.stringify(Object.assign({ action }, extra || {}))
          });
          if (res.ok) applyState(await res.json());
        } catch (e) {}
      }

      async function poll() {
        try {
          const res = await fetch("/api/state", { headers: { "X-Macarok-Token": token } });
          if (res.status === 401) {
            document.getElementById("statusDot").textContent = "● Auth Required";
            document.getElementById("statusDot").style.color = "#ff6b6b";
            return;
          }
          if (res.ok) {
            document.getElementById("statusDot").textContent = "● Connected";
            document.getElementById("statusDot").style.color = "#52d273";
            applyState(await res.json());
          }
        } catch (e) {
          document.getElementById("statusDot").textContent = "● Reconnecting…";
          document.getElementById("statusDot").style.color = "#ffb84d";
        }
      }

      function applyState(s) {
        state = s;
        document.getElementById("title").textContent = s.title || "Not Playing";
        document.getElementById("sub").textContent = [s.artist, s.album].filter(Boolean).join(" — ") || "Macarok";
        document.getElementById("playBtn").textContent = s.isPlaying ? "⏸" : "▶";
        const seek = document.getElementById("seek");
        seek.max = Math.max(1, s.duration || 1);
        seek.value = s.position || 0;
        seek.disabled = !!s.isRadio;
        document.getElementById("pos").textContent = s.isRadio ? "LIVE" : fmt(s.position);
        document.getElementById("dur").textContent = s.isRadio ? "" : fmt(s.duration);
        document.getElementById("vol").value = s.volume ?? 0.75;
        document.getElementById("repeatBtn").textContent = "Repeat: " + (s.repeatMode || "none");
        document.getElementById("stopAfterBtn").classList.toggle("active", !!s.stopAfterCurrent);

        const art = document.getElementById("art");
        if (s.hasArtwork) {
          if (lastArtRev !== s.artworkRevision) {
            lastArtRev = s.artworkRevision;
            art.src = "/api/artwork?token=" + encodeURIComponent(token) + "&v=" + encodeURIComponent(s.artworkRevision);
          }
          art.classList.remove("hidden");
        } else {
          art.classList.add("hidden");
        }

        if (s.visualizer) {
          document.getElementById("visName").textContent = s.visualizer.presetName;
          document.getElementById("visFavBtn").classList.toggle("active", !!s.visualizer.favorite);
        }

        renderQueue();
        renderPresets();
      }

      function renderQueue() {
        if (!state) return;
        const container = document.getElementById("queueList");
        container.innerHTML = "";
        (state.queue || []).forEach(q => {
          const btn = document.createElement("button");
          btn.className = "item" + (q.isCurrent ? " current" : "");
          btn.onclick = () => cmd("playQueueItem", { id: q.id });
          const left = document.createElement("div");
          left.style.minWidth = "0";
          left.innerHTML = '<div class="it-title"></div><div class="it-sub"></div>';
          left.querySelector(".it-title").textContent = q.title;
          left.querySelector(".it-sub").textContent = [q.artist, q.album].filter(Boolean).join(" — ");
          btn.appendChild(left);
          const badge = document.createElement("span");
          badge.className = "badge";
          badge.textContent = q.isCurrent ? "PLAYING" : fmt(q.duration);
          btn.appendChild(badge);
          container.appendChild(btn);
        });
      }

      function renderPresets() {
        if (!state) return;
        const q = (document.getElementById("visSearch").value || "").trim().toLowerCase();
        const container = document.getElementById("presetList");
        container.innerHTML = "";
        const filtered = (state.presets || []).filter(p => !q || p.name.toLowerCase().includes(q)).slice(0, 80);
        filtered.forEach(p => {
          const btn = document.createElement("button");
          btn.className = "item" + (state.visualizer && state.visualizer.presetID === p.id ? " current" : "");
          btn.onclick = () => cmd("visSelect", { presetID: p.id });
          const left = document.createElement("div");
          left.style.minWidth = "0";
          left.innerHTML = '<div class="it-title"></div>';
          left.querySelector(".it-title").textContent = (p.favorite ? "★ " : "") + p.name;
          btn.appendChild(left);
          const badge = document.createElement("span");
          badge.className = "badge";
          badge.textContent = p.engine === "milkdrop" ? "MD" : "NAT";
          btn.appendChild(badge);
          container.appendChild(btn);
        });
      }

      poll();
      setInterval(poll, 1200);
    </script>
    </body>
    </html>
    """
}

/// Settings section / popover for enabling the LAN Web Remote and scanning its QR code.
struct LANRemoteSettingsCard: View {
    @Bindable var model: AppModel
    @State private var copiedURL = false

    private var remote: LANRemoteServer { model.lanRemote }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Enable LAN Web Remote (iPhone / Browser)", isOn: $model.settings.lanRemoteEnabled)

            HStack {
                Text("Port")
                Spacer()
                TextField("Port", value: $model.settings.lanRemotePort, format: .number.grouping(.never))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 78)
            }

            if model.settings.lanRemoteEnabled {
                if let url = remote.connectionURL {
                    HStack(alignment: .top, spacing: 14) {
                        if let qr = LANRemoteServer.generateQRCodeImage(from: url, size: 128) {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 128, height: 128)
                                .padding(6)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Label("Scan with your phone on the same Wi-Fi", systemImage: "qrcode")
                                .font(.caption.weight(.semibold))
                            Text(url)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .lineLimit(2)

                            HStack(spacing: 8) {
                                Button(copiedURL ? "Copied!" : "Copy URL") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(url, forType: .string)
                                    copiedURL = true
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .seconds(1.5))
                                        copiedURL = false
                                    }
                                }
                                .controlSize(.small)

                                Button("New Token") {
                                    model.settings.lanRemoteToken = AppPreferences.generateRemoteToken()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(.top, 4)
                } else if let err = remote.lastError {
                    Label(err, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Starting LAN Remote server…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Control playback, volume, queue, and MilkDrop visualizer presets from your phone on the same local network. Off by default and protected by a random token.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
