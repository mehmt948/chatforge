import AppKit
import Foundation

@MainActor
final class AppModel: ObservableObject {
    @Published var homes: [Home] = []
    @Published var selectedHomeID: Home.ID?
    @Published var sessions: [ChatSession] = []
    @Published var selectedSessionID: ChatSession.ID?
    @Published var transcript: [TranscriptMessage] = []
    @Published var transcriptLimit = AppModel.transcriptPageSize
    /// Transcript order, shared by all chats and remembered across launches.
    @Published var newestFirst = UserDefaults.standard.bool(forKey: AppModel.newestFirstKey) {
        didSet { UserDefaults.standard.set(newestFirst, forKey: Self.newestFirstKey) }
    }
    private static let newestFirstKey = "transcriptNewestFirst"
    @Published var search = ""
    @Published var showArchived = false
    @Published var isLoading = false
    /// Every home's sessions, used for the sidebar counts and cross-home search.
    @Published var allSessions: [Home.ID: [ChatSession]] = [:]
    @Published var errorMessage: String?
    @Published var isLoadingTranscript = false

    /// Bumped on every refresh so a slow, older refresh can't overwrite a newer one.
    private var countsGeneration = 0

    init() { reloadHomes() }

    var selectedHome: Home? { homes.first { $0.id == selectedHomeID } }
    var selectedSession: ChatSession? { sessions.first { $0.id == selectedSessionID } }

    var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    var filteredSessions: [ChatSession] { sessions.filter(matches) }

    /// Number of visible sessions in a home, narrowed to search matches while searching.
    func count(for home: Home) -> Int? {
        allSessions[home.id].map { $0.filter(matches).count }
    }

    private func matches(_ s: ChatSession) -> Bool {
        guard showArchived || !s.archived else { return false }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        // IDs match anywhere (start, middle or end), with or without dashes.
        let bareQuery = q.replacingOccurrences(of: "-", with: "")
        if s.id.contains(q) || (!bareQuery.isEmpty && s.id.replacingOccurrences(of: "-", with: "").contains(bareQuery)) {
            return true
        }
        return [s.title, s.cwd, s.firstPrompt].contains { $0.lowercased().contains(q) }
    }

    func homes(for tool: Tool) -> [Home] { homes.filter { $0.tool == tool } }

    // MARK: Homes

    func reloadHomes() {
        homes = HomeDiscovery.all()
        if selectedHome == nil { selectedHomeID = homes.first?.id }
        refreshCounts()
        loadSessions()
    }

    func addCustomHome(url: URL) {
        guard var home = HomeDiscovery.detect(url.path) else {
            errorMessage = "This folder doesn't look like a Claude home (projects/) or a Codex home (sessions/, state_5.sqlite)."
            return
        }
        if !homes.contains(where: { $0.id == home.id }) {
            home.custom = true
            HomeDiscovery.custom.append(home)
            reloadHomes()
        }
        selectedHomeID = home.id
    }

    func removeCustomHome(_ home: Home) {
        HomeDiscovery.custom.removeAll { $0.id == home.id }
        if selectedHomeID == home.id { selectedHomeID = nil }
        reloadHomes()
    }

    // MARK: Sessions

    nonisolated private static func list(_ home: Home) -> [ChatSession] {
        let s = home.tool == .claude ? ClaudeStore.listSessions(home: home) : CodexStore.listSessions(home: home)
        return s.sorted { $0.updatedAt > $1.updatedAt }
    }

    func refreshCounts() {
        let homes = self.homes
        countsGeneration += 1
        let generation = countsGeneration
        Task.detached {
            var all: [Home.ID: [ChatSession]] = [:]
            for h in homes { all[h.id] = Self.list(h) }
            let result = all
            await MainActor.run { if self.countsGeneration == generation { self.allSessions = result } }
        }
    }

