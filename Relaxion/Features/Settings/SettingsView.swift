import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var showDisconnectConfirm = false

    var body: some View {
        NavigationStack {
            List {
                if let connection = environment.connection.connection {
                    Section("Server") {
                        LabeledRow(label: "Address", value: connection.baseURL.absoluteString)
                        LabeledRow(label: "Name", value: connection.label)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        showDisconnectConfirm = true
                    } label: {
                        Text("Disconnect")
                    }
                }

                Section {
                    LabeledRow(label: "Version", value: "0.1.0")
                    Link(destination: URL(string: "https://github.com/Classity-Real/Relaxion")!) {
                        Text("Source on GitHub")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Disconnect from this server?", isPresented: $showDisconnectConfirm, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) {
                    environment.disconnect()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

private struct LabeledRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack {
            Text(label).foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
