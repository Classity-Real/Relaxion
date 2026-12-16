import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var gitHubToken = ""
    @State private var isVerifyingGitHub = false
    @State private var gitHubError: String?
    @State private var showDisconnectOpenCode = false

    var body: some View {
        NavigationStack {
            Form {
                Section("OpenCode") {
                    if let credential = environment.credentials.openCode {
                        LabeledRow(label: "Status", value: "Connected")
                        LabeledRow(label: "Key", value: masked(credential.apiKey))
                        Button(role: .destructive) { showDisconnectOpenCode = true } label: {
                            Text("Disconnect")
                        }
                    }
                }
                .listRowBackground(Theme.surface)

                Section("GitHub") {
                    if let gitHub = environment.credentials.gitHub {
                        LabeledRow(label: "Account", value: gitHub.username)
                        Button(role: .destructive) { environment.credentials.signOutGitHub() } label: {
                            Text("Disconnect")
                        }
                    } else {
                        SecureField("Personal access token", text: $gitHubToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Link(destination: URL(string: "https://github.com/settings/tokens/new?scopes=repo&description=Relaxion")!) {
                            HStack(spacing: 5) {
                                Text("Create a token with repo access")
                                Image(systemName: "arrow.up.right")
                            }
                            .font(Theme.Font.subhead)
                        }
                        if let gitHubError {
                            Text(gitHubError).font(Theme.Font.subhead).foregroundStyle(Theme.danger)
                        }
                        Button {
                            Task { await connectGitHub() }
                        } label: {
                            HStack {
                                if isVerifyingGitHub { ProgressView() }
                                Text("Connect")
                            }
                        }
                        .disabled(gitHubToken.isEmpty || isVerifyingGitHub)
                    }
                }
                .listRowBackground(Theme.surface)

                Section {
                    LabeledRow(label: "Version", value: "0.2.0")
                    Link(destination: URL(string: "https://github.com/Classity-Real/Relaxion")!) {
                        Text("Source on GitHub")
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Disconnect your OpenCode account?", isPresented: $showDisconnectOpenCode, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) {
                    environment.credentials.signOutOpenCode()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You'll need to sign in again to start new sessions.")
            }
        }
    }

    private func masked(_ key: String) -> String {
        guard key.count > 6 else { return "••••" }
        return "••••\(key.suffix(4))"
    }

    private func connectGitHub() async {
        gitHubError = nil
        isVerifyingGitHub = true
        defer { isVerifyingGitHub = false }
        let token = gitHubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            // GitHub's `GET /user` is the standard way to both confirm a
            // token works and discover the account's login.
            let user = try await fetchUser(token: token)
            environment.credentials.saveGitHub(GitHubCredential(token: token, username: user))
            gitHubToken = ""
        } catch {
            gitHubError = error.localizedDescription
        }
    }

    private func fetchUser(token: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.github.com/user")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError.unauthorized
        }
        struct UserResponse: Decodable { let login: String }
        return try JSONDecoder().decode(UserResponse.self, from: data).login
    }
}

private struct LabeledRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack {
            Text(label).foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
