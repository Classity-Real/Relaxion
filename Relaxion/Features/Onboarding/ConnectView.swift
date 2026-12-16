import SwiftUI

/// First-run screen. No QR code, no "pair with a computer" — Relaxion
/// needs exactly one credential to be usable: an OpenCode API key, which
/// unlocks OpenCode Zen's free models (DeepSeek V4.1 Flash Free, Big
/// Pickle, etc.) directly from the phone. GitHub is a second, optional
/// step since the agent only needs it once a session is attached to a
/// repo — it can be added later from Settings.
struct ConnectView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var apiKey = ""
    @State private var isVerifying = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header

                    VStack(alignment: .leading, spacing: 10) {
                        fieldLabel("OpenCode API key")
                        SecureField("Paste the key from opencode.ai", text: $apiKey)
                            .textFieldStyle(.plain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(12)
                            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10))

                        Link(destination: URL(string: "https://opencode.ai")!) {
                            HStack(spacing: 5) {
                                Text("Sign in at opencode.ai to get a free key")
                                Image(systemName: "arrow.up.right")
                            }
                            .font(Theme.Font.subhead)
                        }
                        .padding(.top, 2)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(Theme.Font.subhead)
                            .foregroundStyle(Theme.danger)
                    }

                    Button {
                        Task { await connect() }
                    } label: {
                        HStack {
                            if isVerifying { ProgressView().tint(.white) }
                            Text(isVerifying ? "Checking…" : "Continue")
                                .font(.system(size: 15, weight: .bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                    }
                    .background(Theme.accentFill, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.white)
                    .disabled(apiKey.trimmingCharacters(in: .whitespaces).isEmpty || isVerifying)
                    .opacity(apiKey.trimmingCharacters(in: .whitespaces).isEmpty ? 0.5 : 1)

                    VStack(alignment: .leading, spacing: 6) {
                        Label("Runs on your phone", systemImage: "iphone")
                        Label("Free models — no card, no Anthropic/OpenAI key", systemImage: "sparkles")
                        Label("Connect GitHub later to let it edit real repos", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.top, 8)
                }
                .padding(20)
            }
            .background(Theme.background)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Theme.accentFill)
                    .frame(width: 30, height: 30)
                    .overlay {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                Text("Relaxion")
                    .font(Theme.Font.largeTitle)
                    .foregroundStyle(Theme.textPrimary)
            }
            Text("A native coding agent for iPhone. No computer required.")
                .font(Theme.Font.body)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.top, 12)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Theme.textTertiary)
            .tracking(0.6)
    }

    private func connect() async {
        errorMessage = nil
        isVerifying = true
        defer { isVerifying = false }
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            // Verify the key actually works before saving it, by listing
            // models — cheap, and catches a pasted-wrong-thing key
            // immediately instead of on the first chat message.
            _ = try await OpenCodeZenClient(apiKey: trimmed).listModels()
            environment.credentials.saveOpenCode(OpenCodeCredential(apiKey: trimmed))
        } catch {
            errorMessage = "Couldn't verify that key: \(error.localizedDescription)"
        }
    }
}
