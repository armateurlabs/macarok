import Foundation

public struct AIToolDefinition: Sendable, Equatable {
    public var name: String
    public var description: String
    public var inputSchemaJSON: String
    public var risk: AIToolRisk

    public init(name: String, description: String, inputSchemaJSON: String, risk: AIToolRisk) {
        self.name = name
        self.description = description
        self.inputSchemaJSON = inputSchemaJSON
        self.risk = risk
    }
}

public struct AIThinkingBlock: Sendable, Equatable {
    public var thinking: String
    public var signature: String

    public init(thinking: String, signature: String) {
        self.thinking = thinking
        self.signature = signature
    }
}

public struct AIRequestMessage: Sendable, Equatable {
    public var role: AIRole
    public var content: String
    public var toolCallID: String?
    public var toolName: String?
    public var toolCalls: [AIToolCallTrace]
    public var thinkingBlocks: [AIThinkingBlock]

    public init(role: AIRole,
                content: String,
                toolCallID: String? = nil,
                toolName: String? = nil,
                toolCalls: [AIToolCallTrace] = [],
                thinkingBlocks: [AIThinkingBlock] = []) {
        self.role = role
        self.content = content
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.toolCalls = toolCalls
        self.thinkingBlocks = thinkingBlocks
    }
}

public struct AIRequest: Sendable {
    public var model: String
    public var systemPrompt: String
    public var messages: [AIRequestMessage]
    public var tools: [AIToolDefinition]
    public var temperature: Double
    public var topP: Double
    public var frequencyPenalty: Double
    public var presencePenalty: Double
    public var thinkingLevel: AIThinkingLevel
    public var maxOutputTokens: Int?
    public var stopSequences: [String]
    public var disableStreaming: Bool

    public init(model: String,
                systemPrompt: String,
                messages: [AIRequestMessage],
                tools: [AIToolDefinition] = [],
                temperature: Double = 1.0,
                topP: Double = 1.0,
                frequencyPenalty: Double = 0.0,
                presencePenalty: Double = 0.0,
                thinkingLevel: AIThinkingLevel = .low,
                maxOutputTokens: Int? = nil,
                stopSequences: [String] = [],
                disableStreaming: Bool = false) {
        self.model = model
        self.systemPrompt = systemPrompt
        self.messages = messages
        self.tools = tools
        self.temperature = temperature
        self.topP = topP
        self.frequencyPenalty = frequencyPenalty
        self.presencePenalty = presencePenalty
        self.thinkingLevel = thinkingLevel
        self.maxOutputTokens = maxOutputTokens
        self.stopSequences = stopSequences
        self.disableStreaming = disableStreaming
    }
}

public enum AIStreamEvent: Sendable, Equatable {
    case thinkingDelta(String)
    case thinkingBlockComplete(thinking: String, signature: String)
    case textDelta(String)
    case toolCall(id: String, name: String, argumentsJSON: String)
    case agentToolTrace(AIToolCallTrace)
    case usage(inputTokens: Int, outputTokens: Int)
    case finished
}

public enum AITransportError: LocalizedError, Sendable {
    case invalidEndpoint(String)
    case missingAPIKey(AIProviderKind)
    case httpError(statusCode: Int, message: String)
    case notConfigured(String)
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let url): "Invalid AI endpoint URL: \(url)"
        case .missingAPIKey(let provider): "No API key saved for \(provider.shortTitle). Add one in Settings › AI."
        case .httpError(let code, let message): "AI provider returned HTTP \(code): \(message)"
        case .notConfigured(let reason): reason
        case .unsupported(let reason): reason
        }
    }
}

public protocol AIAgentTransport: Sendable {
    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIStreamEvent, Error>
}

// MARK: - OpenAI & Local OpenAI-Compatible Transport (Ollama, LM Studio, llama.cpp, OpenAI)

public final class OpenAICompatibleTransport: AIAgentTransport, @unchecked Sendable {
    private let baseURLString: String
    private let apiKey: String?
    private let provider: AIProviderKind
    private let session: URLSession

