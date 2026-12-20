import Photos
import SwiftUI

/// The lab: a contact sheet of recent photos. Ticked ones are shown in the loaded
/// film; one button develops them all in place. Nothing is ticked until the user ticks it.
struct LabView: View {
    @EnvironmentObject private var lab: Lab
    /// Set when the lab is shown over the camera. Gives the masthead a way back.
    var onClose: (() -> Void)?
    @State private var viewing: String?
    /// The camera opened the lab straight onto one photo, so Done there goes back to the camera.
    @State private var fromCamera: Bool
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    /// - Parameter start: A photo to show big right away, in front of the contact sheet.
    init(onClose: (() -> Void)? = nil, start: String? = nil) {
        self.onClose = onClose
        _viewing = State(initialValue: start)
        _fromCamera = State(initialValue: start != nil)
    }

    var body: some View {
        ZStack {
            sheet
                .accessibilityHidden(viewing != nil)
            if let viewing {
                PhotoViewer(start: viewing, onDone: closeViewer, onAll: fromCamera ? showSheet : nil)
                    .transition(.move(edge: .bottom))
                    .zIndex(1)
            }
        }
        .animation(.easeOut(duration: 0.25), value: viewing)
    }

    /// Done on a photo: back to where it was opened from.
    private func closeViewer() {
        if fromCamera, let onClose {
            onClose()
        } else {
            viewing = nil
        }
    }

    /// All photos, on a photo the camera opened: on to the contact sheet.
    private func showSheet() {
        fromCamera = false
        viewing = nil
    }

    private var sheet: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Masthead(onClose: onClose)
                if lab.days.isEmpty {
                    Text("No photos here yet. Take a few, then come back.")
                        .font(.callout)
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 16)
                        .padding(.top, 24)
                }
                ForEach(lab.days) { day in
                    DayHeader(day: day)
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(day.assets, id: \.localIdentifier) { asset in
                            FrameCell(asset: asset) {
                                viewing = asset.localIdentifier
                            }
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
                Text(onClose == nil ? "Negative" : "Your photos")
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
        if count == 0 { return "Tick photos to develop them in \(lab.look.name)." }
        return "\(count) \(count == 1 ? "photo" : "photos") ticked for \(lab.look.name)."
    }
}

private struct DayHeader: View {
    @EnvironmentObject private var lab: Lab
    let day: Day

    var body: some View {
        let anySelected = day.assets.contains(where: lab.isSelected)
        let anyWaiting = day.assets.contains { !lab.isDeveloped($0) }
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
            // Tick all leaves developed photos alone, so a day with nothing else has no use for it.
            if anySelected || anyWaiting {
                Button(anySelected ? "Untick all" : "Tick all") {
                    lab.set(day, selected: !anySelected)
                }
                .font(.footnote.weight(.medium))
                .disabled(lab.isBusy)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 22)
        .padding(.bottom, 8)
    }

    private var title: String {
        dayTitle(day.id)
    }
}

/// "Today", "Yesterday", or a short date.
private func dayTitle(_ date: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(date) { return "Today" }
    if calendar.isDateInYesterday(date) { return "Yesterday" }
    let sameYear = calendar.isDate(date, equalTo: Date(), toGranularity: .year)
    return date.formatted(sameYear
        ? .dateTime.weekday(.abbreviated).day().month(.abbreviated)
        : .dateTime.day().month(.abbreviated).year())
}

/// One frame on the contact sheet. Tap to look at it; tap its circle to tick it.
/// Ticked frames show in the loaded film, the rest as they are in the library.
private struct FrameCell: View {
    @EnvironmentObject private var lab: Lab
    let asset: PHAsset
    let open: () -> Void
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
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .overlay(alignment: .bottomLeading) {
                if let developed, !selected {
                    Text(developed.name)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Theme.bg.opacity(0.72), in: Capsule())
                        .padding(5)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if developed == nil || selected {
                    Button {
                        lab.toggle(asset)
                    } label: {
                        Tick(on: selected)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(lab.isBusy)
                    .accessibilityIdentifier(selected ? "ticked" : "unticked")
                    .accessibilityLabel(selected ? "Ticked. Will be developed." : "Not ticked")
                }
            }
            .task(id: key(selected: selected, developed: developed != nil)) {
                image = await Thumbs.shared.image(
                    for: asset, side: 360,
                    look: selected ? lab.look : nil,
                    fromOriginal: selected && developed != nil)
            }
    }

    private func key(selected: Bool, developed: Bool) -> String {
        let stamp = asset.modificationDate?.timeIntervalSinceReferenceDate ?? 0
        return "\(selected ? lab.lookID : "-")|\(developed)|\(stamp)"
    }
}

/// The round tick mark in a frame's corner.
private struct Tick: View {
    let on: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(on ? Theme.accent : Color.black.opacity(0.28))
            Circle()
                .strokeBorder(.white.opacity(on ? 0 : 0.85), lineWidth: 1.5)
            if on {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.accentInk)
            }
        }
        .frame(width: 22, height: 22)
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

// MARK: The dock

private struct Dock: View {
    @EnvironmentObject private var lab: Lab

    var body: some View {
        VStack(spacing: 12) {
            StatusLine()
                .padding(.horizontal, 14)
            // Four and a half films fit, so the row shows there are more to the side.
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Look.all) { look in
                            FilmChip(look: look)
                                .containerRelativeFrame(.horizontal, count: 9, span: 2, spacing: 8)
                                .id(look.id)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, 14, for: .scrollContent)
                .onAppear { proxy.scrollTo(lab.lookID, anchor: .center) }
                .onChange(of: lab.lookID) { _, id in
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
            DevelopButton()
                .padding(.horizontal, 14)
        }
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}

struct StatusLine: View {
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
        var text = "\(count) \(count == 1 ? "photo" : "photos") developed in \(look)."
        if missed > 0 { text += " \(missed) could not be read." }
        return text
    }
}

/// A film, shown on one of the user's own photos.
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
                    .font(.system(size: 13, weight: .semibold, design: .serif))
                    .foregroundStyle(loaded ? Theme.accent : Theme.muted)
            }
        }
        .buttonStyle(.plain)
        .disabled(lab.isBusy)
        .accessibilityIdentifier("chip-\(look.id)")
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
                Text(count == 0 ? "Nothing ticked" : "Develop \(count) \(count == 1 ? "photo" : "photos")")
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
