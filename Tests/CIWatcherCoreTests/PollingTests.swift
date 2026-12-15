import Foundation
import Testing
@testable import CIWatcherCore

@Test func selectsFirstFifteenAndRetainsRawRepositories() {
    let capped = (0..<18).map { Repository(fullName: "owner/repo\($0)", pushedAt: epoch) }
    let gone = Repository(fullName: "owner/gone", defaultBranch: "trunk")
    let old = Repository(fullName: "owner/old", pushedAt: epoch.addingTimeInterval(-259_200))
    let archived = Repository(fullName: "owner/archived", archived: true, pushedAt: epoch)
    let retained = [capped[16], gone].flatMap { fixtureGroups([fixtureRun()], repo: $0) }
    let result = PollCoordinator.selectRepositories([archived, old] + capped, retaining: retained, now: epoch)
    #expect(result == Array(capped.prefix(15)) + [capped[16], gone])
    let filtered = PollCoordinator.selectRepositories([archived, old] + capped, retaining: retained, now: epoch,
                                                       ignoring: [capped[0].fullName, capped[16].fullName, gone.fullName])
    #expect(filtered == Array(capped[1...15]))
    #expect(gone.branch == "trunk")
    #expect(capped[0].branch == "main")
}

@Test @MainActor func repositoryCommandsAffectPollingAndCachedMarks() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let ignored = IgnoredRepositories(directory: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fork = Repository(fullName: "Me/Project", pushedAt: epoch)
    let upstream = Repository(fullName: "upstream/project", pushedAt: epoch)
    let scheduled = fixtureRun(event: "schedule")
    let fixture = FixtureGitHub(repoPages: [[fork, upstream]], runPages: [
        fork.fullName: [[scheduled]], upstream.fullName: [[fixtureRun()]]
    ], failingRunCalls: [3])
    let clock = TestClock(polls: 4)
    let state = StripState(defaults: isolatedDefaults(), clock: clock, ignoredRepositories: ignored)
    let coordinator = PollCoordinator(client: fixture, clock: clock, ignoredRepositories: ignored)
    var visible: [Set<String>] = []
    await coordinator.run { update in
        state.apply(update)
        visible.append(Set(state.visible.map(\.repository.fullName)))
        do {
            if visible.count == 1 { try ignored.setIgnored(true, repository: "ME/project") }
            if visible.count == 3 { try ignored.setIgnored(false, repository: "me/PROJECT") }
        } catch {
            Issue.record(error)
        }
    }
    #expect(visible == [[fork.fullName, upstream.fullName], [upstream.fullName],
                        [upstream.fullName], [fork.fullName, upstream.fullName]])
    #expect(await fixture.calls.filter { $0 == fork.fullName }.count == 2)
    #expect(await fixture.retentions[1] == [upstream.fullName])
}

@Test @MainActor func activeCadenceAndRetentionSurviveDismissal() async {
    let repo = Repository(fullName: "owner/repo", pushedAt: epoch)
    let newRepos = (0..<15).map { Repository(fullName: "owner/new\($0)", pushedAt: epoch) }
    let working = fixtureRun()
    let done = fixtureRun(status: "completed", conclusion: "success", updated: 16)
    let fixture = FixtureGitHub(repoPages: [[repo], newRepos], runPages: [repo.fullName: [[working], [working], [done]]])
    let clock = TestClock(polls: 3)
    let state = StripState(defaults: isolatedDefaults(), clock: clock)
    let coordinator = PollCoordinator(client: fixture, clock: clock)
    var snapshots = 0
    await coordinator.run { update in
        state.apply(update)
        snapshots += 1
        if snapshots == 1 { _ = state.click(state.visible[0].identity, .secondary) }
        #expect(state.visible.isEmpty)
    }
    #expect(clock.delays == [8, 8, 20])
    #expect(await fixture.discoveries == 3)
    #expect(await fixture.retentions.last?.count == 16)
    #expect(await fixture.retentions.last?.contains(repo.fullName) == true)
}

@Test @MainActor func idleDiscoveryAndConcurrentRunLimit() async {
    let repositories = (0..<15).map { Repository(fullName: "owner/r\($0)", pushedAt: epoch) }
    let fixture = FixtureGitHub(repoPages: [repositories], runDelay: .milliseconds(10))
    let clock = TestClock(polls: 4)
    await PollCoordinator(client: fixture, clock: clock).run { _ in }
    #expect(await fixture.discoveries == 2)
    #expect(await fixture.calls.count == 60)
    #expect(await fixture.peak == 8)
    #expect(clock.delays == [20, 20, 20, 20])
}

@Test @MainActor func emptyWatchedListRediscoversEveryPoll() async {
    let fixture = FixtureGitHub(repoPages: [[]])
    await PollCoordinator(client: fixture, clock: TestClock(polls: 2)).run { _ in }
    #expect(await fixture.discoveries == 2)
    #expect(await fixture.calls.isEmpty)
}

@Test @MainActor func lastSuccessfulSnapshotRendersExpiryDuringErrors() async {
    let fixture = FixtureGitHub(runPages: ["owner/repo": [[
        fixtureRun(id: 1, status: "completed", updated: -295),
        fixtureRun(id: 2, sha: "another123", created: -300)
    ]]], failingRunCalls: [2])
    let clock = TestClock(polls: 2)
    let log = DiagnosticLog()
    let state = StripState(defaults: isolatedDefaults(), clock: clock)
    var visibleCounts: [Int] = []
    await PollCoordinator(client: fixture, clock: clock, log: log).run { update in
        state.apply(update)
        visibleCounts.append(state.visible.count)
    }
    #expect(visibleCounts == [2, 1])
    #expect(state.visible[0].isWorking)
    #expect(clock.delays == [8, 20])
    #expect(await log.recentEntries().count == 1)
}