    public init(baseURL: String, apiKey: String?, provider: AIProviderKind, session: URLSession = .shared) {
        self.baseURLString = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey
        self.provider = provider
        self.session = session
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let endpoint = Self.chatCompletionsURL(from: baseURLString) else {
                        throw AITransportError.invalidEndpoint(baseURLString)
                    }
                    if provider.requiresAPIKey, (apiKey ?? "").isEmpty {
                        throw AITransportError.missingAPIKey(provider)
                    }

                    let useStream = !request.disableStreaming
                    var urlRequest = URLRequest(url: endpoint)
                    urlRequest.httpMethod = "POST"
                    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    urlRequest.setValue(useStream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
                    if let apiKey, !apiKey.isEmpty {
                        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                    }

                    var payloadMessages: [[String: Any]] = []
                    if !request.systemPrompt.isEmpty {
                        payloadMessages.append(["role": "system", "content": request.systemPrompt])
                    }
                    for message in request.messages {
                        if message.role == .assistant && !message.toolCalls.isEmpty {
                            var obj: [String: Any] = ["role": "assistant"]
                            if !message.content.isEmpty { obj["content"] = message.content }
                            obj["tool_calls"] = message.toolCalls.map { call in
                                [
                                    "id": call.id,
                                    "type": "function",
                                    "function": [
                                        "name": call.name,
                                        "arguments": call.argumentsJSON.isEmpty ? "{}" : call.argumentsJSON
                                    ]
                                ]
                            }
                            payloadMessages.append(obj)
                        } else if message.role == .tool {
                            var obj: [String: Any] = [
                                "role": "tool",
                                "content": message.content
                            ]
                            if let toolCallID = message.toolCallID { obj["tool_call_id"] = toolCallID }
                            if let toolName = message.toolName { obj["name"] = toolName }
                            payloadMessages.append(obj)
                        } else {
                            payloadMessages.append([
                                "role": message.role.rawValue,
                                "content": message.content
                            ])
                        }
                    }

                    var body: [String: Any] = [
                        "model": request.model,
                        "messages": payloadMessages,
                        "stream": useStream,
                        "temperature": request.temperature,
                        "top_p": request.topP
                    ]
                    if abs(request.frequencyPenalty) > 0.001 {
                        body["frequency_penalty"] = request.frequencyPenalty
                    }
                    if abs(request.presencePenalty) > 0.001 {
                        body["presence_penalty"] = request.presencePenalty
                    }
                    if let maxOut = request.maxOutputTokens, maxOut > 0 {
                        body["max_tokens"] = maxOut
                    }
                    if !request.stopSequences.isEmpty {
                        body["stop"] = request.stopSequences
                    }
                    if provider == .openai {
                        if useStream { body["stream_options"] = ["include_usage": true] }
                        if let effort = request.thinkingLevel.openAIReasoningEffort {
                            body["reasoning_effort"] = effort
                        }
                    }
                    if !request.tools.isEmpty {
                        body["tools"] = request.tools.compactMap { tool -> [String: Any]? in
                            let schema = (try? JSONSerialization.jsonObject(with: Data(tool.inputSchemaJSON.utf8))) ?? ["type": "object", "properties": [:]]
                            return [
                                "type": "function",
                                "function": [
                                    "name": tool.name,
                                    "description": tool.description,
                                    "parameters": schema
                                ]
                            ]
                        }
                    }

                    urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

                    if !useStream {
                        let (data, response) = try await session.data(for: urlRequest)
                        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                            let msg = String(data: data.prefix(4_096), encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                            throw AITransportError.httpError(statusCode: http.statusCode, message: msg.trimmingCharacters(in: .whitespacesAndNewlines))
                        }
                        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                            if let usage = json["usage"] as? [String: Any] {
                                continuation.yield(.usage(inputTokens: usage["prompt_tokens"] as? Int ?? 0, outputTokens: usage["completion_tokens"] as? Int ?? 0))
                            }
                            if let choices = json["choices"] as? [[String: Any]], let msg = choices.first?["message"] as? [String: Any] {
                                if let reasoning = msg["reasoning_content"] as? String, !reasoning.isEmpty {
                                    continuation.yield(.thinkingDelta(reasoning))
                                }
                                if let content = msg["content"] as? String, !content.isEmpty {
                                    continuation.yield(.textDelta(content))
                                }
                                if let toolCalls = msg["tool_calls"] as? [[String: Any]] {
                                    for call in toolCalls {
                                        let id = call["id"] as? String ?? UUID().uuidString
                                        if let fn = call["function"] as? [String: Any], let name = fn["name"] as? String {
                                            let args = fn["arguments"] as? String ?? "{}"
                                            continuation.yield(.toolCall(id: id, name: name, argumentsJSON: args))
                                        }
                                    }
                                }
                            }
                        }
                        continuation.yield(.finished)
                        continuation.finish()
                        return
                    }

                    let (bytes, response) = try await session.bytes(for: urlRequest)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var errorData = Data()
                        for try await byte in bytes { errorData.append(byte); if errorData.count > 4_096 { break } }
                        let msg = String(data: errorData, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                        throw AITransportError.httpError(statusCode: http.statusCode, message: msg.trimmingCharacters(in: .whitespacesAndNewlines))
                    }

                    var pendingToolCalls: [Int: (id: String, name: String, args: String)] = [:]

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard trimmed.hasPrefix("data:") else { continue }
                        let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                        if let usage = json["usage"] as? [String: Any] {
                            let input = usage["prompt_tokens"] as? Int ?? 0
                            let output = usage["completion_tokens"] as? Int ?? 0
                            if input > 0 || output > 0 {
                                continuation.yield(.usage(inputTokens: input, outputTokens: output))
                            }
                        }

                        guard let choices = json["choices"] as? [[String: Any]], let first = choices.first else { continue }
                        if let delta = first["delta"] as? [String: Any] {
                            if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty {
                                continuation.yield(.thinkingDelta(reasoning))
                            }
                            if let content = delta["content"] as? String, !content.isEmpty {
                                continuation.yield(.textDelta(content))
                            }
                            if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                                for call in toolCalls {
                                    let index = call["index"] as? Int ?? 0
                                    var entry = pendingToolCalls[index] ?? (id: UUID().uuidString, name: "", args: "")
                                    if let id = call["id"] as? String, !id.isEmpty { entry.id = id }
                                    if let fn = call["function"] as? [String: Any] {
                                        if let name = fn["name"] as? String, !name.isEmpty { entry.name = name }
                                        if let args = fn["arguments"] as? String { entry.args += args }
                                    }
                                    pendingToolCalls[index] = entry
                                }
                            }
                        }
                    }

                    for index in pendingToolCalls.keys.sorted() {
                        if let call = pendingToolCalls[index], !call.name.isEmpty {
                            continuation.yield(.toolCall(id: call.id, name: call.name, argumentsJSON: call.args))
                        }
                    }
                    continuation.yield(.finished)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func chatCompletionsURL(from base: String) -> URL? {
        let trimmed = base.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("/chat/completions") { return URL(string: trimmed) }
        return URL(string: "\(trimmed)/chat/completions")
    }
}

