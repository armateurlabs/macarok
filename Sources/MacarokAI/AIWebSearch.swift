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

public struct AIWebPageContent: Codable, Hashable, Sendable {
    public var url: String
    public var title: String
    public var text: String
    public var truncated: Bool

    public init(url: String, title: String, text: String, truncated: Bool) {
        self.url = url
        self.title = title
        self.text = text
        self.truncated = truncated
    }
}

public enum AIWebSearchError: LocalizedError, Sendable {
    case invalidURL(String)
    case blockedHost(String)
    case httpStatus(Int)
    case disabled

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): "Invalid web search URL: \(raw)"
        case .blockedHost(let host): "Refusing to fetch private or local host: \(host)"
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

    /// Fetches a public HTTP(S) web page and extracts clean readable text with preserved line breaks
    /// (ideal for reading lyrics pages, liner notes, or album articles). Blocks private/local network hosts.
    public func fetchPageText(urlString: String, maxCharacters: Int = 12_000) async throws -> AIWebPageContent {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            throw AIWebSearchError.invalidURL(trimmed)
        }
        if Self.isBlockedHost(host) {
            throw AIWebSearchError.blockedHost(host)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,text/plain;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9,*;q=0.5", forHTTPHeaderField: "Accept-Language")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if let finalHost = http.url?.host?.lowercased(), Self.isBlockedHost(finalHost) {
                throw AIWebSearchError.blockedHost(finalHost)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw AIWebSearchError.httpStatus(http.statusCode)
            }
        }

        let bounded = data.prefix(1_500_000)
        let rawText = Self.decodeText(bounded, response: response)
        let contentType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        let extracted: (title: String, text: String)
        if contentType.contains("text/plain") {
            extracted = (url.lastPathComponent, rawText.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            extracted = Self.extractReadablePage(fromHTML: rawText)
        }

        let cap = max(500, min(24_000, maxCharacters))
        let truncated = extracted.text.count > cap
        let finalText = truncated ? String(extracted.text.prefix(cap)) : extracted.text
        return AIWebPageContent(
            url: (response as? HTTPURLResponse)?.url?.absoluteString ?? url.absoluteString,
            title: extracted.title,
            text: finalText,
            truncated: truncated
        )
    }

    public static func isBlockedHost(_ rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).lowercased()
        if host.isEmpty || host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".internal") {
            return true
        }
        if host == "::1" || host == "0:0:0:0:0:0:0:1" || host == "::" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") {
            return true
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            let (a, b) = (parts[0], parts[1])
            if a == 0 || a == 10 || a == 127 { return true }
            if a == 169 && b == 254 { return true }
            if a == 192 && b == 168 { return true }
            if a == 172 && (16...31).contains(b) { return true }
            if a == 100 && (64...127).contains(b) { return true }
        }
        return false
    }

    public static func extractReadablePage(fromHTML html: String) -> (title: String, text: String) {
        var title = ""
        if let titleRegex = try? NSRegularExpression(pattern: #"<title[^>]*>([\s\S]*?)</title>"#, options: .caseInsensitive),
           let match = titleRegex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)),
           match.numberOfRanges >= 2 {
            title = stripTags(decodeHTML((html as NSString).substring(with: match.range(at: 1))))
        }

        var working = html
        // Drop non-content blocks first.
        let removeBlocks = [
            #"<script\b[^>]*>[\s\S]*?</script>"#,
            #"<style\b[^>]*>[\s\S]*?</style>"#,
            #"<noscript\b[^>]*>[\s\S]*?</noscript>"#,
            #"<svg\b[^>]*>[\s\S]*?</svg>"#,
            #"<nav\b[^>]*>[\s\S]*?</nav>"#,
            #"<footer\b[^>]*>[\s\S]*?</footer>"#,
            #"<!--[\s\S]*?-->"#
        ]
        for pattern in removeBlocks {
            working = working.replacingOccurrences(of: pattern, with: "\n", options: [.regularExpression, .caseInsensitive])
        }

        // Preserve stanza and line breaks for lyrics and prose.
        working = working
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"</(?:p|div|li|h[1-6]|section|article|blockquote|tr)>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)

        working = decodeHTML(working)

        let lines = working
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }

        var cleaned: [String] = []
        var previousBlank = true
        for line in lines {
            if line.isEmpty {
                if !previousBlank { cleaned.append("") }
                previousBlank = true
            } else {
                cleaned.append(line)
                previousBlank = false
            }
        }
        return (title, cleaned.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func decodeText(_ data: Data, response: URLResponse) -> String {
        if let encodingName = response.textEncodingName {
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
                if let decoded = String(data: data, encoding: String.Encoding(rawValue: nsEncoding)) {
                    return decoded
                }
            }
        }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let win1251 = String(data: data, encoding: .windowsCP1251) { return win1251 }
        return String(decoding: data, as: UTF8.self)
    }

    private static func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTML(_ text: String) -> String {
        var out = text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&ndash;", with: "–")
            .replacingOccurrences(of: "&laquo;", with: "«")
            .replacingOccurrences(of: "&raquo;", with: "»")

        // Decode decimal (&#1071;) and hex (&#x042F;) numeric character references (essential for Cyrillic/Unicode lyrics sites).
        if out.contains("&#"),
           let regex = try? NSRegularExpression(pattern: #"&#(?:x([0-9a-fA-F]{1,6})|([0-9]{1,7}));"#) {
            let ns = out as NSString
            let matches = regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let scalarValue: UInt32?
                if match.range(at: 1).location != NSNotFound {
                    scalarValue = UInt32(ns.substring(with: match.range(at: 1)), radix: 16)
                } else if match.range(at: 2).location != NSNotFound {
                    scalarValue = UInt32(ns.substring(with: match.range(at: 2)), radix: 10)
                } else {
                    scalarValue = nil
                }
                if let scalarValue, let scalar = UnicodeScalar(scalarValue),
                   let swiftRange = Range(match.range, in: out) {
                    out.replaceSubrange(swiftRange, with: String(scalar))
                }
            }
        }
        return out
    }
}
