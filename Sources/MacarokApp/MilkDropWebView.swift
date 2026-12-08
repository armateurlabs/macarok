import AppKit
import Foundation
import MacarokAudio
import SwiftUI
import WebKit

/// Hosts the offline bundled MilkDrop / Butterchurn WebGL2 engine inside a zero-chrome WKWebView
/// and feeds real-time stereo PCM frames from `AudioTapAnalyzer`.
struct MilkDropWebView: NSViewRepresentable {
    let presetName: String
    let loadRequestID: Int
    let blendSeconds: Double
    let sensitivity: Double
    let frame: AudioVisualizationFrame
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

        if abs(coord.lastSensitivity - sensitivity) > 0.01 {
            coord.lastSensitivity = sensitivity
            coord.sendSensitivity(sensitivity)
        }

        if let splash = songTitleSplash, coord.lastSplashID != splash.id {
            coord.lastSplashID = splash.id
            coord.sendSongTitle(splash.text)
        }

        coord.sendAudioFrameIfReady(frame)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.evaluateJavaScript("window.macarokVisualizer && window.macarokVisualizer.setRunning(false);", completionHandler: nil)
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "macarokVisualizer")
        coordinator.webView = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: WKWebView?
        var onReady: ([String]) -> Void
        var onError: (String) -> Void

        var isReady = false
        var lastLoadedPreset: String?
        var lastLoadRequestID = -1
        var pendingPreset: (name: String, blend: Double)?
        var lastSensitivity: Double = -1
        var lastSplashID: Int = -1
        private var jsCallInFlight = false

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
                if lastSensitivity > 0 { sendSensitivity(lastSensitivity) }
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

        func sendSensitivity(_ value: Double) {
            guard isReady, let webView else { return }
            let js = "window.macarokVisualizer && window.macarokVisualizer.setSensitivity(\(String(format: "%.2f", value)));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func sendSongTitle(_ text: String) {
            guard isReady, let webView, let titleJSON = Self.jsonString(text) else { return }
            let js = "window.macarokVisualizer && window.macarokVisualizer.launchSongTitle(\(titleJSON));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func sendAudioFrameIfReady(_ frame: AudioVisualizationFrame) {
            guard isReady, !jsCallInFlight, let webView else { return }
            let encoded = frame.encodedStereoBase64()
            jsCallInFlight = true
            let js = "window.macarokVisualizer && window.macarokVisualizer.setAudioFrame('\(encoded.left)','\(encoded.right)');"
            webView.evaluateJavaScript(js) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.jsCallInFlight = false
                }
            }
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
