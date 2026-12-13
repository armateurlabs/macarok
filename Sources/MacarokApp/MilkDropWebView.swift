import AppKit
import Foundation
import MacarokAudio
import SwiftUI
import WebKit

/// Hosts the offline bundled MilkDrop / Butterchurn WebGL2 engine inside a zero-chrome WKWebView
/// and feeds real-time stereo PCM frames from `AudioTapAnalyzer`. Frames go from the controller's
/// tick straight to the coordinator: SwiftUI never re-renders this view for audio data.
struct MilkDropWebView: NSViewRepresentable {
    let presetName: String
    let loadRequestID: Int
    let blendSeconds: Double
    let controller: VisualizerController
    let songTitleSplash: (id: Int, text: String)?
    let onReady: ([String]) -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReady: onReady, onError: onError)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        config.userContentController.add(context.coordinator, name: "macarokVisualizer")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        context.coordinator.controller = controller
        controller.addFrameReceiver(context.coordinator)

        if let dir = VisualizerController.visualizerResourcesDirectory() {
            let hostURL = dir.appendingPathComponent("host.html")
            webView.loadFileURL(hostURL, allowingReadAccessTo: dir)
        } else {
            onError("Bundled MilkDrop visualizer resources could not be found.")
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coord = context.coordinator
        coord.onReady = onReady
        coord.onError = onError

        if coord.lastLoadedPreset != presetName || coord.lastLoadRequestID != loadRequestID {
            coord.pendingPreset = (presetName, blendSeconds)
            coord.lastLoadedPreset = presetName
            coord.lastLoadRequestID = loadRequestID
            coord.flushPendingPreset()
        }


        if let splash = songTitleSplash, coord.lastSplashID != splash.id {
            coord.lastSplashID = splash.id
            coord.sendSongTitle(splash.text)
        }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.stopReceivingFrames()
        nsView.evaluateJavaScript("window.macarokVisualizer && window.macarokVisualizer.setRunning(false);", completionHandler: nil)
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "macarokVisualizer")
        coordinator.webView = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, VisualizerFrameReceiver {
        weak var webView: WKWebView?
        weak var controller: VisualizerController?
        var onReady: ([String]) -> Void
        var onError: (String) -> Void

        var isReady = false
        var lastLoadedPreset: String?
        var lastLoadRequestID = -1
        var pendingPreset: (name: String, blend: Double)?
        var lastSplashID: Int = -1
        private var jsCallInFlight = false
        private var sentFramesPerSecond: Double = 0

        init(onReady: @escaping ([String]) -> Void, onError: @escaping (String) -> Void) {
            self.onReady = onReady
            self.onError = onError
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                isReady = true
                let presets = body["presets"] as? [String] ?? []
                onReady(presets)
                flushPendingPreset()
                sentFramesPerSecond = 0
            case "error":
                let msg = body["message"] as? String ?? "Unknown WebGL2 error"
                onError(msg)
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onError(error.localizedDescription)
        }

        func flushPendingPreset() {
            guard isReady, let webView, let pending = pendingPreset else { return }
            pendingPreset = nil
            guard let nameJSON = Self.jsonString(pending.name) else { return }
            let js = "window.macarokVisualizer && window.macarokVisualizer.loadPreset(\(nameJSON), \(String(format: "%.2f", pending.blend)));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func sendSongTitle(_ text: String) {
            guard isReady, let webView, let titleJSON = Self.jsonString(text) else { return }
            let js = "window.macarokVisualizer && window.macarokVisualizer.launchSongTitle(\(titleJSON));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func receive(_ frame: AudioVisualizationFrame, framesPerSecond: Double) {
            if framesPerSecond != sentFramesPerSecond { sendFrameRate(framesPerSecond) }
            sendAudioFrameIfReady(frame)
        }

        func stopReceivingFrames() { controller?.removeFrameReceiver(self) }

        /// Butterchurn follows the visualizer's rate and renders fewer pixels when it has to yield.
        private func sendFrameRate(_ value: Double) {
            guard isReady, let webView else { return }
            sentFramesPerSecond = value
            let scale = value >= 60 ? 1.0 : (value >= 30 ? 0.8 : 0.6)
            let js = "window.macarokVisualizer && window.macarokVisualizer.setPerformance(\(Int(value)), \(String(format: "%.2f", scale)));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func sendAudioFrameIfReady(_ frame: AudioVisualizationFrame) {
            guard isReady, let webView else { return }
            // WebContent has not consumed the previous frame yet: skip rather than queue.
            guard !jsCallInFlight else { VisualizerSignposts.signposter.emitEvent("MilkDrop Frame Skipped"); return }
            jsCallInFlight = true
            let js = Self.audioFrameScript(for: frame)
            // From send to WebContent's acknowledgement: the bridge latency seen by Butterchurn.
            let signpost = VisualizerSignposts.signposter.beginInterval("MilkDrop Frame")
            webView.evaluateJavaScript(js) { [weak self] _, _ in
                VisualizerSignposts.signposter.endInterval("MilkDrop Frame", signpost)
                Task { @MainActor [weak self] in
                    self?.jsCallInFlight = false
                }
            }
        }

        static func audioFrameScript(for frame: AudioVisualizationFrame) -> String {
            let encoded = frame.encodedStereoBase64()
            return "window.macarokVisualizer && window.macarokVisualizer.setAudioFrame('\(encoded.left)','\(encoded.right)');"
        }

        private static func jsonString(_ string: String) -> String? {
            guard let data = try? JSONSerialization.data(withJSONObject: [string]),
                  var raw = String(data: data, encoding: .utf8),
                  raw.count >= 2 else { return nil }
            raw.removeFirst()
            raw.removeLast()
            return raw
        }
    }
}
