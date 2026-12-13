import Foundation

/// Reads and forks Claude Code sessions: <home>/projects/<encoded-cwd>/<sessionId>.jsonl
enum ClaudeStore {
    static func isHome(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path + "/projects")
    }

    /// Claude Code encodes a project path by replacing every non-alphanumeric char with "-".
    static func encodeProjectDir(_ cwd: String) -> String {
        String(cwd.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" })
    }

    static func listSessions(home: Home) -> [ChatSession] {
        let fm = FileManager.default
        let projects = home.url.appendingPathComponent("projects")
        guard let dirs = try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) else { return [] }
        let files = dirs.flatMap { dir in
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "jsonl" }
        }
        var results = [ChatSession?](repeating: nil, count: files.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            let s = summarize(file: files[i], home: home)
            lock.lock(); results[i] = s; lock.unlock()
        }
        return results.compactMap { $0 }
    }

    private static func summarize(file: URL, home: Home) -> ChatSession? {
        guard let lines = try? JSONL.lines(of: file) else { return nil }
        let id = file.deletingPathExtension().lastPathComponent
        var cwd = ""
        var firstPrompt = ""
        var aiTitle: String?
        var customTitle: String?
        for line in lines {
            if line.contains("\"type\":\"custom-title\""), let o = JSONL.object(line), let t = o["customTitle"] as? String {
                customTitle = t
            } else if line.contains("\"type\":\"ai-title\""), let o = JSONL.object(line), let t = o["aiTitle"] as? String {
                aiTitle = t
            } else if firstPrompt.isEmpty, line.contains("\"type\":\"user\""), let o = JSONL.object(line) {
                if cwd.isEmpty { cwd = o["cwd"] as? String ?? "" }
                if o["isMeta"] as? Bool != true, o["isSidechain"] as? Bool != true,
                   let text = userText(o), !text.isEmpty {
                    firstPrompt = text
                }
            } else if cwd.isEmpty, line.contains("\"cwd\":"), let o = JSONL.object(line) {
                cwd = o["cwd"] as? String ?? ""
            }
        }
        guard !firstPrompt.isEmpty else { return nil }
        let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return ChatSession(
            id: id, home: home,
            title: customTitle ?? aiTitle ?? firstPrompt.oneLine.truncated(80),
            cwd: cwd, updatedAt: mtime, fileURL: file,
            firstPrompt: firstPrompt.oneLine.truncated(200))
    }

    private static func userText(_ o: [String: Any]) -> String? {
        guard let msg = o["message"] as? [String: Any] else { return nil }
        var text: String?
        if let s = msg["content"] as? String {
            text = s
        } else if let blocks = msg["content"] as? [[String: Any]] {
            text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        }
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        // Slash-command plumbing and hook output aren't real prompts.
        if t.hasPrefix("<command-") || t.hasPrefix("<local-command") || t.hasPrefix("Caveat:") { return nil }
        return t
    }

    static func transcript(_ session: ChatSession) -> [TranscriptMessage] {
        guard let lines = try? JSONL.lines(of: session.fileURL) else { return [] }
        var out: [TranscriptMessage] = []
        for line in lines where line.contains("\"type\":\"user\"") || line.contains("\"type\":\"assistant\"") {
            guard let o = JSONL.object(line), o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true else { continue }
            let type = o["type"] as? String
            if type == "user" {
                if let t = userText(o) { out.append(.init(role: .user, text: t)) }
            } else if type == "assistant", let blocks = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] {
                for b in blocks {
                    switch b["type"] as? String {
                    case "text":
                        if let t = b["text"] as? String, !t.isEmpty { out.append(.init(role: .assistant, text: t)) }
                    case "tool_use":
                        out.append(.init(role: .tool, text: b["name"] as? String ?? "tool"))
                    default: break
                    }
                }
            }
        }
        return out
    }

    static func fork(_ req: ForkRequest) throws -> ForkResult {
        let src = req.source
        let fm = FileManager.default
        let newId = IDs.uuidV4()
        let cwdChanged = req.cwd != src.cwd
        guard !req.cwd.isEmpty else { throw ForkError.message("A working directory is required.") }

        let projectDirName = (!cwdChanged && req.target == src.home)
            ? src.fileURL.deletingLastPathComponent().lastPathComponent
            : encodeProjectDir(req.cwd)
        let destDir = req.target.url.appendingPathComponent("projects").appendingPathComponent(projectDirName)
        let destFile = destDir.appendingPathComponent(newId + ".jsonl")

        var lines = try JSONL.lines(of: src.fileURL).map { $0.replacingOccurrences(of: src.id, with: newId) }
        if cwdChanged {
            lines = lines.map { line in
                guard line.contains("\"cwd\":"), var o = JSONL.object(line), o["cwd"] is String else { return line }
                o["cwd"] = req.cwd
                return JSONL.string(o)
            }
        }
        lines.append(JSONL.string(["type": "custom-title", "customTitle": req.title, "sessionId": newId]))
        try JSONL.write(lines, to: destFile)

        var notes: [String] = []
        // Companion folder (subagents, tool results) and rewind snapshots.
        let companions: [(URL, URL)] = [
            (src.fileURL.deletingLastPathComponent().appendingPathComponent(src.id), destDir.appendingPathComponent(newId)),
            (src.home.url.appendingPathComponent("file-history/\(src.id)"), req.target.url.appendingPathComponent("file-history/\(newId)")),
        ]
        for (from, to) in companions where fm.fileExists(atPath: from.path) {
            do {
                try copyTree(from: from, to: to, replacing: src.id, with: newId)
                notes.append("Copied \(from.lastPathComponent)/ → \(to.path)")
            } catch {
                notes.append("Warning: couldn't copy \(from.path): \(error.localizedDescription)")
            }
        }
        if !fm.fileExists(atPath: req.cwd) {
            notes.append("Warning: working directory not found: \(req.cwd)")
        }
        return ForkResult(newId: newId, title: req.title, target: req.target, cwd: req.cwd, fileURL: destFile, notes: notes)
    }

    static func rename(_ session: ChatSession, to title: String) throws {
        try JSONL.append(JSONL.string(["type": "custom-title", "customTitle": title, "sessionId": session.id]), to: session.fileURL)
    }

    /// Recursively copies a directory, rewriting the session id inside file names and UTF-8 contents.
    static func copyTree(from: URL, to: URL, replacing old: String, with new: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        for item in try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: [.isDirectoryKey]) {
            let name = item.lastPathComponent.replacingOccurrences(of: old, with: new)
            let dest = to.appendingPathComponent(name)
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                try copyTree(from: item, to: dest, replacing: old, with: new)
            } else if let data = try? Data(contentsOf: item), let s = String(data: data, encoding: .utf8) {
                try Data(s.replacingOccurrences(of: old, with: new).utf8).write(to: dest)
            } else {
                try fm.copyItem(at: item, to: dest)
            }
        }
    }
}
