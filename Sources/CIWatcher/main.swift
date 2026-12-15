import AppKit
import CIWatcherCore

let arguments = CommandLine.arguments.dropFirst()
if let command = arguments.first, ["ignore", "blacklist", "allow"].contains(command) {
    guard arguments.count == 2, let repository = arguments.last else {
        FileHandle.standardError.write(Data("Usage: ci-watcher \(command) <owner>/<repo>\n".utf8))
        exit(2)
    }
    do {
        let ignore = command != "allow"
        let name = try IgnoredRepositories.currentUser.setIgnored(ignore, repository: repository)
        print(ignore ? "Ignoring \(name)." : "Allowing \(name).")
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(error is IgnoredRepositories.InvalidRepository ? 2 : 1)
    }
}

let app = NSApplication.shared
let delegate = WatcherApp()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
