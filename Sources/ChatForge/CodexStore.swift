import Foundation

/// Reads and forks Codex threads.
/// A thread lives in three places inside a CODEX_HOME:
///   sessions/YYYY/MM/DD/rollout-<ts>-<id>.jsonl   (the actual history)
///   state_5.sqlite `threads` table                 (what resume pickers / the app list)
///   session_index.jsonl                            (thread names)
enum CodexStore {
    static let stateDB = "state_5.sqlite"

    static func isHome(_ path: String) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: path + "/sessions") || fm.fileExists(atPath: path + "/" + stateDB)
    }

    static func provider(of home: Home) -> String { configValue("model_provider", in: home) ?? "openai" }

    /// Reads a top-level string key from <home>/config.toml.
    static func configValue(_ key: String, in home: Home) -> String? {
        guard let toml = try? String(contentsOf: home.url.appendingPathComponent("config.toml"), encoding: .utf8) else { return nil }
        for raw in toml.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { break } // only top-level keys
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == key else { continue }
            let value = parts[1].split(separator: "#").first?
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if let value, !value.isEmpty { return value }
        }
        return nil
    }

    // MARK: Listing

    static func listSessions(home: Home) -> [ChatSession] {
        let dbPath = home.path + "/" + stateDB
        if FileManager.default.fileExists(atPath: dbPath), let rows = try? listFromDB(home: home, dbPath: dbPath) {
            return rows
        }
        return listFromFiles(home: home)
    }

    private static func listFromDB(home: Home, dbPath: String) throws -> [ChatSession] {
        let db = try SQLiteDB(path: dbPath, readOnly: true)
        let cols = Set(try db.columns(of: "threads"))
        let nameExpr = cols.contains("name") ? "name" : "NULL"
        let subagentFilter = cols.contains("thread_source") ? "WHERE coalesce(thread_source,'user') != 'subagent'" : ""
        let rows = try db.query("""
            SELECT id, rollout_path, title, \(nameExpr) AS name, cwd, updated_at, model_provider, archived, first_user_message
            FROM threads \(subagentFilter) ORDER BY updated_at DESC
            """)
        return rows.compactMap { r in
            guard let id = r["id"]?.string, let path = r["rollout_path"]?.string else { return nil }
            let first = r["first_user_message"]?.string ?? r["title"]?.string ?? ""
            let name = r["name"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            let fallbackTitle = [r["title"]?.string, first].compactMap { $0 }.first { !$0.isEmpty } ?? id
            return ChatSession(
                id: id, home: home,
                title: name ?? fallbackTitle.oneLine.truncated(80),
                cwd: r["cwd"]?.string ?? "",
                updatedAt: Date(timeIntervalSince1970: TimeInterval(r["updated_at"]?.int ?? 0)),
                fileURL: URL(fileURLWithPath: path),
                firstPrompt: first.oneLine.truncated(200),
                provider: r["model_provider"]?.string,
                archived: (r["archived"]?.int ?? 0) != 0)
        }
    }

    private static func indexNames(home: Home) -> [String: String] {
        guard let lines = try? JSONL.lines(of: home.url.appendingPathComponent("session_index.jsonl")) else { return [:] }
        var names: [String: String] = [:]
        for l in lines {
            if let o = JSONL.object(l), let id = o["id"] as? String, let n = o["thread_name"] as? String { names[id] = n }
        }
        return names
    }

    private static func listFromFiles(home: Home) -> [ChatSession] {
        let names = indexNames(home: home)
        guard let e = FileManager.default.enumerator(at: home.url.appendingPathComponent("sessions"), includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var out: [ChatSession] = []
        for case let url as URL in e where url.pathExtension == "jsonl" && url.lastPathComponent.hasPrefix("rollout-") {
            guard let h = try? FileHandle(forReadingFrom: url) else { continue }
            let head = String(decoding: h.readData(ofLength: 256 * 1024), as: UTF8.self)
            try? h.close()
            guard let firstLine = head.split(separator: "\n").first, let o = JSONL.object(String(firstLine)),
                  o["type"] as? String == "session_meta", let p = o["payload"] as? [String: Any], let id = p["id"] as? String,
                  p["thread_source"] as? String != "subagent" else { continue }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            out.append(ChatSession(
                id: id, home: home, title: names[id] ?? id, cwd: p["cwd"] as? String ?? "",
                updatedAt: mtime, fileURL: url, firstPrompt: "", provider: p["model_provider"] as? String))
        }
        return out
    }

    // MARK: Transcript

    private static let hiddenUserPrefixes = ["<environment_context", "<user_instructions", "<turn_aborted", "# AGENTS.md", "<permissions", "<skills_instructions"]

    static func transcript(_ session: ChatSession) -> [TranscriptMessage] {
        guard let lines = try? JSONL.lines(of: session.fileURL) else { return [] }
        var out: [TranscriptMessage] = []
        for line in lines where line.contains("\"type\":\"response_item\"") {
            guard let o = JSONL.object(line), let p = o["payload"] as? [String: Any] else { continue }
            switch p["type"] as? String {
            case "message":
                let role = p["role"] as? String
                guard role == "user" || role == "assistant" else { continue }
                let text = ((p["content"] as? [[String: Any]]) ?? [])
                    .compactMap { $0["text"] as? String }.joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty || (role == "user" && hiddenUserPrefixes.contains(where: text.hasPrefix)) { continue }
                out.append(.init(role: role == "user" ? .user : .assistant, text: text))
            case "function_call", "custom_tool_call", "local_shell_call", "web_search_call":
                out.append(.init(role: .tool, text: p["name"] as? String ?? (p["type"] as? String ?? "tool")))
            default: break
            }
        }
        return out
    }

    // MARK: Fork

    static func fork(_ req: ForkRequest) throws -> ForkResult {
        let src = req.source
        let target = req.target
        let now = Date()
        let newId = IDs.uuidV7(date: now)
        let sameHome = target == src.home
        let targetProvider = provider(of: target)
        var notes: [String] = []

        let targetDBPath = target.path + "/" + stateDB
        let targetDB: SQLiteDB? = FileManager.default.fileExists(atPath: targetDBPath)
            ? try SQLiteDB(path: targetDBPath, readOnly: false) : nil

        // When moving to another account, attribute the thread to that home's user.
        var creator: (user: String?, account: String?)?
        if !sameHome, let db = targetDB, Set(try db.columns(of: "threads")).contains("creator_user_id") {
            let r = try db.query("SELECT creator_user_id, creator_account_id FROM threads WHERE creator_user_id IS NOT NULL ORDER BY updated_at DESC LIMIT 1").first
            creator = (r?["creator_user_id"]?.string, r?["creator_account_id"]?.string)
        }

        // 1) Rollout file. UUIDs have equal length, so a plain replace keeps the file layout intact.
        let lines = try JSONL.lines(of: src.fileURL)
        let sourceProvider = src.provider ?? metaProvider(lines.first) ?? "openai"
        // Across providers the old model name is usually meaningless; use the target profile's default model.
        let targetModel = sourceProvider != targetProvider ? configValue("model", in: target) : nil
        var out: [String] = []
        var ordinal = 0
        var dropped = 0
        for raw in lines {
            let line = raw.replacingOccurrences(of: src.id, with: newId)
            let isMeta = line.contains("\"type\":\"session_meta\"")
            let isTurnContext = line.contains("\"type\":\"turn_context\"")
            let mayBeReasoning = req.stripReasoning && line.contains("\"type\":\"reasoning\"")
            guard isMeta || isTurnContext || mayBeReasoning || dropped > 0, var o = JSONL.object(line) else {
                out.append(line); ordinal += 1; continue
            }
            var p = o["payload"] as? [String: Any] ?? [:]
            if mayBeReasoning, o["type"] as? String == "response_item", p["type"] as? String == "reasoning" {
                dropped += 1
                continue
            }
            if o["type"] as? String == "session_meta" {
                p["model_provider"] = targetProvider
                p["cwd"] = req.cwd
                if let roots = p["runtime_workspace_roots"] as? [String], req.cwd != src.cwd {
                    p["runtime_workspace_roots"] = roots.map { $0 == src.cwd ? req.cwd : $0 }
                }
                if let creator {
                    p["creator_user_id"] = creator.user ?? NSNull()
                    p["creator_account_id"] = creator.account ?? NSNull()
                }
            } else if o["type"] as? String == "turn_context" {
                if req.cwd != src.cwd { p["cwd"] = req.cwd }
                if let targetModel { p["model"] = targetModel }
            }
            if o["payload"] != nil { o["payload"] = p }
            if o["ordinal"] != nil { o["ordinal"] = ordinal }
            out.append(JSONL.string(o))
            ordinal += 1
        }
        if dropped > 0 { notes.append("Removed \(dropped) reasoning items.") }
        if sourceProvider != targetProvider {
            notes.append("Model provider changed \(sourceProvider) → \(targetProvider)"
                         + (targetModel.map { ", model: \($0)." } ?? "."))
        }

        let comps = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let stamp: String = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
            return f.string(from: now)
        }()
        let destFile = target.url
            .appendingPathComponent(String(format: "sessions/%04d/%02d/%02d", comps.year!, comps.month!, comps.day!))
            .appendingPathComponent("rollout-\(stamp)-\(newId).jsonl")
        try JSONL.write(out, to: destFile)

        // 2) threads row, cloned from the source row so every column the CLI cares about carries over.
        if let db = targetDB {
            do {
                try insertThreadRow(into: db, source: src, newId: newId, destFile: destFile, req: req,
                                    provider: targetProvider, model: targetModel, creator: creator,
                                    paginated: out.first?.contains("\"ordinal\":") ?? false, now: now)
            } catch {
                try? FileManager.default.removeItem(at: destFile)
                throw error
            }
        } else {
            notes.append("Target has no \(stateDB); Codex will import the rollout file on its next start.")
        }

        // 3) Name index. The copy already exists at this point, so a failure here is only a warning.
        do {
            try appendIndexName(home: target, id: newId, title: req.title, date: now)
        } catch {
            notes.append("Warning: couldn't update session_index.jsonl: \(error.localizedDescription)")
        }

        if !FileManager.default.fileExists(atPath: req.cwd) {
            notes.append("Warning: working directory not found: \(req.cwd)")
        }
        return ForkResult(newId: newId, title: req.title, target: target, cwd: req.cwd, fileURL: destFile, notes: notes)
    }

    private static func insertThreadRow(into db: SQLiteDB, source src: ChatSession, newId: String, destFile: URL,
                                        req: ForkRequest, provider: String, model: String?, creator: (user: String?, account: String?)?,
                                        paginated: Bool, now: Date) throws {
        let targetCols = try db.columns(of: "threads")
        var row: [String: SQLValue] = [:]
        let srcDBPath = src.home.path + "/" + stateDB
        if FileManager.default.fileExists(atPath: srcDBPath) {
            let srcDB = try SQLiteDB(path: srcDBPath, readOnly: true)
            row = try srcDB.query("SELECT * FROM threads WHERE id = ?", [.text(src.id)]).first ?? [:]
        }
        let secs = Int64(now.timeIntervalSince1970)
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let defaults: [String: SQLValue] = [
            "source": .text("cli"), "sandbox_policy": .text("{}"), "approval_mode": .text("on-request"),
            "title": .text(src.firstPrompt.isEmpty ? req.title : src.firstPrompt),
            "first_user_message": .text(src.firstPrompt), "preview": .text(src.firstPrompt),
        ]
        for (k, v) in defaults where row[k] == nil { row[k] = v }
        let overrides: [String: SQLValue] = [
            "id": .text(newId),
            "rollout_path": .text(destFile.path),
            "created_at": .int(secs), "updated_at": .int(secs),
            "created_at_ms": .int(ms), "updated_at_ms": .int(ms),
            "recency_at": .int(secs), "recency_at_ms": .int(ms),
            "model_provider": .text(provider),
            "cwd": .text(req.cwd),
            "name": .text(req.title),
            // Codex rebuilds the history projection (thread_history_1.sqlite) from the rollout on first read.
            "history_mode": .text(paginated ? "paginated" : "legacy"),
            "archived": .int(0), "archived_at": .null,
            "is_pinned": .int(0), "thread_section_id": .null, "section_position": .null, "section_entered_at_ms": .null,
            "project_id": .null, "attached_thread_parent_id": .null,
        ]
        for (k, v) in overrides { row[k] = v }
        if let model {
            row["model"] = .text(model)
            row["reasoning_effort"] = .null
        }
        if let creator {
            row["creator_user_id"] = creator.user.map { .text($0) } ?? .null
            row["creator_account_id"] = creator.account.map { .text($0) } ?? .null
        }
        let cols = targetCols.filter { row[$0] != nil }
        let sql = "INSERT INTO threads (\(cols.map { "\"\($0)\"" }.joined(separator: ","))) VALUES (\(cols.map { _ in "?" }.joined(separator: ",")))"
        try db.query(sql, cols.map { row[$0]! })
    }

    static func rename(_ session: ChatSession, to title: String) throws {
        let dbPath = session.home.path + "/" + stateDB
        if FileManager.default.fileExists(atPath: dbPath) {
            let db = try SQLiteDB(path: dbPath, readOnly: false)
            if try db.columns(of: "threads").contains("name") {
                try db.query("UPDATE threads SET name = ? WHERE id = ?", [.text(title), .text(session.id)])
            }
        }
        try appendIndexName(home: session.home, id: session.id, title: title, date: Date())
    }

    private static func appendIndexName(home: Home, id: String, title: String, date: Date) throws {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        try JSONL.append(JSONL.string(["id": id, "thread_name": title, "updated_at": iso.string(from: date)]),
                         to: home.url.appendingPathComponent("session_index.jsonl"))
    }

    /// `model_provider` from a rollout's first (session_meta) line.
    private static func metaProvider(_ firstLine: String?) -> String? {
        guard let firstLine, let o = JSONL.object(firstLine), o["type"] as? String == "session_meta" else { return nil }
        return (o["payload"] as? [String: Any])?["model_provider"] as? String
    }
}
