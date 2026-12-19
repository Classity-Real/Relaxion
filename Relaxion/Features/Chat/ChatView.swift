import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var viewModel: ChatViewModel
    @FocusState private var composerFocused: Bool
    @State private var showPhotoPicker = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var showTextFileImporter = false

    init(viewModel: ChatViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.session.repo == nil {
                NoRepoBanner()
            }

            LocalModelBanner(session: viewModel.session, store: environment.localModels)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(viewModel.session.turns) { turn in
                            TurnRow(turn: turn)
                                .id(turn.id)
                                .transition(.asymmetric(
                                    insertion: .opacity.combined(with: .move(edge: .bottom)),
                                    removal: .opacity
                                ))
                        }
                    }
                    .animation(.easeOut(duration: 0.3), value: viewModel.session.turns.count)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 18)
                }
                .onChange(of: viewModel.session.turns.count) { _, _ in
                    scrollToEnd(proxy)
                }
                .onChange(of: viewModel.session.turns.last) { _, _ in
                    scrollToEnd(proxy)
                }
            }

            Composer(
                text: $viewModel.draft,
                isBusy: viewModel.isBusy,
                canSend: viewModel.canSend,
                thinkingMode: viewModel.session.thinkingMode,
                attachments: viewModel.pendingAttachments,
                isFocused: $composerFocused,
                onToggleThinking: { viewModel.toggleThinking() },
                onRemoveAttachment: { viewModel.removePendingAttachment(id: $0) },
                onAttachPhoto: { showPhotoPicker = true },
                onAttachTextFile: { showTextFileImporter = true },
                onSend: { viewModel.send() },
                onStop: { viewModel.stop() }
            )
        }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $photoSelection,
            maxSelectionCount: 5,
            matching: .images
        )
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty else { return }
            photoSelection = []
            Task {
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        viewModel.addImageAttachment(image)
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $showTextFileImporter,
            allowedContentTypes: [.text],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                for url in urls {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if let content = try? String(contentsOf: url, encoding: .utf8) {
                        viewModel.addTextFile(name: url.lastPathComponent, content: content)
                    }
                }
            case .failure(let error):
                viewModel.errorMessage = error.localizedDescription
            }
        }
        .background(Theme.background)
        .navigationTitle(viewModel.session.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .alert("Something went wrong", isPresented: .constant(viewModel.errorMessage != nil)) {
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        guard let last = viewModel.session.turns.last else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }
}

/// Shows download/load progress while an on-device MLX model is being
/// fetched or loaded for this session; hidden once it's resident.
private struct LocalModelBanner: View {
    let session: AgentSession
    let store: LocalModelStore

    var body: some View {
        if let hubID = session.localHubID, store.loadingID == hubID {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "cpu").foregroundStyle(Theme.accent)
                    Text("Downloading on-device model… \(percent)%")
                        .font(Theme.Font.subhead)
                        .foregroundStyle(Theme.textSecondary)
                }
                ProgressView(value: store.loadFraction ?? 0)
                    .tint(Theme.accent)
                Text("One-time download — afterwards this model runs fully offline on your iPhone.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface)
        } else if let fileName = session.ggufFileName, store.ggufLoadingID == fileName {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "cpu").foregroundStyle(Theme.accent)
                    Text("Downloading on-device model (llama.cpp)… \(Int((store.ggufFraction ?? 0) * 100))%")
                        .font(Theme.Font.subhead)
                        .foregroundStyle(Theme.textSecondary)
                }
                ProgressView(value: store.ggufFraction ?? 0)
                    .tint(Theme.accent)
                Text("One-time download — afterwards this model runs fully on-device (CPU).")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface)
        } else if session.isLocalModel, !DeviceSupport.supportsLocalMLX {
            // A local-model session on a device whose GPU can't run
            // MLX (created elsewhere / restored): warn instead of
            // letting the engine attempt a load that would crash.
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                Text("MLX on-device models need an iPhone 12 or newer (A14+). Start a new session with a cloud model or the llama.cpp (CPU) model on this device.")
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface)
        }
    }

    private var percent: Int {
        Int((store.loadFraction ?? 0) * 100)
    }
}

private struct NoRepoBanner: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
            Text("No repository attached — file and git tools will fail until one is.")
                .font(Theme.Font.subhead)
        }
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
    }
}

private struct TurnRow: View {
    let turn: ChatTurn

