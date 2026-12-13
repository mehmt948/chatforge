import Foundation

enum CLI {
    static let usage = """
    Usage:
      ChatForge homes
      ChatForge list <home>
      ChatForge fork <home> <session-id> [--to <home>] [--title <title>] [--cwd <dir>] [--strip-reasoning]
    """

    static func home(_ path: String) -> Home? { HomeDiscovery.detect(path) }

    static func list(_ h: Home) -> [ChatSession] {
        (h.tool == .claude ? ClaudeStore.listSessions(home: h) : CodexStore.listSessions(home: h)).sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Prints usage to stderr and returns the "bad arguments" exit code.
    static func usageError() -> Int32 {
        FileHandle.standardError.write(Data((usage + "\n").utf8))
        return 2
    }

    static func run(_ cmd: String, _ args: [String]) -> Int32 {
        do {
            switch cmd {
            case "help", "-h", "--help":
                print(usage)
            case "homes":
                for h in HomeDiscovery.all() { print("\(h.tool.rawValue)\t\(h.path)") }
            case "list":
                guard let p = args.first, let h = home(p) else { return usageError() }
                for s in list(h) { print("\(s.id)\t\(s.cwd)\t\(s.title)") }
            case "fork":
                guard args.count >= 2, let src = home(args[0]) else { return usageError() }
                guard let session = list(src).first(where: { $0.id == args[1] }) else { throw ForkError.message("Chat not found: \(args[1])") }
                func opt(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
                let target = try opt("--to").map { p -> Home in
                    guard let h = home(p), h.tool == src.tool else { throw ForkError.message("Invalid target home: \(p)") }
                    return h
                } ?? src
                let req = ForkRequest(source: session, target: target, title: opt("--title") ?? session.title + " (fork)",
                                      cwd: opt("--cwd") ?? session.cwd, stripReasoning: args.contains("--strip-reasoning"))
                let r = src.tool == .claude ? try ClaudeStore.fork(req) : try CodexStore.fork(req)
                print("id: \(r.newId)\nfile: \(r.fileURL.path)\nresume: \(r.resumeCommand)")
                r.notes.forEach { print("note: \($0)") }
            default:
                return usageError()
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }
}
