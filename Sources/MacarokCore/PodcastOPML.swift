import Foundation

public struct OPMLSubscription: Equatable, Hashable, Sendable {
    public let title: String
    public let feedURL: URL
    public let websiteURL: URL?

    public init(title: String, feedURL: URL, websiteURL: URL? = nil) {
        self.title = title
        self.feedURL = feedURL
        self.websiteURL = websiteURL
    }
}

public enum PodcastOPML {
    public static func parse(_ data: Data) throws -> [OPMLSubscription] {
        let delegate = ParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else {
            throw parser.parserError ?? RadioError.invalidResponse
        }
        var seen: Set<String> = []
        return delegate.subscriptions.filter { seen.insert($0.feedURL.absoluteString.lowercased()).inserted }
    }

    public static func export(subscriptions: [OPMLSubscription], title: String = "Macarok Podcasts") -> Data {
        let now = ISO8601DateFormatter().string(from: Date())
        var lines: [String] = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<opml version="2.0">"#,
            "  <head>",
            "    <title>\(escapeXML(title))</title>",
            "    <dateCreated>\(escapeXML(now))</dateCreated>",
            "  </head>",
            "  <body>"
        ]
        for sub in subscriptions {
            let text = escapeXML(sub.title.isEmpty ? (sub.feedURL.host ?? sub.feedURL.absoluteString) : sub.title)
            let xmlURL = escapeXML(sub.feedURL.absoluteString)
            if let html = sub.websiteURL?.absoluteString, !html.isEmpty {
                lines.append("    <outline type=\"rss\" text=\"\(text)\" title=\"\(text)\" xmlUrl=\"\(xmlURL)\" htmlUrl=\"\(escapeXML(html))\" />")
            } else {
                lines.append("    <outline type=\"rss\" text=\"\(text)\" title=\"\(text)\" xmlUrl=\"\(xmlURL)\" />")
            }
        }
        lines.append("  </body>")
        lines.append("</opml>")
        lines.append("")
        return Data(lines.joined(separator: "\n").utf8)
    }

    private static func escapeXML(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        var subscriptions: [OPMLSubscription] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            guard elementName.lowercased() == "outline" else { return }
            let lowered = Dictionary(attributeDict.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
            guard let rawXML = lowered["xmlurl"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawXML.isEmpty,
                  let feedURL = URL(string: rawXML),
                  let scheme = feedURL.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  feedURL.host != nil else { return }
            let title = (lowered["title"] ?? lowered["text"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let htmlURL = lowered["htmlurl"].flatMap { raw -> URL? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: trimmed), let s = url.scheme?.lowercased(), s == "http" || s == "https" else { return nil }
                return url
            }
            subscriptions.append(OPMLSubscription(
                title: title.isEmpty ? (feedURL.host ?? feedURL.absoluteString) : title,
                feedURL: feedURL,
                websiteURL: htmlURL
            ))
        }
    }
}
