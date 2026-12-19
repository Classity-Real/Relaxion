import SwiftUI

/// Picking a model, repo, and options before a session exists.
/// Overhauled as radio-select rows grouped by backend — on-device
/// MLX (A14+), on-device llama.cpp (pre-A14), custom providers from
/// Settings, and OpenCode Zen cloud — so the choice (and its cost:
/// download size, CPU vs GPU, offline or not) is visible at a glance.
struct NewSessionSheet: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let onCreate: (AgentSession) -> Void

    @State private var models: [OpenCodeZenClient.ZenModel] = []
    @State private var selectedModel: String?
    @State private var repos: [GitHubService.Repo] = []
    @State private var selectedRepo: GitHubService.Repo?
    @State private var branch = ""
    @State private var thinkingMode = false
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                modelSection
                repositorySection
                optionsSection

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(Theme.danger).font(Theme.Font.subhead)
                        .listRowBackground(Theme.background)
                }

                Section {
                    Button { create() } label: {
                        Text("Create Session")
                            .font(Theme.Font.title)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .foregroundStyle(selectedModel == nil ? Theme.textTertiary : Theme.onAccent)
                    .listRowBackground(selectedModel == nil ? Theme.surface : Theme.accentFill)
                    .disabled(selectedModel == nil)
                }
                .listRowBackground(Theme.background)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .task { await load() }
    }

    // MARK: Sections

    private var modelSection: some View {
        Section {
            if DeviceSupport.supportsLocalMLX {
                groupCaption("On-Device · MLX (GPU)")
                ForEach(LocalModelCatalog.models) { model in
                    modelRow(
                        title: model.displayName,
                        subtitle: model.sizeLabel + (environment.localModels.isLoaded(model.hubID) ? " · ready" : " · downloads once, then offline"),
                        modelID: model.sessionModelID
                    )
                }
            } else {
                groupCaption("On-Device · MLX (GPU)")
                Text("Needs iPhone 12 or newer (A14 GPU+) — not available on this device.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)

                groupCaption("On-Device · llama.cpp (CPU)")
                ForEach(GGUFModelCatalog.models) { model in
                    modelRow(
                        title: model.displayName,
                        subtitle: model.sizeLabel + (environment.localModels.hasGGUF(model.fileName) ? " · downloaded" : ""),
                        modelID: model.sessionModelID
                    )
                }
            }

            ForEach(environment.providers.providers) { provider in
                groupCaption("Custom · \(provider.name)")
                ForEach(provider.models, id: \.self) { modelID in
                    modelRow(
                        title: modelID,
                        subtitle: provider.hostLabel,
                        modelID: provider.sessionModelID(forModel: modelID)
                    )
                }
            }

            groupCaption("Cloud · OpenCode Zen")
            if isLoading {
                ProgressView()
            } else if models.isEmpty {
                Text("Couldn't load cloud models.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textSecondary)
            } else {
                ForEach(models) { model in
                    modelRow(
                        title: model.displayName,
                        subtitle: model.free == true ? "Free · streamed from opencode.ai" : "Streamed from opencode.ai",
                        modelID: model.id
                    )
                }
            }
        } header: {
            Text("Model")
        }
        .listRowBackground(Theme.surface)
    }

    private var repositorySection: some View {
        Section {
            if environment.credentials.gitHub == nil {
                Text("Connect GitHub in Settings to let the agent read and commit to a repo.")
                    .foregroundStyle(Theme.textSecondary)
                    .font(Theme.Font.subhead)
            } else if repos.isEmpty {
                Text(isLoading ? "Loading repositories…" : "No repositories found.")
                    .foregroundStyle(Theme.textSecondary)
            } else {
                radioRow(title: "No repository", selected: selectedRepo == nil) {
                    selectedRepo = nil
                }
                ForEach(repos, id: \.full_name) { repo in
                    radioRow(title: repo.full_name, selected: selectedRepo?.full_name == repo.full_name) {
                        selectedRepo = repo
                    }
                }
                if let selectedRepo {
                    LabeledContent("Branch") {
                        TextField(selectedRepo.default_branch, text: $branch)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
        } header: {
            Text("Repository (optional)")
        }
        .listRowBackground(Theme.surface)
    }

    private var optionsSection: some View {
        Section {
            Toggle(isOn: $thinkingMode) {
                Label("Thinking mode", systemImage: "brain")
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.textPrimary)
            }
            .tint(Theme.accent)
            Text("Before answering, Relaxion researches your request first — inspecting the repo and the web with read-only tools — then shows you the plan before it acts.")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textSecondary)
        } header: {
            Text("Options")
        }
        .listRowBackground(Theme.surface)
    }

    // MARK: Rows

    private func groupCaption(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .tracking(1.5)
            .foregroundStyle(Theme.textTertiary)
            .padding(.top, 6)
    }

    private func modelRow(title: String, subtitle: String, modelID: String) -> some View {
        radioRow(title: title, subtitle: subtitle, selected: selectedModel == modelID) {
            selectedModel = modelID
        }
    }

    private func radioRow(title: String, subtitle: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.textPrimary : Theme.textTertiary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Theme.Font.body)
                        .foregroundStyle(Theme.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Load & create

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        // Defaults: on-device first (no key/network once downloaded);
        // MLX on A14+, llama.cpp GGUF below that, then a free Zen model.
        if selectedModel == nil, DeviceSupport.supportsLocalMLX {
            selectedModel = LocalModelCatalog.defaultModel.sessionModelID
        } else if selectedModel == nil, let gguf = GGUFModelCatalog.models.first {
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
        let session = environment.sessions.createSession(
            repo: repo, model: selectedModel, thinkingMode: thinkingMode
        )
        onCreate(session)
    }
}
