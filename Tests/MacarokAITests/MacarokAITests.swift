import Foundation
import XCTest
@testable import MacarokAI

final class MacarokAITests: XCTestCase {
    func testChatStorePersistsThreadUnreadState() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokAI-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ai-assistant.sqlite")
        let store = try AIChatStore(url: url)

        let thread = AIChatThread(title: "Routine: Weekly Digest")
        try store.saveThread(thread)
        XCTAssertNil(try store.threads().first?.unread)

        try store.setUnread(.failed, forThreadID: thread.id)
        XCTAssertEqual(try AIChatStore(url: url).threads().first?.unread, .failed)

        var updated = try store.threads()[0]
        updated.unread = .reply
        try store.saveThread(updated)
        XCTAssertEqual(try store.threads().first?.unread, .reply)

        try store.setUnread(nil, forThreadID: thread.id)
        XCTAssertNil(try store.threads().first?.unread)
    }

    func testChatStorePersistsThreadsMessagesToolCallsAndCascadesDelete() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MacarokAI-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try AIChatStore(url: dir.appendingPathComponent("ai-assistant.sqlite"))

        let thread = AIChatThread(title: "Late Night Jazz", provider: .anthropic, model: "claude-sonnet-4-5")
        try store.saveThread(thread)

        let msg1 = AIChatMessage(
            threadID: thread.id,
            role: .user,
            content: "Build a jazz mix",
            attachments: [AIChatAttachment(kind: "track", title: "So What", subtitle: "Miles Davis", payload: "id=t1")]
        )
        let msg2 = AIChatMessage(
            threadID: thread.id,
            role: .assistant,
            content: "Here is your mix.",
            thinking: "Checking recent jazz plays",
            toolCalls: [AIToolCallTrace(name: "sqlite.query_tracks", argumentsJSON: #"{"genre":"Jazz"}"#, status: "completed")],
            inputTokens: 120,
            outputTokens: 45
        )
        try store.saveMessage(msg1)
        try store.saveMessage(msg2)

        let threads = try store.threads()
        XCTAssertEqual(threads.map(\.title), ["Late Night Jazz"])

        let messages = try store.messages(forThreadID: thread.id)
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0].attachments.first?.title, "So What")
        XCTAssertEqual(messages[1].thinking, "Checking recent jazz plays")
        XCTAssertEqual(messages[1].toolCalls.first?.name, "sqlite.query_tracks")
        XCTAssertEqual(messages[1].inputTokens, 120)
        XCTAssertEqual(messages[1].outputTokens, 45)

        try store.deleteThread(id: thread.id)
        XCTAssertTrue(try store.threads().isEmpty)
        XCTAssertTrue(try store.messages(forThreadID: thread.id).isEmpty)
    }

    func testOpenAICompatibleTransportStreamsTextThinkingToolCallsAndUsage() async throws {
        let sse = """
        data: {"choices":[{"delta":{"reasoning_content":"Checking library. "}}]}

        data: {"choices":[{"delta":{"content":"Hello "}}]}

        data: {"choices":[{"delta":{"content":"Macarok!"}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"search_tracks","arguments":"{\\"genre\\":"}}]}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"Jazz\\"}"}}]}}]}

        data: {"choices":[],"usage":{"prompt_tokens":80,"completion_tokens":24}}

        data: [DONE]

        """
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AIMockURLProtocol.self]
        AIMockURLProtocol.responseBody = Data(sse.utf8)
        AIMockURLProtocol.statusCode = 200
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let transport = OpenAICompatibleTransport(baseURL: "http://127.0.0.1:11434/v1", apiKey: nil, provider: .local, session: session)
        let req = AIRequest(model: "qwen3:14b", systemPrompt: "You are helpful.", messages: [AIRequestMessage(role: .user, content: "Hi")])

        var thinking = ""
        var text = ""
        var calls: [(String, String, String)] = []
        var usage: (Int, Int)?

        for try await event in transport.stream(req) {
            switch event {
            case .thinkingDelta(let s): thinking += s
            case .thinkingBlockComplete, .agentToolTrace: break
            case .textDelta(let s): text += s
            case .toolCall(let id, let name, let args): calls.append((id, name, args))
            case .usage(let i, let o): usage = (i, o)
            case .finished: break
            }
        }

        XCTAssertEqual(thinking, "Checking library. ")
        XCTAssertEqual(text, "Hello Macarok!")
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].0, "call_1")
        XCTAssertEqual(calls[0].1, "search_tracks")
        XCTAssertEqual(calls[0].2, #"{"genre":"Jazz"}"#)
        XCTAssertEqual(usage?.0, 80)
        XCTAssertEqual(usage?.1, 24)
    }

    func testAnthropicTransportStreamsThinkingTextToolUseAndUsage() async throws {
        let sse = """
        event: message_start
        data: {"type":"message_start","message":{"usage":{"input_tokens":150}}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Planning mix."}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Ready!"}}

        event: content_block_start
        data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"tu_1","name":"play_mix"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\\"limit\\":10}"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":2}

        event: message_delta
        data: {"type":"message_delta","usage":{"output_tokens":33}}

        """
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AIMockURLProtocol.self]
        AIMockURLProtocol.responseBody = Data(sse.utf8)
        AIMockURLProtocol.statusCode = 200
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let transport = AnthropicTransport(baseURL: "https://api.anthropic.com/v1", apiKey: "sk-ant-test", session: session)
        let req = AIRequest(model: "claude-sonnet-4-5", systemPrompt: "System", messages: [AIRequestMessage(role: .user, content: "Mix")], thinkingLevel: .medium)

        var thinking = ""
        var text = ""
        var calls: [(String, String, String)] = []
        var usage: (Int, Int)?

        for try await event in transport.stream(req) {
            switch event {
            case .thinkingDelta(let s): thinking += s
            case .thinkingBlockComplete, .agentToolTrace: break
            case .textDelta(let s): text += s
            case .toolCall(let id, let name, let args): calls.append((id, name, args))
            case .usage(let i, let o): usage = (i, o)
            case .finished: break
            }
        }

        XCTAssertEqual(thinking, "Planning mix.")
        XCTAssertEqual(text, "Ready!")
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].1, "play_mix")
        XCTAssertEqual(calls[0].2, #"{"limit":10}"#)
        XCTAssertEqual(usage?.0, 150)
        XCTAssertEqual(usage?.1, 33)
    }

    func testPrivacyRedactorAndPathResolver() {
        let sample = "Track at /Users/arthur/Music/Jazz/so-what.flac and file:///Volumes/NAS/album.mp3"
        let redacted = AIPrivacyRedactor.redactLocalPaths(in: sample)
        XCTAssertFalse(redacted.contains("/Users/arthur"))
        XCTAssertFalse(redacted.contains("/Volumes/NAS"))
        XCTAssertTrue(redacted.contains("[local-path]"))

        let path = ShellPathResolver.resolvedPATH(environment: ["PATH": "/usr/bin"])
        XCTAssertTrue(path.contains("/opt/homebrew/bin"))
        XCTAssertTrue(path.contains("/.local/bin"))
    }

    func testModelDiscoverySupportsOpenAIAnthropicAndLocalOllamaFallback() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DiscoveryMockURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = AIModelDiscoveryClient(session: session)
        let keys = InMemoryKeyStore(keys: [.openai: "sk-oai", .anthropic: "sk-ant"])

        // 1. OpenAI /models (filters non-chat utility models)
        DiscoveryMockURLProtocol.handler = { req in
            let body = #"{"data":[{"id":"gpt-5.4"},{"id":"text-embedding-3-large"},{"id":"gpt-4.1"},{"id":"whisper-1"}]}"#
            return (200, Data(body.utf8))
        }
        var aiCfg = AIConfiguration()
        aiCfg.provider = .openai
        let openAIModels = try await client.discoverModels(configuration: aiCfg, keyStore: keys)
        XCTAssertEqual(openAIModels.map(\.id), ["gpt-4.1", "gpt-5.4"])

        // 2. Anthropic /models with display_name
        DiscoveryMockURLProtocol.handler = { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "x-api-key"), "sk-ant")
            let body = #"{"data":[{"id":"claude-sonnet-4-5","display_name":"Claude Sonnet 4.5"},{"id":"claude-opus-4-5","display_name":"Claude Opus 4.5"}]}"#
            return (200, Data(body.utf8))
        }
        aiCfg.provider = .anthropic
        let anthropicModels = try await client.discoverModels(configuration: aiCfg, keyStore: keys)
        XCTAssertEqual(anthropicModels.map(\.displayName), ["Claude Sonnet 4.5", "Claude Opus 4.5"])

        // 3. Local Ollama fallback when /v1/models fails -> /api/tags succeeds
        DiscoveryMockURLProtocol.handler = { req in
            if req.url?.path.hasSuffix("/api/tags") == true {
                return (200, Data(#"{"models":[{"name":"qwen3:14b"},{"name":"llama3.3:8b"}]}"#.utf8))
            }
            return (404, Data())
        }
        aiCfg.provider = .local
        aiCfg.localBaseURL = "http://127.0.0.1:11434/v1"
        let localModels = try await client.discoverModels(configuration: aiCfg, keyStore: keys)
        XCTAssertEqual(localModels.map(\.id), ["llama3.3:8b", "qwen3:14b"])
    }

    func testEmbeddedWebSearchSearXNGAndDuckDuckGoParserAndPresets() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DiscoveryMockURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let searchClient = AIWebSearchClient(session: session)

        // 1. External JSON search (SearXNG / custom endpoint)
        DiscoveryMockURLProtocol.handler = { req in
            XCTAssertTrue(req.url?.query?.contains("format=json") == true)
            let body = #"{"results":[{"title":"Kind of Blue","url":"https://en.wikipedia.org/wiki/Kind_of_Blue","content":"1959 studio album by Miles Davis","engine":"wikipedia"}]}"#
            return (200, Data(body.utf8))
        }
        let externalResults = try await searchClient.search(
            query: "Miles Davis Kind of Blue",
            limit: 5,
            provider: .external,
            externalURL: "http://127.0.0.1:8080"
        )
        XCTAssertEqual(externalResults.count, 1)
        XCTAssertEqual(externalResults[0].title, "Kind of Blue")
        XCTAssertEqual(externalResults[0].engine, "wikipedia")

        // 2. Built-in HTML parser & default config checks
        let ddgHTML = """
        <div class="result">
          <a class="result__a" href="https://duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fjazz">Jazz Guide</a>
          <a class="result__snippet">Essential <b>modal jazz</b> albums.</a>
        </div>
        """
        let ddgResults = AIWebSearchClient.parseDuckDuckGoHTML(ddgHTML, limit: 5)
        XCTAssertEqual(ddgResults.count, 1)
        XCTAssertEqual(ddgResults[0].url, "https://example.com/jazz")
        XCTAssertEqual(ddgResults[0].snippet, "Essential modal jazz albums.")

        // 3. New user defaults: AI enabled, Web Search enabled & Built-in by default
        var aiCfg = AIConfiguration()
        XCTAssertTrue(aiCfg.enabled)
        XCTAssertTrue(aiCfg.webSearchEnabled)
        XCTAssertEqual(aiCfg.webSearchProvider, .builtIn)
        XCTAssertEqual(aiCfg.thinkingDisplayMode, .collapsed)

        // 4. MCP HTTP discovery + tool execution
        let mcpClient = AIMCPClient(session: session)
        let mcpServer = AIMCPServerConfig(name: "Music Meta", transport: .http, url: "http://127.0.0.1:3100/mcp", enabled: true)
        DiscoveryMockURLProtocol.handler = { req in
            let bodyData: Data
            if let direct = req.httpBody {
                bodyData = direct
            } else if let stream = req.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var collected = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let read = stream.read(&buffer, maxLength: buffer.count)
                    if read > 0 { collected.append(buffer, count: read) } else { break }
                }
                bodyData = collected
            } else {
                bodyData = Data()
            }
            let jsonObj = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
            let method = jsonObj["method"] as? String ?? ""
            if method == "tools/list" {
                return (200, Data(#"{"jsonrpc":"2.0","id":1,"result":{"tools":[{"name":"lookup_bpm","description":"Lookup track BPM","inputSchema":{"type":"object","properties":{"title":{"type":"string"}}}}]}}"#.utf8))
            } else if method == "tools/call" {
                return (200, Data(#"{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"124 BPM"}]}}"#.utf8))
            }
            return (200, Data(#"{"jsonrpc":"2.0","id":0,"result":{"protocolVersion":"2024-11-05"}}"#.utf8))
        }
        let discoveredMCP = try await mcpClient.listTools(server: mcpServer)
        XCTAssertEqual(discoveredMCP.count, 1)
        XCTAssertEqual(discoveredMCP.first?.exposedName, "mcp_music_meta_lookup_bpm")
        let mcpResult = try await mcpClient.callTool(server: mcpServer, toolName: "lookup_bpm", argumentsJSON: #"{"title":"So What"}"#)
        XCTAssertEqual(mcpResult, "124 BPM")

        // 5. Standard parameter presets & reset
        let preset = AIParameterPreset(name: "Precise Retagging", temperature: 0.1, topP: 0.9, frequencyPenalty: 0.2, presencePenalty: 0.0, maxOutputTokens: 2048, stopSequences: ["END"], thinkingLevel: .high, webSearchEnabled: true, disableStreaming: true)
        aiCfg.apply(preset: preset)
        XCTAssertEqual(aiCfg.temperature, 0.1)
        XCTAssertEqual(aiCfg.topP, 0.9)
        XCTAssertEqual(aiCfg.maxOutputTokens, 2048)
        XCTAssertEqual(aiCfg.stopSequences, ["END"])
        XCTAssertTrue(aiCfg.disableStreaming)
        aiCfg.resetGenerationParameters()
        XCTAssertEqual(aiCfg.temperature, 1.0)
        XCTAssertEqual(aiCfg.topP, 1.0)
        XCTAssertNil(aiCfg.maxOutputTokens)
        XCTAssertFalse(aiCfg.disableStreaming)
    }

    func testACPCommandLineParsingAndLiveStdioBridge() async throws {
        XCTAssertEqual(
            ACPTransport.parseCommandLine(#"npx -y "@zed-industries/claude-code-acp" --model 'claude-sonnet'"#),
            ["npx", "-y", "@zed-industries/claude-code-acp", "--model", "claude-sonnet"]
        )

        // Write a tiny mock ACP JSON-RPC 2.0 stdio agent script in Python
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mock-acp-\(UUID().uuidString).py")
        let script = """
        import json, sys

        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n")
            sys.stdout.flush()

        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            if method == "initialize":
                send({"jsonrpc": "2.0", "id": req_id, "result": {"protocolVersion": 1}})
            elif method == "session/new":
                servers = msg.get("params", {}).get("mcpServers", [])
                send({"jsonrpc": "2.0", "id": req_id, "result": {"sessionId": f"sess-{len(servers)}"}})
            elif method == "session/prompt":
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "update": {"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "Checking library..."}}
                }})
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "update": {"sessionUpdate": "tool_call", "toolCallId": "tc-1", "title": "search_library", "status": "completed", "rawInput": {"query": "jazz"}}
                }})
                # Ask permission for a benign read tool
                send({"jsonrpc": "2.0", "id": 99, "method": "session/request_permission", "params": {
                    "toolCall": {"title": "search_library"},
                    "options": [{"optionId": "opt-allow", "kind": "allow_once"}, {"optionId": "opt-deny", "kind": "reject_once"}]
                }})
                perm_line = sys.stdin.readline()
                perm = json.loads(perm_line)
                selected = perm.get("result", {}).get("outcome", {}).get("optionId", "")
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": f"Found Miles Davis ({selected})"}}
                }})
                send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn", "usage": {"inputTokens": 42, "outputTokens": 18}}})
                break
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        let transport = ACPTransport(
            commandLine: "/usr/bin/python3 \"\(scriptURL.path)\"",
            mcpServers: [ACPMCPServerDescriptor(name: "macarok", kind: .http(url: "http://127.0.0.1:9999/mcp", headers: ["Authorization": "Bearer test"]))],
            permissionMode: .allowReadAndInteractive
        )
        let req = AIRequest(
            model: "default",
            systemPrompt: "You are Macarok AI.",
            messages: [AIRequestMessage(role: .user, content: "Play jazz")]
        )

        var thinking = ""
        var text = ""
        var traces: [AIToolCallTrace] = []
        var usage: (Int, Int)?
        var finished = false

        for try await event in transport.stream(req) {
            switch event {
            case .thinkingDelta(let d): thinking += d
            case .textDelta(let d): text += d
            case .agentToolTrace(let t): traces.append(t)
            case .usage(let i, let o): usage = (i, o)
            case .finished: finished = true
            default: break
            }
        }

        XCTAssertEqual(thinking, "Checking library...")
        XCTAssertEqual(text, "Found Miles Davis (opt-allow)")
        XCTAssertEqual(traces.count, 1)
        XCTAssertEqual(traces.first?.name, "search_library")
        XCTAssertEqual(usage?.0, 42)
        XCTAssertEqual(usage?.1, 18)
        XCTAssertTrue(finished)
    }

    func testLocalMCPBridgeAuthAndToolExecution() async throws {
        let tool = AIToolDefinition(
            name: "ping_macarok",
            description: "Returns pong",
            inputSchemaJSON: #"{"type":"object","properties":{"who":{"type":"string"}}}"#,
            risk: .readOnly
        )
        let bridge = AILocalMCPBridge(tools: [tool]) { name, args in
            return #"{"tool":"\#(name)","args":\#(args)}"#
        }
        let started = try await bridge.start()
        defer { bridge.stop() }

        // 1. Reject unauthorized requests
        var unauth = URLRequest(url: started.url)
        unauth.httpMethod = "POST"
        unauth.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"#.utf8)
        let (_, unauthResp) = try await URLSession.shared.data(for: unauth)
        XCTAssertEqual((unauthResp as? HTTPURLResponse)?.statusCode, 401)

        // 2. Authorized tools/list
        var listReq = URLRequest(url: started.url)
        listReq.httpMethod = "POST"
        listReq.setValue("Bearer \(started.bearerToken)", forHTTPHeaderField: "Authorization")
        listReq.httpBody = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#.utf8)
        let (listData, listResp) = try await URLSession.shared.data(for: listReq)
        XCTAssertEqual((listResp as? HTTPURLResponse)?.statusCode, 200)
        let listJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: listData) as? [String: Any])
        let tools = ((listJSON["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        XCTAssertEqual(tools.count, 1)
        XCTAssertEqual(tools.first?["name"] as? String, "ping_macarok")

        // 3. Authorized tools/call
        var callReq = URLRequest(url: started.url)
        callReq.httpMethod = "POST"
        callReq.setValue("Bearer \(started.bearerToken)", forHTTPHeaderField: "Authorization")
        callReq.httpBody = Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"ping_macarok","arguments":{"who":"acp"}}}"#.utf8)
        let (callData, _) = try await URLSession.shared.data(for: callReq)
        let callText = String(data: callData, encoding: .utf8) ?? ""
        XCTAssertTrue(callText.contains("ping_macarok"))
        XCTAssertTrue(callText.contains("acp"))
    }

    func testChatStoreV2ActionCardsProposalsAndRoutines() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macarok-ai-v2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try AIChatStore(url: dir.appendingPathComponent("ai.sqlite"))

        let thread = AIChatThread(title: "Retag & Routine", provider: .anthropic, model: "claude-sonnet-4-5")
        try store.saveThread(thread)

        let proposal = AIMetadataDiffProposal(
            title: "Normalize Jazz Genres",
            summary: "1 track ready",
            source: "MusicBrainz",
            items: [
                AIMetadataTrackDiff(
                    trackID: "t1",
                    trackTitle: "So What",
                    trackArtist: "Miles Davis",
                    trackAlbum: "Kind of Blue",
                    changes: [AIMetadataFieldDiff(field: "genre", before: "—", after: "Jazz")],
                    reason: "Missing genre tag"
                )
            ]
        )
        let card = AIActionCard(kind: "track", title: "So What", subtitle: "Miles Davis", badge: "FLAC", trackIDs: ["t1"])
        let msg = AIChatMessage(
            threadID: thread.id,
            role: .assistant,
            content: "Here is my proposal.",
            actionCards: [card],
            metadataProposals: [proposal]
        )
        try store.saveMessage(msg)

        let reloadedMessages = try store.messages(forThreadID: thread.id)
        XCTAssertEqual(reloadedMessages.count, 1)
        XCTAssertEqual(reloadedMessages[0].actionCards.first?.title, "So What")
        XCTAssertEqual(reloadedMessages[0].metadataProposals.first?.items.first?.changes.first?.after, "Jazz")

        // Routines CRUD + Scheduling logic
        var routine = AIRoutine(
            name: "Friday Gems",
            prompt: "Build a Friday smart playlist",
            enabled: true,
            triggerKind: .weekly,
            hour: 9,
            minute: 0,
            weekdays: [6] // Friday
        )
        try store.saveRoutine(routine)
        XCTAssertEqual(try store.routines().count, 1)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        // 2026-12-11 is a Friday
        let friday0905 = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 9, minute: 5))!
        let friday0850 = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 8, minute: 50))!
        let thursday0905 = cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 9, minute: 5))!

        XCTAssertTrue(routine.isDue(at: friday0905, calendar: cal))
        XCTAssertFalse(routine.isDue(at: friday0850, calendar: cal))
        XCTAssertFalse(routine.isDue(at: thursday0905, calendar: cal))

        routine.lastRunAt = friday0905
        XCTAssertFalse(routine.isDue(at: friday0905, calendar: cal), "Must not fire twice on the same day")

        try store.deleteRoutine(id: routine.id)
        XCTAssertTrue(try store.routines().isEmpty)
    }

    func testAIConfigurationDecodesNewVoiceDefaults() throws {
        // Legacy JSON without new voice fields should decode cleanly with defaults
        let legacyJSON = #"{"enabled":true,"provider":"anthropic","model":"claude-sonnet-4-5"}"#
        let decoded = try JSONDecoder().decode(AIConfiguration.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.voiceAutoDucking)
        XCTAssertEqual(decoded.voiceDuckingFactor, 0.15, accuracy: 0.001)
        XCTAssertFalse(decoded.voiceAutoReadAloud)
        XCTAssertTrue(decoded.voicePushToTalkEnabled)
    }

    func testWebPageFetchBlocksPrivateHostsAndExtractsUnicodeLyricsHTML() {
        XCTAssertTrue(AIWebSearchClient.isBlockedHost("localhost"))
        XCTAssertTrue(AIWebSearchClient.isBlockedHost("127.0.0.1"))
        XCTAssertTrue(AIWebSearchClient.isBlockedHost("192.168.1.42"))
        XCTAssertTrue(AIWebSearchClient.isBlockedHost("10.0.0.5"))
        XCTAssertTrue(AIWebSearchClient.isBlockedHost("169.254.169.254"))
        XCTAssertTrue(AIWebSearchClient.isBlockedHost("::1"))
        XCTAssertFalse(AIWebSearchClient.isBlockedHost("lrclib.net"))
        XCTAssertFalse(AIWebSearchClient.isBlockedHost("genius.com"))

        let html = """
        <html><head><title>&#1071;&#1085;&#1082;&#1072; &mdash; Lyrics</title><style>body{color:red;}</style></head>
        <body><nav>Menu</nav><script>var x=1;</script>
        <div class="lyrics"><p>Line one<br/>Line two</p><p>&#x041D;&#x044E;&#x0440;&#x043A;&#x0438;&#x043D;&#x0430; песня</p></div>
        <footer>Copyright</footer></body></html>
        """
        let extracted = AIWebSearchClient.extractReadablePage(fromHTML: html)
        XCTAssertEqual(extracted.title, "Янка — Lyrics")
        XCTAssertTrue(extracted.text.contains("Line one\nLine two"))
        XCTAssertTrue(extracted.text.contains("Нюркина песня"))
        XCTAssertFalse(extracted.text.contains("var x=1"))
        XCTAssertFalse(extracted.text.contains("Copyright"))
    }
}

private struct InMemoryKeyStore: AIAPIKeyStoring {
    let keys: [AIProviderKind: String]
    func apiKey(for provider: AIProviderKind) -> String? { keys[provider] }
    func saveAPIKey(_ key: String, for provider: AIProviderKind) throws {}
    func deleteAPIKey(for provider: AIProviderKind) throws {}
}

private final class DiscoveryMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, data) = Self.handler?(request) ?? (404, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class AIMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responseBody = Data()
    nonisolated(unsafe) static var statusCode = 200

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.statusCode, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.responseBody)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
