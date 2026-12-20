import Photos
import SwiftUI

/// One photo, big. Swipe for the next. Tap a film to see the photo in it, then
/// Develop. No sliders: the film is the only choice.
struct PhotoViewer: View {
    @EnvironmentObject private var lab: Lab
    private let onDone: () -> Void
    /// Set when the camera opened this photo directly. Leads to the contact sheet.
    private let onAll: (() -> Void)?
    @State private var current: String?
    /// A film tapped here, for the photo on screen. Cleared when the page turns.
    @State private var tried: String?
    @State private var comparing = false
    /// Something was developed or reverted from this screen, so its result belongs here.
    @State private var acted = false

    init(start: String, onDone: @escaping () -> Void, onAll: (() -> Void)? = nil) {
        _current = State(initialValue: start)
        self.onDone = onDone
        self.onAll = onAll
    }

    var body: some View {
        let photos = lab.photos
        let asset = photos.first { $0.localIdentifier == current }
        VStack(spacing: 0) {
            HStack {
                if let onAll {
                    Button("All photos", systemImage: "square.grid.2x2", action: onAll)
                        .font(.callout.weight(.medium))
                        .accessibilityIdentifier("viewerAll")
                } else {
                    Text(asset.flatMap(\.creationDate).map(stamp) ?? "")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                Button("Done", action: onDone)
                    .font(.body.weight(.semibold))
                    .accessibilityIdentifier("viewerDone")
            }
            .padding(.horizontal, 18)
            .frame(height: 48)

            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(photos, id: \.localIdentifier) { photo in
                        let onScreen = photo.localIdentifier == current
                        Page(asset: photo, film: showing(photo, tried: onScreen ? tried : nil), original: onScreen && comparing)
                            .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .scrollIndicators(.hidden)
            .onChange(of: current) { _, _ in
                tried = nil
                comparing = false
                acted = false
            }

            if let asset {
                controls(for: asset)
            }
        }
        // It sits in front of the contact sheet, so it has to cover all of it.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg.ignoresSafeArea())
        .contentShape(Rectangle())
    }

    /// The film a photo is shown in: the one tapped, else the one it was developed
    /// in, else the loaded film as a preview of what Develop would do.
    private func showing(_ asset: PHAsset, tried: String?) -> Look {
        if let tried { return Look.named(tried) }
        return lab.developedLook(asset) ?? lab.look
    }

    @ViewBuilder
    private func controls(for asset: PHAsset) -> some View {
        let developed = lab.developedLook(asset)
        let film = showing(asset, tried: tried)
        let isAsDeveloped = developed?.id == film.id
        VStack(spacing: 10) {
            Text(isAsDeveloped ? "Developed in \(film.name)" : "Preview in \(film.name). \(film.blurb)")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(minHeight: 34)
                .accessibilityIdentifier("viewerState")

            FilmStrip(chosen: film.id, onChoose: { look in
                tried = look.id
            }, testName: "viewerFilm")
            .disabled(lab.isBusy)

            // A batch developed back on the contact sheet is not this photo's news.
            if acted {
                StatusLine()
            }

            HStack(spacing: 10) {
                Text("Hold for original")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(comparing ? Theme.accent : Theme.text)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Theme.raise, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in comparing = true }
                            .onEnded { _ in comparing = false }
                    )
                    .accessibilityAddTraits(.isButton)

                if isAsDeveloped {
                    Button {
                        acted = true
                        lab.backToOriginal(asset)
                    } label: {
                        Text("Back to original")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Theme.raise, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(lab.isBusy)
                    .accessibilityIdentifier("viewerRevert")
                } else {
                    Button {
                        acted = true
                        lab.develop(asset, in: film)
                        tried = nil
                    } label: {
                        Text(lab.isBusy ? "Developing" : "Develop")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Theme.accentInk)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(lab.isBusy)
                    .accessibilityIdentifier("viewerDevelop")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
    }

    private func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }
}

/// One page of the viewer.
private struct Page: View {
    @EnvironmentObject private var lab: Lab
    let asset: PHAsset
    /// The film to show the photo in.
    let film: Look
    /// Show the untouched original instead.
    let original: Bool
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView().tint(Theme.muted)
            }
            if original {
                Text("Original")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.bg.opacity(0.75), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 12)
            }
        }
        .frame(maxHeight: .infinity)
        .task(id: key) {
            let developed = lab.developedLook(asset)
            if original {
                image = await Thumbs.shared.image(for: asset, side: 1500, look: nil, fromOriginal: true, whole: true)
            } else if film.id != developed?.id {
                // A film other than the one it's in: preview it from the untouched original.
                image = await Thumbs.shared.image(for: asset, side: 1500, look: film, fromOriginal: developed != nil, whole: true)
            } else {
                image = await Thumbs.shared.image(for: asset, side: 1500, look: nil, fromOriginal: false, whole: true)
            }
        }
    }

    private var key: String {
        let stamp = asset.modificationDate?.timeIntervalSinceReferenceDate ?? 0
        return "\(film.id)|\(original)|\(stamp)|\(asset.hasAdjustments)"
    }
}
