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

/// Routes between onboarding and the main app depending on whether an
/// OpenCode account is connected. There is no "pair with a computer" step
/// anywhere — Relaxion talks to OpenCode Zen and GitHub directly from the
/// phone, so the only thing gating entry is having an OpenCode API key.
struct RootView: View {
    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        Group {
            if environment.credentials.isReady {
                SessionListView()
            } else {
                ConnectView()
            }
        }
        .animation(.default, value: environment.credentials.isReady)
    }
}
