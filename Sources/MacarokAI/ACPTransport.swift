import Foundation

/// Descriptor for an MCP server passed into an ACP agent's `session/new` payload.
public struct ACPMCPServerDescriptor: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case http(url: String, headers: [String: String])
        case stdio(command: String, args: [String], env: [String: String])
    }

    public var name: String
    public var kind: Kind

    public init(name: String, kind: Kind) {
        self.name = name
        self.kind = kind
    }

    func toACPJSON() -> [String: Any] {
        switch kind {
        case .http(let url, let headers):
            let headerArray = headers.map { ["name": $0.key, "value": $0.value] }
            return [
                "type": "http",
                "name": name,
                "url": url,
                "headers": headerArray
            ]
        case .stdio(let command, let args, let env):
            let envArray = env.map { ["name": $0.key, "value": $0.value] }
            return [
                "type": "stdio",
                "name": name,
                "command": command,
                "args": args,
                "env": envArray
            ]
        }
    }
}

public enum ACPPermissionMode: Sendable, Equatable {
    case allowAll
    case allowReadAndInteractive
    case denyAll
}

/// Real Agent Client Protocol (ACP) JSON-RPC 2.0 `stdio` transport.
/// Connects to CLIs such as `claude --acp`, `codex --acp`, `gemini --acp`, or custom ACP bridges.
public final class ACPTransport: AIAgentTransport, @unchecked Sendable {
    public let commandLine: String
    public let mcpServers: [ACPMCPServerDescriptor]
    public let permissionMode: ACPPermissionMode
    public let workingDirectory: String