// MARK: - Anthropic Messages API Transport

public final class AnthropicTransport: AIAgentTransport, @unchecked Sendable {
    private let baseURLString: String
    private let apiKey: String?
    private let session: URLSession

    public init(baseURL: String = "https://api.anthropic.com/v1", apiKey: String?, session: URLSession = .shared) {
        self.baseURLString = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey
        self.session = session
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let apiKey, !apiKey.isEmpty else {
                        throw AITransportError.missingAPIKey(.anthropic)
                    }
                    let trimmedBase = baseURLString.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                    let urlString = trimmedBase.hasSuffix("/messages") ? trimmedBase : "\(trimmedBase)/messages"
                    guard let endpoint = URL(string: urlString) else {
                        throw AITransportError.invalidEndpoint(baseURLString)
                    }

                    let useStream = !request.disableStreaming
                    var urlRequest = URLRequest(url: endpoint)
                    urlRequest.httpMethod = "POST"
                    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
                    urlRequest.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

                    var messages: [[String: Any]] = []
                    for msg in request.messages where msg.role != .system {
                        if msg.role == .assistant && (!msg.toolCalls.isEmpty || !msg.thinkingBlocks.isEmpty) {
                            var blocks: [[String: Any]] = []
                            for tb in msg.thinkingBlocks where !tb.signature.isEmpty {
                                blocks.append([
                                    "type": "thinking",
                                    "thinking": tb.thinking,
                                    "signature": tb.signature
                                ])
                            }
                            if !msg.content.isEmpty {
                                blocks.append(["type": "text", "text": msg.content])
                            }
                            for call in msg.toolCalls {
                                let inputObj = (try? JSONSerialization.jsonObject(with: Data((call.argumentsJSON.isEmpty ? "{}" : call.argumentsJSON).utf8))) ?? [:]
                                blocks.append([
                                    "type": "tool_use",
                                    "id": call.id,
                                    "name": call.name,
                                    "input": inputObj
                                ])
                            }
                            messages.append(["role": "assistant", "content": blocks])
                        } else if msg.role == .tool, let callID = msg.toolCallID {
                            let block: [String: Any] = [
                                "type": "tool_result",
                                "tool_use_id": callID,
                                "content": msg.content
                            ]
                            if var last = messages.last, (last["role"] as? String) == "user",
                               var existing = last["content"] as? [[String: Any]],
                               (existing.first?["type"] as? String) == "tool_result" {
                                existing.append(block)
                                last["content"] = existing
                                messages[messages.count - 1] = last
                            } else {
                                messages.append(["role": "user", "content": [block]])
                            }
                        } else {
                            messages.append(["role": msg.role == .assistant ? "assistant" : "user", "content": msg.content])
                        }
                    }

                    let desiredOutput = request.maxOutputTokens ?? 4_096
                    var body: [String: Any] = [
                        "model": request.model,
                        "max_tokens": max(desiredOutput, (request.thinkingLevel.anthropicBudgetTokens ?? 0) + 1_024),
                        "stream": useStream,
                        "messages": messages
                    ]
                    if !request.systemPrompt.isEmpty {
                        body["system"] = request.systemPrompt
                    }
                    if !request.stopSequences.isEmpty {
                        body["stop_sequences"] = request.stopSequences
                    }
                    if let budget = request.thinkingLevel.anthropicBudgetTokens {
                        body["thinking"] = ["type": "enabled", "budget_tokens": budget]
                        body["temperature"] = 1.0
                    } else {
                        body["temperature"] = min(max(request.temperature, 0.0), 1.0)
                        if request.topP < 0.999 {
                            body["top_p"] = request.topP
                        }
                    }
                    if !request.tools.isEmpty {
                        body["tools"] = request.tools.map { tool -> [String: Any] in
                            let schema = (try? JSONSerialization.jsonObject(with: Data(tool.inputSchemaJSON.utf8))) ?? ["type": "object", "properties": [:]]
                            return [
                                "name": tool.name,
                                "description": tool.description,
                                "input_schema": schema
                            ]
                        }
                    }

                    urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

                    if !useStream {
                        let (data, response) = try await session.data(for: urlRequest)
                        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                            let msg = String(data: data.prefix(4_096), encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                            throw AITransportError.httpError(statusCode: http.statusCode, message: msg.trimmingCharacters(in: .whitespacesAndNewlines))
                        }
                        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                            if let usage = json["usage"] as? [String: Any] {
                                continuation.yield(.usage(inputTokens: usage["input_tokens"] as? Int ?? 0, outputTokens: usage["output_tokens"] as? Int ?? 0))
                            }
                            if let blocks = json["content"] as? [[String: Any]] {
                                for block in blocks {
                                    let type = block["type"] as? String
                                    if type == "thinking", let t = block["thinking"] as? String {
                                        continuation.yield(.thinkingDelta(t))
                                        if let sig = block["signature"] as? String, !sig.isEmpty {
                                            continuation.yield(.thinkingBlockComplete(thinking: t, signature: sig))
                                        }
                                    } else if type == "text", let t = block["text"] as? String {
                                        continuation.yield(.textDelta(t))
                                    } else if type == "tool_use", let id = block["id"] as? String, let name = block["name"] as? String {
                                        let argsData = (try? JSONSerialization.data(withJSONObject: block["input"] ?? [:])) ?? Data("{}".utf8)
                                        let argsStr = String(data: argsData, encoding: .utf8) ?? "{}"
                                        continuation.yield(.toolCall(id: id, name: name, argumentsJSON: argsStr))
                                    }
                                }
                            }
                        }
                        continuation.yield(.finished)
                        continuation.finish()
                        return
                    }

