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

/// There is no onboarding gate: Relaxion talks to OpenCode Zen directly
/// from the phone using the same anonymous "public" credential opencode's
/// own CLI falls back to for free models, so it's usable immediately with
/// no sign-in and no "pair with a computer" step. Signing in with a real
/// OpenCode account (for paid models) and connecting GitHub (to edit real
/// repos) are both optional, from Settings.
struct RootView: View {
    var body: some View {
        SessionListView()
    }
}
