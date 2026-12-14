import AppKit
import CIWatcherCore

@MainActor
final class MacBrowser: BrowserAdapter {
    private struct Browser {
        let id: String
        let safari: Bool

        var currentTab: String { safari ? "current tab" : "active tab" }
        var selectedIndex: String { safari ? "index of current tab of aWindow" : "active tab index of aWindow" }
        var tabID: String { safari ? "tabIndex as text" : "(id of aTab) as text" }
        var selection: String {
            safari ? "set current tab of aWindow to aTab" : "set active tab index of aWindow to tabIndex"
        }
        var unminimize: String {
            safari ? "set miniaturized of aWindow to false" : "set minimized of aWindow to false"
        }
    }

    private let supported = [
        Browser(id: "com.apple.Safari", safari: true),
        Browser(id: "com.google.Chrome", safari: false),
        Browser(id: "org.chromium.Chromium", safari: false),
        Browser(id: "com.brave.Browser", safari: false),
        Browser(id: "com.microsoft.edgemac", safari: false),
        Browser(id: "com.vivaldi.Vivaldi", safari: false),
        Browser(id: "com.google.Chrome.beta", safari: false)
    ]
    private var activity: [String] = []
    private var observer: (any NSObjectProtocol)?

    init() {
        let workspace = NSWorkspace.shared
        remember(workspace.frontmostApplication?.bundleIdentifier)
        observer = workspace.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                            object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated { self?.remember(id) }
        }
    }

    private func remember(_ id: String?) {
        guard let id,
              supported.contains(where: { $0.id == id }) ||
              NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://github.com")!)
                .flatMap({ Bundle(url: $0)?.bundleIdentifier }) == id else { return }
        activity.removeAll { $0 == id }
        activity.insert(id, at: 0)
    }

    func tabs() async -> [BrowserTab] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        var result: [BrowserTab] = []
        for browser in supported where running.contains(browser.id) {
            let script = """
            set fieldSeparator to character id 9
            tell application id "\(browser.id)"
                set foundTabs to ""
                repeat with aWindow in windows
                    try
                        set windowID to (id of aWindow) as text
                        set selectedIndex to \(browser.selectedIndex)
                        set windowTabs to tabs of aWindow
                        repeat with tabIndex from 1 to count of windowTabs
                            try
                                set aTab to item tabIndex of windowTabs
                                set tabID to \(browser.tabID)
                                set tabURL to URL of aTab
                                if tabURL is not missing value then
                                    set isSelected to "0"
                                    if selectedIndex is tabIndex then set isSelected to "1"
                                    set foundTabs to foundTabs & windowID & fieldSeparator & tabID & fieldSeparator & isSelected & fieldSeparator & tabURL & linefeed
                                end if
                            end try
                        end repeat
                    end try
                end repeat
                return foundTabs
            end tell
            """
            guard let output = await execute(script) else { continue }
            result += output.split(separator: "\n").compactMap { line in
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count == 4, let url = URL(string: String(fields[3])) else { return nil }
                return BrowserTab(browser: browser.id, window: String(fields[0]), tab: String(fields[1]),
                                  url: url, selected: fields[2] == "1")
            }
        }
        return result
    }

    func focus(_ tab: BrowserTab) async -> Bool {
        guard let browser = supported.first(where: { $0.id == tab.browser }),
              !NSRunningApplication.runningApplications(withBundleIdentifier: browser.id).isEmpty else { return false }
        let script = """
        on run argv
            set expectedWindow to item 1 of argv
            set expectedTab to item 2 of argv
            set expectedURL to item 3 of argv
            tell application id "\(browser.id)"
                repeat with aWindow in windows
                    if ((id of aWindow) as text) is expectedWindow then
                        set windowTabs to tabs of aWindow
                        repeat with tabIndex from 1 to count of windowTabs
                            set aTab to item tabIndex of windowTabs
                            if \(browser.tabID) is expectedTab and (URL of aTab) is expectedURL then
                                \(browser.selection)
                                try
                                    \(browser.unminimize)
                                end try
                                set index of aWindow to 1
                                activate
                                if ((id of front window) as text) is expectedWindow and (URL of \(browser.currentTab) of aWindow) is expectedURL then return "focused"
                                return "missing"
                            end if
                        end repeat
                        return "missing"
                    end if
                end repeat
            end tell
            return "missing"
        end run
        """
        return await execute(script, arguments: [tab.window, tab.tab, tab.url.absoluteString])?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "focused"
    }

    func raiseLastActiveWindow() {
        for id in activity {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first, !app.isTerminated {
                app.activate(options: [])
                return
            }
        }
    }

    func open(_ url: URL) { NSWorkspace.shared.open(url) }

    private func execute(_ script: String, arguments: [String] = []) async -> String? {
        let result = try? await LocalCommand.run(URL(filePath: "/usr/bin/osascript"),
                                                 arguments: ["-e", script, "--"] + arguments, timeout: 20)
        guard let result, result.status == 0 else { return nil }
        return String(data: result.stdout, encoding: .utf8)
    }
}
