import Foundation
import Network

/// Lightweight loopback-only (`127.0.0.1`) MCP HTTP JSON-RPC 2.0 server so external ACP agents
/// (`claude --acp`, `codex --acp`, `gemini --acp`) can invoke Macarok's native tools securely.
public final class AILocalMCPBridge: @unchecked Sendable {
    public typealias ToolExecutor = @Sendable (_ toolName: String, _ argumentsJSON: String) async -> String

    private let tools: [AIToolDefinition]
    private let executor: ToolExecutor
    private let bearerToken: String
    private let queue = DispatchQueue(label: "com.armateurlabs.Macarok.localMCPBridge", qos: .userInitiated)
    private var listener: NWListener?
    private var portValue: UInt16 = 0

    public init(tools: [AIToolDefinition], executor: @escaping ToolExecutor) {
        self.tools = tools
        self.executor = executor
        self.bearerToken = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    public func start() async throws -> (url: URL, bearerToken: String) {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

        let listener = try NWListener(using: params)
        self.listener = listener

        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = OneShotResume()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let assigned = listener.port?.rawValue, assigned > 0, once.claim() {
                        continuation.resume(returning: assigned)
                    }
                case .failed(let error):
                    if once.claim() {
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if once.claim() {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            listener.start(queue: queue)
        }

        portValue = port
        guard let url = URL(string: "http://127.0.0.1:\(port)/mcp") else {
            throw AITransportError.invalidEndpoint("http://127.0.0.1:\(port)/mcp")
        }
        return (url, bearerToken)
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    deinit {
        listener?.cancel()
    }

    // MARK: - HTTP Connection Handling

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if error != nil {
                connection.cancel()
                return
            }
            var updated = buffer
            if let data { updated.append(data) }

            if let parsed = Self.parseHTTPRequest(from: updated) {
                Task { [weak self] in
                    guard let self else { connection.cancel(); return }
                    let responseData = await self.processHTTPRequest(parsed)
                    connection.send(content: responseData, completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                }
                return
            }

            if isComplete || updated.count > 4_000_000 {
                let bad = Self.httpResponse(status: "400 Bad Request", body: Data())
                connection.send(content: bad, completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            self.receiveHTTPRequest(on: connection, buffer: updated)
        }
    }

    private struct ParsedHTTPRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private static func parseHTTPRequest(from data: Data) -> ParsedHTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = data.range(of: separator) else { return nil }
        guard let headerText = String(data: data[..<headerEnd.lowerBound], encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headerEnd.upperBound
        let availableBody = data.count - bodyStart
        guard availableBody >= contentLength else { return nil }
        let body = data[bodyStart..<(bodyStart + contentLength)]
        return ParsedHTTPRequest(method: method, path: path, headers: headers, body: Data(body))
    }

    private func processHTTPRequest(_ req: ParsedHTTPRequest) async -> Data {
        let expectedAuth = "Bearer \(bearerToken)"
        guard req.headers["authorization"] == expectedAuth else {
            return Self.httpResponse(status: "401 Unauthorized", body: Data(#"{"error":"unauthorized"}"#.utf8))
        }
        guard req.method == "POST" else {
            return Self.httpResponse(status: "405 Method Not Allowed", body: Data())
        }
        guard let json = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
              let method = json["method"] as? String else {
            return Self.httpResponse(status: "400 Bad Request", body: Data(#"{"jsonrpc":"2.0","error":{"code":-32700,"message":"Parse error"}}"#.utf8))
        }

        let id = json["id"]
        let params = json["params"] as? [String: Any] ?? [:]

        // Notifications have no id
        if id == nil {
            return Self.httpResponse(status: "202 Accepted", body: Data())
        }

        let resultPayload: Any
        switch method {
        case "initialize":
            resultPayload = [
                "protocolVersion": "2024-11-05",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "Macarok", "version": "1.2.0"]
            ] as [String: Any]

        case "tools/list":
            let toolEntries: [[String: Any]] = tools.map { tool in
                let schema = (try? JSONSerialization.jsonObject(with: Data(tool.inputSchemaJSON.utf8)) as? [String: Any])
                    ?? ["type": "object", "properties": [:]]
                return [
                    "name": tool.name,
                    "description": tool.description,
                    "inputSchema": schema
                ]
            }
            resultPayload = ["tools": toolEntries]

        case "tools/call":
            let name = params["name"] as? String ?? ""
            let argsObj = params["arguments"] as? [String: Any] ?? [:]
            let argsData = (try? JSONSerialization.data(withJSONObject: argsObj)) ?? Data("{}".utf8)
            let argsJSON = String(data: argsData, encoding: .utf8) ?? "{}"
            let output = await executor(name, argsJSON)
            resultPayload = [
                "content": [["type": "text", "text": output]],
                "isError": false
            ] as [String: Any]

        default:
            let errObj: [String: Any] = [
                "jsonrpc": "2.0",
                "id": id ?? NSNull(),
                "error": ["code": -32601, "message": "Method not found: \(method)"]
            ]
            let errData = (try? JSONSerialization.data(withJSONObject: errObj)) ?? Data()
            return Self.httpResponse(status: "200 OK", body: errData)
        }

        let responseObj: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id ?? NSNull(),
            "result": resultPayload
        ]
        let responseData = (try? JSONSerialization.data(withJSONObject: responseObj)) ?? Data()
        return Self.httpResponse(status: "200 OK", body: responseData)
    }

    private static func httpResponse(status: String, body: Data) -> Data {
        let headers = [
            "HTTP/1.1 \(status)",
            "Content-Type: application/json",
            "Content-Length: \(body.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var data = Data(headers.utf8)
        data.append(body)
        return data
    }
}

private final class OneShotResume: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}
