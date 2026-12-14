import Foundation
@testable import CIWatcherCore

let epoch = Date(timeIntervalSince1970: 1_800_000_000)
let fullSHA = "abcdef012345678901234567890123456789abcd"

func fixtureRun(id: Int = 1, status: String = "queued", conclusion: String? = nil, name: String? = "Build",
                sha: String = fullSHA, actor: String? = "me", triggeringActor: String? = nil,
                branch: String? = "main", event: String = "push", created: Int = -60, started: Int? = nil,
                updated: Int = 0, attempt: Int? = nil, pulls: [(Int, String)] = []) -> WorkflowRun {
    func timestamp(_ offset: Int) -> String {
        epoch.addingTimeInterval(Double(offset)).ISO8601Format()
    }
    var fixture: [String: Any] = [
        "id": id, "status": status, "head_sha": sha, "event": event,
        "created_at": timestamp(created), "updated_at": timestamp(updated),
        "html_url": "https://github.com/owner/repo/actions/runs/\(id)",
        "pull_requests": pulls.map { ["number": $0.0, "url": "https://api.github.com/repos/\($0.1)/pulls/\($0.0)"] }
    ]
    fixture["name"] = name
    fixture["conclusion"] = conclusion
    fixture["actor"] = actor.map { ["login": $0] }
    fixture["triggering_actor"] = triggeringActor.map { ["login": $0] }
    fixture["head_branch"] = branch
    fixture["run_started_at"] = started.map(timestamp)
    fixture["run_attempt"] = attempt
    return try! GitHubAPI.decoder().decode(WorkflowRun.self, from: JSONSerialization.data(withJSONObject: fixture))
}

func fixtureGroups(_ runs: [WorkflowRun], repo: Repository = Repository(fullName: "owner/repo"),
                   now: Date = epoch) -> [RunGroup] {
    GroupBuilder.groups(for: repo, runs: runs, login: "me", now: now)
}

final class TestClock: WatcherClock, @unchecked Sendable {
    struct Stop: Error {}
    private let lock = NSLock()
    private var date = epoch
    private var sleeps: [Int] = []
    private let polls: Int
    private let advanceOverride: Int?

    init(polls: Int = 1, advanceOverride: Int? = nil) {
        self.polls = polls
        self.advanceOverride = advanceOverride
    }

    var now: Date { lock.withLock { date } }
    var delays: [Int] { lock.withLock { sleeps } }

    func advance(_ seconds: Int) {
        lock.withLock { date = date.addingTimeInterval(Double(seconds)) }
    }

    func sleep(seconds: Int) async throws {
        let count = lock.withLock {
            sleeps.append(seconds)
            date = date.addingTimeInterval(Double(advanceOverride ?? seconds))
            return sleeps.count
        }
        if count >= polls { throw Stop() }
    }
}

actor FixtureGitHub: GitHubClient {
    var repoPages: [[Repository]]
    var runPages: [String: [[WorkflowRun]]]
    var pullResponse: Result<[PullRequest], GitHubError>
    var failingRunCalls: Set<Int>
    var runDelay: Duration?
    private(set) var discoveries = 0
    private(set) var calls: [String] = []
    private(set) var retentions: [Set<String>] = []
    private(set) var pullCalls: [String] = []
    private(set) var peak = 0
    private var outstanding = 0

    init(repoPages: [[Repository]] = [[Repository(fullName: "owner/repo", pushedAt: epoch)]],
         runPages: [String: [[WorkflowRun]]] = [:], pullResponse: Result<[PullRequest], GitHubError> = .success([]),
         failingRunCalls: Set<Int> = [], runDelay: Duration? = nil) {
        self.repoPages = repoPages
        self.runPages = runPages
        self.pullResponse = pullResponse
        self.failingRunCalls = failingRunCalls
        self.runDelay = runDelay
    }

    func authenticatedLogin() -> String { "me" }
    func repositories() -> [Repository] {
        let page = repoPages[min(discoveries, repoPages.count - 1)]
        discoveries += 1
        return page
    }
    func runs(for repository: String) async throws -> [WorkflowRun] {
        let index = calls.filter { $0 == repository }.count
        calls.append(repository)
        let call = calls.count
        outstanding += 1
        peak = max(peak, outstanding)
        defer { outstanding -= 1 }
        if let runDelay { try await Task.sleep(for: runDelay) }
        if failingRunCalls.contains(call) { throw GitHubError.http(500, "runs") }
        guard let pages = runPages[repository], !pages.isEmpty else { return [] }
        return pages[min(index, pages.count - 1)]
    }
    func pulls(for repository: String, sha: String) throws -> [PullRequest] {
        pullCalls.append("\(repository)@\(sha)")
        return try pullResponse.get()
    }
    func retainRunCaches(for repositories: Set<String>) { retentions.append(repositories) }
}

@MainActor
func isolatedDefaults() -> UserDefaults {
    UserDefaults(suiteName: "CIWatcherTests.\(UUID().uuidString)")!
}
