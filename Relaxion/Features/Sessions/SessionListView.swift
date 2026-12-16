import SwiftUI

struct SessionListView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var viewModel: SessionListViewModel
    @State private var navigationPath: [Session] = []
    @State private var showSettings = false

    init() {
        // `environment` isn't available until the view is inserted into
        // the hierarchy, but `OpenCodeService` only needs the persisted
        // connection, which `RootView` has already guaranteed exists
        // before showing this screen — so we read it once here via a
        // throwaway environment object lookup isn't possible in `init`,
        // hence the `onAppear`-driven rebuild below instead.
        _viewModel = StateObject(wrappedValue: SessionListViewModel(service: OpenCodeService(connection: .placeholder)))
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            List {
                ForEach(viewModel.sessions) { session in
                    NavigationLink(value: session) {
                        SessionRow(session: session)
                    }
                    .listRowBackground(Theme.background)
                    .listRowSeparatorTint(Theme.separator)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { await viewModel.delete(session) }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Sessions")
            .navigationDestination(for: Session.self) { session in
                if let connection = environment.connection.connection {
                    ChatView(viewModel: ChatViewModel(session: session, connection: connection))
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            if let created = await viewModel.createSession() {
                                navigationPath.append(created)
                            }
                        }
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                }
            }
            .overlay {
                if viewModel.sessions.isEmpty && !viewModel.isLoading {
                    emptyState
                }
            }
            .refreshable { await viewModel.load() }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .alert("Something went wrong", isPresented: .constant(viewModel.errorMessage != nil)) {
                Button("OK") { viewModel.errorMessage = nil }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
        .task {
            // Rebuild with the real connection once the environment is
            // available (see note in `init`), then load.
            if let connection = environment.connection.connection {
                await rebind(connection: connection)
            }
        }
    }

    @MainActor
    private func rebind(connection: ServerConnection) async {
        viewModel.rebind(service: OpenCodeService(connection: connection))
        await viewModel.load()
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
    let session: Session

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(session.isRunning ? Theme.accentFill : Theme.surfaceRaised)
                    .frame(width: 36, height: 36)
                if session.isRunning {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.7)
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
                Text(RelativeDateFormatter.string(from: session.time.updated))
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }
}

enum RelativeDateFormatter {
    static func string(from unixSeconds: Double) -> String {
        guard unixSeconds > 0 else { return "" }
        let date = Date(timeIntervalSince1970: unixSeconds)
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

private extension ServerConnection {
    /// Satisfies `SessionListViewModel`'s initializer before the real
    /// connection is read from the environment; immediately replaced by
    /// `rebind(connection:)` in `.task`. `RootView` never shows this
    /// screen unless `connection.isConnected` is already true, so the
    /// placeholder client is never actually used to make a request.
    static let placeholder = ServerConnection(baseURL: URL(string: "http://localhost")!, token: "", label: "")
}
