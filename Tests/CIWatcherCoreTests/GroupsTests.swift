import CoreGraphics
import Foundation
import Testing
@testable import CIWatcherCore

@Test func groupsByRepositoryAndFullCommitAndSelectsActors() throws {
    let collidingSHA = String(fullSHA.prefix(10)) + "00000000000000000000"
    let runs = [
        fixtureRun(id: 2, name: "Lint", actor: "other", triggeringActor: "me", event: "pull_request", created: -20, started: -18),
        fixtureRun(id: 1, name: "Test", created: -30, started: -25),
        fixtureRun(id: 3, sha: collidingSHA, created: -10),
        fixtureRun(id: 4, actor: "other"),
        fixtureRun(id: 5, created: -86_401),
        fixtureRun(id: 6, sha: "boundary123", created: -90_000, started: -86_400)
    ]
    let groups = fixtureGroups(runs)
    #expect(groups.map(\.sha) == ["boundary123", fullSHA, collidingSHA])
    let combined = groups[1]
    #expect(combined.id == "owner~repo@abcdef0123")
    #expect(combined.runs.map(\.id) == [1, 2])
    #expect(combined.workflowNames == "Test · Lint")
    #expect(combined.start == epoch.addingTimeInterval(-25))
    #expect(combined.event == "pull_request")
    #expect(groups[1].identity != groups[2].identity)
    #expect(fixtureGroups(runs, repo: Repository(fullName: "owner/other"))[1].id == "owner~other@abcdef0123")
}

@Test func sortsDistinctRunsAndUsesNewestMetadata() throws {
    let group = try #require(fixtureGroups([
        fixtureRun(id: 3, name: "Build", branch: nil, event: "workflow_dispatch", created: -5, attempt: 0),
        fixtureRun(id: 1, name: "Build", created: -50, updated: -20),
        fixtureRun(id: 2, name: nil, created: -40, updated: -1, attempt: 2),
        fixtureRun(id: 2, name: "Old attempt", created: -40, updated: 0, attempt: 1)
    ]).first)
    #expect(group.runs.map(\.id) == [1, 2, 3])
    #expect(group.branch.isEmpty)
    #expect(group.trigger == "manual")
    #expect(group.workflowNames == "Build · workflow")
    #expect(group.revision == 4_003)
}

@Test func outcomePrecedenceAndLateCompletionWindow() throws {
    let failedRuns = [
        fixtureRun(id: 1, status: "completed", conclusion: "cancelled", created: -1_000, updated: -301),
        fixtureRun(id: 2, status: "completed", conclusion: "startup_failure", created: -800, updated: -300)
    ]
    let failed = try #require(fixtureGroups(failedRuns).first)
    #expect(failed.state == .failed)
    #expect(failed.end == epoch.addingTimeInterval(-300))
    #expect(failed.elapsed(at: epoch.addingTimeInterval(600)) == "11m 40s")
    #expect(fixtureGroups(failedRuns, now: epoch.addingTimeInterval(0.01)).isEmpty)
    #expect(fixtureGroups(failedRuns + [fixtureRun(id: 3)])[0].state == .working)
    #expect(fixtureGroups([failedRuns[0]], now: epoch.addingTimeInterval(-10))[0].state == .cancelled)
    #expect(fixtureGroups([fixtureRun(status: "completed", conclusion: "neutral")])[0].state == .success)
    for conclusion in ["failure", "timed_out", "startup_failure"] {
        #expect(fixtureGroups([fixtureRun(status: "completed", conclusion: conclusion)])[0].state == .failed)
    }
    #expect(fixtureGroups([fixtureRun(status: "completed", created: -100_000)])[0].state == .success)
}

@Test func elapsedAndTriggerLabels() {
    #expect(RunGroup.formatElapsed(-3) == "0s")
    #expect(RunGroup.formatElapsed(9.99) == "9s")
    #expect(RunGroup.formatElapsed(125) == "2m 05s")
    #expect(RunGroup.formatElapsed(3_749) == "1h 02m")
    let running = fixtureGroups([fixtureRun(created: -9)])[0]
    #expect(running.elapsed(at: epoch) == "9s")
    #expect(running.elapsed(at: epoch.addingTimeInterval(1)) == "10s")
    for (event, label) in [("push", "push"), ("schedule", "schedule"), ("", "run"), ("check_suite", "check suite")] {
        #expect(fixtureGroups([fixtureRun(event: event)])[0].trigger == label)
    }
}

@Test func runReferencedPullsAndFallbackDestinations() {
    let first = fixtureRun(pulls: [(12, "Owner/REPO"), (4, "owner/repo"), (1, "owner/fork")])
    let second = fixtureRun(id: 2, pulls: [(4, "owner/repo"), (20, "owner/repo")])
    let single = fixtureGroups([first])[0]
    let multi = fixtureGroups([first, second])[0]
    #expect(single.destination == first.htmlUrl)
    #expect(multi.pullNumbers == [4, 12, 20])
    #expect(multi.trigger == "PR #4")
    #expect(multi.destination.absoluteString == "https://github.com/owner/repo/pull/4/checks")
    #expect(fixtureGroups([fixtureRun(), fixtureRun(id: 2)])[0].destination.absoluteString
            == "https://github.com/owner/repo/commit/\(fullSHA)/checks")
}

@Test func cardClampsToAnchoredDisplay() {
    let display = CGRect(x: -1440, y: 330, width: 1440, height: 900)
    let size = CGSize(width: 232, height: 110)
    #expect(CardPlacement.frame(size: size, anchor: CGRect(x: -1438, y: 1206, width: 24, height: 24), display: display)
            == CGRect(x: -1432, y: 1091, width: 232, height: 110))
    #expect(CardPlacement.frame(size: size, anchor: CGRect(x: -725, y: 1206, width: 24, height: 24), display: display).midX == -713)
    #expect(CardPlacement.frame(size: size, anchor: CGRect(x: -25, y: 1206, width: 24, height: 24), display: display).maxX == -8)
}
