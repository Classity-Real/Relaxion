import Combine
import Foundation
import LlamaSwift
import Metal
import MLXLLM
import MLXLMCommon

/// Hardware floor for on-device MLX inference.
///
/// MLX's Metal kernels require the `apple7` GPU family (A14 / iPhone 12
/// and newer). On A12 (`apple5`, e.g. iPhone XS) and A13 (`apple6`,
/// iPhone 11) the Metal compiler service dies compiling MLX kernels
/// and MLX aborts the process with a fatal error — there is no
/// catchable Swift error to recover from (upstream:
/// ml-explore/mlx-swift#526, still open). So support is gated *before*
/// MLX is ever touched: unsupported devices get a plain error and the
/// cloud (Zen) models remain fully usable.
enum DeviceSupport {
    static var supportsLocalMLX: Bool {
        MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7) ?? false
    }

    /// Under ~6 GB RAM a resident 4-bit LLM risks an iOS jetsam kill
    /// during generation. Warning only — the GPU gate above is the
    /// hard stop.
    static var isLowMemory: Bool {
        ProcessInfo.processInfo.physicalMemory < 6_000_000_000
    }
}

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

/// One downloadable GGUF model for the llama.cpp backend — the path
/// for devices whose GPU can't run MLX (pre-A14), where llama.cpp
/// runs on CPU instead.
struct GGUFModelDecl: Identifiable, Hashable {
    let fileName: String
    let displayName: String
    let sizeLabel: String
    let remoteURL: URL

    var id: String { fileName }

    /// The value persisted in `AgentSession.model` for this model.
    var sessionModelID: String { AgentSession.ggufModelPrefix + fileName }
}

enum GGUFModelCatalog {
    /// Ordered fastest-first: on pre-A14 (CPU-only) devices the first
    /// entry is the picker default. Sizes are the GGUF files' sizes
    /// on the Hub. The 0.5B/360M models decode roughly 3–4× faster
    /// than the 1.5B on A12-class CPUs and use far less RAM — the
    /// right trade on iPhone XR/XS-class hardware.
    static let models: [GGUFModelDecl] = [
        GGUFModelDecl(
            fileName: "qwen2.5-coder-0.5b-instruct-q4_k_m.gguf",
            displayName: "Qwen2.5-Coder 0.5B (GGUF Q4_K_M)",
            sizeLabel: "~490 MB download · CPU · fast",
            remoteURL: URL(string: "https://huggingface.co/Qwen/Qwen2.5-Coder-0.5B-Instruct-GGUF/resolve/main/qwen2.5-coder-0.5b-instruct-q4_k_m.gguf")!
        ),
        GGUFModelDecl(
            fileName: "smollm2-360m-instruct-q8_0.gguf",
            displayName: "SmolLM2 360M (GGUF Q8_0)",
            sizeLabel: "~390 MB download · CPU · fastest",
            remoteURL: URL(string: "https://huggingface.co/HuggingFaceTB/SmolLM2-360M-Instruct-GGUF/resolve/main/smollm2-360m-instruct-q8_0.gguf")!
        ),
        GGUFModelDecl(
            fileName: "qwen2.5-coder-1.5b-instruct-q4_k_m.gguf",
            displayName: "Qwen2.5-Coder 1.5B (GGUF Q4_K_M)",
            sizeLabel: "~1.1 GB download · CPU · best quality",
            remoteURL: URL(string: "https://huggingface.co/Qwen/Qwen2.5-Coder-1.5B-Instruct-GGUF/resolve/main/qwen2.5-coder-1.5b-instruct-q4_k_m.gguf")!
        ),
    ]

    /// Picker default on pre-A14 devices.
    static var defaultModel: GGUFModelDecl { models[0] }
}

@MainActor
final class LocalModelStore: ObservableObject {

    @Published private(set) var loadedID: String?
    @Published private(set) var loadingID: String?
    /// 0...1 while `loadingID` is downloading/loading, nil otherwise.
    @Published var loadFraction: Double?
    @Published var errorMessage: String?

    // llama.cpp (GGUF) side, mirroring the MLX state above.
    @Published private(set) var ggufLoadingID: String?
    @Published var ggufFraction: Double?

    private var container: ModelContainer?
    private var loadTask: Task<ModelContainer, Error>?

    private var llamaEngine: LlamaEngine?
    private var llamaEngineFileName: String?
    private var ggufTask: Task<URL, Error>?
    private static var didInitLlamaBackend = false

    func isLoaded(_ hubID: String) -> Bool { loadedID == hubID && container != nil }

    /// Returns the resident container for `hubID`, downloading and
    /// loading it first if needed. Concurrent callers share one
    /// in-flight load (single-flight) instead of racing downloads; a
    /// caller asking for a *different* model waits for the in-flight
    /// load, then loads its own (replacing the resident container).
    func container(for hubID: String) async throws -> ModelContainer {
        // Hard gate, checked before any MLX code runs: on unsupported
        // GPUs MLX does not throw — it aborts the process inside the
        // Metal compiler (see DeviceSupport).
        guard DeviceSupport.supportsLocalMLX else {
            throw LocalModelError.unsupportedDevice
        }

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

    // MARK: llama.cpp (GGUF)

    func ggufURL(for fileName: String) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("models", isDirectory: true).appendingPathComponent(fileName)
    }