@Test @MainActor func expirationAndSecondaryClicksOnlyRemoveTheAffectedMarks() {
    let clock = TestClock()
    let state = StripState(defaults: isolatedDefaults(), clock: clock)
    let working = fixtureGroups([fixtureRun()])[0]
    let firstDone = fixtureGroups([
        fixtureRun(id: 2, status: "completed", sha: "finished-one", created: -400, updated: -280)
    ])[0]
    let lastDone = fixtureGroups([
        fixtureRun(id: 3, status: "completed", sha: "finished-two", created: -350, updated: -260)
    ])[0]
    let snapshot = [firstDone, lastDone, working]
    state.apply(.snapshot(snapshot))
    #expect(state.visible == snapshot)
    #expect(state.nextExpiration == epoch.addingTimeInterval(20))

    clock.advance(20)
    state.apply(.renderCached)
    #expect(state.visible == snapshot)
    clock.advance(1)
    state.apply(.renderCached)
    #expect(state.visible == [lastDone, working])
    #expect(state.nextExpiration == epoch.addingTimeInterval(40))

    #expect(state.click(lastDone.identity, .secondary) == nil)
    #expect(state.visible == [working])
    #expect(state.nextExpiration == nil)
    #expect(state.click(working.identity, .secondary) == nil)
    state.apply(.snapshot(snapshot))
    #expect(state.visible.isEmpty)
}

@Test @MainActor func pullLookupCachesRawEntriesAndFiltersForLatestEvent() async {
    let repo = "owner/repo"
    let ref = fixtureRun(id: 3, sha: "embedded123", branch: "topic", pulls: [(1, repo)])
    let standard = fixtureRun(id: 2, sha: "standard123", branch: "main")
    let push = fixtureRun(branch: "topic")
    let pr = fixtureRun(branch: "topic", event: "pull_request_target")
    let fixture = FixtureGitHub(runPages: [repo: [[push, standard, ref], [pr, standard, ref]]],
                               pullResponse: .success([PullRequest(number: 8, state: "open"),
                                                       PullRequest(number: 3, state: "closed")]))
    var numbers: [[Int]] = []
    await PollCoordinator(client: fixture, clock: TestClock(polls: 2)).run { update in
        if case let .snapshot(groups) = update {
            numbers.append(groups.first(where: { $0.sha == fullSHA })!.pullNumbers)
            #expect(groups.first(where: { $0.sha == "embedded123" })?.pullNumbers == [1])
            #expect(groups.first(where: { $0.sha == "standard123" })?.pullNumbers == [])
        }
    }
    #expect(numbers == [[8], [3, 8]])
    #expect(await fixture.pullCalls == ["\(repo)@\(fullSHA)"])
}

@Test @MainActor func pullLookupCachesHTTPErrorsAsEmpty() async {
    let fixture = FixtureGitHub(runPages: ["owner/repo": [[fixtureRun(branch: "topic")]]],
                               pullResponse: .failure(.http(404, "pulls")))
    await PollCoordinator(client: fixture, clock: TestClock(polls: 2)).run { update in
        guard case let .snapshot(groups) = update else {
            Issue.record("A pull lookup HTTP error must not fail the poll")
            return
        }
        #expect(groups.first?.pullNumbers.isEmpty == true)
    }
    #expect(await fixture.pullCalls.count == 1)
}

@Test @MainActor func dismissalsPersistAndOnlyEqualRevisionsAreSuppressed() {
    let defaults = isolatedDefaults()
    let first = StripState(defaults: defaults, clock: TestClock())
    let active = fixtureGroups([fixtureRun()])[0]
    let done = fixtureGroups([fixtureRun(status: "completed")])[0]
    first.apply(.snapshot([active]))
    #expect(first.click(active.identity, .primary) == active)
    #expect(first.visible == [active])
    #expect(first.click(active.identity, .secondary) == nil)
    #expect(first.visible.isEmpty)
    let reopened = StripState(defaults: defaults, clock: TestClock())
    #expect(reopened.visible.isEmpty)
    reopened.apply(.renderCached)
    reopened.apply(.snapshot([done]))
    #expect(reopened.visible.isEmpty)
    let rerun = fixtureGroups([fixtureRun(attempt: 2)])[0]
    reopened.apply(.snapshot([rerun]))
    #expect(reopened.visible == [rerun])
    let added = fixtureGroups([fixtureRun(status: "completed"), fixtureRun(id: 2, status: "completed")])[0]
    reopened.apply(.snapshot([added]))
    #expect(reopened.click(added.identity, .primary) == added)
    #expect(reopened.visible.isEmpty)
    reopened.apply(.snapshot([added]))
    #expect(reopened.visible.isEmpty)
    reopened.apply(.snapshot([]))
    reopened.apply(.snapshot([added]))
    #expect(reopened.visible == [added])
}

@Test @MainActor func anInFlightPollCannotUndoDismissal() async {
    let fixture = FixtureGitHub(runPages: ["owner/repo": [[fixtureRun(status: "completed")]]], runDelay: .milliseconds(160))
    let clock = TestClock()
    let state = StripState(defaults: isolatedDefaults(), clock: clock)
    let initial = fixtureGroups([fixtureRun()])[0]
    state.apply(.snapshot([initial]))
    let coordinator = PollCoordinator(client: fixture, clock: clock)
    let task = Task { await coordinator.run { state.apply($0) } }
    while await fixture.calls.isEmpty { await Task.yield() }
    _ = state.click(initial.identity, .secondary)
    #expect(state.visible.isEmpty)
    await task.value
    #expect(state.visible.isEmpty)
}
