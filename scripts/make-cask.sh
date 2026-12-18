#!/bin/zsh
# Prints the Homebrew cask for a released DMG (goes to Casks/chatforge.rb in the homebrew-tap repo).
# Usage: scripts/make-cask.sh <version> <sha256>   (env REPO=owner/name, default mehmt948/chatforge)
set -euo pipefail

VERSION=${1:?usage: scripts/make-cask.sh <version> <sha256>}
SHA256=${2:?usage: scripts/make-cask.sh <version> <sha256>}
REPO=${REPO:-mehmt948/chatforge}

cat <<EOF
cask "chatforge" do
  version "$VERSION"
  sha256 "$SHA256"

  url "https://github.com/$REPO/releases/download/v#{version}/ChatForge-#{version}.dmg"
  name "ChatForge"
  desc "Browse Claude Code and Codex chats and fork them into new sessions"
  homepage "https://github.com/$REPO"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sonoma

  app "ChatForge.app"
  binary "#{appdir}/ChatForge.app/Contents/MacOS/ChatForge", target: "chatforge"

  # The app is ad-hoc signed, not notarized: drop the quarantine flag before it is moved
  # to Applications so Gatekeeper doesn't block it.
  preflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "ChatForge.app"],
                          chdir: ".", writable_paths: ["ChatForge.app"]
  end

  zap trash: "~/Library/Preferences/io.github.mehmt948.chatforge.plist"
end
EOF
