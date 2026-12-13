import Foundation

public enum AIMCPTransportKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case http
    case stdio

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .http: "HTTP (JSON-RPC / Streamable MCP)"
        case .stdio: "Local Command (stdio)"
        }
    }
}

public struct AIMCPServerConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var transport: AIMCPTransportKind
    public var url: String
    public var command: String
    public var enabled: Bool
    public var allowWrite: Bool

    public init(id: String = UUID().uuidString,
                name: String,
                transport: AIMCPTransportKind = .http,
                url: String = "",
                command: String = "",
                enabled: Bool = true,
                allowWrite: Bool = false) {
        self.id = id
        self.name = name
        self.transport = transport
        self.url = url
        self.command = command
        self.enabled = enabled
        self.allowWrite = allowWrite
    }

    public var slug: String {
        let lower = name.lowercased()
        let cleaned = lower.map { ch -> Character in
            (ch.isLetter || ch.isNumber) ? ch : "_"
        }
        let collapsed = String(cleaned).replacingOccurrences(of: "_+", with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return collapsed.isEmpty ? "server" : String(collapsed.prefix(24))
    }
}

public struct AIMCPDiscoveredTool: Equatable, Sendable {
    public var serverID: String
    public var serverName: String
    public var remoteName: String
    public var exposedName: String
    public var description: String
    public var inputSchemaJSON: String
    public var allowWrite: Bool

    public init(serverID: String,
                serverName: String,
                remoteName: String,
                exposedName: String,
                description: String,
                inputSchemaJSON: String,
                allowWrite: Bool) {
        self.serverID = serverID
        self.serverName = serverName
        self.remoteName = remoteName
        self.exposedName = exposedName
        self.description = description
        self.inputSchemaJSON = inputSchemaJSON
        self.allowWrite = allowWrite
    }

    public var definition: AIToolDefinition {
        AIToolDefinition(
            name: exposedName,
            description: "[MCP: \(serverName)] \(description)",
            inputSchemaJSON: inputSchemaJSON,
            risk: allowWrite ? .mutating : .readOnly
        )
    }
}

public enum AIMCPError: LocalizedError, Sendable {
    case invalidEndpoint(String)
    case commandNotFound(String)
    case protocolError(String)
    case httpStatus(Int, String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let raw): "Invalid MCP server URL: \(raw)"
        case .commandNotFound(let cmd): "MCP executable not found in PATH: \(cmd)"
        case .protocolError(let msg): "MCP error: \(msg)"
        case .httpStatus(let code, let msg): "MCP HTTP \(code): \(msg)"
        }
    }
}

/// Lightweight JSON-RPC 2.0 MCP client supporting HTTP and stdio servers for tool discovery & invocation.
public final class AIMCPClient: @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func listTools(server: AIMCPServerConfig) async throws -> [AIMCPDiscoveredTool] {
        let response: [String: Any]
        switch server.transport {
        case .http:
            _ = try? await sendHTTP(server: server, method: "initialize", params: initializeParams())
            response = try await sendHTTP(server: server, method: "tools/list", params: [:])
        case .stdio:
            let responses = try await runStdioSequence(server: server, calls: [
                (id: 1, method: "initialize", params: initializeParams()),
                (id: 2, method: "tools/list", params: [:])
            ])
            guard let listResp = responses[2] else {
                throw AIMCPError.protocolError("No tools/list response from stdio MCP server.")
            }
            response = listResp
        }

        if let error = response["error"] as? [String: Any], let msg = error["message"] as? String {
            throw AIMCPError.protocolError(msg)
        }
        guard let result = response["result"] as? [String: Any],
              let tools = result["tools"] as? [[String: Any]] else {
            return []
        }

        return tools.compactMap { entry -> AIMCPDiscoveredTool? in
            guard let remoteName = entry["name"] as? String, !remoteName.isEmpty else { return nil }
            let desc = (entry["description"] as? String) ?? "MCP tool \(remoteName)"
            let schemaObj = entry["inputSchema"] ?? ["type": "object", "properties": [:]]
            let schemaData = (try? JSONSerialization.data(withJSONObject: schemaObj)) ?? Data(#"{"type":"object","properties":{}}"#.utf8)
            let schemaJSON = String(data: schemaData, encoding: .utf8) ?? #"{"type":"object","properties":{}}"#
            let safeRemote = remoteName.map { ($0.isLetter || $0.isNumber || $0 == "_") ? $0 : "_" }
            let exposed = "mcp_\(server.slug)_\(String(safeRemote))"
            return AIMCPDiscoveredTool(
                serverID: server.id,
                serverName: server.name,
                remoteName: remoteName,
                exposedName: String(exposed.prefix(63)),
                description: desc,
                inputSchemaJSON: schemaJSON,
                allowWrite: server.allowWrite
            )
        }
    }

