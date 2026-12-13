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
                // The camera is the front door. Where there isn't one, the lab is.
                if Camera.isSupported {
                    CameraView()
                } else {
                    LabView()
                }
            case .notDetermined:
                WelcomeView()
            default:
                DeniedView()
            }
        }
        .background(Theme.bg.ignoresSafeArea())
    }
}
