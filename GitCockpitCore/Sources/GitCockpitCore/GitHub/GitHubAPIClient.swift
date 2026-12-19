//
//  GitHubAPIClient.swift
//  GitCockpitCore
//
//  Stateless client for the GitHub REST API and the OAuth device flow.
//

import Foundation

// MARK: - Models

public struct GitHubUser: Codable, Identifiable, Hashable, Sendable {
    public let id: Int
    public let login: String
    public let name: String?
    public let avatarURL: URL
    public let htmlURL: URL
    public let publicRepos: Int?
    public let totalPrivateRepos: Int?

    enum CodingKeys: String, CodingKey {
        case id, login, name
        case avatarURL = "avatar_url"
        case htmlURL = "html_url"
        case publicRepos = "public_repos"
        case totalPrivateRepos = "total_private_repos"
    }
}

public struct GitHubRepository: Codable, Identifiable, Hashable, Sendable {
    public struct Owner: Codable, Hashable, Sendable {
        public let login: String
        public let avatarURL: URL

        enum CodingKeys: String, CodingKey {
            case login
            case avatarURL = "avatar_url"
        }
    }

    public let id: Int
    public let name: String
    public let fullName: String
    public let owner: Owner
    public let description: String?
    public let htmlURL: URL
    public let cloneURL: String
    public let sshURL: String
    public let isPrivate: Bool
    public let isFork: Bool
    public let isArchived: Bool
    public let language: String?
    public let stargazersCount: Int
    public let forksCount: Int
    public let openIssuesCount: Int
    public let defaultBranch: String
    public let pushedAt: Date?
    public let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, name, owner, description, language
        case fullName = "full_name"
        case htmlURL = "html_url"
        case cloneURL = "clone_url"
        case sshURL = "ssh_url"
        case isPrivate = "private"
        case isFork = "fork"
        case isArchived = "archived"
        case stargazersCount = "stargazers_count"
        case forksCount = "forks_count"
        case openIssuesCount = "open_issues_count"
        case defaultBranch = "default_branch"
        case pushedAt = "pushed_at"
        case updatedAt = "updated_at"
    }
}

public struct GitHubIssue: Codable, Hashable, Sendable {
    public let number: Int
    public let title: String
    public let state: IssueState
    public let htmlURL: URL

    enum CodingKeys: String, CodingKey {
        case number, title, state
        case htmlURL = "html_url"
    }
}

public struct GitHubDeviceCode: Codable, Hashable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURI: URL
    public let expiresIn: Int
    public let interval: Int

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case expiresIn = "expires_in"
        case interval
    }
}

public enum GitHubAPIError: LocalizedError {
    case unauthorized
    case rateLimited(resetsAt: Date?)
    case http(status: Int, message: String?)
    case deviceFlow(String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "The GitHub token is invalid or has been revoked."
        case .rateLimited(let resetsAt):
            if let resetsAt {
                return "GitHub rate limit reached. Try again \(resetsAt.formatted(.relative(presentation: .named)))."
            }
            return "GitHub rate limit reached."
        case .http(let status, let message):
            return "GitHub API error \(status)\(message.map { ": \($0)" } ?? "")"
        case .deviceFlow(let message):
            return message
        case .invalidResponse:
            return "Unexpected response from GitHub."
        }
    }
}

// MARK: - Client

public struct GitHubAPIClient: Sendable {
    public static let apiBaseURL = URL(string: "https://api.github.com")!
    public static let webBaseURL = URL(string: "https://github.com")!

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    // MARK: Account & repositories

    public func currentUser(token: String) async throws -> GitHubUser {
        let (data, _) = try await send("GET", Self.apiBaseURL.appending(path: "user"), token: token)
        return try Self.decoder.decode(GitHubUser.self, from: data)
    }

    /// All repositories the user owns, collaborates on or can access through an organization.
    public func repositories(token: String) async throws -> [GitHubRepository] {
        var components = URLComponents(url: Self.apiBaseURL.appending(path: "user/repos"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "per_page", value: "100"),
            URLQueryItem(name: "sort", value: "pushed"),
            URLQueryItem(name: "affiliation", value: "owner,collaborator,organization_member")
        ]

        var nextURL = components.url
        var result: [GitHubRepository] = []

        while let url = nextURL {
            let (data, response) = try await send("GET", url, token: token)
            result += try Self.decoder.decode([GitHubRepository].self, from: data)
            nextURL = Self.nextPageURL(from: response)
        }
        return result
    }

    // MARK: Issues

    public func createIssue(
        token: String,
        repository fullName: String,
        title: String,
        body: String,
        labels: [String] = []
    ) async throws -> GitHubIssue {
        var payload: [String: Any] = ["title": title, "body": body]
        if !labels.isEmpty { payload["labels"] = labels }

        let (data, _) = try await send(
            "POST", Self.issuesURL(fullName), token: token,
            json: try JSONSerialization.data(withJSONObject: payload)
        )
        return try Self.decoder.decode(GitHubIssue.self, from: data)
    }

