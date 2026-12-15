import Foundation

public protocol WatcherClock: Sendable {
    var now: Date { get }
    func sleep(seconds: Int) async throws
}

public struct SystemWatcherClock: WatcherClock {
    public init() {}
    public var now: Date { Date() }
    public func sleep(seconds: Int) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }
}

public enum PollUpdate: Sendable {
    case snapshot([RunGroup])
    case renderCached
}

public actor PollCoordinator {
    private struct PullKey: Hashable {
        let repository: String
        let sha: String
    }

    private let client: any GitHubClient
    private let clock: any WatcherClock
    private let log: DiagnosticLog
    private let ignoredRepositories: IgnoredRepositories?
    private var running = false
    private var rawGroups: [RunGroup] = []
    private var discovered: [Repository] = []
    private var watched: [Repository] = []
    private var lastDiscovery: Date?
    private var pullCache: [PullKey: [PullRequest]] = [:]

    public init(client: any GitHubClient, clock: any WatcherClock = SystemWatcherClock(),
                log: DiagnosticLog = DiagnosticLog(), ignoredRepositories: IgnoredRepositories? = nil) {
        self.client = client
        self.clock = clock
        self.log = log
        self.ignoredRepositories = ignoredRepositories
    }

    public func run(publish: @escaping @MainActor @Sendable (PollUpdate) -> Void) async {
        guard !running else { return }
        running = true
        defer { running = false }
        while !Task.isCancelled {
            let delay: Int
            do {
                let groups = try await poll(at: clock.now)
                try Task.checkCancellation()
                rawGroups = groups
                await publish(.snapshot(groups))
                delay = groups.contains(where: \.isWorking) ? 8 : 20
            } catch {
                if Task.isCancelled { return }
                await log.record(error)
                await publish(.renderCached)
                delay = 20
            }
            do {
                try await clock.sleep(seconds: delay)
            } catch {
                return
            }
        }
    }

    public static func selectRepositories(_ repositories: [Repository], retaining groups: [RunGroup],
                                          now: Date, ignoring ignored: Set<String> = []) -> [Repository] {
        let eligible = repositories.filter { repo in
            !repo.archived && !ignored.contains(repo.fullName.lowercased())
                && (repo.pushedAt.map { now.timeIntervalSince($0) < 259_200 } ?? false)
        }
        var result = Array(eligible.prefix(15))
        var names = Set(result.map { $0.fullName.lowercased() })
        var discovered: [String: Repository] = [:]
        for repo in repositories { discovered[repo.fullName.lowercased()] = repo }
        for group in groups {
            let key = group.repository.fullName.lowercased()
            let repo = discovered[key] ?? group.repository
            if !repo.archived && !ignored.contains(key) && names.insert(key).inserted { result.append(repo) }
        }
        return result
    }

    private func poll(at now: Date) async throws -> [RunGroup] {
        let login = try await client.authenticatedLogin()
        let rediscover = lastDiscovery.map { now.timeIntervalSince($0) >= 60 } ?? true
        if watched.isEmpty || rawGroups.contains(where: \.isWorking) || rediscover {
            discovered = try await client.repositories()
            lastDiscovery = now
        }
        watched = Self.selectRepositories(discovered, retaining: rawGroups, now: now,
                                          ignoring: ignoredRepositories?.names ?? [])
        await client.retainRunCaches(for: Set(watched.map(\.fullName)))
        var groups = try await fetchGroups(for: watched, login: login, now: now)
        for index in groups.indices where groups[index].needsPullLookup {
            let group = groups[index]
            let key = PullKey(repository: group.repository.fullName.lowercased(), sha: group.sha)
            let pulls = try await associatedPulls(key: key, repository: group.repository.fullName)
            let numbers = pulls.filter { $0.state == "open" || ($0.state == "closed" && group.isPullEvent) }
                .map(\.number)
            groups[index].pullNumbers = Set(numbers).sorted()
        }
        return groups.sorted(by: GroupBuilder.oldestFirst)
    }

    private func fetchGroups(for repositories: [Repository], login: String, now: Date) async throws -> [RunGroup] {
        let client = self.client
        return try await withThrowingTaskGroup(of: [RunGroup].self) { tasks in
            var remaining = repositories.makeIterator()
            for _ in 0..<min(8, repositories.count) {
                guard let repository = remaining.next() else { break }
                tasks.addTask {
                    let runs = try await client.runs(for: repository.fullName)
                    return GroupBuilder.groups(for: repository, runs: runs, login: login, now: now)
                }
            }
            var groups: [RunGroup] = []
            while let result = try await tasks.next() {
                groups.append(contentsOf: result)
                if let repository = remaining.next() {
                    tasks.addTask {
                        let runs = try await client.runs(for: repository.fullName)
                        return GroupBuilder.groups(for: repository, runs: runs, login: login, now: now)
                    }
                }
            }
            return groups
        }
    }

    private func associatedPulls(key: PullKey, repository: String) async throws -> [PullRequest] {
        if let cached = pullCache[key] { return cached }
        let pulls: [PullRequest]
        do {
            pulls = try await client.pulls(for: repository, sha: key.sha)
        } catch GitHubError.http {
            pulls = []
        }
        pullCache[key] = pulls
        return pulls
    }
}

@MainActor
public final class StripState {
    public enum Click {
        case primary, secondary
    }

    private let defaults: UserDefaults
    private let key: String
    private let clock: any WatcherClock
    private let ignoredRepositories: IgnoredRepositories?
    private var raw: [RunGroup] = []
    private var dismissed: [String: [String: Int]]
    public private(set) var visible: [RunGroup] = []
    public var nextExpiration: Date? { visible.compactMap(\.expiresAt).min() }
    public var onRender: (([RunGroup]) -> Void)?

    public init(defaults: UserDefaults = .standard, key: String = "dismissedRevisions",
                clock: any WatcherClock = SystemWatcherClock(), ignoredRepositories: IgnoredRepositories? = nil) {
        self.defaults = defaults
        self.key = key
        self.clock = clock
        self.ignoredRepositories = ignoredRepositories
        self.dismissed = defaults.dictionary(forKey: key) as? [String: [String: Int]] ?? [:]
    }

    public func apply(_ update: PollUpdate) {
        if case let .snapshot(groups) = update {
            raw = groups
            var retained: [String: [String: Int]] = [:]
            for group in groups {
                retained[group.id, default: [:]][group.sha] = dismissed[group.id]?[group.sha]
            }
            save(retained.filter { !$0.value.isEmpty })
        }
        render()
    }

    // Return the click snapshot even if rendering removes its view immediately.
    public func click(_ identity: RunGroup.Identity, _ click: Click) -> RunGroup? {
        guard let group = visible.first(where: { $0.identity == identity }) else { return nil }
        if click == .secondary || !group.isWorking {
            var revisions = dismissed
            revisions[group.id, default: [:]][group.sha] = group.revision
            save(revisions)
            render()
        }
        return click == .primary ? group : nil
    }

    private func render() {
        let now = clock.now
        let ignored = ignoredRepositories?.names ?? []
        visible = raw.filter {
            !ignored.contains($0.repository.fullName.lowercased())
                && $0.isVisible(at: now) && dismissed[$0.id]?[$0.sha] != $0.revision
        }
        onRender?(visible)
    }

    private func save(_ revisions: [String: [String: Int]]) {
        guard revisions != dismissed else { return }
        dismissed = revisions
        defaults.set(revisions, forKey: key)
    }
}
