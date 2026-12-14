import Foundation
import Testing
@testable import CIWatcherCore

private func tab(_ path: String, number: String = "1", selected: Bool = false) -> BrowserTab {
    let url = path.hasPrefix("https:") ? path : "https://github.com/owner/repo/" + path
    return BrowserTab(browser: "browser", window: number, tab: number, url: URL(string: url)!, selected: selected)
}

@Test func tabRankingIncludesAllRunsPullsAndShortCommits() {
    let group = fixtureGroups([fixtureRun(pulls: [(3, "owner/repo"), (8, "owner/repo")]), fixtureRun(id: 7)])[0]
    let cases: [(BrowserTab, Int?)] = [
        (tab("https://www.github.com/OWNER/RePo/actions/runs/7/job/20?x=y#here"), 1),
        (tab("actions/runs/1"), 1), (tab("pull/8/files"), 2), (tab("pull/3/checks"), 2),
        (tab("commit/\(fullSHA)"), 3), (tab("commit/ABCDEF0/checks"), 3), (tab("commit/abcdef"), nil),
        (tab("actions/runs/999"), 4), (tab("actions/workflows/test.yml"), 4), (tab("pulls?q=is%3Aopen"), 5),
        (tab("pull/2"), nil), (tab("https://github.com/owner/other/actions/runs/1"), nil),
        (tab("https://github.com.example.org/owner/repo/actions/runs/1"), nil)
    ]
    for (tab, priority) in cases { #expect(TabMatcher.priority(for: tab.url, group: group) == priority) }
    let groupWithoutPulls = fixtureGroups([fixtureRun()])[0]
    #expect(TabMatcher.priority(for: tab("pulls").url, group: groupWithoutPulls) == 5)
    let tabs = [tab("actions/runs/1"), tab("pull/3", selected: true),
                tab("actions/runs/7", number: "2", selected: true), tab("actions/runs/1", number: "3", selected: true)]
    #expect(TabMatcher.best(in: tabs, for: group) == tabs[2])
    #expect(TabMatcher.best(in: Array(tabs.prefix(2)), for: group) == tabs[0])
}

@MainActor
private final class BrowserFixture: BrowserAdapter {
    var found: [BrowserTab] = []
    var acceptsFocus = false
    var focused: [BrowserTab] = []
    var actions: [String] = []

    func tabs() async -> [BrowserTab] { found }
    func focus(_ tab: BrowserTab) async -> Bool {
        focused.append(tab)
        return acceptsFocus
    }
    func raiseLastActiveWindow() { actions.append("raise") }
    func open(_ url: URL) { actions.append(url.absoluteString) }
}

@Test @MainActor func fallbackOpensOnceWhenAutomationIsMissingOrSelectionFails() async {
    let group = fixtureGroups([fixtureRun()])[0]
    let adapter = BrowserFixture()
    let navigator = BrowserNavigator(adapter: adapter)
    await navigator.navigate(to: group)
    #expect(adapter.actions == ["raise", group.destination.absoluteString])
    adapter.actions = []
    adapter.found = [tab("actions/runs/1"), tab("pulls")]
    await navigator.navigate(to: group)
    #expect(adapter.focused == [adapter.found[0]])
    #expect(adapter.actions == ["raise", group.destination.absoluteString])
    adapter.actions = []
    adapter.acceptsFocus = true
    await navigator.navigate(to: group)
    #expect(adapter.actions.isEmpty)
}
