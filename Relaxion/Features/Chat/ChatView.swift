import SwiftUI

struct ChatView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var viewModel: ChatViewModel
    @FocusState private var composerFocused: Bool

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
                        }
                    }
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
                isFocused: $composerFocused,
                onSend: { viewModel.send() },
                onStop: { viewModel.stop() }
            )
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
            UserBubble(text: t.text)
        case .assistant(let t):
            AssistantTurnView(turn: t)
        }
    }
}

private struct UserBubble: View {
    let text: String
    var body: some View {
        HStack {
            Spacer(minLength: 48)
            Text(text)
                .font(Theme.Font.body)
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

private struct AssistantTurnView: View {
    let turn: ChatTurn.AssistantTurn

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AgentAvatar()
            VStack(alignment: .leading, spacing: 10) {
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

private struct AgentAvatar: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Theme.accentFill)
            .frame(width: 26, height: 26)
            .overlay {
                Text("R")
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(.white)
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
        case .toolCall(let call):
            ToolCallView(call: call)
        }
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
    var isFocused: FocusState<Bool>.Binding
    let onSend: () -> Void
    let onStop: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 9) {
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
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(isBusy ? Theme.danger : Theme.accentFill, in: Circle())
            }
            .disabled(!isBusy && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(!isBusy && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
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
