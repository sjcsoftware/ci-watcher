import Foundation

public struct Repository: Decodable, Equatable, Sendable {
    public let fullName: String
    public let archived: Bool
    public let pushedAt: Date?
    private let defaultBranch: String?

    public var branch: String { defaultBranch.flatMap { $0.isEmpty ? nil : $0 } ?? "main" }

    public init(fullName: String, archived: Bool = false, pushedAt: Date? = nil, defaultBranch: String? = nil) {
        self.fullName = fullName
        self.archived = archived
        self.pushedAt = pushedAt
        self.defaultBranch = defaultBranch
    }
}

public struct Login: Decodable, Sendable {
    public let login: String
}

public struct RunPage: Decodable, Sendable {
    public let workflowRuns: [WorkflowRun]
}

public struct WorkflowRun: Decodable, Equatable, Sendable {
    public struct PullReference: Decodable, Equatable, Sendable {
        public let number: Int
        public let url: String
    }

    public let id: Int64
    public let name: String?
    public let status: String
    public let conclusion: String?
    public let actor: Actor?
    public let triggeringActor: Actor?
    public let headSha: String
    public let headBranch: String?
    public let event: String
    public let runStartedAt: Date?
    public let createdAt: Date
    public let updatedAt: Date
    public let runAttempt: Int?
    public let pullRequests: [PullReference]
    public let htmlUrl: URL

    public struct Actor: Decodable, Equatable, Sendable {
        public let login: String
    }

    public var start: Date { runStartedAt ?? createdAt }
    public var isWorking: Bool { status != "completed" }

    private enum CodingKeys: String, CodingKey {
        case id, name, status, conclusion, actor, triggeringActor, headSha, headBranch, event
        case runStartedAt, createdAt, updatedAt, runAttempt, pullRequests, htmlUrl
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(Int64.self, forKey: .id)
        name = try fields.decodeIfPresent(String.self, forKey: .name)
        status = try fields.decode(String.self, forKey: .status)
        conclusion = try fields.decodeIfPresent(String.self, forKey: .conclusion)
        actor = try fields.decodeIfPresent(Actor.self, forKey: .actor)
        triggeringActor = try fields.decodeIfPresent(Actor.self, forKey: .triggeringActor)
        headSha = try fields.decode(String.self, forKey: .headSha)
        headBranch = try fields.decodeIfPresent(String.self, forKey: .headBranch)
        event = try fields.decodeIfPresent(String.self, forKey: .event) ?? ""
        runStartedAt = try fields.decodeIfPresent(Date.self, forKey: .runStartedAt)
        createdAt = try fields.decode(Date.self, forKey: .createdAt)
        updatedAt = try fields.decode(Date.self, forKey: .updatedAt)
        runAttempt = try fields.decodeIfPresent(Int.self, forKey: .runAttempt)
        pullRequests = try fields.decodeIfPresent([PullReference].self, forKey: .pullRequests) ?? []
        htmlUrl = try fields.decode(URL.self, forKey: .htmlUrl)
    }
}

public struct PullRequest: Decodable, Sendable {
    public let number: Int
    public let state: String

    public init(number: Int, state: String) {
        self.number = number
        self.state = state
    }
}

public struct RunGroup: Equatable, Sendable {
    public struct Identity: Hashable, Sendable {
        public let id: String
        public let sha: String
    }

    public enum State: String, Equatable, Sendable {
        case working, success, failed, cancelled
    }

    public let id: String
    public let repository: Repository
    public let sha: String
    public let runs: [WorkflowRun]
    public let start: Date
    public let end: Date
    public let state: State
    public let workflowNames: String
    public let revision: Int
    public internal(set) var pullNumbers: [Int]

    public var identity: Identity { Identity(id: id, sha: sha) }
    public var branch: String { runs.last?.headBranch ?? "" }
    public var event: String { runs.last?.event ?? "" }
    public var isWorking: Bool { state == .working }
    public var expiresAt: Date? { isWorking ? nil : end.addingTimeInterval(300) }
    public var owner: String { String(repository.fullName.split(separator: "/").first ?? "") }
    public var repo: String { String(repository.fullName.split(separator: "/").last ?? "") }
    public var isPullEvent: Bool { event.hasPrefix("pull_request") }
    public var needsPullLookup: Bool { pullNumbers.isEmpty && (isPullEvent || branch != repository.branch) }

