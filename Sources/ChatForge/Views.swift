import AppKit
import SwiftUI

struct ChatForgeApp: App {
    @StateObject private var model = AppModel()

    init() { NSApplication.shared.setActivationPolicy(.regular) }

    var body: some Scene {
        WindowGroup("ChatForge") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 600)
                .onAppear { NSApp.activate(ignoringOtherApps: true) }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Reload") { model.reloadHomes() }.keyboardShortcut("r")
            }
        }
        Settings { SettingsView() }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            HomeSidebar()
        } content: {
            SessionList()
        } detail: {
            if let s = model.selectedSession {
                SessionDetail(session: s)
            } else {
                ContentUnavailableView("Select a Chat", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Pick the chat you want to copy or fork."))
            }
        }
        .onChange(of: model.selectedHomeID) { model.loadSessions() }
        .onChange(of: model.selectedSessionID) { model.loadTranscript() }
        .alert("Error", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

// MARK: Sidebar

struct HomeSidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: $model.selectedHomeID) {
            ForEach(Tool.allCases) { tool in
                Section(tool.displayName) {
                    ForEach(model.homes(for: tool)) { home in
                        HStack {
                            Label(home.name, systemImage: tool.symbol)
                            Spacer()
                            if let c = model.count(for: home) {
                                if model.isSearching {
                                    // Matches for the current search, highlighted so other homes' hits stand out.
                                    Text("\(c)")
                                        .font(.caption.bold()).monospacedDigit()
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .foregroundStyle(c > 0 ? Color.white : Color.secondary)
                                        .background(c > 0 ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                                } else {
                                    Text("\(c)").foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        }
                        .help(home.path)
                        .tag(home.id)
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([home.url]) }
                            Button("Copy Path") { AppModel.copy(home.path) }
                            if home.custom { Button("Remove from List") { model.removeCustomHome(home) } }
                        }
                    }
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 210)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { addHome() } label: { Label("Add Home", systemImage: "plus") }
                Spacer()
                Button { model.reloadHomes() } label: { Image(systemName: "arrow.clockwise") }.help("Reload (⌘R)")
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
    }

    private func addHome() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        panel.message = "Choose a Claude config directory (CLAUDE_CONFIG_DIR) or a CODEX_HOME"
        if panel.runModal() == .OK, let url = panel.url { model.addCustomHome(url: url) }
    }
}

// MARK: Session list

struct SessionList: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(model.filteredSessions, selection: $model.selectedSessionID) { s in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(s.title).font(.headline).lineLimit(1)
                    if s.archived { Image(systemName: "archivebox").foregroundStyle(.secondary) }
                }
                Text(s.id)
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(s.cwd.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Text(s.updatedAt, format: .relative(presentation: .named))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 2)
            .tag(s.id)
            .contextMenu {
                Button("Copy ID") { AppModel.copy(s.id) }
                Button("Copy Resume Command") {
                    AppModel.copy(ResumeCommand.make(tool: s.tool, home: s.home, cwd: s.cwd, id: s.id))
                }
                Button("Copy Resume Command (Raw)") { AppModel.copy(ResumeCommand.raw(tool: s.tool, home: s.home, id: s.id)) }
            }
        }
        .overlay {
            if model.isLoading { ProgressView() }
            else if model.filteredSessions.isEmpty { ContentUnavailableView.search }
        }
        .searchable(text: $model.search, placement: .toolbar, prompt: "Title, folder or any part of an ID")
        .navigationTitle(model.selectedHome?.name ?? "")
        .navigationSubtitle(model.filteredSessions.count == 1 ? "1 chat" : "\(model.filteredSessions.count) chats")
        .navigationSplitViewColumnWidth(min: 260, ideal: 320)
        .toolbar {
            if model.selectedHome?.tool == .codex {
                Toggle(isOn: $model.showArchived) { Image(systemName: "archivebox") }.help("Show archived chats")
            }
        }
    }
}

// MARK: Detail

