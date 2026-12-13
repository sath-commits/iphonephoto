import SwiftUI

/// First run: says what the app does and asks for the photo library.
struct WelcomeView: View {
    @EnvironmentObject private var lab: Lab

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer()
            Text("Negative")
                .font(Theme.display(22).italic())
                .foregroundStyle(Theme.accent)
            Text("Your photos, developed like 35mm film.")
                .font(Theme.display(36))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Text("Load a film and shoot. Photos land in your library already developed. Photos you took with another camera can be developed too, right where they are.")
                .font(.body)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                Point("No copies and no exporting. Each photo is one photo in your library.")
                Point("The original stays underneath. Revert in Photos, any time.")
                Point("Nothing is uploaded. It all happens on this phone.")
            }
            .padding(.top, 4)
            Spacer()
            Button {
                Task { await lab.requestAccess() }
            } label: {
                Text("Allow photo access")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.accentInk)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("allowAccess")
            Text("Choose Allow Full Access, so Negative can save photos and see the ones you want developed.")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.bg.ignoresSafeArea())
    }
}

private struct Point: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(Theme.accent).frame(width: 6, height: 6).offset(y: -2)
            Text(text)
                .font(.callout)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Shown when photo access was refused. The app can't do anything without it.
struct DeniedView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer()
            Text("Negative needs your photo library.")
                .font(Theme.display(30))
                .foregroundStyle(Theme.text)
            Text("It develops photos in place, so it has to be able to read and change them. Turn on photo access for Negative in Settings.")
                .font(.body)
                .foregroundStyle(Theme.muted)
            Spacer()
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Text("Open Settings")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.accentInk)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.bg.ignoresSafeArea())
    }
}
