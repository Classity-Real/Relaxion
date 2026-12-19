import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var gitHubToken = ""
    @State private var isVerifyingGitHub = false
    @State private var gitHubError: String?
    @State private var showDisconnectOpenCode = false

    @State private var openCodeKeyField = ""
    @State private var isVerifyingOpenCode = false
    @State private var openCodeError: String?

    @State private var showAddProvider = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let credential = environment.credentials.openCode {
                        LabeledRow(label: "Status", value: "Signed in")
                        LabeledRow(label: "Key", value: masked(credential.apiKey))
                        Button { showDisconnectOpenCode = true } label: {
                            Text("Sign out").foregroundStyle(Theme.danger)
                        }
                    } else {
                        LabeledRow(label: "Status", value: "Using free models")
                        Text("Relaxion already works with OpenCode Zen's free models — no sign-in needed. Sign in only if you want paid/non-free models too.")
                            .font(Theme.Font.subhead)
                            .foregroundStyle(Theme.textSecondary)
                        SecureField("OpenCode API key", text: $openCodeKeyField)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Link(destination: URL(string: "https://opencode.ai")!) {
                            HStack(spacing: 5) {
                                Text("Get a key at opencode.ai")
                                Image(systemName: "arrow.up.right")
                            }
                            .font(Theme.Font.subhead)
                        }
                        if let openCodeError {
                            Text(openCodeError).font(Theme.Font.subhead).foregroundStyle(Theme.danger)
                        }
                        Button {
                            Task { await connectOpenCode() }
                        } label: {
                            HStack {
                                if isVerifyingOpenCode { ProgressView() }
                                Text("Sign in")
                            }
                        }
                        .disabled(openCodeKeyField.trimmingCharacters(in: .whitespaces).isEmpty || isVerifyingOpenCode)
                    }
                } header: {
                    Text("OpenCode")
                }
                .listRowBackground(Theme.surface)

                Section {
                    if environment.providers.providers.isEmpty {
                        Text("No custom providers yet. Add any OpenAI-compatible endpoint — OpenAI, OpenRouter, LM Studio, Ollama on your LAN — and its models appear in the new-session picker.")
                            .font(Theme.Font.subhead)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    ForEach(environment.providers.providers) { provider in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(provider.name)
                                    .font(Theme.Font.body)
                                    .foregroundStyle(Theme.textPrimary)
                                Text("\(provider.hostLabel) · \(provider.models.count) model\(provider.models.count == 1 ? "" : "s")")
                                    .font(Theme.Font.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Button {
                                environment.providers.delete(id: provider.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(Theme.danger)
                            }
                        }
                    }
                    Button { showAddProvider = true } label: {
                        Label("Add Provider", systemImage: "plus")
                    }
                } header: {
                    Text("Custom Providers")
                }
                .listRowBackground(Theme.surface)

                Section {
                    if !DeviceSupport.supportsLocalMLX {
                        Text("On-device models need an iPhone 12 or newer (A14 GPU or later). This device's GPU isn't supported by MLX, so downloads are disabled here — cloud models still work.")
                            .font(Theme.Font.subhead)
                            .foregroundStyle(Theme.danger)
                    } else if DeviceSupport.isLowMemory {
                        Text("Heads up: this device has under 6 GB of RAM. iOS may terminate the app while a large model is loaded.")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    ForEach(LocalModelCatalog.models) { model in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.displayName)
                                    Text(model.sizeLabel)
                                        .font(Theme.Font.caption)
                                        .foregroundStyle(Theme.textSecondary)
                                }
                                Spacer()
                                if !DeviceSupport.supportsLocalMLX {
                                    Text("Unsupported")
                                        .font(Theme.Font.caption)
                                        .foregroundStyle(Theme.danger)
                                } else if environment.localModels.isLoaded(model.hubID) {
                                    Label("Loaded", systemImage: "checkmark.circle.fill")
                                        .font(Theme.Font.caption)
                                        .foregroundStyle(Theme.success)
                                } else if environment.localModels.loadingID == model.hubID {
                                    Text("Loading…")
                                        .font(Theme.Font.caption)
                                        .foregroundStyle(Theme.textSecondary)
                                } else {
                                    Button("Download") {
                                        environment.localModels.preload(model.hubID)
                                    }
                                    .font(Theme.Font.subhead)
                                }
                            }
                            if environment.localModels.loadingID == model.hubID,
                               let fraction = environment.localModels.loadFraction {
                                ProgressView(value: fraction)
                                    .tint(Theme.accent)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    if let error = environment.localModels.errorMessage {
                        Text(error).font(Theme.Font.subhead).foregroundStyle(Theme.danger)
                    }
                    Text("On-device models run entirely on this iPhone via MLX. The first download fetches the weights once from Hugging Face; inference after that is fully offline. Only one model stays loaded at a time.")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.textSecondary)
                } header: {
                    Text("On-Device Model (MLX)")
                }
                .listRowBackground(Theme.surface)

                if !DeviceSupport.supportsLocalMLX {
                    Section {
                        ForEach(GGUFModelCatalog.models) { model in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(model.displayName)
                                        Text(model.sizeLabel)
                                            .font(Theme.Font.caption)
                                            .foregroundStyle(Theme.textSecondary)
                                    }
                                    Spacer()
                                    if environment.localModels.hasGGUF(model.fileName)
                                        && environment.localModels.ggufLoadingID != model.fileName {
                                        Label("Downloaded", systemImage: "checkmark.circle.fill")
                                            .font(Theme.Font.caption)
                                            .foregroundStyle(Theme.success)
                                    } else if environment.localModels.ggufLoadingID == model.fileName {
                                        Text("Downloading…")
                                            .font(Theme.Font.caption)
                                            .foregroundStyle(Theme.textSecondary)
                                    } else {
                                        Button("Download") {
                                            Task { _ = try? await environment.localModels.downloadGGUF(model) }
                                        }
                                        .font(Theme.Font.subhead)
                                    }
                                }
                                if environment.localModels.ggufLoadingID == model.fileName,
                                   let fraction = environment.localModels.ggufFraction {
                                    ProgressView(value: fraction)
                                        .tint(Theme.accent)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        if let error = environment.localModels.errorMessage {
                            Text(error).font(Theme.Font.subhead).foregroundStyle(Theme.danger)
                        }
                        Text("Runs on CPU via llama.cpp — the only on-device path on A12/A13 GPUs, where MLX's Metal kernels crash. Expect slower replies than MLX on newer devices.")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.textSecondary)
                    } header: {
                        Text("On-Device Model (llama.cpp)")
                    }
                    .listRowBackground(Theme.surface)
                }

                Section("GitHub") {
                    if let gitHub = environment.credentials.gitHub {
                        LabeledRow(label: "Account", value: gitHub.username)
                        Button { environment.credentials.signOutGitHub() } label: {
                            Text("Disconnect").foregroundStyle(Theme.danger)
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
                    LabeledRow(label: "Version", value: "0.3.0")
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
            .sheet(isPresented: $showAddProvider) {
                AddProviderView()
            }
            .confirmationDialog("Disconnect your OpenCode account?", isPresented: $showDisconnectOpenCode, titleVisibility: .visible) {
                Button("Disconnect") {
                    environment.credentials.signOutOpenCode()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You'll fall back to free models — nothing stops working.")
            }
        }
    }

    private func masked(_ key: String) -> String {
        guard key.count > 6 else { return "••••" }
        return "••••\(key.suffix(4))"
    }

    private func connectOpenCode() async {
        openCodeError = nil
        isVerifyingOpenCode = true
        defer { isVerifyingOpenCode = false }
        let trimmed = openCodeKeyField.trimmingCharacters(in: .whitespacesAndNewlines)
        // There's no lightweight "check this key" endpoint on OpenCode
        // Zen — `listModels()` returns the same bundled catalog
        // regardless of the key, and the only real check is a chat
        // completion. Save it now; if it's wrong, the first message in a
        // new session will surface that clearly instead.
        environment.credentials.saveOpenCode(OpenCodeCredential(apiKey: trimmed))
        openCodeKeyField = ""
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

/// Add a custom OpenAI-compatible provider: endpoint + key, fetch
/// its model list (or type ids manually), pick which models to expose
/// in the new-session picker. Saved to the Keychain via ProviderStore.
private struct AddProviderView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var fetchedModels: [String] = []
    @State private var selectedModels: Set<String> = []
    @State private var manualModels = ""
    @State private var isFetching = false
    @State private var fetchError: String?

    private var manualList: [String] {
        manualModels.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !baseURL.trimmingCharacters(in: .whitespaces).isEmpty
            && (!selectedModels.isEmpty || !manualList.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Provider") {
                    TextField("Name (e.g. OpenRouter)", text: $name)
                    TextField("Base URL (e.g. https://api.openai.com/v1)", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API key (optional for local servers)", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Any OpenAI-compatible endpoint works: OpenAI, Anthropic-compatible gateways, OpenRouter, LM Studio, Ollama (/v1), llama.cpp server…")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                .listRowBackground(Theme.surface)

                Section("Models") {
                    Button {
                        Task { await fetchModels() }
                    } label: {
                        HStack {
                            if isFetching { ProgressView() }
                            Text(fetchedModels.isEmpty ? "Fetch Models from Provider" : "Refetch Models")
                        }
                    }
                    .disabled(isFetching || baseURL.trimmingCharacters(in: .whitespaces).isEmpty)

                    if let fetchError {
                        Text(fetchError)
                            .font(Theme.Font.subhead)
                            .foregroundStyle(Theme.danger)
                    }

                    if !fetchedModels.isEmpty {
                        ForEach(fetchedModels, id: \.self) { modelID in
                            Button {
                                if selectedModels.contains(modelID) {
                                    selectedModels.remove(modelID)
                                } else {
                                    selectedModels.insert(modelID)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: selectedModels.contains(modelID) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selectedModels.contains(modelID) ? Theme.textPrimary : Theme.textTertiary)
                                    Text(modelID)
                                        .font(Theme.Font.body)
                                        .foregroundStyle(Theme.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    TextField("…or type model ids, comma-separated", text: $manualModels, axis: .vertical)
                        .font(Theme.Font.mono)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Add Provider")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(!canSave)
                }
            }
        }
    }

    private func fetchModels() async {
        isFetching = true
        fetchError = nil
        defer { isFetching = false }
        do {
            fetchedModels = try await ProviderStore.fetchModels(
                baseURLString: baseURL,
                apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            selectedModels = []
            if fetchedModels.isEmpty {
                fetchError = "The provider returned no models — type model ids manually below."
            }
        } catch {
            fetchError = error.localizedDescription
        }
    }

    private func save() {
        let models = selectedModels.isEmpty ? manualList : fetchedModels.filter { selectedModels.contains($0) }
        guard !models.isEmpty else { return }
        environment.providers.add(CustomProvider(
            id: UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURLString: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            models: models
        ))
        dismiss()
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
