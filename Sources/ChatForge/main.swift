import Foundation

// `ChatForge <command>` runs headless; no arguments launches the app.
let args = Array(CommandLine.arguments.dropFirst())
if let cmd = args.first, !cmd.hasPrefix("-psn") {
    exit(CLI.run(cmd, Array(args.dropFirst())))
} else {
    ChatForgeApp.main()
}
