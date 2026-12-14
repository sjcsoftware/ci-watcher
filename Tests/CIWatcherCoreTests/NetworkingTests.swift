import Foundation
import Testing
@testable import CIWatcherCore

private actor TransportFixture {
    struct Reply: Sendable {
        let code: Int
        var body = ""
        var etag: String?
    }
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []
    private(set) var credentials = 0

    init(_ replies: [Reply]) { self.replies = replies }

    func token() -> String {
        credentials += 1
        return "test-token-\(credentials)"
    }

    func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let next = replies.removeFirst()
        let headers = next.etag.map { ["ETag": $0] }
        let response = HTTPURLResponse(url: request.url!, statusCode: next.code, httpVersion: nil, headerFields: headers)!
        return (Data(next.body.utf8), response)
    }
}

@Test func conditionalRequestsReuseDecodedBodyAndCacheLogin() async throws {
    let server = TransportFixture([
        .init(code: 200, body: #"{"login":"me"}"#, etag: #""login""#),
        .init(code: 200, body: #"[{"full_name":"owner/repo","archived":false,"pushed_at":"2026-01-02T10:00:00Z"}]"#, etag: #"W/"repos""#),
        .init(code: 304)
    ])
    let api = GitHubAPI(transport: { try await server.send($0) }, tokenProvider: { await server.token() })
    #expect(try await api.authenticatedLogin() == "me")
    #expect(try await api.authenticatedLogin() == "me")
    let repos = try await api.repositories()
    #expect(try await api.repositories() == repos)
    #expect(repos[0].fullName == "owner/repo")
    let requests = await server.requests
    #expect(requests.count == 3)
    let request = requests[2]
    #expect(request.url?.absoluteString ==
            "https://api.github.com/user/repos?sort=pushed&direction=desc&per_page=50&affiliation=owner,collaborator,organization_member")
    #expect(request.timeoutInterval == 15)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token-1")
    #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
    #expect(request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2022-11-28")
    #expect(request.value(forHTTPHeaderField: "User-Agent")?.contains("CIWatcher") == true)
    #expect(request.value(forHTTPHeaderField: "If-None-Match") == #"W/"repos""#)
}

@Test func unauthorizedClearsTokenForTheNextRequest() async throws {
    let server = TransportFixture([.init(code: 401), .init(code: 200, body: #"{"login":"me"}"#)])
    let api = GitHubAPI(transport: { try await server.send($0) }, tokenProvider: { await server.token() })
    await #expect(throws: GitHubError.http(401, "/user")) { try await api.authenticatedLogin() }
    #expect(try await api.authenticatedLogin() == "me")
    #expect(await server.credentials == 2)
}

@Test func goneReposLoseTheirRunCacheAndForbiddenRunPagesAreEmpty() async throws {
    let body = #"{"workflow_runs":[{"id":1,"actor":{"login":"me"},"head_sha":"01234567890","status":"queued","created_at":"2026-01-02T10:00:00Z","updated_at":"2026-01-02T10:01:00Z","html_url":"https://github.com/owner/repo/actions/runs/1"}]}"#
    let server = TransportFixture([
        .init(code: 200, body: body, etag: #""runs""#),
        .init(code: 304), .init(code: 403), .init(code: 404),
        .init(code: 200, body: body, etag: #""new""#), .init(code: 200, body: body),
        .init(code: 403)
    ])
    let api = GitHubAPI(transport: { try await server.send($0) }, tokenProvider: { await server.token() })
    let repo = "owner/repo"
    let first = try await api.runs(for: repo)
    #expect(first.first?.id == 1)
    #expect(try await api.runs(for: repo) == first)
    #expect(try await api.runs(for: repo).isEmpty)
    #expect(try await api.runs(for: repo).isEmpty)
    #expect(try await api.runs(for: repo) == first)
    await api.retainRunCaches(for: [])
    #expect(try await api.runs(for: repo) == first)
    await #expect(throws: GitHubError.http(403, "/user/repos")) { try await api.repositories() }
    let requests = await server.requests
    #expect(requests[1].value(forHTTPHeaderField: "If-None-Match") == #""runs""#)
    #expect(requests[5].value(forHTTPHeaderField: "If-None-Match") == nil)
    #expect(requests[0].url?.absoluteString == "https://api.github.com/repos/owner/repo/actions/runs?per_page=20")
}

@Test func localCommandDrainsOutputAndTimesOut() async throws {
    let shell = URL(filePath: "/bin/sh")
    let result = try await LocalCommand.run(shell, arguments: ["-c", "/usr/bin/yes fixture | /usr/bin/head -n 50000"], timeout: 3)
    #expect(result.status == 0)
    #expect(result.stdout.count == 400_000)
    await #expect(throws: GitHubError.timeout) {
        try await LocalCommand.run(URL(filePath: "/bin/sleep"), arguments: ["3"], timeout: 0.05)
    }
}
