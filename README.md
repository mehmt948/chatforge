# ChatForge

A macOS app for browsing your **Claude Code** and **Codex** chats and making copies of them: same history, new ID.
The copy can stay in the same place or go to another account/profile, and the original chat is never modified.

**Why?** Talk a topic through until the agent has built up useful context, then branch it into several follow-up
tasks, each in its own chat that starts from that shared history — even under a different account or provider.

![ChatForge: chats from several Claude Code and Codex homes, with the transcript of the selected chat](docs/screenshot.png)

> [!WARNING]
> ChatForge is an unofficial tool, not affiliated with or endorsed by Anthropic or OpenAI.
> It reads and writes the internal storage of Claude Code and Codex, which can change between versions.
> **Back up your `~/.claude*` / `~/.codex*` folders before using it.**

## Install

Requires macOS 14 or later.

### Homebrew

```sh
brew install --cask mehmt948/tap/chatforge
```

This installs the app into Applications and the `chatforge` command (see [Command line](#command-line)).
Homebrew removes the download flag, so there's no Gatekeeper warning. Update with `brew upgrade --cask chatforge`.

### Download

Download `ChatForge-<version>.dmg` from [Releases](../../releases).

ChatForge isn't notarized by Apple, so macOS blocks downloaded copies with
*"Apple could not verify … is free of malware that may harm your Mac or compromise your privacy."*
Use **one** of the two options below.

**Option 1: System Settings**

1. Double-click the DMG. When the warning appears, click **Done**.
2. Open **System Settings → Privacy & Security**, scroll down to the message about `ChatForge-<version>.dmg`
   and click **Open Anyway**. Confirm with your password or Touch ID; the DMG opens.
3. Drag **ChatForge** to **Applications**.
4. Open ChatForge from Applications. The same warning appears for the app; click **Done**.
5. Go back to **System Settings → Privacy & Security** and click **Open Anyway** for ChatForge, then confirm.
   From now on the app opens normally.

**Option 2: Terminal**

1. Before opening the DMG, remove the download flag:

   ```sh
   xattr -d com.apple.quarantine ~/Downloads/ChatForge-*.dmg
   ```

2. Open the DMG and drag **ChatForge** to **Applications**. Both the DMG and the app now open without a warning.

You can check the download against the `.sha256` file attached to the release with `shasum -a 256 ChatForge-*.dmg`.

### Build from source

Requires the Swift toolchain (Xcode or the Command Line Tools):

```sh
./build.sh
cp -R build/ChatForge.app /Applications/
```

## Concepts

A **home** is the folder where a tool keeps its chats:

| Tool | Default home | Other homes |
|---|---|---|
| Claude Code | `~/.claude` | any `~/.claude*` folder, or the one in `$CLAUDE_CONFIG_DIR` |
| Codex | `~/.codex` | any `~/.codex*` folder (e.g. `~/.codex_personal`), or the one in `$CODEX_HOME` |

If you use separate homes for separate accounts or providers, ChatForge can copy a chat from one to another.
Copies stay within the same tool: a Claude chat can't be turned into a Codex chat.

## Usage

1. **Pick a home** in the sidebar. Homes are found automatically; use **Add Home** for a folder elsewhere.
2. **Find the chat.** Search by title, folder, first prompt, or any part of the ID (with or without dashes).
   While searching, the sidebar shows how many matches each home has.
3. **Copy it** with **Copy / Fork…** (⌘D). Choose the target home, a title, the working directory and how many
   copies to make.

   ![The Copy Chat sheet: copying a Codex chat to another home](docs/screenshot_copy.png)

4. **Continue the copy.** You get a ready-to-run command such as
   `cd ~/code/app && CODEX_HOME=~/.codex_personal codex resume <new-id>`. **Open in Terminal** runs it in the
   terminal chosen in Settings.

The detail view also shows the transcript (200 messages at a time, oldest or newest first) and lets you **Rename…**
a chat, which is the only action that changes an existing chat.

- **Refresh** — ⟳ above the transcript reloads the open chat's messages. The ⏱ menu refreshes them automatically
  (Off, or every 2–60 seconds); the choice applies to every chat and is remembered. Only the open chat is checked,
  and its file is read again only when it has changed. New messages don't move what you're reading: with
  **Newest first** the view follows them only if you're already at the top; with **Oldest first** they're added at
  the end. The order (Oldest first / Newest first) is also shared by all chats and remembered.
- **Resume commands** — right-click a chat in the list for **Copy ID**, **Copy Resume Command** (with `cd` into the
  chat's folder) or **Copy Resume Command (Raw)** (without `cd`; the `CLAUDE_CONFIG_DIR` / `CODEX_HOME` prefix is kept
  for homes other than the default).
- **Settings** (⌘,) — **Terminal**: the app **Open in Terminal** uses. Terminal, iTerm2, Ghostty and Warp are
  offered when installed.

### Command line

The app binary also works without a window:

```sh
alias chatforge=/Applications/ChatForge.app/Contents/MacOS/ChatForge

chatforge homes                       # list detected homes
chatforge list ~/.codex               # list chats: id, folder, title
chatforge fork ~/.codex <id> --to ~/.codex_personal --title "New task" [--cwd <dir>] [--strip-reasoning]
```

## What a copy contains

**Claude Code** — `projects/<encoded-cwd>/<id>.jsonl` is written with a new UUID (every `sessionId` is replaced) and a
`custom-title` record is appended. The companion `<id>/` folder (subagents, tool results) and `file-history/<id>/`
are copied too. If the working directory changes, the `cwd` fields are updated and the file goes to that project's folder.

**Codex** — the rollout file is written under `sessions/YYYY/MM/DD/` with a new UUIDv7, the `threads` row in
`state_5.sqlite` is cloned from the source (Codex rebuilds its history index on first open), and the name is added to
`session_index.jsonl`. When the target home uses a different provider (e.g. `openai` → `openrouter`), the provider and
model are taken from the target's `config.toml`, and encrypted reasoning items, which another provider can't decrypt,
are removed by default.

> [!NOTE]
> ChatForge itself never sends anything over the network; it only copies files on your Mac. But when you continue a
> copied chat under another account or provider, its **entire history is sent to that account/provider**. Check that
> this is allowed before moving chats that contain work, client or other confidential data.

### Limitations

- Only the chat (session/thread) ID changes; message and turn IDs inside the history are kept.
- Codex subagent threads aren't copied; references to them in the copy still point at the originals.
- The storage formats are internal to Claude Code and Codex; a new version of either may break ChatForge.

## Development

```sh
swift build          # debug build
swift test           # unit + end-to-end tests (use temporary homes, never your real ones)
VERSION=1.2.0 UNIVERSAL=1 ./build.sh && scripts/make-dmg.sh 1.2.0   # same DMG as a release
```

```
Sources/ChatForge/
  ClaudeStore.swift   Claude Code sessions: listing, transcript, fork, rename
  CodexStore.swift    Codex threads: listing, transcript, fork, rename
  Models.swift        shared types, home discovery, JSONL helpers
  SQLite.swift        minimal SQLite wrapper
  AppModel.swift      app state and search
  Terminal.swift      terminal choice, Open in Terminal, Settings window
  Views.swift         SwiftUI interface
  CLI.swift           command-line interface
Tests/ChatForgeTests/ tests
scripts/              make-icon.swift (renders the icon), make-dmg.sh (packs the DMG)
build.sh              builds and ad-hoc signs build/ChatForge.app (env: VERSION, BUILD_NUMBER, UNIVERSAL)
```

### Releasing

Run the **Release** workflow from the repository's **Actions** tab (**Run workflow**) and enter the branch, tag or
commit to build and the version number. It runs the tests, builds a universal (Apple Silicon + Intel) app, packs it
into a DMG and publishes it as release `v<version>` with generated notes and a SHA-256 checksum.

For releases that are neither drafts nor pre-releases, it then writes the new version and checksum to
`Casks/chatforge.rb` in the `<owner>/homebrew-tap` repository (generated by `scripts/make-cask.sh`). This needs a
`HOMEBREW_TAP_TOKEN` repository secret: a fine-grained token with **Contents: Read and write** on that repository.
Without the secret the step is skipped with a warning.

If you publish builds of your own fork, change `CFBundleIdentifier` in `build.sh` to your own ID.

## License

[MIT](LICENSE)