    var body: some View {
        switch turn {
        case .user(let t):
            UserBubble(text: t.text, attachments: t.attachments, createdAt: t.createdAt)
        case .assistant(let t):
            AssistantTurnView(turn: t)
        }
    }
}

private struct UserBubble: View {
    let text: String
    let attachments: [ChatAttachment]
    let createdAt: Date

    private var imageAttachments: [ChatAttachment] {
        attachments.filter { $0.kind == .image }
    }

    private var textFileAttachments: [ChatAttachment] {
        attachments.filter { $0.kind == .textFile }
    }

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .leading, spacing: 8) {
                if !imageAttachments.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(imageAttachments) { attachment in
                            if let uiImage = UIImage(contentsOfFile: AgentEngine.attachmentsDirectory.appendingPathComponent(attachment.fileName).path) {
                                Image(uiImage: uiImage)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 84, height: 84)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                }
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(text)
                        .font(Theme.Font.body)
                        .foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                }
                if !textFileAttachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(textFileAttachments) { attachment in
                            Label(attachment.fileName, systemImage: "doc.text")
                                .font(Theme.Font.caption)
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Theme.surfaceRaised, in: Capsule())
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(alignment: .bottomTrailing) {
                Text(createdAt, style: .time)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .offset(y: 14)
            }
            .padding(.bottom, 12)
        }
    }
}

private struct AssistantTurnView: View {
    let turn: ChatTurn.AssistantTurn

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // Timeline rail: a hairline running down behind the avatars.
            VStack(spacing: 0) {
                ThinkingLogo(isThinking: !turn.isFinished)
                Rectangle()
                    .fill(Theme.separator)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 26)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Relaxion")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                    Text(turn.createdAt, style: .time)
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.textTertiary)
                }

                if turn.parts.isEmpty && !turn.isFinished {
                    TypingDots()
                }
                ForEach(turn.parts) { part in
                    PartView(part: part)
                }
                if let error = turn.error {
                    SystemNote(text: error, tint: Theme.danger)
                }
            }
            Spacer(minLength: 24)
        }
    }
}

/// The Relaxion mark. Idle: a quiet gray tile. While a turn is
/// thinking/working: a bright arc sweeps around it (TimelineView —
/// no state to reset when it stops) and the mark pulses. Honors
/// Reduce Motion by holding still.
private struct ThinkingLogo: View {
    let isThinking: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isThinking ? Theme.accentFill : Theme.surfaceRaised)

            if isThinking {
                if reduceMotion {
                    ring(degrees: 0)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                        let elapsed = context.date.timeIntervalSinceReferenceDate
                        let angle = (elapsed.truncatingRemainder(dividingBy: 1.4) / 1.4) * 360
                        ring(degrees: angle)
                    }
                }
            }

            Text("R")
                .font(.system(size: 12, weight: .heavy))
                .foregroundStyle(isThinking ? Theme.onAccent : Theme.textSecondary)
                .modifier(PulseModifier(active: isThinking && !reduceMotion))
        }
        .frame(width: 26, height: 26)
        .transition(.opacity)
    }

    private func ring(degrees: Double) -> some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .trim(from: 0, to: 0.32)
            .stroke(
                AngularGradient(colors: [.white, .white.opacity(0.15), .clear], center: .center),
                style: StrokeStyle(lineWidth: 2, lineCap: .round)
            )
            .rotationEffect(.degrees(degrees))
            .padding(-1.5)
    }
}

/// Gentle scale/opacity pulse while active (phaseAnimator loops on
/// its own; the modifier is only applied during thinking turns).
private struct PulseModifier: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.phaseAnimator([0.0, 1.0]) { view, phase in
                view.scaleEffect(phase == 0 ? 1.0 : 1.12)
                    .opacity(phase == 0 ? 1.0 : 0.75)
            } animation: { _ in
                .easeInOut(duration: 0.55)
            }
        } else {
            content
        }
    }
}

private struct PartView: View {
    let part: TurnPart

    var body: some View {
        switch part {
        case .text(let text):
            if !text.isEmpty {
                Text(text)
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
            }
        case .thinking(let text):
            if !text.isEmpty {
                ThinkingPartView(text: text)
            }
        case .toolCall(let call):
            ToolCallView(call: call)
        }
    }
}

/// The thinking-mode research/plan block: muted, collapsible when long.
private struct ThinkingPartView: View {
    let text: String
    @State private var expanded = false

    private var isLong: Bool { text.count > 280 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Thinking", systemImage: "brain")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)

            Text(text)
                .font(Theme.Font.subhead)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(expanded ? nil : 4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            if isLong {
                Button(expanded ? "Show less" : "Show more") {
                    withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() }
                }
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textPrimary)
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.separator, lineWidth: 1))
    }
}

