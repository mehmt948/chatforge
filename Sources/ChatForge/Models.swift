import Foundation

enum Tool: String, Codable, CaseIterable, Identifiable {
    case claude, codex
    var id: String { rawValue }

    var displayName: String { self == .claude ? "Claude" : "Codex" }
    var symbol: String { self == .claude ? "sparkle" : "terminal" }
    var envVar: String { self == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME" }
    var defaultHome: String { NSHomeDirectory() + (self == .claude ? "/.claude" : "/.codex") }
}

/// A Claude config dir or Codex home (e.g. ~/.codex_personal).
struct Home: Identifiable, Hashable, Codable {
    let tool: Tool
    let path: String
    var custom: Bool = false

    var id: String { tool.rawValue + ":" + path }
    var name: String { (path as NSString).lastPathComponent }
    var isDefault: Bool { path == tool.defaultHome }
    var url: URL { URL(fileURLWithPath: path) }
}

/// Finds homes: ~/.claude* and ~/.codex*, $CLAUDE_CONFIG_DIR / $CODEX_HOME, and folders the user added.
enum HomeDiscovery {
    private static let customKey = "customHomes"

    /// The home at `path` (tilde expanded), or nil if it isn't a Claude/Codex home (of the given tool, if any).
    static func detect(_ path: String, as tool: Tool? = nil) -> Home? {
        let p = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        if tool != .codex, ClaudeStore.isHome(p) { return Home(tool: .claude, path: p) }
        if tool != .claude, CodexStore.isHome(p) { return Home(tool: .codex, path: p) }
        return nil
    }

    static func all() -> [Home] {
        var found: [Home] = []
        func add(_ h: Home) { if !found.contains(where: { $0.id == h.id }) { found.append(h) } }

        let home = NSHomeDirectory()
        for e in ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).sorted() {
            for tool in Tool.allCases where e.hasPrefix("." + tool.rawValue) {
                if let h = detect(home + "/" + e, as: tool) { add(h) }
            }
        }
        let env = ProcessInfo.processInfo.environment
        for tool in Tool.allCases {
            if let p = env[tool.envVar], let h = detect(p, as: tool) { add(h) }
        }
        custom.forEach(add)
        return found.sorted { ($0.tool.rawValue, $0.isDefault ? 0 : 1, $0.name) < ($1.tool.rawValue, $1.isDefault ? 0 : 1, $1.name) }
    }

    /// Homes added with "Add Home", stored in UserDefaults.
    static var custom: [Home] {
        get {
            guard let d = UserDefaults.standard.data(forKey: customKey) else { return [] }
            return (try? JSONDecoder().decode([Home].self, from: d)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: customKey) }
    }
}

enum AutoRefresh {
    /// UserDefaults key for the interval (seconds, 0 = off), shared by all chats.
    static let key = "transcriptAutoRefresh"
    static let options = [0, 2, 5, 10, 20, 30, 60]
    static func label(_ seconds: Int) -> String { seconds == 0 ? "Off" : "Every \(seconds)s" }
}

struct ChatSession: Identifiable, Hashable {
    let id: String
    let home: Home
    var title: String
    var cwd: String
    var updatedAt: Date
    var fileURL: URL
    var firstPrompt: String
    var provider: String?
    var archived: Bool = false

    var tool: Tool { home.tool }
}

struct TranscriptMessage: Identifiable {
    /// Position in the chat (0 = oldest). Stable across refreshes, so SwiftUI keeps rows and the scroll position.
    var id = 0
    let role: Role
    let text: String

    enum Role { case user, assistant, tool }
}

struct ForkRequest {
    var source: ChatSession
    var target: Home
    var title: String
    var cwd: String
    var stripReasoning: Bool
}

struct ForkResult: Identifiable {
    var id: String { newId }
    let newId: String
    let title: String
    let target: Home
    let cwd: String
    let fileURL: URL
    let notes: [String]

    var resumeCommand: String { ResumeCommand.make(tool: target.tool, home: target, cwd: cwd, id: newId) }
}

enum ForkError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
}

enum ResumeCommand {
    static func make(tool: Tool, home: Home, cwd: String, id: String) -> String {
        let command = raw(tool: tool, home: home, id: id)
        return cwd.isEmpty ? command : "cd \(shellQuote(cwd)) && \(command)"
    }

    /// The resume call without `cd`; keeps the home's environment variable when it isn't the default home.
    static func raw(tool: Tool, home: Home, id: String) -> String {
        let command = tool == .claude ? "claude --resume \(id)" : "codex resume \(id)"
        return home.isDefault ? command : "\(tool.envVar)=\(shellQuote(home.path)) \(command)"
    }

    static func shellQuote(_ s: String) -> String {
        if s.range(of: "^[A-Za-z0-9_./~-]+$", options: .regularExpression) != nil { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

enum IDs {
    static func uuidV4() -> String { UUID().uuidString.lowercased() }

    /// Codex uses time-ordered UUIDv7 thread ids.
    static func uuidV7(date: Date = Date()) -> String {
        var b = [UInt8](repeating: 0, count: 16)
        arc4random_buf(&b, 16)
        let ms = UInt64(date.timeIntervalSince1970 * 1000)
        for i in 0..<6 { b[i] = UInt8((ms >> (8 * (5 - i))) & 0xff) }
        b[6] = (b[6] & 0x0f) | 0x70
        b[8] = (b[8] & 0x3f) | 0x80
        let hex = b.map { String(format: "%02x", $0) }.joined()
        let c = Array(hex)
        return [String(c[0..<8]), String(c[8..<12]), String(c[12..<16]), String(c[16..<20]), String(c[20..<32])].joined(separator: "-")
    }
}

enum JSONL {
    static func lines(of url: URL) throws -> [String] {
        let s = try String(contentsOf: url, encoding: .utf8)
        return s.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    static func object(_ line: String) -> [String: Any]? {
        guard let d = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    static func string(_ obj: Any) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])) ?? Data()
        return String(data: d, encoding: .utf8) ?? ""
    }

    static func write(_ lines: [String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw ForkError.message("Target file already exists: \(url.path)")
        }
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    static func append(_ line: String, to url: URL) throws {
        let data = Data((line + "\n").utf8)
        if FileManager.default.fileExists(atPath: url.path) {
            let h = try FileHandle(forUpdating: url)
            defer { try? h.close() }
            // Make sure we start on a fresh line.
            let end = try h.seekToEnd()
            if end > 0 {
                try h.seek(toOffset: end - 1)
                if h.readData(ofLength: 1) != Data("\n".utf8) { try h.write(contentsOf: Data("\n".utf8)) }
                try h.seekToEnd()
            }
            try h.write(contentsOf: data)
        } else {
            try data.write(to: url)
        }
    }
}

extension String {
    var oneLine: String {
        replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func truncated(_ n: Int) -> String { count > n ? String(prefix(n)) + "…" : self }
}
