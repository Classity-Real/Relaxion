import SwiftUI

/// Relaxion is dark-mode only and iPhone-only by design (see project.yml:
/// `UIUserInterfaceStyle: Dark`, `TARGETED_DEVICE_FAMILY: 1`). The
/// `.preferredColorScheme(.dark)` below is a belt-and-suspenders fallback —
/// it forces dark appearance even if a future refactor renders this root
/// view inside a context that ignores the Info.plist key (e.g. a widget
/// extension or a SwiftUI preview).
@main
struct RelaxionApp: App {

    @StateObject private var environment = AppEnvironment()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(environment)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

/// Routes between the pairing flow and the main app depending on whether we
/// already hold a server connection + token.
struct RootView: View {
    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        Group {
            if environment.connection.isConnected {
                SessionListView()
            } else {
                PairingView()
            }
        }
        .animation(.default, value: environment.connection.isConnected)
    }
}
