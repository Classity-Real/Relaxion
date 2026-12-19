import SwiftUI

/// Picking a model and (optionally) a repo before a session exists, so
/// `AgentSession.model` never has to fall back to a guessed id. The
/// picker offers both backends: on-device MLX models (downloaded once,
/// then fully local — the default) and OpenCode Zen cloud models.
struct NewSessionSheet: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let onCreate: (AgentSession) -> Void

    @State private var models: [OpenCodeZenClient.ZenModel] = []
    @State private var selectedModel: String?
    @State private var repos: [GitHubService.Repo] = []
    @State private var selectedRepo: GitHubService.Repo?
    @State private var branch = ""
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Model — On-Device") {
                    if !DeviceSupport.supportsLocalMLX {
                        Text("On-device models need an iPhone 12 or newer (A14 GPU or later). This device isn't supported by MLX — pick a cloud model below instead.")
                            .font(Theme.Font.subhead)
                            .foregroundStyle(Theme.danger)
                    } else {
                    Picker("Model", selection: $selectedModel) {
                        ForEach(LocalModelCatalog.models) { model in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.displayName)
                                    Text(model.sizeLabel)
                                        .font(Theme.Font.caption)
                                        .foregroundStyle(Theme.textSecondary)
                                }
                                Spacer()
                                if environment.localModels.isLoaded(model.hubID) {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                                }
                            }
                            .tag(Optional(model.sessionModelID))
                        }
                    }
                    .pickerStyle(.navigationLink)
                    Text("Runs entirely on your iPhone via MLX — no API key, nothing leaves the device. The first message downloads the model once; after that it works offline.")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.textSecondary)
                    }
                }
                .listRowBackground(Theme.surface)

                if !DeviceSupport.supportsLocalMLX {
                    Section("Model — On-Device (llama.cpp)") {
                        Picker("Model", selection: $selectedModel) {
                            ForEach(GGUFModelCatalog.models) { model in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(model.displayName)
                                        Text(model.sizeLabel)
                                            .font(Theme.Font.caption)
                                            .foregroundStyle(Theme.textSecondary)
                                    }
                                    Spacer()
                                    if environment.localModels.hasGGUF(model.fileName) {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                                    }
                                }
                                .tag(Optional(model.sessionModelID))
                            }
                        }
                        .pickerStyle(.navigationLink)
                        Text("For devices without MLX GPU support (pre-iPhone 12): runs the same class of model on CPU via llama.cpp. Slower than MLX, but fully on-device and offline after the one-time download.")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .listRowBackground(Theme.surface)
                }

                Section("Model — OpenCode Zen (cloud)") {
                    if isLoading {
                        ProgressView()
                    } else if models.isEmpty {
                        Text("Couldn't load cloud models.").foregroundStyle(Theme.textSecondary)
                    } else {
                        Picker("Model", selection: $selectedModel) {
                            ForEach(models) { model in
                                HStack {
                                    Text(model.displayName)
                                    if model.free == true { Text("Free").foregroundStyle(Theme.success) }
                                }
                                .tag(Optional(model.id))
                            }
                        }
                        .pickerStyle(.navigationLink)
                    }
                }
                .listRowBackground(Theme.surface)

                Section("Repository (optional)") {
                    if environment.credentials.gitHub == nil {
                        Text("Connect GitHub in Settings to let the agent read and commit to a repo.")
                            .foregroundStyle(Theme.textSecondary)
                            .font(Theme.Font.subhead)
                    } else if repos.isEmpty {
                        Text(isLoading ? "Loading repositories…" : "No repositories found.")
                            .foregroundStyle(Theme.textSecondary)
                    } else {
                        Picker("Repository", selection: $selectedRepo) {
                            Text("None").tag(Optional<GitHubService.Repo>.none)
                            ForEach(repos, id: \.full_name) { repo in
                                Text(repo.full_name).tag(Optional(repo))
                            }
                        }
                        .pickerStyle(.navigationLink)
                        if let selectedRepo {
                            LabeledContent("Branch") {
                                TextField(selectedRepo.default_branch, text: $branch)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
                .listRowBackground(Theme.surface)

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(Theme.danger).font(Theme.Font.subhead)
                        .listRowBackground(Theme.background)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }.disabled(selectedModel == nil)
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        // Default to the on-device model — it needs no key and no
        // network once downloaded. On unsupported GPUs it would crash
        // MLX, so there the default falls through to a free cloud
        // model below instead.
        if selectedModel == nil, DeviceSupport.supportsLocalMLX {
            selectedModel = LocalModelCatalog.defaultModel.sessionModelID
        } else if selectedModel == nil, let gguf = GGUFModelCatalog.models.first {
            // Pre-A14: MLX would crash; default to the CPU llama.cpp model.
            selectedModel = gguf.sessionModelID
        }
        let apiKey = environment.credentials.openCode?.apiKey ?? OpenCodeZenClient.publicAPIKey
        do {
            models = try await OpenCodeZenClient(apiKey: apiKey).listModels()
            if selectedModel == nil {
                selectedModel = models.first(where: { $0.free == true })?.id ?? models.first?.id
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        if let token = environment.credentials.gitHub?.token {
            repos = (try? await GitHubService(token: token).listRepos()) ?? []
        }
    }

    private func create() {
        guard let selectedModel else { return }
        let repo = selectedRepo.map {
            RepoRef(owner: String($0.full_name.split(separator: "/").first ?? ""),
                    name: String($0.full_name.split(separator: "/").last ?? ""),
                    branch: branch.isEmpty ? $0.default_branch : branch)
        }
        let session = environment.sessions.createSession(repo: repo, model: selectedModel)
        onCreate(session)
    }
}
