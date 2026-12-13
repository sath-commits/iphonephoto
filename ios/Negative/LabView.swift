import Photos
import SwiftUI

/// The whole app: a contact sheet of recent photos, the films, and one button.
struct LabView: View {
    @EnvironmentObject private var lab: Lab
    /// Set when the lab is shown over the camera. Gives the masthead a way back.
    var onClose: (() -> Void)?
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Masthead(onClose: onClose)
                if lab.days.isEmpty {
                    Text("No photos here yet. Take some with your camera, then come back.")
                        .font(.callout)
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 16)
                        .padding(.top, 24)
                }
                ForEach(lab.days) { day in
                    DayHeader(day: day)
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(day.assets, id: \.localIdentifier) { asset in
                            FrameCell(asset: asset)
                        }
                    }
                }
                if lab.hasMore {
                    Button("Show earlier photos") { lab.loadMore() }
                        .font(.callout.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 22)
                }
            }
            .padding(.bottom, 12)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { Dock() }
        .background(Theme.bg.ignoresSafeArea())
    }
}

private struct Masthead: View {
    @EnvironmentObject private var lab: Lab
    let onClose: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(onClose == nil ? "Negative" : "The lab")
                    .font(Theme.display(30).italic())
                    .foregroundStyle(Theme.text)
                Spacer()
                if let onClose {
                    Button("Camera", systemImage: "camera", action: onClose)
                        .font(.callout.weight(.medium))
                        .accessibilityIdentifier("backToCamera")
                }
            }
            Text(summary)
                .font(.callout)
                .foregroundStyle(Theme.muted)
                .accessibilityIdentifier("summary")
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private var summary: String {
        let count = lab.selectedCount
        if count == 0 { return "Nothing new since last time. Tap any photo to develop it." }
        return "\(count) \(count == 1 ? "photo" : "photos") ready for \(lab.look.name). Tap one to leave it out."
    }
}

private struct DayHeader: View {
    @EnvironmentObject private var lab: Lab
    let day: Day

    var body: some View {
        let anySelected = day.assets.contains(where: lab.isSelected)
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .textCase(.uppercase)
                .kerning(0.6)
                .foregroundStyle(Theme.text)
            Text("\(day.assets.count)")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
            Spacer()
            Button(anySelected ? "Skip all" : "Select all") {
                lab.set(day, selected: !anySelected)
            }
            .font(.footnote.weight(.medium))
            .disabled(lab.isBusy)
        }
        .padding(.horizontal, 16)
        .padding(.top, 22)
        .padding(.bottom, 8)
    }

    private var title: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day.id) { return "Today" }
        if calendar.isDateInYesterday(day.id) { return "Yesterday" }
        let sameYear = calendar.isDate(day.id, equalTo: Date(), toGranularity: .year)
        return day.id.formatted(sameYear
            ? .dateTime.weekday(.abbreviated).day().month(.abbreviated)
            : .dateTime.day().month(.abbreviated).year())
    }
}

/// One frame on the contact sheet. Selected frames show in the loaded film,
/// the rest show as they are in the library, dimmed.
private struct FrameCell: View {
    @EnvironmentObject private var lab: Lab
    let asset: PHAsset
    @State private var image: UIImage?

    var body: some View {
        let selected = lab.isSelected(asset)
        let developed = lab.developedLook(asset)
        Theme.panel
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .opacity(selected || developed != nil ? 1 : 0.42)
            .overlay(alignment: .topTrailing) {
                if selected {
                    Circle()
                        .fill(Theme.accent)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Theme.bg.opacity(0.7), lineWidth: 2))
                        .padding(7)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let developed, !selected {
                    Text(developed.name)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Theme.bg.opacity(0.72), in: Capsule())
                        .padding(5)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { lab.toggle(asset) }
            .contextMenu {
                Button(selected ? "Leave this one out" : "Develop this one too") { lab.toggle(asset) }
                if developed != nil {
                    Button("Back to original", role: .destructive) { lab.backToOriginal(asset) }
                }
            } preview: {
                FramePreview(asset: asset, look: selected ? lab.look : nil, fromOriginal: selected && developed != nil)
            }
            .task(id: key(selected: selected, developed: developed != nil)) {
                image = await Thumbs.shared.image(
                    for: asset, side: 360,
                    look: selected ? lab.look : nil,
                    fromOriginal: selected && developed != nil)
            }
            .accessibilityElement()
            .accessibilityLabel(selected ? "Photo, will be developed" : "Photo")
            .accessibilityAddTraits(.isButton)
    }