struct SessionDetail: View {
    @EnvironmentObject var model: AppModel
    let session: ChatSession
    @State private var showFork = false
    @State private var renaming = false
    @State private var newTitle = ""
    /// The message at the top of the visible area; nil before the user scrolls.
    @State private var scrolledID: Int?
    /// Seconds between automatic refreshes of the open chat's messages; 0 means off. Applies to every chat.
    @AppStorage(AutoRefresh.key) private var autoRefresh = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcriptBar
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(model.visibleTranscript) { MessageRow(message: $0) }
                        if model.remainingTranscript > 0 {
                            Button {
                                model.loadMoreTranscript()
                            } label: {
                                Label("Next \(min(AppModel.transcriptPageSize, model.remainingTranscript)) messages (\(model.remainingTranscript) left)",
                                      systemImage: model.newestFirst ? "arrow.up" : "arrow.down")
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                    }
                    .scrollTargetLayout()
                    .padding()
                    .textSelection(.enabled)
                }
                // Keeps the message being read in place when messages are added above it.
                .scrollPosition(id: $scrolledID, anchor: .top)
                .onChange(of: model.visibleTranscript.first?.id) { oldFirst, newFirst in
                    // Follow new messages at the top only if the user was already looking at the top.
                    guard let newFirst, scrolledID == nil || scrolledID == oldFirst else { return }
                    scrolledID = newFirst
                    proxy.scrollTo(newFirst, anchor: .top)
                }
                .onChange(of: model.newestFirst) { scrollToTop(proxy) }
                .onChange(of: session.id) { scrollToTop(proxy) }
            }
        }
        .task(id: "\(session.id)|\(autoRefresh)") {
            guard autoRefresh > 0 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(autoRefresh))
                guard !Task.isCancelled else { break }
                model.refreshTranscript(force: false)
            }
        }
        .sheet(isPresented: $showFork) { ForkSheet(source: session) }
        .alert("Rename Chat", isPresented: $renaming) {
            TextField("Title", text: $newTitle)
            Button("Save") { model.rename(session, to: newTitle.trimmingCharacters(in: .whitespaces)) }
                .disabled(newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This changes the title of the original chat.")
        }
    }

    private func scrollToTop(_ proxy: ScrollViewProxy) {
        scrolledID = nil
        if let first = model.visibleTranscript.first?.id { proxy.scrollTo(first, anchor: .top) }
    }

    private var transcriptBar: some View {
        HStack {
            Text(model.isLoadingTranscript
                 ? "Loading messages…"
                 : "\(model.visibleTranscript.count) of \(model.transcript.count) messages")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button {
                model.refreshTranscript(force: true)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Reload this chat's messages")
            Picker(selection: $autoRefresh) {
                ForEach(AutoRefresh.options, id: \.self) { Text(AutoRefresh.label($0)).tag($0) }
            } label: {
                Image(systemName: "timer")
            }
            .pickerStyle(.menu)
            .fixedSize()
            .help("Reload the open chat's messages automatically")
            Spacer().frame(width: 16)
            Button {
                model.toggleTranscriptOrder()
            } label: {
                Label(model.newestFirst ? "Newest first" : "Oldest first", systemImage: "arrow.up.arrow.down")
            }
            .buttonStyle(.borderless)
            .help("Reverse the order")
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(session.title).font(.title2.bold()).textSelection(.enabled)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                info("ID", session.id)
                info("Folder", session.cwd)
                info("Home", session.home.path)
                if let p = session.provider { info("Provider", p) }
                GridRow {
                    Text("Updated").foregroundStyle(.secondary)
                    Text(session.updatedAt, format: .dateTime)
                }
            }
            .font(.callout)
            HStack {
                Button { showFork = true } label: { Label("Copy / Fork…", systemImage: "arrow.triangle.branch") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("d")
                Button {
                    AppModel.copy(ResumeCommand.make(tool: session.tool, home: session.home, cwd: session.cwd, id: session.id))
                } label: { Label("Resume Command", systemImage: "doc.on.doc") }
                Button {
                    TerminalApp.open(ResumeCommand.make(tool: session.tool, home: session.home, cwd: session.cwd, id: session.id))
                } label: { Label("Open in Terminal", systemImage: "terminal") }
                Menu {
                    Button("Copy ID") { AppModel.copy(session.id) }
                    Button("Show File in Finder") { NSWorkspace.shared.activateFileViewerSelecting([session.fileURL]) }
                    Button("Rename…") { newTitle = session.title; renaming = true }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func info(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
        }
    }
}

struct MessageRow: View {
    let message: TranscriptMessage

    var body: some View {
        switch message.role {
        case .tool:
            Label(message.text, systemImage: "wrench.and.screwdriver")
                .font(.caption).foregroundStyle(.secondary)
        case .user, .assistant:
            let isUser = message.role == .user
            VStack(alignment: .leading, spacing: 4) {
                Text(isUser ? "You" : "Assistant").font(.caption.bold()).foregroundStyle(isUser ? .blue : .purple)
                Text(message.text.truncated(6000)).font(.body)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isUser ? Color.blue.opacity(0.08) : Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

// MARK: Fork sheet

struct ForkSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let source: ChatSession

    @State private var targetID: Home.ID = ""
    @State private var title = ""
    @State private var cwd = ""
    @State private var copies = 1
    @State private var stripReasoning = false
    @State private var working = false
    @State private var results: [ForkResult]?

    private var target: Home? { model.homes.first { $0.id == targetID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Copy Chat").font(.title2.bold())
            Text("The original chat is left untouched. A new chat with the same history and a new ID is created.")
                .foregroundStyle(.secondary)

            if let results { resultView(results) } else { form }
        }
        .padding(20)
        .frame(width: 600)
        .onAppear {
            targetID = source.home.id
            title = source.title + " (fork)"
            cwd = source.cwd
            updateReasoningDefault()
        }
        .onChange(of: targetID) { updateReasoningDefault() }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                Picker("Target home", selection: $targetID) {
                    ForEach(model.homes(for: source.tool)) { h in
                        Text(h.id == source.home.id ? "\(h.name) (same)" : h.name).tag(h.id)
                    }
                }
                TextField("New title", text: $title)
                HStack {
                    TextField("Working directory", text: $cwd)
                    Button("Choose…") { pickFolder() }
                }
                Stepper("Copies: \(copies)", value: $copies, in: 1...10)
                if source.tool == .codex {
                    Toggle("Remove encrypted reasoning items", isOn: $stripReasoning)
                    if let t = target {
                        let tp = CodexStore.provider(of: t)
                        if let sp = source.provider, sp != tp {
                            Text("Source provider is \(sp), target is \(tp). Encrypted reasoning can't be decrypted by another provider, so removing it is recommended.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button {
                    run()
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Text("Copy") }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(working || target == nil || title.trimmingCharacters(in: .whitespaces).isEmpty || cwd.isEmpty)
            }
        }
    }

    private func resultView(_ results: [ForkResult]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(results.count == 1 ? "Copy created" : "\(results.count) copies created", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(results) { r in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(r.title).font(.headline)
                            Text(r.resumeCommand).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                            HStack {
                                Button("Copy Command") { AppModel.copy(r.resumeCommand) }
                                Button("Open in Terminal") { TerminalApp.open(r.resumeCommand) }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.fileURL]) }
                            }
                            ForEach(r.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .frame(maxHeight: 360)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func updateReasoningDefault() {
        guard source.tool == .codex, let t = target else { return }
        stripReasoning = (source.provider ?? "openai") != CodexStore.provider(of: t)
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: cwd)
        if panel.runModal() == .OK, let url = panel.url { cwd = url.path }
    }

    private func run() {
        guard let target else { return }
        working = true
        let req = ForkRequest(source: source, target: target, title: title.trimmingCharacters(in: .whitespaces),
                              cwd: cwd, stripReasoning: stripReasoning)
        Task {
            results = await model.fork(req, copies: copies)
            working = false
        }
    }
}
