import Combine
import Foundation
import MLXLLM
import MLXLMCommon

/// Owns the on-device MLX models: which one is loaded in memory, and
/// downloading/loading a new one on first use.
///
/// Weights are fetched once from Hugging Face (`mlx-community/*`
/// 4-bit-quantized checkpoints, Apache-2.0) by MLX's built-in Hub
/// downloader and cached in the app's caches directory by that
/// downloader — after the first download a model loads from disk and
/// inference never touches the network. Only one model is resident at
/// a time (a 4B-4bit model plus KV cache is multiple GB), so loading a
/// different one replaces the previous container.
/// One downloadable on-device checkpoint. Kept outside the
/// `@MainActor` store so views/models can read the catalog from any
/// context without hopping actors.
struct LocalCatalogModel: Identifiable, Hashable {
    /// Hugging Face repo id, e.g. "mlx-community/Qwen2.5-Coder-1.5B-Instruct-4bit".
    let hubID: String
    let displayName: String
    /// Human-readable on-disk size of the weights, for the picker.
    let sizeLabel: String

    var id: String { hubID }

    /// The value persisted in `AgentSession.model` for this model.
    var sessionModelID: String { AgentSession.localModelPrefix + hubID }
}

enum LocalModelCatalog {
    /// Small, coding-capable checkpoints that fit comfortably on a
    /// phone. Sizes are the weights' `model.safetensors` sizes on the
    /// Hub at the time of writing.
    static let models: [LocalCatalogModel] = [
        LocalCatalogModel(
            hubID: "mlx-community/Qwen2.5-Coder-1.5B-Instruct-4bit",
            displayName: "Qwen2.5-Coder 1.5B (4-bit)",
            sizeLabel: "~870 MB download"
        ),
        LocalCatalogModel(
            hubID: "mlx-community/Qwen3-1.7B-4bit",
            displayName: "Qwen3 1.7B (4-bit)",
            sizeLabel: "~970 MB download"
        ),
        LocalCatalogModel(
            hubID: "mlx-community/Qwen3-4B-4bit",
            displayName: "Qwen3 4B (4-bit)",
            sizeLabel: "~2.3 GB download"
        ),
    ]

    /// Default on-device model: the smallest coding-tuned checkpoint
    /// in the catalog, so the first download is painless on cellular.
    static var defaultModel: LocalCatalogModel { models[0] }
}

@MainActor
final class LocalModelStore: ObservableObject {

    @Published private(set) var loadedID: String?
    @Published private(set) var loadingID: String?
    /// 0...1 while `loadingID` is downloading/loading, nil otherwise.
    @Published var loadFraction: Double?
    @Published var errorMessage: String?

    private var container: ModelContainer?
    private var loadTask: Task<ModelContainer, Error>?

    func isLoaded(_ hubID: String) -> Bool { loadedID == hubID && container != nil }

    /// Returns the resident container for `hubID`, downloading and
    /// loading it first if needed. Concurrent callers share one
    /// in-flight load (single-flight) instead of racing downloads; a
    /// caller asking for a *different* model waits for the in-flight
    /// load, then loads its own (replacing the resident container).
    func container(for hubID: String) async throws -> ModelContainer {
        while true {
            if hubID == loadedID, let container {
                return container
            }
            if let loadTask {
                _ = try await loadTask.value
                continue
            }
            break
        }

        loadingID = hubID
        loadFraction = 0
        errorMessage = nil

        let task = Task<ModelContainer, Error> { [weak self] in
            // Force-retain MLXLLM: MLXLMCommon locates its factory by
            // looking up `MLXLLM.TrampolineModelFactory` dynamically
            // (NSClassFromString), so the module must be linked in
            // even though this file otherwise only uses MLXLMCommon.
            _ = LLMModelFactory.shared
            return try await loadModelContainer(id: hubID) { progress in
                let fraction = progress.fractionCompleted
                Task { @MainActor [weak self] in
                    guard let self, loadingID == hubID else { return }
                    loadFraction = fraction
                }
            }
        }
        loadTask = task

        do {
            let loaded = try await task.value
            container = loaded
            loadedID = hubID
            loadingID = nil
            loadFraction = nil
            loadTask = nil
            return loaded
        } catch {
            loadingID = nil
            loadFraction = nil
            loadTask = nil
            errorMessage = error.localizedDescription
            throw LocalModelError.loadFailed(hubID: hubID, detail: error.localizedDescription)
        }
    }

    /// Fire-and-forget download/load, for the Settings screen's
    /// "Download" button so the user can fetch a model ahead of time.
    func preload(_ hubID: String) {
        Task { _ = try? await container(for: hubID) }
    }
}

enum LocalModelError: LocalizedError {
    case loadFailed(hubID: String, detail: String)

    var errorDescription: String? {
        switch self {
        case .loadFailed(let hubID, let detail):
            return "Couldn't load the on-device model (\(hubID)). The first load downloads it once — check your connection and try again. \(detail)"
        }
    }
}
