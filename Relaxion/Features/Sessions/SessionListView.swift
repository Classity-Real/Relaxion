import SwiftUI

struct SessionListView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var showSettings = false
    @State private var showNewSession = false
    @State private var navigationPath: [AgentSession] = []

    var body: some View {
        NavigationStack(path: $navigationPath) {
            List {
                ForEach(environment.sessions.sessions) { session in
                    NavigationLink(value: session) {
                        SessionRow(session: session)
                    }
                    .listRowBackground(Theme.background)
                    .listRowSeparatorTint(Theme.separator)
                    .swipeActions(edge: .trailing) {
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
            .background(Theme.background)
            .navigationTitle("Sessions")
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
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showNewSession) {
                NewSessionSheet { session in
                    showNewSession = false
                    navigationPath.append(session)
                }
            }
        }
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
