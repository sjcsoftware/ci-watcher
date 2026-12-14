import Foundation
import os

public protocol GitHubClient: Sendable {
    func authenticatedLogin() async throws -> String
    func repositories() async throws -> [Repository]
    func runs(for repository: String) async throws -> [WorkflowRun]
    func pulls(for repository: String, sha: String) async throws -> [PullRequest]
    func retainRunCaches(for repositories: Set<String>) async
}

public enum GitHubError: LocalizedError, Equatable {
    case missingCLI
    case authentication
    case timeout
    case invalidResponse
    case invalidJSON(String)
    case http(Int, String)

    public var errorDescription: String? {
        switch self {
        case .missingCLI: "GitHub CLI was not found"
        case .authentication: "GitHub CLI could not provide a credential"
        case .timeout: "GitHub CLI authentication timed out"
        case .invalidResponse: "GitHub returned an unusable response"
        case let .invalidJSON(path): "GitHub returned unexpected JSON at \(path)"
        case let .http(code, path): "GitHub returned HTTP \(code) at \(path)"
        }
    }
}

public struct CommandResult: Sendable {
    public let status: Int32
    public let stdout: Data
}

public enum LocalCommand {
    public static func run(_ executable: URL, arguments: [String], timeout: TimeInterval) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let process = Process()
                    let output = Pipe()
                    let finished = DispatchSemaphore(value: 0)
                    process.executableURL = executable
                    process.arguments = arguments
                    process.standardOutput = output
                    process.standardError = FileHandle.nullDevice
                    process.standardInput = FileHandle.nullDevice
                    process.terminationHandler = { _ in finished.signal() }
                    try process.run()
                    try output.fileHandleForWriting.close()
                    // Drain stdout as the process runs, including browser sessions with many tabs.
                    let read = Task.detached(priority: .utility) {
                        (try? output.fileHandleForReading.readToEnd()) ?? Data()
                    }
                    guard finished.wait(timeout: .now() + timeout) == .success else {
                        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                        try? output.fileHandleForReading.close()
                        continuation.resume(throwing: GitHubError.timeout)
                        return
                    }
                    let status = process.terminationStatus
                    Task {
                        continuation.resume(returning: CommandResult(status: status, stdout: await read.value))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

public enum GHCredential {
    public static func executable(path: String? = ProcessInfo.processInfo.environment["PATH"]) -> URL? {
        let directories = (path ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        return directories.lazy.map { URL(filePath: $0).appending(path: "gh") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public static func token() async throws -> String {
        guard let executable = executable() else { throw GitHubError.missingCLI }
        let result = try await LocalCommand.run(executable, arguments: ["auth", "token", "--hostname", "github.com"], timeout: 10)
        guard result.status == 0,
              let token = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { throw GitHubError.authentication }
        return token
    }
}

public actor GitHubAPI: GitHubClient {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    public typealias TokenProvider = @Sendable () async throws -> String

    private struct CachedResponse {
        let etag: String?
        let body: any Sendable
    }

    private let transport: Transport
    private let tokenProvider: TokenProvider
    private var token: String?
    private var tokenLoad: Task<String, any Error>?
    private var credentialVersion = 0
    private var login: String?
    private var cache: [URL: CachedResponse] = [:]
    private var runCacheURLs: [String: URL] = [:]

    public init(transport: @escaping Transport = GitHubAPI.urlSessionTransport,
                tokenProvider: @escaping TokenProvider = GHCredential.token) {
        self.transport = transport
        self.tokenProvider = tokenProvider
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    public static func urlSessionTransport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        return (data, http)
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func credential() async throws -> (token: String, version: Int) {
        while token == nil {
            let version = credentialVersion
            let task: Task<String, any Error>
            if let tokenLoad {
                task = tokenLoad
            } else {
                task = Task { try await tokenProvider() }
                tokenLoad = task
            }
            do {
                let loaded = try await task.value
                if version == credentialVersion {
                    token = loaded
                    tokenLoad = nil
                }
            } catch {
                if version == credentialVersion {
                    tokenLoad = nil
                    credentialVersion += 1
                }
                throw error
            }
        }
        return (token!, credentialVersion)
    }

    private func url(_ path: String, query: String? = nil) -> URL {
        let endpoint = URL(string: "https://api.github.com")!.appending(path: path)
        var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        parts.percentEncodedQuery = query
        return parts.url!
    }

    private func get<T: Decodable & Sendable>(_ url: URL, as type: T.Type) async throws -> T {
        let credential = try await credential()
        let cached = cache[url]
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer \(credential.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("CIWatcher (macOS)", forHTTPHeaderField: "User-Agent")
        request.setValue(cached?.etag, forHTTPHeaderField: "If-None-Match")
        let (data, response) = try await transport(request)
        if response.statusCode == 401, credential.version == credentialVersion {
            token = nil
            credentialVersion += 1
        }
        if response.statusCode == 304 {
            guard let body = cached?.body as? T else { throw GitHubError.invalidResponse }
            return body
        }
        guard (200..<300).contains(response.statusCode) else {
            throw GitHubError.http(response.statusCode, url.path)
        }
        guard let body = try? Self.decoder().decode(type, from: data) else {
            throw GitHubError.invalidJSON(url.path)
        }
        cache[url] = CachedResponse(etag: response.value(forHTTPHeaderField: "ETag"), body: body)
        return body
    }

    public func authenticatedLogin() async throws -> String {
        if let login { return login }
        let user = try await get(url("user"), as: Login.self)
        login = user.login
        return user.login
    }

    public func repositories() async throws -> [Repository] {
        try await get(url("user/repos", query: "sort=pushed&direction=desc&per_page=50&affiliation=owner,collaborator,organization_member"),
                      as: [Repository].self)
    }

    public func runs(for repository: String) async throws -> [WorkflowRun] {
        let endpoint = url("repos/\(repository)/actions/runs", query: "per_page=20")
        runCacheURLs[repository] = endpoint
        do {
            return try await get(endpoint, as: RunPage.self).workflowRuns
        } catch let GitHubError.http(code, _) where code == 403 || code == 404 {
            cache.removeValue(forKey: endpoint)
            return []
        }
    }

    public func pulls(for repository: String, sha: String) async throws -> [PullRequest] {
        try await get(url("repos/\(repository)/commits/\(sha)/pulls"), as: [PullRequest].self)
    }

    public func retainRunCaches(for repositories: Set<String>) {
        let departed = Set(runCacheURLs.keys).subtracting(repositories)
        for repo in departed {
            if let endpoint = runCacheURLs.removeValue(forKey: repo) { cache.removeValue(forKey: endpoint) }
        }
    }
}

public actor DiagnosticLog {
    private let logger = Logger(subsystem: "com.sjcsoftware.ci-watcher", category: "polling")
    private var entries: [String] = []

    public init() {}

    public func record(_ error: any Error) {
        let message: String
        if let error = error as? GitHubError {
            message = error.localizedDescription
        } else {
            let error = error as NSError
            message = "\(error.domain) (\(error.code))"
        }
        entries.append(message)
        if entries.count > 64 { entries.removeFirst() }
        // The bounded in-memory ring holds each error. Unified logging only
        // records a change, so a prolonged outage does not repeat one message.
        if entries.dropLast().last != message { logger.error("\(message, privacy: .public)") }
    }

    public func recentEntries() -> [String] { entries }
}
