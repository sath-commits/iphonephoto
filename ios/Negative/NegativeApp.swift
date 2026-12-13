import SwiftUI

@main
struct NegativeApp: App {
    @StateObject private var lab = Lab()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(lab)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

/// Picks the screen for the current photo-library permission.
struct RootView: View {
    @EnvironmentObject private var lab: Lab

    var body: some View {
        Group {
            switch lab.access {
            case .authorized, .limited:
                LabView()
            case .notDetermined:
                WelcomeView()
            default:
                DeniedView()
            }
        }
        .background(Theme.bg.ignoresSafeArea())
    }
}
