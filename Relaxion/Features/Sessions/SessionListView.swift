import SwiftUI

struct SessionListView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var showSettings = false
    @State private var showNewSession = false
    @State private var navigationPath: [AgentSession] = []
    @State private var renameTarget: AgentSession?
    @State private var renameDraft = ""
    @State private var showRename = false

    var body: some View {
        NavigationStack(path: $navigationPath) {
            VStack(alignment: .leading, spacing: 0) {
                header
                List {
                    ForEach(environment.sessions.sessions) { session in
                        NavigationLink(value: session) {
                            SessionRow(session: session)
                        }
                        .listRowBackground(Theme.background)
                        .listRowSeparatorTint(Theme.separator)
                        .contextMenu {
                            Button { beginRename(session) } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                environment.sessions.delete(session)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button {
                                beginRename(session)
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            .tint(Theme.surfaceRaised)
                            Button(role: .destructive) {
                                environment.sessions.delete(session)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(Theme.surfaceRaised)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            .background(Theme.background)
            .navigationTitle("")
            .navigationDestination(for: AgentSession.self) { session in
                ChatView(viewModel: ChatViewModel(session: session, environment: environment))
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNewSession = true } label: { Image(systemName: "square.and.pencil") }
                }
            }
            .overlay {
                if environment.sessions.sessions.isEmpty { emptyState }
            }
            .alert("Rename Session", isPresented: $showRename) {
                TextField("Title", text: $renameDraft)
                Button("Cancel", role: .cancel) {}
                Button("Rename") {
                    if let renameTarget {
                        environment.sessions.rename(renameTarget, title: renameDraft)
                    }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showNewSession) {
                NewSessionSheet { session in
                    showNewSession = false
                    navigationPath.append(session)
                }
            }
        }
    }

    /// Code-font wordmark — the home screen's title treatment
    /// (replaces the plain navigation title).
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("RELAXION")
                .font(.system(size: 26, weight: .heavy, design: .monospaced))
                .tracking(3)
                .foregroundStyle(Theme.textPrimary)
            Text("ON-DEVICE CODING AGENT")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .tracking(2)
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 14)
    }

    private func beginRename(_ session: AgentSession) {
        renameTarget = session
        renameDraft = session.title
        showRename = true
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 34))
                .foregroundStyle(Theme.textTertiary)
            Text("No sessions yet")
                .font(Theme.Font.title)
                .foregroundStyle(Theme.textPrimary)
            Text("Tap the pencil to start one.")
                .font(Theme.Font.body)
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

private struct SessionRow: View {
    let session: AgentSession

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(session.isBusy ? Theme.accentFill : Theme.surfaceRaised)
                    .frame(width: 36, height: 36)
                if session.isBusy {
                    ProgressView().tint(Theme.onAccent).scaleEffect(0.7)
                } else {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(session.displayTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text("\(session.repo?.fullName ?? "No repository attached") · \(session.displayModelName)")
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }
}
