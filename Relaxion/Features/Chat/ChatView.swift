import SwiftUI

struct ChatView: View {
    @StateObject private var viewModel: ChatViewModel
    @FocusState private var composerFocused: Bool

    init(viewModel: ChatViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(viewModel.messages) { message in
                            MessageRow(message: message)
                                .id(message.id)
                        }
                        if viewModel.isAgentBusy {
                            TypingIndicator()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 18)
                }
                .onChange(of: viewModel.messages.count) { _, _ in
                    guard let last = viewModel.messages.last else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }

            Composer(
                text: $viewModel.draft,
                isBusy: viewModel.isAgentBusy,
                isFocused: $composerFocused,
                onSend: { Task { await viewModel.send() } },
                onStop: { Task { await viewModel.interrupt() } }
            )
        }
        .background(Theme.background)
        .navigationTitle(viewModel.session.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { viewModel.onAppear() }
        .onDisappear { viewModel.onDisappear() }
        .alert("Something went wrong", isPresented: .constant(viewModel.errorMessage != nil)) {
            Button("OK") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }
}

private struct MessageRow: View {
    let message: SessionMessage

    var body: some View {
        switch message {
        case .user(let m):
            UserBubble(text: m.text)
        case .assistant(let m):
            AssistantTurn(message: m)
        case .idle(let m):
            if let error = m.error {
                SystemNote(text: error.message, tint: Theme.danger)
            }
        case .compaction(_, let summary):
            if let summary {
                SystemNote(text: "Compacted: \(summary)", tint: Theme.textTertiary)
            }
        case .other:
            EmptyView()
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

private struct AssistantTurn: View {
    let message: SessionMessage.Assistant

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AgentAvatar()
            VStack(alignment: .leading, spacing: 10) {
                ForEach(message.content) { part in
                    PartView(part: part)
                }
                if let error = message.error {
                    SystemNote(text: error.message, tint: Theme.danger)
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
    let part: AssistantPart

    var body: some View {
        switch part {
        case .text(let text):
            if !text.isEmpty {
                Text(text)
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
            }
        case .reasoning(let text):
            if !text.isEmpty {
                Text(text)
                    .font(.system(size: 13, weight: .regular).italic())
                    .foregroundStyle(Theme.textTertiary)
            }
        case .tool(let call):
            ToolCallView(call: call)
        }
    }
}

private struct ToolCallView: View {
    let call: AssistantPart.ToolCall

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                icon
                Text(call.name)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                if call.state.isInFlight {
                    ProgressView().scaleEffect(0.6)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if let detail {
                Divider().overlay(Theme.separator)
                Text(detail)
                    .font(Theme.Font.mono)
                    .foregroundStyle(Theme.textPrimary.opacity(0.85))
                    .lineLimit(6)
                    .padding(12)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.separator, lineWidth: 1))
    }

    private var icon: some View {
        Group {
            switch call.state {
            case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.danger)
            case .completed: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            case .running, .streaming: Image(systemName: "bolt.fill").foregroundStyle(Theme.accent)
            }
        }
        .font(.system(size: 12))
    }

    private var detail: String? {
        switch call.state {
        case .completed(let input, let summary):
            return summary ?? input.values.compactMap { $0.displayString }.first
        case .failed(_, let error):
            return error.message
        case .running(let input):
            return input.values.compactMap { $0.displayString }.first
        case .streaming:
            return nil
        }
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

private struct TypingIndicator: View {
    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar()
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(Theme.textTertiary).frame(width: 5, height: 5)
                }
            }
        }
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
            TextField("Message opencode…", text: $text, axis: .vertical)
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
