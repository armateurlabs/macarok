import Foundation

public struct AIDiscoveredModel: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var displayName: String
    public var ownedBy: String?

    public init(id: String, displayName: String? = nil, ownedBy: String? = nil) {
        self.id = id
        self.displayName = (displayName?.isEmpty == false) ? displayName! : id
        self.ownedBy = ownedBy
    }
}

public final class AIModelDiscoveryClient: @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func discoverModels(configuration: AIConfiguration, keyStore: AIAPIKeyStoring = AIKeychainStore()) async throws -> [AIDiscoveredModel] {
        switch configuration.provider {
        case .acp:
            return [AIDiscoveredModel(id: "default", displayName: "Agent Default")]
        case .local:
            return try await discoverLocalModels(baseURL: configuration.localBaseURL)
        case .openai:
            let key = keyStore.apiKey(for: .openai)
            guard let key, !key.isEmpty else { throw AITransportError.missingAPIKey(.openai) }
            return try await discoverOpenAIModels(baseURL: configuration.openAIBaseURL, apiKey: key)
        case .anthropic:
            let key = keyStore.apiKey(for: .anthropic)
            guard let key, !key.isEmpty else { throw AITransportError.missingAPIKey(.anthropic) }
            return try await discoverAnthropicModels(baseURL: configuration.anthropicBaseURL, apiKey: key)
        }
    }

    private func discoverLocalModels(baseURL: String) async throws -> [AIDiscoveredModel] {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty else { throw AITransportError.invalidEndpoint(baseURL) }

        // 1. Standard OpenAI-compatible /models endpoint (Ollama /v1/models, LM Studio, llama.cpp, vLLM)
        let modelsURLString = trimmed.hasSuffix("/models") ? trimmed : "\(trimmed)/models"
        if let url = URL(string: modelsURLString),
           let models = try? await fetchOpenAIModelList(url: url, apiKey: nil),
           !models.isEmpty {
            return models
        }

        // 2. Fallback to native Ollama /api/tags endpoint
        let root = trimmed.hasSuffix("/v1") ? String(trimmed.dropLast(3)) : trimmed
        guard let tagsURL = URL(string: "\(root)/api/tags") else {
            throw AITransportError.invalidEndpoint(baseURL)
        }
        var request = URLRequest(url: tagsURL)
        request.timeoutInterval = 8
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AITransportError.httpError(statusCode: http.statusCode, message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["models"] as? [[String: Any]] else {
            return []
        }
        let discovered = list.compactMap { entry -> AIDiscoveredModel? in
            guard let name = entry["name"] as? String, !name.isEmpty else { return nil }
            return AIDiscoveredModel(id: name, displayName: name, ownedBy: "ollama")
        }
        return discovered.sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    private func discoverOpenAIModels(baseURL: String, apiKey: String) async throws -> [AIDiscoveredModel] {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let urlString = trimmed.hasSuffix("/models") ? trimmed : "\(trimmed)/models"
        guard let url = URL(string: urlString) else { throw AITransportError.invalidEndpoint(baseURL) }
        let all = try await fetchOpenAIModelList(url: url, apiKey: apiKey)
        // Filter out non-chat utility models (embeddings, tts, whisper, dall-e, moderation) when chat models are present.
        let excludedPrefixes = ["text-embedding", "embedding", "tts-", "whisper", "dall-e", "omni-moderation", "text-moderation", "babbage", "davinci"]
        let filtered = all.filter { model in
            let lower = model.id.lowercased()
            return !excludedPrefixes.contains { lower.hasPrefix($0) }
        }
        return filtered.isEmpty ? all : filtered
    }

    private func fetchOpenAIModelList(url: URL, apiKey: String?) async throws -> [AIDiscoveredModel] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let msg = String(data: data.prefix(512), encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw AITransportError.httpError(statusCode: http.statusCode, message: msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            return []
        }
        var seen = Set<String>()
        var result: [AIDiscoveredModel] = []
        for entry in list {
            guard let id = entry["id"] as? String, !id.isEmpty, seen.insert(id).inserted else { continue }
            let ownedBy = entry["owned_by"] as? String
            result.append(AIDiscoveredModel(id: id, displayName: id, ownedBy: ownedBy))
        }
        return result.sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    private func discoverAnthropicModels(baseURL: String, apiKey: String) async throws -> [AIDiscoveredModel] {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let urlString = trimmed.hasSuffix("/models") ? trimmed : "\(trimmed)/models"
        guard let url = URL(string: urlString) else { throw AITransportError.invalidEndpoint(baseURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let msg = String(data: data.prefix(512), encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw AITransportError.httpError(statusCode: http.statusCode, message: msg.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            return []
        }
        var seen = Set<String>()
        var result: [AIDiscoveredModel] = []
        for entry in list {
            guard let id = entry["id"] as? String, !id.isEmpty, seen.insert(id).inserted else { continue }
            let displayName = entry["display_name"] as? String
            result.append(AIDiscoveredModel(id: id, displayName: displayName, ownedBy: "anthropic"))
        }
        return result
    }
}
