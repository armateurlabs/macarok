import Foundation
import GRDB

/// Dedicated SQLite database for AI Assistant conversations, opened lazily only when AI is enabled.
public final class AIChatStore: @unchecked Sendable {
    private let dbQueue: DatabaseQueue

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }
        dbQueue = try DatabaseQueue(path: url.path, configuration: config)
        try migrate()
    }

    /// Follows `MACAROK_DATA_DIRECTORY` like the library store, so a test run keeps the real chat history untouched.
    public static func defaultURL() -> URL {
        if let path = ProcessInfo.processInfo.environment["MACAROK_DATA_DIRECTORY"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("ai-assistant.sqlite")
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent("Macarok", isDirectory: true).appendingPathComponent("ai-assistant.sqlite")
    }

    private func migrate() throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("ai-chats-v1") { db in
            try db.create(table: "ai_threads") { t in
                t.column("id", .text).primaryKey()
                t.column("title", .text).notNull()
                t.column("provider", .text).notNull()
                t.column("model", .text).notNull()
                t.column("createdAt", .double).notNull()
                t.column("updatedAt", .double).notNull()
                t.column("totalInputTokens", .integer).notNull().defaults(to: 0)
                t.column("totalOutputTokens", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "ai_messages") { t in
                t.column("id", .text).primaryKey()
                t.column("threadID", .text).notNull().references("ai_threads", onDelete: .cascade)
                t.column("role", .text).notNull()
                t.column("content", .text).notNull()
                t.column("thinking", .text)
                t.column("toolCallsJSON", .text).notNull().defaults(to: "[]")
                t.column("attachmentsJSON", .text).notNull().defaults(to: "[]")
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .double).notNull()
            }
            try db.create(index: "ai_messages_thread_created", on: "ai_messages", columns: ["threadID", "createdAt"])
        }
        migrator.registerMigration("ai-chats-v2") { db in
            try db.alter(table: "ai_messages") { t in
                t.add(column: "actionCardsJSON", .text).notNull().defaults(to: "[]")
                t.add(column: "metadataProposalsJSON", .text).notNull().defaults(to: "[]")
            }
            try db.create(table: "ai_routines") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("prompt", .text).notNull()
                t.column("enabled", .boolean).notNull().defaults(to: true)
                t.column("triggerKind", .text).notNull()
                t.column("hour", .integer).notNull().defaults(to: 9)
                t.column("minute", .integer).notNull().defaults(to: 0)
                t.column("weekdaysJSON", .text).notNull().defaults(to: "[]")
                t.column("lastRunAt", .double)
                t.column("lastStatus", .text)
                t.column("lastSummary", .text)
                t.column("threadID", .text)
                t.column("createdAt", .double).notNull()
            }
        }
        migrator.registerMigration("ai-chats-v3-unread") { db in
            try db.alter(table: "ai_threads") { t in
                t.add(column: "unreadState", .text)
            }
        }
        try migrator.migrate(dbQueue)
    }

    public func threads() throws -> [AIChatThread] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, title, provider, model, createdAt, updatedAt, totalInputTokens, totalOutputTokens, unreadState
                FROM ai_threads
                ORDER BY updatedAt DESC
                """)
            return rows.map { row in
                AIChatThread(
                    id: row["id"],
                    title: row["title"],
                    provider: AIProviderKind(rawValue: row["provider"]) ?? .anthropic,
                    model: row["model"],
                    createdAt: Date(timeIntervalSince1970: row["createdAt"]),
                    updatedAt: Date(timeIntervalSince1970: row["updatedAt"]),
                    totalInputTokens: row["totalInputTokens"],
                    totalOutputTokens: row["totalOutputTokens"],
                    unread: (row["unreadState"] as String?).flatMap(AIThreadUnreadState.init(rawValue:))
                )
            }
        }
    }

    public func saveThread(_ thread: AIChatThread) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO ai_threads (id, title, provider, model, createdAt, updatedAt, totalInputTokens, totalOutputTokens, unreadState)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    provider = excluded.provider,
                    model = excluded.model,
                    updatedAt = excluded.updatedAt,
                    totalInputTokens = excluded.totalInputTokens,
                    totalOutputTokens = excluded.totalOutputTokens,
                    unreadState = excluded.unreadState
                """, arguments: [
                    thread.id,
                    thread.title,
                    thread.provider.rawValue,
                    thread.model,
                    thread.createdAt.timeIntervalSince1970,
                    thread.updatedAt.timeIntervalSince1970,
                    thread.totalInputTokens,
                    thread.totalOutputTokens,
                    thread.unread?.rawValue
                ])
        }
    }

    public func setUnread(_ state: AIThreadUnreadState?, forThreadID id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE ai_threads SET unreadState = ? WHERE id = ?", arguments: [state?.rawValue, id])
        }
    }

    public func deleteThread(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM ai_threads WHERE id = ?", arguments: [id])
        }
    }

    public func messages(forThreadID threadID: String) throws -> [AIChatMessage] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, threadID, role, content, thinking, toolCallsJSON, attachmentsJSON, actionCardsJSON, metadataProposalsJSON, inputTokens, outputTokens, createdAt
                FROM ai_messages
                WHERE threadID = ?
                ORDER BY createdAt ASC
                """, arguments: [threadID])
            let decoder = JSONDecoder()
            return rows.map { row in
                let toolJSON: String = row["toolCallsJSON"]
                let attachJSON: String = row["attachmentsJSON"]
                let cardsJSON: String = row["actionCardsJSON"]
                let proposalsJSON: String = row["metadataProposalsJSON"]
                let tools = (try? decoder.decode([AIToolCallTrace].self, from: Data(toolJSON.utf8))) ?? []
                let attachments = (try? decoder.decode([AIChatAttachment].self, from: Data(attachJSON.utf8))) ?? []
                let actionCards = (try? decoder.decode([AIActionCard].self, from: Data(cardsJSON.utf8))) ?? []
                let proposals = (try? decoder.decode([AIMetadataDiffProposal].self, from: Data(proposalsJSON.utf8))) ?? []
                return AIChatMessage(
                    id: row["id"],
                    threadID: row["threadID"],
                    role: AIRole(rawValue: row["role"]) ?? .user,
                    content: row["content"],
                    thinking: row["thinking"],
                    toolCalls: tools,
                    attachments: attachments,
                    actionCards: actionCards,
                    metadataProposals: proposals,
                    inputTokens: row["inputTokens"],
                    outputTokens: row["outputTokens"],
                    createdAt: Date(timeIntervalSince1970: row["createdAt"])
                )
            }
        }
    }

    public func saveMessage(_ message: AIChatMessage) throws {
        let encoder = JSONEncoder()
        let toolJSON = String(data: (try? encoder.encode(message.toolCalls)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        let attachJSON = String(data: (try? encoder.encode(message.attachments)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        let cardsJSON = String(data: (try? encoder.encode(message.actionCards)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        let proposalsJSON = String(data: (try? encoder.encode(message.metadataProposals)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        try dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO ai_messages (id, threadID, role, content, thinking, toolCallsJSON, attachmentsJSON, actionCardsJSON, metadataProposalsJSON, inputTokens, outputTokens, createdAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    content = excluded.content,
                    thinking = excluded.thinking,
                    toolCallsJSON = excluded.toolCallsJSON,
                    attachmentsJSON = excluded.attachmentsJSON,
                    actionCardsJSON = excluded.actionCardsJSON,
                    metadataProposalsJSON = excluded.metadataProposalsJSON,
                    inputTokens = excluded.inputTokens,
                    outputTokens = excluded.outputTokens
                """, arguments: [
                    message.id,
                    message.threadID,
                    message.role.rawValue,
                    message.content,
                    message.thinking,
                    toolJSON,
                    attachJSON,
                    cardsJSON,
                    proposalsJSON,
                    message.inputTokens,
                    message.outputTokens,
                    message.createdAt.timeIntervalSince1970
                ])
        }
    }

    // MARK: - AI Routines

    public func routines() throws -> [AIRoutine] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, name, prompt, enabled, triggerKind, hour, minute, weekdaysJSON, lastRunAt, lastStatus, lastSummary, threadID, createdAt
                FROM ai_routines
                ORDER BY createdAt ASC
                """)
            let decoder = JSONDecoder()
            return rows.map { row in
                let weekdaysJSON: String = row["weekdaysJSON"]
                let weekdays = (try? decoder.decode([Int].self, from: Data(weekdaysJSON.utf8))) ?? []
                let lastRunRaw: Double? = row["lastRunAt"]
                return AIRoutine(
                    id: row["id"],
                    name: row["name"],
                    prompt: row["prompt"],
                    enabled: row["enabled"],
                    triggerKind: AIRoutineTriggerKind(rawValue: row["triggerKind"]) ?? .manual,
                    hour: row["hour"],
                    minute: row["minute"],
                    weekdays: weekdays,
                    lastRunAt: lastRunRaw.map { Date(timeIntervalSince1970: $0) },
                    lastStatus: row["lastStatus"],
                    lastSummary: row["lastSummary"],
                    threadID: row["threadID"],
                    createdAt: Date(timeIntervalSince1970: row["createdAt"])
                )
            }
        }
    }

    public func saveRoutine(_ routine: AIRoutine) throws {
        let encoder = JSONEncoder()
        let weekdaysJSON = String(data: (try? encoder.encode(routine.weekdays)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        try dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO ai_routines (id, name, prompt, enabled, triggerKind, hour, minute, weekdaysJSON, lastRunAt, lastStatus, lastSummary, threadID, createdAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    prompt = excluded.prompt,
                    enabled = excluded.enabled,
                    triggerKind = excluded.triggerKind,
                    hour = excluded.hour,
                    minute = excluded.minute,
                    weekdaysJSON = excluded.weekdaysJSON,
                    lastRunAt = excluded.lastRunAt,
                    lastStatus = excluded.lastStatus,
                    lastSummary = excluded.lastSummary,
                    threadID = excluded.threadID
                """, arguments: [
                    routine.id,
                    routine.name,
                    routine.prompt,
                    routine.enabled,
                    routine.triggerKind.rawValue,
                    routine.hour,
                    routine.minute,
                    weekdaysJSON,
                    routine.lastRunAt?.timeIntervalSince1970,
                    routine.lastStatus,
                    routine.lastSummary,
                    routine.threadID,
                    routine.createdAt.timeIntervalSince1970
                ])
        }
    }

    public func deleteRoutine(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM ai_routines WHERE id = ?", arguments: [id])
        }
    }
}
