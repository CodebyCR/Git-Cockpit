//
//  GitHubSession.swift
//  Git Cockpit
//
//  Sign-in state and repository list of the connected GitHub account.
//

import AppKit
import Foundation
import GitCockpitCore
import Observation

@MainActor
@Observable
final class GitHubSession {
    /// Client ID of a GitHub OAuth App with "Device Flow" enabled
    /// (github.com/settings/developers → New OAuth App → Enable Device Flow).
    /// Leave empty to only offer sign-in with a personal access token.
    static let oauthClientID = ""
    static let scopes = ["repo", "read:user", "read:org"]

    enum State: Equatable {
        case restoring
        case signedOut
        case requestingCode
        case awaitingAuthorization(GitHubDeviceCode)
        case signedIn(GitHubUser)
    }

    private(set) var state: State = .restoring
    private(set) var repositories: [GitHubRepository] = []
    private(set) var isLoadingRepositories = false
    private(set) var lastRefresh: Date?
    var errorMessage: String?

    var user: GitHubUser? {
        if case .signedIn(let user) = state { return user }
        return nil
    }

    var supportsDeviceFlow: Bool { !Self.oauthClientID.isEmpty }

    /// True if a token is stored but could not be verified (e.g. offline at launch).
    private(set) var canRetryStoredToken = false

    @ObservationIgnored private let client: GitHubAPIClient
    @ObservationIgnored private let keychain: KeychainStore
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var deviceFlowTask: Task<Void, Never>?

    init(client: GitHubAPIClient = GitHubAPIClient(), keychain: KeychainStore = .gitHubToken) {
        self.client = client
        self.keychain = keychain
        Task { await restore() }
    }

    // MARK: Sign in / out

    func signIn(withToken rawToken: String) async {
        let candidate = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return }
        errorMessage = nil
        await activate(token: candidate)
    }

    func startDeviceFlow() {
        guard supportsDeviceFlow else { return }
        errorMessage = nil
        state = .requestingCode

        deviceFlowTask?.cancel()
        deviceFlowTask = Task {
            do {
                let code = try await client.requestDeviceCode(clientID: Self.oauthClientID, scopes: Self.scopes)
                state = .awaitingAuthorization(code)

                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code.userCode, forType: .string)
                NSWorkspace.shared.open(code.verificationURI)

                let token = try await client.pollAccessToken(clientID: Self.oauthClientID, deviceCode: code)
                await activate(token: token)
            } catch is CancellationError {
                state = .signedOut
            } catch {
                errorMessage = error.localizedDescription
                state = .signedOut
            }
        }
    }

    func cancelDeviceFlow() {
        deviceFlowTask?.cancel()
        deviceFlowTask = nil
        state = .signedOut
    }

    func signOut() {
        deviceFlowTask?.cancel()
        keychain.delete()
        canRetryStoredToken = false
        token = nil
        repositories = []
        lastRefresh = nil
        state = .signedOut
    }

    // MARK: Data

    func refreshRepositories() async {
        guard let token, !isLoadingRepositories else { return }
        isLoadingRepositories = true
        defer { isLoadingRepositories = false }

        do {
            repositories = try await client.repositories(token: token)
            lastRefresh = .now
            errorMessage = nil
        } catch GitHubAPIError.unauthorized {
            signOut()
            errorMessage = GitHubAPIError.unauthorized.localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Retries signing in with the stored token after a network error.
    func retryStoredToken() async {
        errorMessage = nil
        state = .restoring
        await restore()
    }

    // MARK: Private

    private func restore() async {
        guard let stored = keychain.read() else {
            state = .signedOut
            return
        }
        await activate(token: stored)
    }

    private func activate(token candidate: String) async {
        do {
            let user = try await client.currentUser(token: candidate)
            keychain.save(candidate)
            token = candidate
            canRetryStoredToken = false
            state = .signedIn(user)
            await refreshRepositories()
        } catch GitHubAPIError.unauthorized {
            keychain.delete()
            canRetryStoredToken = false
            errorMessage = GitHubAPIError.unauthorized.localizedDescription
            state = .signedOut
        } catch {
            // Keep the stored token on network errors so a later retry works.
            canRetryStoredToken = keychain.read() != nil
            errorMessage = error.localizedDescription
            state = .signedOut
        }
    }
}
