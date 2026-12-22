import Foundation
import Testing
@testable import GitCockpitCore

@Suite("GitHub client")
struct GitHubAPIClientTests {
    @Test("Every request carries the token and the API version")
    func sendsHeaders() async throws {
        let gitHub = StubGitHub { _ in .init(body: StubGitHub.issue(7, .open)) }
        let issue = try await gitHub.client.issue(token: "secret", repository: "me/app", number: 7)

        #expect(issue.number == 7)
        let request = try #require(gitHub.requests.first)
        #expect(request.url.absoluteString == "https://api.github.com/repos/me/app/issues/7")
        #expect(request.headers["Authorization"] == "Bearer secret")
        #expect(request.headers["X-GitHub-Api-Version"] == "2022-11-28")
    }

    @Test("Open issues are collected over all pages, without pull requests")
    func followsPages() async throws {
        let gitHub = StubGitHub { request in
            if request.url.query()?.contains("page=2") == true, request.url.path == "/next" {
                return .init(body: "[\(StubGitHub.issue(3, .open))]")
            }
            let pullRequest = """
                {"number": 2, "title": "PR", "state": "open", "html_url": "https://github.com/me/app/pull/2",
                 "pull_request": {}}
                """
            return .init(
                headers: ["Link": #"<https://api.github.com/next?page=2>; rel="next", <https://api.github.com/x>; rel="last""#],
                body: "[\(StubGitHub.issue(1, .open)), \(pullRequest)]"
            )
        }
        let issues = try await gitHub.client.openIssues(token: "t", repository: "me/app")
        #expect(issues.map(\.number) == [1, 3])
        #expect(gitHub.requests.count == 2)
    }

    @Test("Labels are only sent when there are some; closing gives a reason, reopening does not")
    func payloads() async throws {
        let gitHub = StubGitHub { _ in .init(body: StubGitHub.issue(1, .open)) }
        _ = try await gitHub.client.createIssue(token: "t", repository: "me/app", title: "A", body: "B")
        _ = try await gitHub.client.createIssue(token: "t", repository: "me/app", title: "A", body: "B", labels: ["bug"])
        _ = try await gitHub.client.setIssueState(token: "t", repository: "me/app", number: 1, state: .closed)
        _ = try await gitHub.client.setIssueState(token: "t", repository: "me/app", number: 1, state: .open)

        let bodies = gitHub.requests.map(\.json)
        #expect(bodies[0]["title"] as? String == "A")
        #expect(bodies[0]["labels"] == nil)
        #expect(bodies[1]["labels"] as? [String] == ["bug"])
        #expect(bodies[2]["state_reason"] as? String == "completed")
        #expect(bodies[3]["state"] as? String == "open")
        #expect(bodies[3]["state_reason"] == nil)
    }

    @Test("401 means the token is no longer valid")
    func unauthorized() async throws {
        let gitHub = StubGitHub { _ in .init(status: 401) }
        await #expect {
            try await gitHub.client.currentUser(token: "old")
        } throws: { error in
            if case GitHubAPIError.unauthorized = error { true } else { false }
        }
    }

    @Test("An exhausted rate limit is told apart from a plain 403")
    func rateLimit() async throws {
        let limited = StubGitHub { _ in
            .init(status: 403, headers: ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "1000"])
        }
        await #expect {
            try await limited.client.currentUser(token: "t")
        } throws: { error in
            if case GitHubAPIError.rateLimited(let reset) = error { reset == Date(timeIntervalSince1970: 1_000) } else { false }
        }

        let forbidden = StubGitHub { _ in .init(status: 403, body: #"{"message": "Not allowed"}"#) }
        await #expect {
            try await forbidden.client.currentUser(token: "t")
        } throws: { error in
            if case GitHubAPIError.http(403, "Not allowed") = error { true } else { false }
        }
    }

    @Test("Device sign-in keeps polling while the user has not confirmed yet")
    func deviceFlow() async throws {
        let gitHub = StubGitHub { _ in .init(body: #"{"error": "authorization_pending"}"#) }
        let code = GitHubDeviceCode(
            deviceCode: "d", userCode: "ABCD", verificationURI: GitHubAPIClient.webBaseURL, expiresIn: 60, interval: 0
        )
        // Pending answers must not end the sign-in; only cancelling does here.
        let polling = Task { try await gitHub.client.pollAccessToken(clientID: "c", deviceCode: code) }
        while gitHub.requests.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        polling.cancel()
        await #expect(throws: (any Error).self) { try await polling.value }

        let denied = StubGitHub { _ in
            .init(body: #"{"error": "access_denied", "error_description": "The user said no"}"#)
        }
        await #expect {
            try await denied.client.pollAccessToken(clientID: "c", deviceCode: code)
        } throws: { error in
            if case GitHubAPIError.deviceFlow("The user said no") = error { true } else { false }
        }

        let approved = StubGitHub { _ in .init(body: #"{"access_token": "token"}"#) }
        #expect(try await approved.client.pollAccessToken(clientID: "c", deviceCode: code) == "token")
    }
}
