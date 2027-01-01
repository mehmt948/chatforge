import SQLite3
import XCTest
@testable import ChatForge

/// End-to-end tests against throwaway Claude / Codex homes in a temp directory.
final class ForkTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("chatforge-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func write(_ text: String, to path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private func objects(_ url: URL) throws -> [[String: Any]] { try JSONL.lines(of: url).compactMap(JSONL.object) }

    private func sqlite(_ path: String, _ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            throw ForkError.message("open failed")
        }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw ForkError.message(String(cString: sqlite3_errmsg(db)))
        }
    }

    // MARK: Claude

    private let claudeID = "11111111-2222-4333-8444-555555555555"

    private func makeClaudeHome() throws -> (Home, URL) {
        let id = claudeID
        let file = try write("""
            {"type":"user","sessionId":"\(id)","cwd":"/tmp/proj","isMeta":true,"message":{"role":"user","content":"<command-name>/init</command-name>"}}
            {"type":"user","sessionId":"\(id)","cwd":"/tmp/proj","message":{"role":"user","content":"Hello Claude"}}
            {"type":"assistant","sessionId":"\(id)","cwd":"/tmp/proj","message":{"content":[{"type":"text","text":"Hi!"},{"type":"tool_use","name":"Bash"}]}}
            {"type":"ai-title","aiTitle":"Greeting","sessionId":"\(id)"}
            """, to: "claude/projects/-tmp-proj/\(id).jsonl")
        _ = try write("{\"sessionId\":\"\(id)\"}", to: "claude/projects/-tmp-proj/\(id)/subagents/agent-\(id).jsonl")
        _ = try write("snapshot", to: "claude/file-history/\(id)/a.txt")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("claude2/projects"), withIntermediateDirectories: true)
        return (Home(tool: .claude, path: root.appendingPathComponent("claude").path), file)
    }

    func testClaudeListAndTranscript() throws {
        let (home, _) = try makeClaudeHome()
        let sessions = ClaudeStore.listSessions(home: home)
        XCTAssertEqual(sessions.count, 1)
        let s = try XCTUnwrap(sessions.first)
        XCTAssertEqual(s.id, claudeID)
        XCTAssertEqual(s.title, "Greeting")
        XCTAssertEqual(s.cwd, "/tmp/proj")
        XCTAssertEqual(s.firstPrompt, "Hello Claude")

        let t = ClaudeStore.transcript(s)
        XCTAssertEqual(t.map(\.role), [.user, .assistant, .tool])
        XCTAssertEqual(t.map(\.text), ["Hello Claude", "Hi!", "Bash"])
    }

    func testTranscriptIDsAreStableAcrossRefreshes() throws {
        let (home, file) = try makeClaudeHome()
        let s = try XCTUnwrap(ClaudeStore.listSessions(home: home).first)
        let before = AppModel.parseTranscript(s)
        XCTAssertEqual(before.map(\.id), [0, 1, 2])
        try JSONL.append(#"{"type":"user","sessionId":"x","message":{"role":"user","content":"Next"}}"#, to: file)
        let after = AppModel.parseTranscript(s)
        // Existing messages keep their ids; only the new one gets a new id.
        XCTAssertEqual(after.map(\.id), [0, 1, 2, 3])
        XCTAssertEqual(after.last?.text, "Next")
    }

    func testClaudeForkToOtherHomeWithNewCwd() throws {
        let (home, srcFile) = try makeClaudeHome()
        let original = try Data(contentsOf: srcFile)
        let source = try XCTUnwrap(ClaudeStore.listSessions(home: home).first)
        let target = Home(tool: .claude, path: root.appendingPathComponent("claude2").path)

        let r = try ClaudeStore.fork(ForkRequest(source: source, target: target, title: "Branch", cwd: "/tmp/other", stripReasoning: false))

        XCTAssertNotEqual(r.newId, claudeID)
        XCTAssertEqual(r.fileURL.path, target.path + "/projects/-tmp-other/\(r.newId).jsonl")
        let text = try read(r.fileURL)
        XCTAssertFalse(text.contains(claudeID))
        let objs = try objects(r.fileURL)
        XCTAssertTrue(objs.compactMap { $0["cwd"] as? String }.allSatisfy { $0 == "/tmp/other" })
        XCTAssertEqual(objs.last?["customTitle"] as? String, "Branch")
        XCTAssertEqual(objs.last?["sessionId"] as? String, r.newId)

        // Companion folder and file history are copied with the new id.
        let agent = target.url.appendingPathComponent("projects/-tmp-other/\(r.newId)/subagents/agent-\(r.newId).jsonl")
        XCTAssertEqual(try read(agent), "{\"sessionId\":\"\(r.newId)\"}")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path + "/file-history/\(r.newId)/a.txt"))

        // The copy is listed under its new title, and the original is byte-for-byte unchanged.
        XCTAssertEqual(ClaudeStore.listSessions(home: target).first?.title, "Branch")
        XCTAssertEqual(try Data(contentsOf: srcFile), original)
        XCTAssertEqual(r.resumeCommand, "cd /tmp/other && CLAUDE_CONFIG_DIR=\(target.path) claude --resume \(r.newId)")
    }

    func testClaudeForkInSameHomeKeepsProjectFolder() throws {
        let (home, _) = try makeClaudeHome()
        let source = try XCTUnwrap(ClaudeStore.listSessions(home: home).first)
        let r = try ClaudeStore.fork(ForkRequest(source: source, target: home, title: "Copy", cwd: source.cwd, stripReasoning: false))
        XCTAssertEqual(r.fileURL.deletingLastPathComponent().lastPathComponent, "-tmp-proj")
        XCTAssertEqual(Set(ClaudeStore.listSessions(home: home).map(\.title)), ["Greeting", "Copy"])
    }

    func testClaudeRename() throws {
        let (home, _) = try makeClaudeHome()
        let source = try XCTUnwrap(ClaudeStore.listSessions(home: home).first)
        try ClaudeStore.rename(source, to: "Renamed")
        XCTAssertEqual(ClaudeStore.listSessions(home: home).first?.title, "Renamed")
    }

    // MARK: Codex

    private let codexID = "019a0000-0000-7000-8000-000000000001"
    private let schema = """
        CREATE TABLE threads (id TEXT PRIMARY KEY, rollout_path TEXT, title TEXT, name TEXT, cwd TEXT,
          created_at INTEGER, updated_at INTEGER, model_provider TEXT, model TEXT, reasoning_effort TEXT,
          archived INTEGER DEFAULT 0, first_user_message TEXT, history_mode TEXT, source TEXT, thread_source TEXT,
          creator_user_id TEXT, creator_account_id TEXT);
        """

    private func makeCodexHomes() throws -> (source: Home, target: Home, rollout: URL) {
        let id = codexID
        let rollout = try write("""
            {"type":"session_meta","ordinal":0,"payload":{"id":"\(id)","cwd":"/tmp/proj","model_provider":"openai"}}
            {"type":"turn_context","ordinal":1,"payload":{"cwd":"/tmp/proj","model":"gpt-5"}}
            {"type":"response_item","ordinal":2,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>x</environment_context>"}]}}
            {"type":"response_item","ordinal":3,"payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Hello Codex"}]}}
            {"type":"response_item","ordinal":4,"payload":{"type":"reasoning","encrypted_content":"secret"}}
            {"type":"response_item","ordinal":5,"payload":{"type":"function_call","name":"shell"}}
            {"type":"response_item","ordinal":6,"payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Hi!"}]}}
            """, to: "codex/sessions/2026/01/01/rollout-2026-01-01T10-00-00-\(id).jsonl")
        _ = try write("model_provider = \"openai\"\n", to: "codex/config.toml")
        try sqlite(root.appendingPathComponent("codex/state_5.sqlite").path, schema + """
            INSERT INTO threads (id, rollout_path, title, cwd, created_at, updated_at, model_provider, model, first_user_message, source, thread_source)
            VALUES ('\(id)', '\(rollout.path)', 'Hello Codex', '/tmp/proj', 1, 2, 'openai', 'gpt-5', 'Hello Codex', 'cli', 'user'),
                   ('sub-1', '/nowhere.jsonl', 'subagent', '/tmp/proj', 1, 3, 'openai', 'gpt-5', 'sub', 'cli', 'subagent');
            """)

        _ = try write("model_provider = \"openrouter\"\nmodel = \"vendor/model\"\n\n[profiles.x]\nmodel = \"ignored\"\n", to: "codex2/config.toml")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("codex2/sessions"), withIntermediateDirectories: true)
        try sqlite(root.appendingPathComponent("codex2/state_5.sqlite").path, schema + """
            INSERT INTO threads (id, rollout_path, cwd, updated_at, creator_user_id, creator_account_id)
            VALUES ('other', '/x.jsonl', '/tmp', 5, 'user-target', 'acct-target');
            """)
        return (Home(tool: .codex, path: root.appendingPathComponent("codex").path),
                Home(tool: .codex, path: root.appendingPathComponent("codex2").path), rollout)
    }

    func testCodexListSkipsSubagentsAndReadsTranscript() throws {
        let (home, _, _) = try makeCodexHomes()
        let sessions = CodexStore.listSessions(home: home)
        XCTAssertEqual(sessions.map(\.id), [codexID])
        let s = try XCTUnwrap(sessions.first)
        XCTAssertEqual(s.title, "Hello Codex")
        XCTAssertEqual(s.provider, "openai")
        XCTAssertEqual(CodexStore.transcript(s).map(\.text), ["Hello Codex", "shell", "Hi!"])
    }

    func testCodexForkAcrossProviders() throws {
        let (home, target, rollout) = try makeCodexHomes()
        let original = try Data(contentsOf: rollout)
        let source = try XCTUnwrap(CodexStore.listSessions(home: home).first)

        let r = try CodexStore.fork(ForkRequest(source: source, target: target, title: "Branch", cwd: "/tmp/other", stripReasoning: true))

        // Rollout file: new id, reasoning gone, ordinals renumbered, provider/model/cwd/creator rewritten.
        XCTAssertTrue(r.fileURL.path.hasPrefix(target.path + "/sessions/"))
        XCTAssertTrue(r.fileURL.lastPathComponent.hasSuffix("-\(r.newId).jsonl"))
        let text = try read(r.fileURL)
        XCTAssertFalse(text.contains(codexID))
        XCTAssertFalse(text.contains("secret"))
        let objs = try objects(r.fileURL)
        XCTAssertEqual(objs.compactMap { $0["ordinal"] as? Int }, Array(0..<6))
        let meta = try XCTUnwrap(objs.first?["payload"] as? [String: Any])
        XCTAssertEqual(meta["id"] as? String, r.newId)
        XCTAssertEqual(meta["model_provider"] as? String, "openrouter")
        XCTAssertEqual(meta["cwd"] as? String, "/tmp/other")
        XCTAssertEqual(meta["creator_user_id"] as? String, "user-target")
        let turn = try XCTUnwrap(objs[1]["payload"] as? [String: Any])
        XCTAssertEqual(turn["model"] as? String, "vendor/model")
        XCTAssertEqual(turn["cwd"] as? String, "/tmp/other")
        XCTAssertTrue(r.notes.contains("Removed 1 reasoning items."))

        // threads row in the target database.
        let db = try SQLiteDB(path: target.path + "/state_5.sqlite", readOnly: true)
        let row = try XCTUnwrap(db.query("SELECT * FROM threads WHERE id = ?", [.text(r.newId)]).first)
        XCTAssertEqual(row["name"]?.string, "Branch")
        XCTAssertEqual(row["rollout_path"]?.string, r.fileURL.path)
        XCTAssertEqual(row["model_provider"]?.string, "openrouter")
        XCTAssertEqual(row["model"]?.string, "vendor/model")
        XCTAssertEqual(row["cwd"]?.string, "/tmp/other")
        XCTAssertEqual(row["history_mode"]?.string, "paginated")
        XCTAssertEqual(row["creator_account_id"]?.string, "acct-target")

        // Name index, listing, and the untouched original.
        XCTAssertTrue(try read(target.url.appendingPathComponent("session_index.jsonl")).contains(r.newId))
        XCTAssertEqual(CodexStore.listSessions(home: target).first { $0.id == r.newId }?.title, "Branch")
        XCTAssertEqual(try Data(contentsOf: rollout), original)
        XCTAssertEqual(r.resumeCommand, "cd /tmp/other && CODEX_HOME=\(target.path) codex resume \(r.newId)")
    }

    func testCodexForkSameProviderKeepsModelAndReasoning() throws {
        let (home, _, _) = try makeCodexHomes()
        let source = try XCTUnwrap(CodexStore.listSessions(home: home).first)
        let r = try CodexStore.fork(ForkRequest(source: source, target: home, title: "Copy", cwd: source.cwd, stripReasoning: false))
        let text = try read(r.fileURL)
        XCTAssertTrue(text.contains("secret"))
        XCTAssertTrue(text.contains("\"model\":\"gpt-5\""))
        XCTAssertEqual(Set(CodexStore.listSessions(home: home).map(\.title)), ["Hello Codex", "Copy"])
    }

    func testCodexRename() throws {
        let (home, _, _) = try makeCodexHomes()
        let source = try XCTUnwrap(CodexStore.listSessions(home: home).first)
        try CodexStore.rename(source, to: "Renamed")
        XCTAssertEqual(CodexStore.listSessions(home: home).first?.title, "Renamed")
    }

    // MARK: Home discovery

    func testDetectHome() throws {
        let (claude, _) = try makeClaudeHome()
        XCTAssertEqual(HomeDiscovery.detect(claude.path)?.tool, .claude)
        XCTAssertNil(HomeDiscovery.detect(claude.path, as: .codex))
        XCTAssertNil(HomeDiscovery.detect(root.path))
    }
}