    /// All open issues of a repository, without pull requests (the issues API returns both).
    public func openIssues(token: String, repository fullName: String) async throws -> [GitHubOpenIssue] {
        var components = URLComponents(url: Self.issuesURL(fullName), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "state", value: "open"),
            URLQueryItem(name: "per_page", value: "100"),
            URLQueryItem(name: "sort", value: "created"),
            URLQueryItem(name: "direction", value: "asc")
        ]

        var nextURL = components.url
        var result: [GitHubOpenIssue] = []
        while let url = nextURL {
            let (data, response) = try await send("GET", url, token: token)
            result += try Self.decoder.decode([GitHubOpenIssue].self, from: data).filter { !$0.isPullRequest }
            nextURL = Self.nextPageURL(from: response)
        }
        return result
    }

    public func issue(token: String, repository fullName: String, number: Int) async throws -> GitHubIssue {
        let (data, _) = try await send("GET", Self.issuesURL(fullName).appending(path: String(number)), token: token)
        return try Self.decoder.decode(GitHubIssue.self, from: data)
    }

    public func setIssueState(
        token: String,
        repository fullName: String,
        number: Int,
        state: IssueState
    ) async throws -> GitHubIssue {
        var payload: [String: Any] = ["state": state.rawValue]
        if state == .closed { payload["state_reason"] = "completed" }

        let (data, _) = try await send(
            "PATCH", Self.issuesURL(fullName).appending(path: String(number)), token: token,
            json: try JSONSerialization.data(withJSONObject: payload)
        )
        return try Self.decoder.decode(GitHubIssue.self, from: data)
    }

    // MARK: OAuth device flow

    public func requestDeviceCode(clientID: String, scopes: [String]) async throws -> GitHubDeviceCode {
        let data = try await postForm(
            Self.webBaseURL.appending(path: "login/device/code"),
            fields: ["client_id": clientID, "scope": scopes.joined(separator: " ")]
        )
        if let error = try? Self.decoder.decode(OAuthError.self, from: data) {
            throw GitHubAPIError.deviceFlow(error.message)
        }
        return try Self.decoder.decode(GitHubDeviceCode.self, from: data)
    }

    /// Polls until the user approved the device code; returns the access token.
    public func pollAccessToken(clientID: String, deviceCode: GitHubDeviceCode) async throws -> String {
        var interval = deviceCode.interval
        let deadline = Date.now.addingTimeInterval(TimeInterval(deviceCode.expiresIn))

        while Date.now < deadline {
            try await Task.sleep(for: .seconds(interval))

            let data = try await postForm(
                Self.webBaseURL.appending(path: "login/oauth/access_token"),
                fields: [
                    "client_id": clientID,
                    "device_code": deviceCode.deviceCode,
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code"
                ]
            )

            if let token = try? Self.decoder.decode(OAuthToken.self, from: data) {
                return token.accessToken
            }

            let error = try Self.decoder.decode(OAuthError.self, from: data)
            switch error.error {
            case "authorization_pending":
                continue
            case "slow_down":
                interval = error.interval ?? interval + 5
            default:
                throw GitHubAPIError.deviceFlow(error.message)
            }
        }
        throw GitHubAPIError.deviceFlow("The sign-in code has expired. Please try again.")
    }

    // MARK: Private

    private struct OAuthToken: Decodable {
        let accessToken: String
        enum CodingKeys: String, CodingKey { case accessToken = "access_token" }
    }

    private struct OAuthError: Decodable {
        let error: String
        let errorDescription: String?
        let interval: Int?

        enum CodingKeys: String, CodingKey {
            case error, interval
            case errorDescription = "error_description"
        }

        var message: String { errorDescription ?? error }
    }

    private struct APIMessage: Decodable { let message: String }

    private static func issuesURL(_ fullName: String) -> URL {
        apiBaseURL.appending(path: "repos/\(fullName)/issues")
    }

    private func send(_ method: String, _ url: URL, token: String, json: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let json {
            request.httpBody = json
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.invalidResponse }

        let isRateLimited = http.statusCode == 429
            || (http.statusCode == 403 && http.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0")

        switch http.statusCode {
        case 200..<300:
            return (data, http)
        case 401:
            throw GitHubAPIError.unauthorized
        case _ where isRateLimited:
            let reset = http.value(forHTTPHeaderField: "x-ratelimit-reset")
                .flatMap(TimeInterval.init)
                .map(Date.init(timeIntervalSince1970:))
            throw GitHubAPIError.rateLimited(resetsAt: reset)
        default:
            let message = (try? Self.decoder.decode(APIMessage.self, from: data))?.message
            throw GitHubAPIError.http(status: http.statusCode, message: message)
        }
    }

    private func postForm(_ url: URL, fields: [String: String]) async throws -> Data {
        var components = URLComponents()
        components.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw GitHubAPIError.invalidResponse
        }
        return data
    }

    /// Parses `Link: <…>; rel="next", <…>; rel="last"`.
    private static func nextPageURL(from response: HTTPURLResponse) -> URL? {
        guard let link = response.value(forHTTPHeaderField: "Link") else { return nil }
        for part in link.split(separator: ",") where part.contains(#"rel="next""#) {
            guard let start = part.firstIndex(of: "<"), let end = part.firstIndex(of: ">") else { continue }
            return URL(string: String(part[part.index(after: start)..<end]))
        }
        return nil
    }
}
