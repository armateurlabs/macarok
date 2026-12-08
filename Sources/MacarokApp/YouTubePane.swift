import AppKit
import MacarokAudio
import MacarokCore
import Observation
import SwiftUI
import WebKit

/// YouTube's embedded player and search page, with the app identifying itself as the embedding site.
@MainActor
enum YouTubeWeb {
    /// YouTube refuses embedded playback without a referrer naming the embedding site (error 153).
    static let origin = URL(string: "https://com.armateurlabs.macarok/")!

    /// One persistent store, separate from Safari, keeps YouTube's consent choice and an optional sign-in.
    static let dataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "6D9A7C2E-4B1F-4E8A-9C3D-2F5B8E1A7D40")!)

    static func configuration(messages: WKScriptMessageHandler? = nil) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.preferences.isElementFullscreenEnabled = true
        if let messages { configuration.userContentController.add(messages, name: "macarok") }
        return configuration
    }

    static func searchURL(_ query: String) -> URL {
        var components = URLComponents(string: "https://www.youtube.com/results")!
        components.queryItems = [URLQueryItem(name: "search_query", value: query)]
        return components.url!
    }

    /// YouTube pages, its consent screen, and Google sign-in stay in the tab; any other link opens the browser.
    static func staysInline(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased(), url?.scheme?.lowercased() == "https" else { return false }
        return ["youtube.com", "consent.youtube.com", "accounts.google.com", "consent.google.com", "accounts.youtube.com"].contains(host)
            || host.hasSuffix(".youtube.com")
    }

    static func playerHTML(videoID: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}#player{position:absolute;inset:0;width:100%;height:100%}</style>
        </head><body><div id="player"></div><script>
        function post(m){try{window.webkit.messageHandlers.macarok.postMessage(m)}catch(e){}}
        var player;
        function onYouTubeIframeAPIReady(){
          player=new YT.Player('player',{videoId:'\(videoID)',
            playerVars:{playsinline:1,rel:0,origin:'\(origin.absoluteString.dropLast())'},
            events:{onStateChange:function(e){post({event:'state',value:e.data})},onError:function(e){post({event:'error',value:e.data})}}});
        }
        function macarokPause(){if(player&&player.pauseVideo){player.pauseVideo()}}
        var tag=document.createElement('script');tag.src='https://www.youtube.com/iframe_api';document.head.appendChild(tag);
        </script></body></html>
        """
    }

    enum PlayerEvent: Equatable { case playing, stopped, refused, missing }

    /// IFrame API states and errors: https://developers.google.com/youtube/iframe_api_reference
    nonisolated static func playerEvent(_ body: Any) -> PlayerEvent? {
        guard let message = body as? [String: Any], let event = message["event"] as? String,
              let value = (message["value"] as? NSNumber)?.intValue else { return nil }
        switch (event, value) {
        case ("state", 1): return .playing
        case ("state", 0), ("state", 2): return .stopped
        case ("error", 100): return .missing
        case ("error", 101), ("error", 150), ("error", 152), ("error", 153): return .refused
        default: return nil
        }
    }
}

@MainActor @Observable
final class YouTubeBrowserState {
    var currentURL: URL?
    var webCanGoBack = false
    var webCanGoForward = false
    var isLoading = false
    var reloadToken = 0
    @ObservationIgnored weak var activeWebView: WKWebView?

    func resetWebState() {
        currentURL = nil
        webCanGoBack = false
        webCanGoForward = false
        isLoading = false
        activeWebView = nil
    }
}

struct YouTubePane: View {
    @Bindable var model: AppModel
    @Bindable var links: SongLinksController
    @ObservedObject var player: VLCPlaybackEngine
    @State private var browser = YouTubeBrowserState()
    @State private var copiedVideoID: String?
    @State private var copyFeedbackTask: Task<Void, Never>?

    private var track: TrackRecord? { model.playingContextTrack }
    private var targetKey: [String]? { track.map { [$0.sourceID, $0.id, $0.artist, $0.title] } }

    var body: some View {
        VStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            PanelFooter {
                Text(caption).lineLimit(1)
                Spacer(minLength: 0)
                Button("Open in Browser", systemImage: "arrow.up.right.square") { if let url = browserURL { NSWorkspace.shared.open(url) } }
                    .disabled(browserURL == nil)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { follow() }
        .onChange(of: targetKey) { _, _ in browser.resetWebState(); follow() }
        .onChange(of: links.state) { _, newState in
            if case .searching = newState {
                browser.isLoading = false
            } else {
                browser.resetWebState()
            }
        }
        .onChange(of: links.apiKeyRevision) { _, _ in browser.resetWebState(); follow(force: true) }
        .onDisappear { copyFeedbackTask?.cancel(); browser.resetWebState(); links.hide() }
        .accessibilityIdentifier("youtubePane")
    }

    private func follow(force: Bool = false) {
        links.show(track, kind: track.flatMap { model.sourcesByID[$0.sourceID]?.kind }, force: force)
    }

    @ViewBuilder private var content: some View {
        switch links.state {
        case .idle, .loading:
            ProgressView("Finding a video…").controlSize(.small).emptyPanel()
        case .unavailable(let message):
            ContentUnavailableView("No Video", systemImage: "play.rectangle", description: Text(message)).emptyPanel()
        case .found(let video):
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    VStack(spacing: 0) {
                        navigationBar(
                            urlText: video.watchURL.absoluteString,
                            canGoBack: links.canNavigateBack,
                            canGoForward: links.canNavigateForward,
                            isLoading: browser.isLoading,
                            onBack: { links.goBack() },
                            onForward: { links.goForward() },
                            onReload: {
                                if video.isEmbeddable {
                                    browser.reloadToken += 1
                                } else {
                                    follow(force: true)
                                }
                            },
                            onSearch: { links.searchYouTube() }
                        )
                        Divider()
                        videoArea(video)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        if !video.title.isEmpty { Text(video.title).font(.system(size: 13, weight: .semibold)).textSelection(.enabled) }
                        Text([video.channel, links.isCurrentVideoSaved ? Self.originTitle(video.origin) : "preview (not saved)"].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    actions(video)
                    if video.isEmbeddable {
                        Label("Playing the video pauses your music.", systemImage: "pause.circle").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            }
        case .searching(let query, let notice):
            let cardShape = UnevenRoundedRectangle(
                topLeadingRadius: 8,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 8
            )
            VStack(alignment: .leading, spacing: 14) {
                header
                VStack(spacing: 0) {
                    navigationBar(
                        urlText: (browser.currentURL ?? YouTubeWeb.searchURL(query)).absoluteString,
                        canGoBack: browser.webCanGoBack || links.canNavigateBack,
                        canGoForward: browser.webCanGoForward || links.canNavigateForward,
                        isLoading: browser.isLoading,
                        onBack: {
                            if browser.webCanGoBack {
                                browser.activeWebView?.goBack()
                            } else if links.canNavigateBack {
                                links.goBack()
                            }
                        },
                        onForward: {
                            if browser.webCanGoForward {
                                browser.activeWebView?.goForward()
                            } else if links.canNavigateForward {
                                links.goForward()
                            }
                        },
                        onReload: {
                            if browser.isLoading {
                                browser.activeWebView?.stopLoading()
                            } else {
                                browser.activeWebView?.reload()
                            }
                        }
                    )
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        Text(notice ?? "No video is linked to this song. Choose one from YouTube search.")
                            .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 12).padding(.vertical, 6).background(.bar)
                    Divider()
                    YouTubeSearchView(query: query, browser: browser) { links.preview(videoID: $0) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .clipShape(cardShape)
                .overlay(
                    cardShape
                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                        .padding(.bottom, -1)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.top, 18)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }
    }

    private func navigationBar(
        urlText: String,
        canGoBack: Bool,
        canGoForward: Bool,
        isLoading: Bool,
        onBack: @escaping () -> Void,
        onForward: @escaping () -> Void,
        onReload: @escaping () -> Void,
        onSearch: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 22, height: 20)
                }
                .buttonStyle(HoverIconButtonStyle(cornerRadius: 5, horizontalPadding: 2, verticalPadding: 2))
                .disabled(!canGoBack)
                .help("Back")
                .accessibilityIdentifier("youtubeBackButton")

                Button(action: onForward) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 22, height: 20)
                }
                .buttonStyle(HoverIconButtonStyle(cornerRadius: 5, horizontalPadding: 2, verticalPadding: 2))
                .disabled(!canGoForward)
                .help("Forward")
                .accessibilityIdentifier("youtubeForwardButton")

                Button(action: onReload) {
                    Image(systemName: isLoading ? "xmark" : "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 22, height: 20)
                }
                .buttonStyle(HoverIconButtonStyle(cornerRadius: 5, horizontalPadding: 2, verticalPadding: 2))
                .help(isLoading ? "Stop Loading" : "Reload")
                .accessibilityIdentifier("youtubeReloadButton")

                if let onSearch {
                    Button(action: onSearch) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 22, height: 20)
                    }
                    .buttonStyle(HoverIconButtonStyle(cornerRadius: 5, horizontalPadding: 2, verticalPadding: 2))
                    .help("Search on YouTube")
                    .accessibilityIdentifier("youtubeSearchButton")
                }
            }

            HStack(spacing: 5) {
                Image(systemName: urlText.hasPrefix("https://") ? "lock.fill" : "globe")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                Text(urlText)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.7)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.primary.opacity(0.1), lineWidth: 1)
            )
            .accessibilityIdentifier("youtubeAddressBar")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(track?.title ?? "").font(.system(size: 22, weight: .semibold)).lineLimit(2)
            Text([track?.artist ?? "", track?.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    @ViewBuilder private func videoArea(_ video: YouTubeVideo) -> some View {
        Group {
            if video.isEmbeddable {
                YouTubePlayerView(
                    videoID: video.id,
                    reloadToken: browser.reloadToken,
                    musicIsPlaying: player.state == .playing,
                    browser: browser
                ) { event in
                    switch event {
                    case .playing:
                        if [.playing, .opening, .buffering].contains(player.state) { model.pausePlayback() }
                    case .refused: links.videoRefusedEmbedding()
                    case .missing: links.searchYouTube()
                    case .stopped: break
                    }
                }
            } else {
                ZStack {
                    AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(video.id)/hqdefault.jpg")) { image in
                        image.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: { Color.black }
                    Color.black.opacity(0.6)
                    VStack(spacing: 10) {
                        Image(systemName: "play.slash").font(.system(size: 28)).foregroundStyle(.white.opacity(0.8))
                        Text("This video can only be played on YouTube.").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        Text("Its owner does not allow playback in other apps.").font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                        Button { NSWorkspace.shared.open(video.watchURL) } label: { Label("Watch on YouTube", systemImage: "arrow.up.forward.app") }
                            .buttonStyle(.borderedProminent)
                    }.multilineTextAlignment(.center).padding().environment(\.colorScheme, .dark)
                }.clipped()
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit).frame(maxWidth: .infinity)
    }

    private func actions(_ video: YouTubeVideo) -> some View {
        HStack(spacing: 8) {
            Button { NSWorkspace.shared.open(video.watchURL) } label: { Label("Open in YouTube", systemImage: "arrow.up.forward.app") }
                .help("Open this video in your web browser")
            ShareButton(help: "Share this video", share: { SharePresenter.show(ShareText.video(video), from: $0) }) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
            Button { copyVideoLink(video) } label: {
                Label(copiedVideoID == video.id ? "Copied" : "Copy Link",
                      systemImage: copiedVideoID == video.id ? "checkmark" : "link")
            }
            .help("Copy YouTube URL to clipboard")
            .accessibilityIdentifier("youtubeCopyLinkButton")
            Button { links.toggleSaveCurrentVideo() } label: {
                Label(links.isCurrentVideoSaved ? "Saved" : "Save for Song",
                      systemImage: links.isCurrentVideoSaved ? "pin.fill" : "pin")
            }
            .tint(links.isCurrentVideoSaved ? .accentColor : nil)
            .help(links.isCurrentVideoSaved
                  ? "Unlink this video from the song (next time opens YouTube search)"
                  : "Pin this video to this song")
            .accessibilityIdentifier("youtubePinVideoButton")
            Menu("Other Videos") {
                ForEach(links.alternatives) { candidate in
                    Button(candidate.channel.isEmpty ? candidate.title : "\(candidate.title) — \(candidate.channel)") { links.choose(candidate) }
                }
                if links.alternatives.isEmpty && links.hasAPIKey {
                    Button(links.isLoadingAlternatives ? "Searching…" : "Find Other Videos") { links.loadAlternatives() }
                        .disabled(links.isLoadingAlternatives)
                }
                if !links.alternatives.isEmpty || links.hasAPIKey { Divider() }
                Button("Choose on YouTube…") { links.searchYouTube() }
            }.fixedSize()
            Spacer(minLength: 0)
        }
    }

    private func copyVideoLink(_ video: YouTubeVideo) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(video.watchURL.absoluteString, forType: .string)
        copiedVideoID = video.id
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled, copiedVideoID == video.id { copiedVideoID = nil }
        }
    }

    private var caption: String {
        switch links.state {
        case .found: "YouTube"
        case .searching: "YouTube search"
        default: "YouTube"
        }
    }

    private var browserURL: URL? {
        switch links.state {
        case .found(let video): video.watchURL
        case .searching(let query, _): browser.currentURL ?? YouTubeWeb.searchURL(query)
        default: nil
        }
    }

    static func originTitle(_ origin: YouTubeVideo.Origin) -> String {
        switch origin {
        case .musicBrainz: "linked by MusicBrainz"
        case .youTubeSearch: "found by YouTube search"
        case .chosen: "chosen by you"
        }
    }
}

/// The IFrame player. It reports playback and refusals, and pauses when Macarok's music starts again.
/// Fullscreen is WebKit's own: its fullscreen button moves the web view into WebKit's fullscreen window.
private struct YouTubePlayerView: NSViewRepresentable {
    let videoID: String
    let reloadToken: Int
    let musicIsPlaying: Bool
    let browser: YouTubeBrowserState
    let onEvent: (YouTubeWeb.PlayerEvent) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WebViewContainer {
        let view = WKWebView(frame: .zero, configuration: YouTubeWeb.configuration(messages: WeakMessageHandler(context.coordinator)))
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        context.coordinator.loadingObservation = view.observe(\.isLoading, options: [.new]) { [weak browser] view, _ in
            MainActor.assumeIsolated { browser?.isLoading = view.isLoading }
        }
        return WebViewContainer(webView: view)
    }

    func updateNSView(_ container: WebViewContainer, context: Context) {
        let view = container.webView
        let coordinator = context.coordinator
        coordinator.onEvent = onEvent
        if coordinator.videoID != videoID || coordinator.reloadToken != reloadToken {
            coordinator.videoID = videoID
            coordinator.reloadToken = reloadToken
            coordinator.isPlaying = false
            view.loadHTMLString(YouTubeWeb.playerHTML(videoID: videoID), baseURL: YouTubeWeb.origin)
        }
        if musicIsPlaying && !coordinator.musicWasPlaying && coordinator.isPlaying {
            view.evaluateJavaScript("macarokPause()")
        }
        coordinator.musicWasPlaying = musicIsPlaying
    }

    static func dismantleNSView(_ container: WebViewContainer, coordinator: Coordinator) {
        coordinator.loadingObservation = nil
        let view = container.webView
        view.evaluateJavaScript("macarokPause()")
        view.stopLoading(); view.navigationDelegate = nil; view.uiDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "macarok")
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var videoID: String?
        var reloadToken = -1
        var isPlaying = false
        var musicWasPlaying = false
        var onEvent: ((YouTubeWeb.PlayerEvent) -> Void)?
        var loadingObservation: NSKeyValueObservation?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let event = YouTubeWeb.playerEvent(message.body) else { return }
            isPlaying = event == .playing
            onEvent?(event)
        }

        /// The player page itself loads inline; its YouTube links (title, logo) open the browser.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.targetFrame?.isMainFrame == true else { return .allow }
            if action.request.url == YouTubeWeb.origin || action.request.url?.scheme == "about" { return .allow }
            if let url = action.request.url, action.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
            return .cancel
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url { NSWorkspace.shared.open(url) }
            return nil
        }
    }
}

/// YouTube's search page. Opening a video there links it to the song instead of playing it on the page.
private struct YouTubeSearchView: NSViewRepresentable {
    let query: String
    let browser: YouTubeBrowserState
    let onChoose: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WebViewContainer {
        let view = WKWebView(frame: .zero, configuration: YouTubeWeb.configuration())
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        browser.webCanGoBack = false
        browser.webCanGoForward = false
        browser.isLoading = false
        browser.activeWebView = view
        // YouTube changes pages without navigations; KVO keeps address and back/forward state in sync.
        context.coordinator.observations = [
            view.observe(\.url, options: [.new]) { [weak coordinator = context.coordinator, weak browser] view, _ in
                MainActor.assumeIsolated {
                    browser?.currentURL = view.url
                    coordinator?.inspect(view.url, in: view)
                }
            },
            view.observe(\.canGoBack, options: [.new]) { [weak browser] view, _ in
                MainActor.assumeIsolated { browser?.webCanGoBack = view.canGoBack }
            },
            view.observe(\.canGoForward, options: [.new]) { [weak browser] view, _ in
                MainActor.assumeIsolated { browser?.webCanGoForward = view.canGoForward }
            },
            view.observe(\.isLoading, options: [.new]) { [weak browser] view, _ in
                MainActor.assumeIsolated { browser?.isLoading = view.isLoading }
            }
        ]
        return WebViewContainer(webView: view)
    }

    func updateNSView(_ container: WebViewContainer, context: Context) {
        let view = container.webView
        let coordinator = context.coordinator
        coordinator.onChoose = onChoose
        browser.activeWebView = view
        guard coordinator.query != query else { return }
        coordinator.query = query; coordinator.chosen = false
        let initialURL = YouTubeWeb.searchURL(query)
        browser.currentURL = initialURL
        view.load(URLRequest(url: initialURL))
    }

    static func dismantleNSView(_ container: WebViewContainer, coordinator: Coordinator) {
        coordinator.observations = []
        let view = container.webView
        view.evaluateJavaScript("document.querySelectorAll('video').forEach(function(v){v.pause()})")
        view.stopLoading(); view.navigationDelegate = nil; view.uiDelegate = nil
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var query: String?
        var chosen = false
        var onChoose: ((String) -> Void)?
        var observations: [NSKeyValueObservation] = []

        func inspect(_ url: URL?, in view: WKWebView) {
            guard !chosen, let url, let id = YouTubeVideo.videoID(from: url) else { return }
            chosen = true
            view.stopLoading()
            view.evaluateJavaScript("document.querySelectorAll('video').forEach(function(v){v.pause()})")
            onChoose?(id)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.targetFrame?.isMainFrame == true else { return .allow }
            if let url = action.request.url, YouTubeVideo.videoID(from: url) != nil { inspect(url, in: webView); return .cancel }
            if YouTubeWeb.staysInline(action.request.url) { return .allow }
            if let url = action.request.url, action.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
            return .cancel
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url { NSWorkspace.shared.open(url) }
            return nil
        }
    }
}

/// WebKit retains script message handlers; this keeps the coordinator collectible.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// Hosts the web view by frame, not by SwiftUI's Auto Layout constraints.
/// On macOS, WebKit presents HTML5 fullscreen itself: it takes the web view out of the
/// app's view hierarchy, shows its own fullscreen window, and puts the web view back
/// on exit. A web view constrained by SwiftUI ancestors keeps no constraints to restore,
/// and its viewport collapses to 0×0 in fullscreen (WebKit bug 313802, the black screen).
/// A plain container with a frame-based, autoresizing web view survives that round trip.
private final class WebViewContainer: NSView {
    let webView: WKWebView
    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
    }
    required init?(coder: NSCoder) { nil }
}