    private func key(selected: Bool, developed: Bool) -> String {
        let stamp = asset.modificationDate?.timeIntervalSinceReferenceDate ?? 0
        return "\(selected ? lab.lookID : "-")|\(developed)|\(stamp)"
    }
}

private struct FramePreview: View {
    let asset: PHAsset
    let look: Look?
    let fromOriginal: Bool
    @State private var image: UIImage?

    var body: some View {
        let ratio = CGFloat(max(asset.pixelWidth, 1)) / CGFloat(max(asset.pixelHeight, 1))
        Theme.panel
            .aspectRatio(ratio, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                }
            }
            .frame(width: 340)
            .task {
                image = await Thumbs.shared.image(for: asset, side: 1100, look: look, fromOriginal: fromOriginal)
            }
    }
}

// MARK: The dock

private struct Dock: View {
    @EnvironmentObject private var lab: Lab

    var body: some View {
        VStack(spacing: 12) {
            StatusLine()
            HStack(spacing: 8) {
                ForEach(Look.all) { look in
                    FilmChip(look: look)
                }
            }
            DevelopButton()
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}

private struct StatusLine: View {
    @EnvironmentObject private var lab: Lab

    var body: some View {
        switch lab.phase {
        case .finished(let count, let missed, let look):
            HStack {
                Text(finishedText(count, missed, look))
                    .font(.footnote)
                    .foregroundStyle(Theme.text)
                    .accessibilityIdentifier("doneText")
                Spacer()
                if lab.canUndo {
                    Button("Undo") { lab.undo() }
                        .font(.footnote.weight(.semibold))
                        .accessibilityIdentifier("undoButton")
                }
            }
        case .failed(let message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("failedText")
        default:
            EmptyView()
        }
    }

    private func finishedText(_ count: Int, _ missed: Int, _ look: String) -> String {
        var text = "\(count) \(count == 1 ? "photo" : "photos") developed in \(look). They're in your library."
        if missed > 0 { text += " \(missed) could not be read." }
        return text
    }
}

private struct FilmChip: View {
    @EnvironmentObject private var lab: Lab
    let look: Look
    @State private var image: UIImage?

    var body: some View {
        let loaded = lab.lookID == look.id
        Button {
            lab.lookID = look.id
        } label: {
            VStack(spacing: 6) {
                Theme.raise
                    .aspectRatio(1.5, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(loaded ? Theme.accent : .clear, lineWidth: 2)
                    }
                Text(look.name)
                    .font(.caption.weight(loaded ? .semibold : .regular))
                    .foregroundStyle(loaded ? Theme.text : Theme.muted)
            }
        }
        .buttonStyle(.plain)
        .disabled(lab.isBusy)
        .accessibilityIdentifier("film-\(look.id)")
        .accessibilityLabel("\(look.name). \(look.blurb)")
        .accessibilityAddTraits(loaded ? .isSelected : [])
        .task(id: sampleKey) {
            guard let sample = lab.sample else {
                image = nil
                return
            }
            image = await Thumbs.shared.image(for: sample, side: 240, look: look, fromOriginal: lab.isDeveloped(sample))
        }
    }

    private var sampleKey: String {
        guard let sample = lab.sample else { return "-" }
        return "\(sample.localIdentifier)|\(sample.modificationDate?.timeIntervalSinceReferenceDate ?? 0)"
    }
}

private struct DevelopButton: View {
    @EnvironmentObject private var lab: Lab

    var body: some View {
        switch lab.phase {
        case .developing(let done, let total):
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Developing \(min(done + 1, total)) of \(total)")
                        .font(.footnote)
                        .foregroundStyle(Theme.text)
                    ProgressView(value: Double(done), total: Double(max(total, 1)))
                        .tint(Theme.accent)
                }
                Button("Stop") { lab.stop() }
                    .font(.footnote.weight(.semibold))
            }
            .frame(height: 50)
        case .saving:
            Text("Photos will ask if Negative can change these. Say yes to finish.")
                .font(.footnote)
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        default:
            let count = lab.selectedCount
            Button {
                lab.develop()
            } label: {
                Text(count == 0 ? "Nothing to develop" : "Develop \(count) \(count == 1 ? "photo" : "photos")")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(count == 0 ? Theme.muted : Theme.accentInk)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(count == 0 ? Theme.raise : Theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(count == 0 || lab.isBusy)
            .accessibilityIdentifier("developButton")
        }
    }
}
