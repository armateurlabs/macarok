import Foundation

public enum RadioLibrary {
    public static let sourceID = "macarok-internet-radio"
    public static var source: SourceRecord { SourceRecord(id: sourceID, kind: .radio, name: "Internet Radio", location: "") }
}

public struct RadioStationRecord: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var sourceID: String
    public var name: String
    public var streamURL: String
    public var resolvedURL: String?
    public var directoryID: String?
    public var homepage: String?
    public var artworkURL: String?
    public var country: String
    public var countryCode: String
    public var language: String
    public var tags: String
    public var codec: String
    public var bitrate: Int
    public var isFavorite: Bool
    public var isHLS: Bool

    public init(id: String? = nil, sourceID: String = RadioLibrary.sourceID, name: String, streamURL: String,
                resolvedURL: String? = nil, directoryID: String? = nil, homepage: String? = nil,
                artworkURL: String? = nil, country: String = "", countryCode: String = "", language: String = "", tags: String = "",
                codec: String = "", bitrate: Int = 0, isFavorite: Bool = false, isHLS: Bool = false) {
        self.id = id ?? StableID.make(sourceID, "radio", directoryID ?? streamURL)
        self.sourceID = sourceID; self.name = name; self.streamURL = streamURL; self.resolvedURL = resolvedURL
        self.directoryID = directoryID; self.homepage = homepage; self.artworkURL = artworkURL
        self.country = country; self.countryCode = countryCode; self.language = language; self.tags = tags; self.codec = codec
        self.bitrate = max(0, bitrate); self.isFavorite = isFavorite; self.isHLS = isHLS
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sourceID = try c.decode(String.self, forKey: .sourceID)
        name = try c.decode(String.self, forKey: .name)
        streamURL = try c.decode(String.self, forKey: .streamURL)
        resolvedURL = try c.decodeIfPresent(String.self, forKey: .resolvedURL)
        directoryID = try c.decodeIfPresent(String.self, forKey: .directoryID)
        homepage = try c.decodeIfPresent(String.self, forKey: .homepage)
        artworkURL = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        country = try c.decodeIfPresent(String.self, forKey: .country) ?? ""
        countryCode = try c.decodeIfPresent(String.self, forKey: .countryCode) ?? ""
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? ""
        tags = try c.decodeIfPresent(String.self, forKey: .tags) ?? ""
        codec = try c.decodeIfPresent(String.self, forKey: .codec) ?? ""
        bitrate = max(0, try c.decodeIfPresent(Int.self, forKey: .bitrate) ?? 0)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        isHLS = try c.decodeIfPresent(Bool.self, forKey: .isHLS) ?? false
    }
    public var title: String { name }
    public var description: String {
        let formatLabel: String = {
            if isHLS {
                return codec.isEmpty ? "HLS" : (codec.uppercased() == "HLS" ? "HLS" : "\(codec) · HLS")
            }
            return codec
        }()
        return [country, language, formatLabel, bitrate > 0 ? "\(bitrate) kbps" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    public var track: TrackRecord {
        TrackRecord(id: id, sourceID: sourceID, albumID: StableID.make(sourceID, "stations"), title: name,
                    artist: "", albumArtist: "", album: "", genre: tags.isEmpty ? nil : tags,
                    duration: 0, fileURL: streamURL, remoteID: directoryID, format: codec.isEmpty ? "RADIO" : codec)
    }
}

public enum RadioError: LocalizedError, Sendable {
    case invalidURL, invalidResponse, hlsRequiresStandardTrust, playlistLoop, emptyPlaylist
    public var errorDescription: String? {
        switch self {
        case .invalidURL: "Enter a valid HTTP or HTTPS radio stream URL without embedded credentials."
        case .invalidResponse: "The radio service returned an invalid response."
        case .hlsRequiresStandardTrust: "HLS radio streams require a standard HTTP or system-trusted HTTPS connection."
        case .playlistLoop: "The radio playlist contains too many nested playlists."
        case .emptyPlaylist: "The playlist contains no supported radio stream."
        }
    }
    public static func validatedURL(_ text: String) throws -> URL {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { throw RadioError.invalidURL }
        return url
    }
}