    func loadSessions() {
        guard let home = selectedHome else { sessions = []; return }
        isLoading = true
        let keep = selectedSessionID
        Task.detached {
            let list = Self.list(home)
            await MainActor.run {
                guard self.selectedHomeID == home.id else { return }
                self.sessions = list
                self.allSessions[home.id] = list
                self.isLoading = false
                self.selectedSessionID = list.contains { $0.id == keep } ? keep : nil
                self.loadTranscript()
            }
        }
    }

    static let transcriptPageSize = 200

    /// The file is parsed once; the view shows it in pages of `transcriptPageSize`.
    var visibleTranscript: [TranscriptMessage] {
        Array((newestFirst ? transcript.reversed() : transcript).prefix(transcriptLimit))
    }

    var remainingTranscript: Int { max(0, transcript.count - transcriptLimit) }

    func loadMoreTranscript() { transcriptLimit += Self.transcriptPageSize }

    func toggleTranscriptOrder() {
        newestFirst.toggle()
        transcriptLimit = Self.transcriptPageSize
    }

    /// Modification date of the transcript file when it was last parsed, to skip refreshes when nothing changed.
    private var transcriptFileDate: Date?
    private var isRefreshingTranscript = false

    func loadTranscript() {
        transcriptLimit = Self.transcriptPageSize
        transcript = []
        transcriptFileDate = nil
        guard let s = selectedSession else { isLoadingTranscript = false; return }
        isLoadingTranscript = true
        Task.detached {
            let date = Self.modificationDate(s.fileURL)
            let t = Self.parseTranscript(s)
            await MainActor.run {
                guard self.selectedSessionID == s.id else { return }
                self.transcript = t
                self.transcriptFileDate = date
                self.isLoadingTranscript = false
            }
        }
    }

    /// Re-reads the selected chat's messages, keeping the current page. Unless `force` is set,
    /// the file is only parsed again when it has changed since the last read.
    func refreshTranscript(force: Bool) {
        guard let s = selectedSession, !isLoadingTranscript, !isRefreshingTranscript else { return }
        let known = transcriptFileDate
        isRefreshingTranscript = true
        Task.detached {
            let date = Self.modificationDate(s.fileURL)
            let t = (force || date != known) ? Self.parseTranscript(s) : nil
            await MainActor.run {
                self.isRefreshingTranscript = false
                guard let t, self.selectedSessionID == s.id else { return }
                self.transcript = t
                self.transcriptFileDate = date
            }
        }
    }

    nonisolated static func parseTranscript(_ s: ChatSession) -> [TranscriptMessage] {
        let messages = s.tool == .claude ? ClaudeStore.transcript(s) : CodexStore.transcript(s)
        return messages.enumerated().map { i, m in var m = m; m.id = i; return m }
    }

    /// Read from the file system each time: URL.resourceValues caches the date and would miss later writes.
    nonisolated static func modificationDate(_ url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    // MARK: Actions

    /// Returns the copies that were created; if one fails, the earlier ones are still returned alongside the error.
    func fork(_ req: ForkRequest, copies: Int) async -> [ForkResult]? {
        let (results, failure) = await Task.detached { () -> ([ForkResult], String?) in
            var done: [ForkResult] = []
            for i in 0..<copies {
                var r = req
                if copies > 1 { r.title = "\(req.title) #\(i + 1)" }
                do {
                    done.append(req.source.tool == .claude ? try ClaudeStore.fork(r) : try CodexStore.fork(r))
                } catch {
                    return (done, error.localizedDescription)
                }
            }
            return (done, nil)
        }.value
        if !results.isEmpty {
            refreshCounts()
            if req.target.id == selectedHomeID { loadSessions() }
        }
        if let failure {
            errorMessage = results.isEmpty ? failure : "Created \(results.count) of \(copies) copies, then failed: \(failure)"
        }
        return results.isEmpty ? nil : results
    }

    func rename(_ s: ChatSession, to title: String) {
        do {
            if s.tool == .claude { try ClaudeStore.rename(s, to: title) } else { try CodexStore.rename(s, to: title) }
            loadSessions()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