    init(repository: Repository, runs: [WorkflowRun]) {
        precondition(!runs.isEmpty)
        self.repository = repository
        self.runs = runs
        sha = runs[runs.count - 1].headSha
        id = "\(repository.fullName.replacingOccurrences(of: "/", with: "~"))@\(sha.prefix(10))"
        start = runs.map(\.start).min()!
        end = runs.map(\.updatedAt).max()!
        if runs.contains(where: \.isWorking) {
            state = .working
        } else if runs.contains(where: { ["failure", "timed_out", "startup_failure"].contains($0.conclusion ?? "") }) {
            state = .failed
        } else if runs.contains(where: { $0.conclusion == "cancelled" }) {
            state = .cancelled
        } else {
            state = .success
        }
        var names = Set<String>()
        workflowNames = runs.map { run in
            run.name.flatMap { $0.isEmpty ? nil : $0 } ?? "workflow"
        }.filter { names.insert($0).inserted }.joined(separator: " · ")
        revision = 1_000 * runs.reduce(0) { $0 + max(1, $1.runAttempt ?? 1) } + runs.count
        let repoPath = "/repos/\(repository.fullName.lowercased())/"
        pullNumbers = Set(runs.flatMap(\.pullRequests).filter { $0.url.lowercased().contains(repoPath) }
            .map(\.number)).sorted()
    }

    public var trigger: String {
        if let pr = pullNumbers.first { return "PR #\(pr)" }
        switch event {
        case "workflow_dispatch": return "manual"
        case "": return "run"
        default: return event.replacingOccurrences(of: "_", with: " ")
        }
    }

    public var accessibilityTitle: String {
        let status = isWorking ? "Working" : "Completed, \(state.rawValue)"
        return "\(repository.fullName), \(status)"
    }

    public func isVisible(at now: Date) -> Bool {
        expiresAt.map { now <= $0 } ?? true
    }

    public func elapsed(at now: Date) -> String {
        Self.formatElapsed((isWorking ? now : end).timeIntervalSince(start))
    }

    public static func formatElapsed(_ duration: TimeInterval) -> String {
        let seconds = Int(max(0, duration))
        if seconds >= 3_600 {
            return String(format: "%dh %02dm", seconds / 3_600, seconds / 60 % 60)
        }
        if seconds >= 60 { return String(format: "%dm %02ds", seconds / 60, seconds % 60) }
        return "\(seconds)s"
    }

    public var destination: URL {
        if runs.count == 1 { return runs[0].htmlUrl }
        let base = URL(string: "https://github.com")!.appending(path: repository.fullName)
        if let pr = pullNumbers.first { return base.appending(path: "pull/\(pr)/checks") }
        return base.appending(path: "commit/\(sha)/checks")
    }
}

public enum GroupBuilder {
    public static func groups(for repository: Repository, runs: [WorkflowRun], login: String, now: Date) -> [RunGroup] {
        let included = runs.filter { run in
            let matchesLogin = [run.actor?.login, run.triggeringActor?.login].contains(login)
            return matchesLogin && (!run.isWorking || now.timeIntervalSince(run.start) <= 86_400)
        }
        return Dictionary(grouping: included, by: \.headSha).values.compactMap { runs in
            var distinct: [Int64: WorkflowRun] = [:]
            for run in runs {
                if let current = distinct[run.id],
                   (current.runAttempt ?? 1, current.updatedAt) >= (run.runAttempt ?? 1, run.updatedAt) {
                    continue
                }
                distinct[run.id] = run
            }
            let ordered = distinct.values.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
            let group = RunGroup(repository: repository, runs: ordered)
            return group.isVisible(at: now) ? group : nil
        }.sorted(by: oldestFirst)
    }

    public static func oldestFirst(_ lhs: RunGroup, _ rhs: RunGroup) -> Bool {
        (lhs.start, lhs.id, lhs.sha) < (rhs.start, rhs.id, rhs.sha)
    }
}
