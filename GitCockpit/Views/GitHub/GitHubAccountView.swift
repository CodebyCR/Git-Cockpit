//
//  GitHubAccountView.swift
//  Git Cockpit
//

import GitCockpitCore
import SwiftUI

/// Entry point of the "GitHub" sidebar item: sign-in or the repository overview.
struct GitHubAccountView: View {
    @Environment(GitHubSession.self)
    private var gitHub

    var body: some View {
        Group {
            switch gitHub.state {
            case .restoring, .requestingCode:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .signedOut:
                GitHubSignInView()

            case .awaitingAuthorization(let code):
                GitHubDeviceCodeView(code: code)

            case .signedIn(let user):
                GitHubRepositoriesView(user: user)
            }
        }
        .contentWell()
        .navigationTitle(SidebarRegister.gitHub.displayedName)
    }
}

struct GitHubSignInView: View {
    @Environment(GitHubSession.self)
    private var gitHub

    @State private var token = ""
    @State private var isSigningIn = false

    private let tokenURL = URL(string: "https://github.com/settings/tokens/new?scopes=repo,read:user,read:org&description=Git%20Cockpit")!

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)

            Text("Connect your GitHub account")
                .font(.title2.weight(.semibold))

            Text("See all your GitHub repositories next to your local clones.")
                .foregroundStyle(.secondary)

            if gitHub.supportsDeviceFlow {
                Button {
                    gitHub.startDeviceFlow()
                } label: {
                    Label("Sign in with GitHub", systemImage: "arrow.up.forward.app")
                        .frame(minWidth: 220)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)

                Text("or use a personal access token")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SecureField("Personal access token", text: $token)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(signInWithToken)

                    Button("Sign in", action: signInWithToken)
                        .disabled(token.isEmpty || isSigningIn)
                }

                Link("Create a token on GitHub (scopes: repo, read:user, read:org)", destination: tokenURL)
                    .font(.callout)
            }
            .frame(maxWidth: 420)

            if let error = gitHub.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .frame(maxWidth: 420)
            }

            if gitHub.canRetryStoredToken {
                Button("Try Again") {
                    Task { await gitHub.retryStoredToken() }
                }
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func signInWithToken() {
        guard !token.isEmpty else { return }
        isSigningIn = true
        Task {
            await gitHub.signIn(withToken: token)
            token = ""
            isSigningIn = false
        }
    }
}

private struct GitHubDeviceCodeView: View {
    @Environment(GitHubSession.self)
    private var gitHub

    let code: GitHubDeviceCode

    var body: some View {
        VStack(spacing: 20) {
            Text("Enter this code on GitHub")
                .font(.title2.weight(.semibold))

            Text(code.userCode)
                .font(.system(size: 40, weight: .bold, design: .monospaced))
                .textSelection(.enabled)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))

            Text("The code has been copied to the clipboard.")
                .foregroundStyle(.secondary)

            HStack {
                Button("Open GitHub") {
                    NSWorkspace.shared.open(code.verificationURI)
                }
                .buttonStyle(.borderedProminent)

                Button("Copy code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code.userCode, forType: .string)
                }

                Button("Cancel", role: .cancel) {
                    gitHub.cancelDeviceFlow()
                }
            }

            ProgressView("Waiting for confirmation…")
                .controlSize(.small)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
