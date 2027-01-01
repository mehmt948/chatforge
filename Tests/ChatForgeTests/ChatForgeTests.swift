import XCTest
@testable import ChatForge

final class ChatForgeTests: XCTestCase {
    func testEncodeProjectDir() {
        XCTAssertEqual(ClaudeStore.encodeProjectDir("/Users/me/code/my_app"), "-Users-me-code-my-app")
        XCTAssertEqual(ClaudeStore.encodeProjectDir("/tmp/çalışma 1"), "-tmp--al--ma-1")
    }

    func testUUIDv7() {
        let date = Date(timeIntervalSince1970: 1_700_000_000.123)
        let id = IDs.uuidV7(date: date)
        XCTAssertNotNil(id.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression))
        // The first 48 bits are the Unix time in milliseconds.
        let msHex = id.replacingOccurrences(of: "-", with: "").prefix(12)
        XCTAssertEqual(UInt64(msHex, radix: 16), 1_700_000_000_123)
    }

    func testShellQuote() {
        XCTAssertEqual(ResumeCommand.shellQuote("/Users/me/code"), "/Users/me/code")
        XCTAssertEqual(ResumeCommand.shellQuote("/tmp/my dir"), "'/tmp/my dir'")
        XCTAssertEqual(ResumeCommand.shellQuote("it's"), "'it'\\''s'")
    }

    func testResumeCommand() {
        let home = Home(tool: .codex, path: "/tmp/.codex_personal")
        XCTAssertEqual(ResumeCommand.make(tool: .codex, home: home, cwd: "/tmp/a b", id: "abc"),
                       "cd '/tmp/a b' && CODEX_HOME=/tmp/.codex_personal codex resume abc")
        XCTAssertEqual(ResumeCommand.raw(tool: .codex, home: home, id: "abc"), "CODEX_HOME=/tmp/.codex_personal codex resume abc")
        let defaultClaude = Home(tool: .claude, path: Tool.claude.defaultHome)
        XCTAssertEqual(ResumeCommand.raw(tool: .claude, home: defaultClaude, id: "abc"), "claude --resume abc")
        XCTAssertEqual(ResumeCommand.make(tool: .claude, home: defaultClaude, cwd: "", id: "abc"), "claude --resume abc")
    }

    func testConfigValueReadsTopLevelOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try """
        model = "gpt-x" # comment
        model_provider = 'openrouter'
        [profiles.other]
        model = "ignored"
        """.write(to: dir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let home = Home(tool: .codex, path: dir.path)
        XCTAssertEqual(CodexStore.configValue("model", in: home), "gpt-x")
        XCTAssertEqual(CodexStore.provider(of: home), "openrouter")
        XCTAssertNil(CodexStore.configValue("missing", in: home))
    }

    func testModificationDateSeesLaterWrites() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("{}".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: url.path)
        let before = AppModel.modificationDate(url)
        try JSONL.append("{}", to: url) // the same URL value, as the auto-refresh uses
        XCTAssertNotEqual(AppModel.modificationDate(url), before)
    }

    func testJSONLAppendStartsOnFreshLine() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("{\"a\":1}".utf8).write(to: url) // no trailing newline
        try JSONL.append("{\"b\":2}", to: url)
        XCTAssertEqual(try JSONL.lines(of: url), ["{\"a\":1}", "{\"b\":2}"])
    }
}