    public init(
        commandLine: String,
        mcpServers: [ACPMCPServerDescriptor] = [],
        permissionMode: ACPPermissionMode = .allowReadAndInteractive,
        workingDirectory: String = NSHomeDirectory()
    ) {
        self.commandLine = commandLine
        self.mcpServers = mcpServers
        self.permissionMode = permissionMode
        self.workingDirectory = workingDirectory
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            // Agent processes stay below playback and the UI: they are network-bound and a slower turn is acceptable.
            let task = Task.detached(priority: .utility) { [commandLine, mcpServers, permissionMode, workingDirectory] in
                let parts = Self.parseCommandLine(commandLine)
                guard let binary = parts.first, !binary.isEmpty else {
                    continuation.finish(throwing: AITransportError.notConfigured("ACP command is empty. Configure it in Settings › AI (e.g. `claude --acp`)."))
                    return
                }
                guard let resolved = ShellPathResolver.resolveExecutable(binary) else {
                    continuation.finish(throwing: AITransportError.notConfigured(
                        "ACP executable `\(binary)` was not found in your login PATH. Install it or specify its full path in Settings › AI."
                    ))
                    return
                }

                let process = Process()
                process.executableURL = URL(fileURLWithPath: resolved)
                process.arguments = Array(parts.dropFirst())
                process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
                process.qualityOfService = .utility

                var env = ProcessInfo.processInfo.environment
                env["PATH"] = ShellPathResolver.resolvedPATH(environment: env)
                process.environment = env

                let stdinPipe = Pipe()
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardInput = stdinPipe
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let stderrBox = LockedString()
                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty, let text = String(data: chunk, encoding: .utf8) else { return }
                    stderrBox.append(text)
                }

                let cleanup: @Sendable () -> Void = {
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    try? stdinPipe.fileHandleForWriting.close()
                    if process.isRunning {
                        process.terminate()
                    }
                }

                continuation.onTermination = { _ in
                    cleanup()
                }

                do {
                    try process.run()
                } catch {
                    cleanup()
                    continuation.finish(throwing: AITransportError.notConfigured("Could not launch ACP agent `\(commandLine)`: \(error.localizedDescription)"))
                    return
                }

                let writer = ACPJSONRPCWriter(handle: stdinPipe.fileHandleForWriting)
                let reader = ACPLineReader(handle: stdoutPipe.fileHandleForReading)

                do {
                    // 1. ACP initialize handshake
                    try writer.sendRequest(
                        id: 1,
                        method: "initialize",
                        params: [
                            "protocolVersion": 1,
                            "clientCapabilities": [
                                "fs": ["readTextFile": false, "writeTextFile": false],
                                "terminal": false
                            ],
                            "clientInfo": [
                                "name": "Macarok",
                                "version": "1.2.1"
                            ]
                        ]
                    )
                    _ = try await Self.awaitResponse(
                        expectedID: 1,
                        reader: reader,
                        writer: writer,
                        permissionMode: permissionMode,
                        continuation: continuation
                    )

                    // 2. ACP session/new (attaching Macarok's native MCP bridge + enabled MCP servers)
                    let sessionParams: [String: Any] = [
                        "cwd": workingDirectory,
                        "mcpServers": mcpServers.map { $0.toACPJSON() }
                    ]
                    try writer.sendRequest(id: 2, method: "session/new", params: sessionParams)
                    let sessionResult = try await Self.awaitResponse(
                        expectedID: 2,
                        reader: reader,
                        writer: writer,
                        permissionMode: permissionMode,
                        continuation: continuation
                    )
                    let sessionID = (sessionResult["sessionId"] as? String)
                        ?? (sessionResult["id"] as? String)
                        ?? "default"

                    // 3. ACP session/prompt with full conversation & Macarok context
                    let promptText = Self.composePrompt(from: request)
                    var promptParams: [String: Any] = [
                        "sessionId": sessionID,
                        "prompt": [["type": "text", "text": promptText]]
                    ]
                    if !request.model.isEmpty && request.model != "default" {
                        promptParams["model"] = request.model
                    }
                    try writer.sendRequest(id: 3, method: "session/prompt", params: promptParams)
                    let promptResult = try await Self.awaitResponse(
                        expectedID: 3,
                        reader: reader,
                        writer: writer,
                        permissionMode: permissionMode,
                        continuation: continuation
                    )

                    // Extract optional usage if the ACP agent reports token counts
                    if let usage = promptResult["usage"] as? [String: Any] {
                        let inp = (usage["inputTokens"] as? Int) ?? (usage["input_tokens"] as? Int) ?? 0
                        let out = (usage["outputTokens"] as? Int) ?? (usage["output_tokens"] as? Int) ?? 0
                        if inp > 0 || out > 0 {
                            continuation.yield(.usage(inputTokens: inp, outputTokens: out))
                        }
                    }

                    cleanup()
                    continuation.yield(.finished)
                    continuation.finish()
                } catch is CancellationError {
                    cleanup()
                    continuation.finish()
                } catch {
                    cleanup()
                    let stderrExcerpt = stderrBox.snapshot().trimmingCharacters(in: .whitespacesAndNewlines)
                    if !stderrExcerpt.isEmpty {
                        let trimmed = String(stderrExcerpt.prefix(400))
                        continuation.finish(throwing: AITransportError.notConfigured("\(error.localizedDescription)\nACP stderr: \(trimmed)"))
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - JSON-RPC message pump

    private static func awaitResponse(
        expectedID: Int,
        reader: ACPLineReader,
        writer: ACPJSONRPCWriter,
        permissionMode: ACPPermissionMode,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws -> [String: Any] {
        while let line = reader.nextLine() {
            if Task.isCancelled { throw CancellationError() }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            // Response to one of our requests
            if let respID = parseID(json["id"]), json["method"] == nil {
                if respID == expectedID {
                    if let err = json["error"] as? [String: Any] {
                        let msg = err["message"] as? String ?? "ACP agent returned an error."
                        throw AITransportError.notConfigured("ACP error: \(msg)")
                    }
                    return (json["result"] as? [String: Any]) ?? [:]
                }
                continue
            }

            // Notification or server-to-client request
            guard let method = json["method"] as? String else { continue }
            let params = json["params"] as? [String: Any] ?? [:]

            switch method {
            case "session/update":
                handleSessionUpdate(params: params, continuation: continuation)

            case "session/request_permission":
                if let reqID = json["id"] {
                    let reply = buildPermissionReply(params: params, permissionMode: permissionMode)
                    try? writer.sendResponse(id: reqID, result: reply)
                }

            default:
                // If the agent sends an unknown server request expecting a reply, return Method Not Found cleanly.
                if let reqID = json["id"] {
                    try? writer.sendError(id: reqID, code: -32601, message: "Unsupported client method: \(method)")
                }
            }
        }
        throw AITransportError.notConfigured("ACP agent exited before completing the request.")
    }

    private static func handleSessionUpdate(
        params: [String: Any],
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) {
        let update = (params["update"] as? [String: Any]) ?? params
        let kind = (update["sessionUpdate"] as? String)
            ?? (update["type"] as? String)
            ?? ""

        switch kind {
        case "agent_message_chunk", "message_chunk":
            if let text = extractText(from: update) {
                continuation.yield(.textDelta(text))
            }

        case "agent_thought_chunk", "thought_chunk":
            if let text = extractText(from: update) {
                continuation.yield(.thinkingDelta(text))
            }

        case "tool_call", "tool_call_update":
            let id = (update["toolCallId"] as? String) ?? (update["id"] as? String) ?? UUID().uuidString
            let title = (update["title"] as? String) ?? (update["name"] as? String) ?? "ACP Tool"
            let rawStatus = (update["status"] as? String) ?? "completed"
            let status: String
            switch rawStatus.lowercased() {
            case "completed", "done", "succeeded": status = "completed"
            case "failed", "error": status = "error"
            case "cancelled", "denied": status = "denied"
            default: status = "pending"
            }
            let argsString: String
            if let rawInput = update["rawInput"] {
                if let str = rawInput as? String {
                    argsString = str
                } else if let data = try? JSONSerialization.data(withJSONObject: rawInput),
                          let str = String(data: data, encoding: .utf8) {
                    argsString = str
                } else {
                    argsString = "{}"
                }
            } else {
                argsString = "{}"
            }
            var preview: String?
            if let rawOutput = update["rawOutput"] {
                if let str = rawOutput as? String {
                    preview = String(str.prefix(400))
                } else if let data = try? JSONSerialization.data(withJSONObject: rawOutput),
                          let str = String(data: data, encoding: .utf8) {
                    preview = String(str.prefix(400))
                }
            } else if let contentText = extractText(from: update) {
                preview = String(contentText.prefix(400))
            }
            continuation.yield(.agentToolTrace(AIToolCallTrace(
                id: id,
                name: title,
                argumentsJSON: argsString,
                outputPreview: preview,
                status: status
            )))

        default:
            break
        }
    }

    private static func extractText(from dict: [String: Any]) -> String? {
        if let content = dict["content"] as? [String: Any], let text = content["text"] as? String, !text.isEmpty {
            return text
        }
        if let contentArray = dict["content"] as? [[String: Any]] {
            let joined = contentArray.compactMap { $0["text"] as? String }.joined()
            return joined.isEmpty ? nil : joined
        }
        if let text = dict["text"] as? String, !text.isEmpty {
            return text
        }
        return nil
    }

    private static func buildPermissionReply(params: [String: Any], permissionMode: ACPPermissionMode) -> [String: Any] {
        let options = params["options"] as? [[String: Any]] ?? []
        let pickKind: (String) -> String? = { target in
            options.first(where: { ($0["kind"] as? String) == target })?["optionId"] as? String
        }

        switch permissionMode {
        case .allowAll:
            if let id = pickKind("allow_once") ?? pickKind("allow_always") ?? (options.first?["optionId"] as? String) {
                return ["outcome": ["outcome": "selected", "optionId": id]]
            }
        case .allowReadAndInteractive:
            let toolCall = params["toolCall"] as? [String: Any]
            let title = ((toolCall?["title"] as? String) ?? "").lowercased()
            let looksDestructive = title.contains("delete") || title.contains("remove") || title.contains("rm ") || title.contains("write") || title.contains("bash") || title.contains("shell")
            if !looksDestructive, let id = pickKind("allow_once") ?? pickKind("allow_always") {
                return ["outcome": ["outcome": "selected", "optionId": id]]
            }
            if let id = pickKind("reject_once") ?? pickKind("reject_always") {
                return ["outcome": ["outcome": "selected", "optionId": id]]
            }
        case .denyAll:
            if let id = pickKind("reject_once") ?? pickKind("reject_always") {
                return ["outcome": ["outcome": "selected", "optionId": id]]
            }
        }
        return ["outcome": ["outcome": "cancelled"]]
    }

    private static func parseID(_ value: Any?) -> Int? {
        if let intVal = value as? Int { return intVal }
        if let numVal = value as? NSNumber { return numVal.intValue }
        if let strVal = value as? String { return Int(strVal) }
        return nil
    }

    public static func composePrompt(from request: AIRequest) -> String {
        var sections: [String] = []
        let sys = request.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sys.isEmpty {
            sections.append("System Context:\n\(sys)")
        }
        if request.messages.count > 1 {
            let prior = request.messages.dropLast().map { msg -> String in
                let label = msg.role == .user ? "User" : "Assistant"
                return "\(label): \(msg.content)"
            }.joined(separator: "\n\n")
            sections.append("Conversation History:\n\(prior)")
        }
        if let last = request.messages.last {
            sections.append("User Request:\n\(last.content)")
        }
        return sections.joined(separator: "\n\n---\n\n")
    }

    /// Splits a command line into argv tokens, honoring single and double quotes.
    public static func parseCommandLine(_ command: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false

        for ch in command {
            if escaping {
                current.append(ch)
                escaping = false
                continue
            }
            if ch == "\\" && quote != "'" {
                escaping = true
                continue
            }
            if let active = quote {
                if ch == active {
                    quote = nil
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }
}

private final class ACPJSONRPCWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()

    init(handle: FileHandle) {
        self.handle = handle
    }

    func sendRequest(id: Int, method: String, params: [String: Any]) throws {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params
        ]
        try writeJSON(payload)
    }

    func sendResponse(id: Any, result: [String: Any]) throws {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ]
        try writeJSON(payload)
    }

    func sendError(id: Any, code: Int, message: String) throws {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "error": ["code": code, "message": message]
        ]
        try writeJSON(payload)
    }

    private func writeJSON(_ object: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0A) // newline
        lock.lock()
        defer { lock.unlock() }
        try handle.write(contentsOf: data)
    }
}

private final class ACPLineReader: @unchecked Sendable {
    private let handle: FileHandle
    private var buffer = Data()

    init(handle: FileHandle) {
        self.handle = handle
    }

    func nextLine() -> String? {
        while true {
            if let newlineIdx = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[..<newlineIdx]
                buffer.removeSubrange(...newlineIdx)
                return String(data: lineData, encoding: .utf8) ?? ""
            }
            let chunk = handle.availableData
            if chunk.isEmpty {
                if buffer.isEmpty { return nil }
                let remaining = buffer
                buffer.removeAll()
                return String(data: remaining, encoding: .utf8)
            }
            buffer.append(chunk)
        }
    }
}

private final class LockedString: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""

    func append(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        value += text
    }

    func snapshot() -> String {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
