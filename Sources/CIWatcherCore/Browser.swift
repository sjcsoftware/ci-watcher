import Foundation

public struct BrowserTab: Equatable, Sendable {
    public let browser: String
    public let window: String
    public let tab: String
    public let url: URL
    public let selected: Bool

    public init(browser: String, window: String, tab: String, url: URL, selected: Bool) {
        self.browser = browser
        self.window = window
        self.tab = tab
        self.url = url
        self.selected = selected
    }
}

public enum TabMatcher {
    public static func priority(for url: URL, group: RunGroup) -> Int? {
        guard let host = url.host?.lowercased(), host == "github.com" || host == "www.github.com" else {
            return nil
        }
        let parts = url.pathComponents.dropFirst().map { $0.lowercased() }
        guard parts.count >= 3, parts[0] == group.owner.lowercased(), parts[1] == group.repo.lowercased() else {
            return nil
        }
        switch parts[2] {
        case "actions":
            if parts.count >= 5, parts[3] == "runs", let run = Int64(parts[4]), group.runs.contains(where: { $0.id == run }) {
                return 1
            }
            return 4
        case "pull":
            if parts.count >= 4, let pull = Int(parts[3]), group.pullNumbers.contains(pull) { return 2 }
        case "commit":
            if parts.count >= 4, parts[3].count >= 7, group.sha.lowercased().hasPrefix(parts[3]) { return 3 }
        case "pulls": return 5
        default: break
        }
        return nil
    }

    public static func best(in tabs: [BrowserTab], for group: RunGroup) -> BrowserTab? {
        var best: (tab: BrowserTab, rank: Int)?
        for tab in tabs {
            guard let rank = priority(for: tab.url, group: group) else { continue }
            if let best, (best.rank, !best.tab.selected ? 1 : 0) <= (rank, !tab.selected ? 1 : 0) { continue }
            best = (tab, rank)
        }
        return best?.tab
    }
}

@MainActor
public protocol BrowserAdapter {
    func tabs() async -> [BrowserTab]
    func focus(_ tab: BrowserTab) async -> Bool
    func raiseLastActiveWindow()
    func open(_ url: URL)
}

@MainActor
public struct BrowserNavigator {
    private let adapter: any BrowserAdapter

    public init(adapter: any BrowserAdapter) { self.adapter = adapter }

    public func navigate(to group: RunGroup) async {
        let tabs = await adapter.tabs()
        if let best = TabMatcher.best(in: tabs, for: group), await adapter.focus(best) { return }
        adapter.raiseLastActiveWindow()
        adapter.open(group.destination)
    }
}
