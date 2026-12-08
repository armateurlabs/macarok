import Foundation

public enum AIWebSearchProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case builtIn
    case external

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .builtIn: "Built-in"
        case .external: "External (URL)"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "builtIn"
        switch raw {
        case "builtIn", "duckDuckGo":
            self = .builtIn
        case "external", "searxng":
            self = .external
        default:
            self = .builtIn
        }
    }
}

public struct AIWebSearchResult: Codable, Hashable, Identifiable, Sendable {
    public var id: String { url }
    public var title: String
    public var url: String
    public var snippet: String
    public var engine: String?

    public init(title: String, url: String, snippet: String, engine: String? = nil) {
        self.title = title
        self.url = url
        self.snippet = snippet
        self.engine = engine
    }
}

public enum AIWebSearchError: LocalizedError, Sendable {
    case invalidURL(String)
    case httpStatus(Int)
    case disabled

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): "Invalid web search URL: \(raw)"
        case .httpStatus(let code): "Web search returned HTTP \(code)."
        case .disabled: "Web Search is disabled in AI Parameters."
        }
    }
}

/// Embedded web search with a zero-config built-in engine plus an optional external URL endpoint
/// (supports SearXNG base URLs, custom JSON endpoints, or `{query}` URL templates).
public final class AIWebSearchClient: @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func search(query: String,
                       limit: Int = 6,
                       provider: AIWebSearchProvider,
                       externalURL: String,
                       language: String = "auto") async throws -> [AIWebSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let capped = max(1, min(12, limit))

        switch provider {
        case .builtIn:
            return try await searchBuiltIn(query: trimmed, limit: capped)
        case .external:
            return try await searchExternal(query: trimmed, limit: capped, rawURL: externalURL, language: language)
        }
    }

    private func searchExternal(query: String, limit: Int, rawURL: String, language: String) async throws -> [AIWebSearchResult] {
        let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { throw AIWebSearchError.invalidURL("Empty external search URL") }

        let url: URL
        if trimmedURL.contains("{query}") {
            let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
            let replaced = trimmedURL.replacingOccurrences(of: "{query}", with: encoded)
            guard let built = URL(string: replaced) else { throw AIWebSearchError.invalidURL(trimmedURL) }
            url = built
        } else {
            let cleaned = trimmedURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let endpointString = cleaned.hasSuffix("/search") ? cleaned : "\(cleaned)/search"
            guard var components = URLComponents(string: endpointString) else {
                throw AIWebSearchError.invalidURL(trimmedURL)
            }
            var items = components.queryItems ?? []
            if !items.contains(where: { $0.name == "q" }) {
                items.append(URLQueryItem(name: "q", value: query))
            }
            if !items.contains(where: { $0.name == "format" }) {
                items.append(URLQueryItem(name: "format", value: "json"))
            }
            if language != "auto", !language.isEmpty, !items.contains(where: { $0.name == "language" }) {
                items.append(URLQueryItem(name: "language", value: language))
            }
            components.queryItems = items
            guard let built = components.url else { throw AIWebSearchError.invalidURL(trimmedURL) }
            url = built
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Macarok/1.2", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AIWebSearchError.httpStatus(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        // Support SearXNG ("results"), Brave/Kagi/custom ("items", "data", "web.results")
        let rawResults: [[String: Any]] = (json["results"] as? [[String: Any]])
            ?? (json["items"] as? [[String: Any]])
            ?? (json["data"] as? [[String: Any]])
            ?? ((json["web"] as? [String: Any])?["results"] as? [[String: Any]])
            ?? []

        var results: [AIWebSearchResult] = []
        var seen = Set<String>()
        for entry in rawResults {
            guard let itemURL = (entry["url"] as? String) ?? (entry["link"] as? String),
                  !itemURL.isEmpty, seen.insert(itemURL).inserted else { continue }
            let title = (entry["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? itemURL
            let snippet = ((entry["content"] as? String) ?? (entry["snippet"] as? String) ?? (entry["description"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let engine = entry["engine"] as? String
            results.append(AIWebSearchResult(title: title, url: itemURL, snippet: snippet, engine: engine))
            if results.count >= limit { break }
        }
        return results
    }

    private func searchBuiltIn(query: String, limit: Int) async throws -> [AIWebSearchResult] {
        var components = URLComponents(string: "https://html.duckduckgo.com/html/")!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components.url else { throw AIWebSearchError.invalidURL("duckduckgo") }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) Macarok/1.2", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AIWebSearchError.httpStatus(http.statusCode)
        }
        let html = String(data: data, encoding: .utf8) ?? ""
        return Self.parseDuckDuckGoHTML(html, limit: limit)
    }

    static func parseDuckDuckGoHTML(_ html: String, limit: Int) -> [AIWebSearchResult] {
        let linkPattern = #"<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)</a>"#
        let snippetPattern = #"class="result__snippet"[^>]*>([\s\S]*?)</(?:a|div|span)>"#
        guard let linkRegex = try? NSRegularExpression(pattern: linkPattern, options: .caseInsensitive) else { return [] }
        let snippetRegex = try? NSRegularExpression(pattern: snippetPattern, options: .caseInsensitive)

        let ns = html as NSString
        let linkMatches = linkRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        let snippetMatches = snippetRegex?.matches(in: html, range: NSRange(location: 0, length: ns.length)) ?? []

        var results: [AIWebSearchResult] = []
        var seen = Set<String>()
        for (idx, match) in linkMatches.enumerated() {
            guard match.numberOfRanges >= 3 else { continue }
            var rawURL = decodeHTML(ns.substring(with: match.range(at: 1)))
            if let comps = URLComponents(string: rawURL),
               let uddg = comps.queryItems?.first(where: { $0.name == "uddg" })?.value {
                rawURL = uddg
            }
            if rawURL.hasPrefix("//") { rawURL = "https:\(rawURL)" }
            guard rawURL.hasPrefix("http://") || rawURL.hasPrefix("https://"), seen.insert(rawURL).inserted else { continue }
            let title = stripTags(decodeHTML(ns.substring(with: match.range(at: 2))))
            let snippet: String
            if idx < snippetMatches.count, snippetMatches[idx].numberOfRanges >= 2 {
                snippet = stripTags(decodeHTML(ns.substring(with: snippetMatches[idx].range(at: 1))))
            } else {
                snippet = ""
            }
            results.append(AIWebSearchResult(title: title.isEmpty ? rawURL : title, url: rawURL, snippet: snippet, engine: "built-in"))
            if results.count >= limit { break }
        }
        return results
    }

    private static func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}