    func hasGGUF(_ fileName: String) -> Bool {
        let url = ggufURL(for: fileName)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return false }
        return size.int64Value > 0
    }

    /// Downloads the GGUF file into the caches directory (once),
    /// publishing progress; returns the local URL. Concurrent callers
    /// share one in-flight download.
    func downloadGGUF(_ model: GGUFModelDecl) async throws -> URL {
        let destination = ggufURL(for: model.fileName)
        // Single-flight per file: share an in-flight download of the
        // same model; wait out a different model's download, then
        // start this one (never return another model's file).
        while true {
            if hasGGUF(model.fileName) { return destination }
            if let ggufTask {
                if ggufLoadingID == model.fileName {
                    return try await ggufTask.value
                }
                _ = try? await ggufTask.value
                continue
            }
            break
        }

        ggufLoadingID = model.fileName
        ggufFraction = 0
        errorMessage = nil

        let task = Task<URL, Error> { [weak self] in
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            return try await Self.performDownload(url: model.remoteURL, destination: destination) { fraction in
                Task { @MainActor [weak self] in
                    guard let self, ggufLoadingID == model.fileName else { return }
                    ggufFraction = fraction
                }
            }
        }
        ggufTask = task

        do {
            let url = try await task.value
            ggufLoadingID = nil
            ggufFraction = nil
            ggufTask = nil
            return url
        } catch {
            ggufLoadingID = nil
            ggufFraction = nil
            ggufTask = nil
            errorMessage = error.localizedDescription
            throw LocalModelError.downloadFailed(detail: error.localizedDescription)
        }
    }

    /// Returns the resident llama.cpp engine for `fileName`,
    /// downloading first if needed. GPU layers: all on `apple7`+
    /// (where llama.cpp's Metal kernels are supported), zero — pure
    /// CPU — everywhere else, which is the whole point of this path.
    func llamaEngine(for fileName: String) async throws -> LlamaEngine {
        if let llamaEngine, llamaEngineFileName == fileName {
            return llamaEngine
        }
        guard let model = GGUFModelCatalog.models.first(where: { $0.fileName == fileName }) else {
            throw LocalModelError.unknownGGUF(fileName)
        }
        let url = try await downloadGGUF(model)
        if !Self.didInitLlamaBackend {
            llama_backend_init()
            Self.didInitLlamaBackend = true
        }
        let engine = LlamaEngine(
            path: url.path,
            gpuLayers: DeviceSupport.supportsLocalMLX ? 99 : 0
        )
        llamaEngine = engine
        llamaEngineFileName = fileName
        return engine
    }

    private static func performDownload(
        url: URL,
        destination: URL,
        onProgress: @Sendable @escaping (Double) -> Void
    ) async throws -> URL {
        let tracker = GGUFDownloadTracker(destination: destination, onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: tracker, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        session.downloadTask(with: url).resume()
        return try await tracker.wait()
    }
}

/// `URLSessionDownloadDelegate` "download to file with progress"
/// wrapped as one async call. The session retains its delegate until
/// the task completes, and the continuation is resumed exactly once
/// (from `didCompleteWithError`, after `didFinishDownloadingTo` has
/// moved the file into place).
private final class GGUFDownloadTracker: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onProgress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var resumed = false
    private let lock = NSLock()

    init(destination: URL, onProgress: @Sendable @escaping (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func wait() async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            continuation = cont
            lock.unlock()
        }
    }

    private func resumeOnce(_ result: Result<URL, Error>) {
        lock.lock()
        guard !resumed, let continuation else {
            lock.unlock()
            return
        }
        resumed = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            resumeOnce(.failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            resumeOnce(.failure(error))
        } else {
            resumeOnce(.success(destination))
        }
    }
}

enum LocalModelError: LocalizedError {
    case loadFailed(hubID: String, detail: String)
    case downloadFailed(detail: String)
    case unknownGGUF(String)
    /// This device's GPU can't run MLX at all (pre-A14) — see
    /// `DeviceSupport`. Surfaced as a normal, catchable error so the
    /// app keeps working with cloud models instead of crashing.
    case unsupportedDevice

    var errorDescription: String? {
        switch self {
        case .loadFailed(let hubID, let detail):
            return "Couldn't load the on-device model (\(hubID)). The first load downloads it once — check your connection and try again. \(detail)"
        case .unsupportedDevice:
            return "On-device MLX models need an iPhone 12 or newer (A14 GPU or later) — this device's GPU isn't supported by MLX. Use an OpenCode Zen cloud model (or the llama.cpp GGUF model, which runs on CPU) in this session instead."
        case .downloadFailed(let detail):
            return "Couldn't download the on-device model — check your connection and try again. \(detail)"
        case .unknownGGUF(let fileName):
            return "Unknown on-device model file: \(fileName)"
        }
    }
}