    public func callTool(server: AIMCPServerConfig, toolName: String, argumentsJSON: String) async throws -> String {
        let argsObj = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8)) as? [String: Any]) ?? [:]
        let params: [String: Any] = ["name": toolName, "arguments": argsObj]

        let response: [String: Any]
        switch server.transport {
        case .http:
            response = try await sendHTTP(server: server, method: "tools/call", params: params)
        case .stdio:
            let responses = try await runStdioSequence(server: server, calls: [
                (id: 1, method: "initialize", params: initializeParams()),
                (id: 2, method: "tools/call", params: params)
            ])
            guard let callResp = responses[2] else {
                throw AIMCPError.protocolError("No tools/call response from stdio MCP server.")
            }
            response = callResp
        }

        if let error = response["error"] as? [String: Any], let msg = error["message"] as? String {
            throw AIMCPError.protocolError(msg)
        }
        guard let result = response["result"] as? [String: Any] else {
            return "{}"
        }
        if let contentBlocks = result["content"] as? [[String: Any]] {
            let texts = contentBlocks.compactMap { $0["text"] as? String }
            if !texts.isEmpty {
                return texts.joined(separator: "\n")
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: result),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    private func initializeParams() -> [String: Any] {
        [
            "protocolVersion": "2024-11-05",
            "capabilities": [:],
            "clientInfo": ["name": "Macarok", "version": "1.2.1"]
        ]
    }

    private func sendHTTP(server: AIMCPServerConfig, method: String, params: [String: Any]) async throws -> [String: Any] {
        let trimmed = server.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" else {
            throw AIMCPError.invalidEndpoint(server.url)
        }
        let bodyObj: [String: Any] = [
            "jsonrpc": "2.0",
            "id": Int.random(in: 1...999_999),
            "method": method,
            "params": params
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let msg = String(data: data.prefix(512), encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw AIMCPError.httpStatus(http.statusCode, msg)
        }
        if let direct = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return direct
        }
        // Support SSE-wrapped JSON-RPC responses (Streamable HTTP)
        if let rawText = String(data: data, encoding: .utf8) {
            for line in rawText.components(separatedBy: .newlines) {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("data:") {
                    let payload = String(t.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if let d = payload.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                        return obj
                    }
                }
            }
        }
        throw AIMCPError.protocolError("Invalid JSON-RPC payload from \(trimmed)")
    }

    private func runStdioSequence(server: AIMCPServerConfig,
                                  calls: [(id: Int, method: String, params: [String: Any])]) async throws -> [Int: [String: Any]] {
        let parts = Self.splitCommandLine(server.command)
        guard let first = parts.first, !first.isEmpty else {
            throw AIMCPError.commandNotFound(server.command)
        }
        guard let executable = ShellPathResolver.resolveExecutable(first) else {
            throw AIMCPError.commandNotFound(first)
        }
        let args = Array(parts.dropFirst())
        let payloadLines: [String] = try calls.map { call in
            let obj: [String: Any] = ["jsonrpc": "2.0", "id": call.id, "method": call.method, "params": call.params]
            let data = try JSONSerialization.data(withJSONObject: obj)
            return (String(data: data, encoding: .utf8) ?? "{}") + "\n"
        }
        let inputString = payloadLines.joined()

        return try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = args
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

            try process.run()
            stdinPipe.fileHandleForWriting.write(Data(inputString.utf8))
            try? stdinPipe.fileHandleForWriting.close()

            let deadline = Date().addingTimeInterval(15)
            while process.isRunning && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if process.isRunning { process.terminate() }

            let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let outText = String(data: outData, encoding: .utf8) ?? ""
            var byID: [Int: [String: Any]] = [:]
            for line in outText.components(separatedBy: .newlines) {
                let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty, let d = t.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                      let id = obj["id"] as? Int else { continue }
                byID[id] = obj
            }
            if byID.isEmpty {
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !errText.isEmpty {
                    throw AIMCPError.protocolError(errText)
                }
            }
            return byID
        }.value
    }

    static func splitCommandLine(_ command: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        for ch in command {
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty { result.append(current); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