                    let (bytes, response) = try await session.bytes(for: urlRequest)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var errorData = Data()
                        for try await byte in bytes { errorData.append(byte); if errorData.count > 4_096 { break } }
                        let msg = String(data: errorData, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                        throw AITransportError.httpError(statusCode: http.statusCode, message: msg.trimmingCharacters(in: .whitespacesAndNewlines))
                    }

                    var activeToolIndex: Int?
                    var activeToolID = ""
                    var activeToolName = ""
                    var activeToolJSON = ""
                    var activeThinkingIndex: Int?
                    var activeThinkingText = ""
                    var activeThinkingSignature = ""
                    var inputTokens = 0
                    var outputTokens = 0

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard trimmed.hasPrefix("data:") else { continue }
                        let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        guard let data = payload.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let type = json["type"] as? String else { continue }

                        switch type {
                        case "message_start":
                            if let msg = json["message"] as? [String: Any],
                               let usage = msg["usage"] as? [String: Any],
                               let inp = usage["input_tokens"] as? Int {
                                inputTokens = inp
                            }
                        case "content_block_start":
                            if let block = json["content_block"] as? [String: Any] {
                                let blockType = block["type"] as? String
                                if blockType == "tool_use" {
                                    activeToolIndex = json["index"] as? Int
                                    activeToolID = block["id"] as? String ?? UUID().uuidString
                                    activeToolName = block["name"] as? String ?? ""
                                    activeToolJSON = ""
                                } else if blockType == "thinking" {
                                    activeThinkingIndex = json["index"] as? Int
                                    activeThinkingText = ""
                                    activeThinkingSignature = ""
                                }
                            }
                        case "content_block_delta":
                            guard let delta = json["delta"] as? [String: Any],
                                  let deltaType = delta["type"] as? String else { continue }
                            if deltaType == "text_delta", let text = delta["text"] as? String {
                                continuation.yield(.textDelta(text))
                            } else if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String {
                                activeThinkingText += thinking
                                continuation.yield(.thinkingDelta(thinking))
                            } else if deltaType == "signature_delta", let sig = delta["signature"] as? String {
                                activeThinkingSignature += sig
                            } else if deltaType == "input_json_delta", let partial = delta["partial_json"] as? String {
                                activeToolJSON += partial
                            }
                        case "content_block_stop":
                            if activeToolIndex != nil, !activeToolName.isEmpty {
                                continuation.yield(.toolCall(id: activeToolID, name: activeToolName, argumentsJSON: activeToolJSON))
                                activeToolIndex = nil
                                activeToolID = ""
                                activeToolName = ""
                                activeToolJSON = ""
                            }
                            if activeThinkingIndex != nil {
                                if !activeThinkingSignature.isEmpty {
                                    continuation.yield(.thinkingBlockComplete(thinking: activeThinkingText, signature: activeThinkingSignature))
                                }
                                activeThinkingIndex = nil
                                activeThinkingText = ""
                                activeThinkingSignature = ""
                            }
                        case "message_delta":
                            if let usage = json["usage"] as? [String: Any],
                               let out = usage["output_tokens"] as? Int {
                                outputTokens = out
                            }
                        default:
                            break
                        }
                    }

                    if inputTokens > 0 || outputTokens > 0 {
                        continuation.yield(.usage(inputTokens: inputTokens, outputTokens: outputTokens))
                    }
                    continuation.yield(.finished)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

public enum AITransportFactory {
    public static func make(
        configuration: AIConfiguration,
        keyStore: AIAPIKeyStoring = AIKeychainStore(),
        mcpServersForACP: [ACPMCPServerDescriptor] = [],
        acpPermissionMode: ACPPermissionMode = .allowReadAndInteractive
    ) -> any AIAgentTransport {
        switch configuration.provider {
        case .acp:
            return ACPTransport(
                commandLine: configuration.acpCommand,
                mcpServers: mcpServersForACP,
                permissionMode: acpPermissionMode
            )
        case .local:
            return OpenAICompatibleTransport(baseURL: configuration.localBaseURL, apiKey: nil, provider: .local)
        case .openai:
            return OpenAICompatibleTransport(baseURL: configuration.openAIBaseURL, apiKey: keyStore.apiKey(for: .openai), provider: .openai)
        case .anthropic:
            return AnthropicTransport(baseURL: configuration.anthropicBaseURL, apiKey: keyStore.apiKey(for: .anthropic))
        }
    }
}