private struct ToolCallView: View {
    let call: TurnPart.ToolCall

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                icon
                Text(call.name)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                if call.status == .running {
                    ProgressView().scaleEffect(0.6)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if let summary = call.resultSummary, !summary.isEmpty {
                Divider().overlay(Theme.separator)
                Text(summary)
                    .font(Theme.Font.mono)
                    .foregroundStyle(Theme.textPrimary.opacity(0.85))
                    .lineLimit(8)
                    .padding(12)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.separator, lineWidth: 1))
    }

    private var icon: some View {
        Group {
            switch call.status {
            case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.danger)
            case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            case .running: Image(systemName: "bolt.fill").foregroundStyle(Theme.accent)
            }
        }
        .font(.system(size: 12))
    }
}

private struct SystemNote: View {
    let text: String
    let tint: Color
    var body: some View {
        Text(text)
            .font(Theme.Font.caption)
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(tint.opacity(0.1), in: Capsule())
    }
}

private struct TypingDots: View {
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { _ in
                Circle().fill(Theme.textTertiary).frame(width: 5, height: 5)
            }
        }
        .frame(height: 20)
    }
}

private struct Composer: View {
    @Binding var text: String
    let isBusy: Bool
    let canSend: Bool
    let thinkingMode: Bool
    let attachments: [ChatViewModel.PendingAttachment]
    var isFocused: FocusState<Bool>.Binding
    let onToggleThinking: () -> Void
    let onRemoveAttachment: (UUID) -> Void
    let onAttachPhoto: () -> Void
    let onAttachTextFile: () -> Void
    let onSend: () -> Void
    let onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { attachment in
                            AttachmentChip(
                                attachment: attachment,
                                onRemove: { onRemoveAttachment(attachment.id) }
                            )
                            .transition(.scale.combined(with: .opacity))
                        }
                    }
                }
                .animation(.spring(duration: 0.3), value: attachments.count)
            }

            HStack(alignment: .bottom, spacing: 9) {
                Button(action: onToggleThinking) {
                    Image(systemName: thinkingMode ? "brain.fill" : "brain")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(thinkingMode ? Theme.onAccent : Theme.textSecondary)
                        .frame(width: 34, height: 34)
                        .background(thinkingMode ? Theme.accentFill : Theme.surfaceRaised, in: Circle())
                }
                .disabled(isBusy)
                .opacity(isBusy ? 0.4 : 1)
                .accessibilityLabel("Thinking mode")
                .animation(.easeOut(duration: 0.2), value: thinkingMode)

                Menu {
                    Button { onAttachPhoto() } label: {
                        Label("Photo Library", systemImage: "photo.on.rectangle")
                    }
                    Button { onAttachTextFile() } label: {
                        Label("Attach Text File", systemImage: "doc.text")
                    }
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 34, height: 34)
                        .background(Theme.surfaceRaised, in: Circle())
                }
                .disabled(isBusy)
                .opacity(isBusy ? 0.4 : 1)

                TextField("Message Relaxion…", text: $text, axis: .vertical)
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1...6)
                    .focused(isFocused)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 18))

                Button(action: isBusy ? onStop : onSend) {
                    Image(systemName: isBusy ? "stop.fill" : "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(isBusy ? Theme.textPrimary : Theme.onAccent)
                        .frame(width: 34, height: 34)
                        .background(isBusy ? Theme.surfaceRaised : Theme.accentFill, in: Circle())
                }
                .disabled(!isBusy && !canSend)
                .opacity(!isBusy && !canSend ? 0.45 : 1)
                .animation(.easeOut(duration: 0.2), value: canSend)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(Theme.background)
        .overlay(alignment: .top) {
            Divider().overlay(Theme.separator)
        }
    }
}

/// One queued attachment in the composer: photo thumbnail or a
/// text-file chip, with a remove button.
private struct AttachmentChip: View {
    let attachment: ChatViewModel.PendingAttachment
    let onRemove: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            switch attachment {
            case .image(_, _, let thumbnail):
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            case .textFile(_, let name, _):
                Label(name, systemImage: "doc.text")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: 160, alignment: .leading)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10))
            }

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textPrimary)
                    .background(Circle().fill(Theme.background))
            }
            .offset(x: 6, y: -6)
        }
        .padding(.top, 4)
        .padding(.trailing, 4)
    }
}
