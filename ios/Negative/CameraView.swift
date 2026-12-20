import AVFoundation
import AVKit
import SwiftUI

/// The camera screen. Four things to touch: the shutter, the film names, the
/// lenses, and the flip button. Drag on the picture for brighter or darker.
struct CameraView: View {
    @EnvironmentObject private var lab: Lab
    @StateObject private var camera = Camera()
    @Environment(\.scenePhase) private var scenePhase
    @State private var visit: LabVisit?
    @State private var blink = false
    @State private var drag: DragKind?
    @State private var biasAtDragStart: Float = 0
    @State private var focusMark: CGPoint?
    @State private var focusID = 0
    @State private var caption: Look?
    @State private var captionID = 0

    private enum DragKind {
        case exposure, film
    }

    /// One trip to the lab, and the photo to open it on, if any.
    private struct LabVisit: Identifiable {
        let id = UUID()
        let photo: String?
    }

    var body: some View {
        VStack(spacing: 0) {
            viewfinder
                .padding(.top, 6)
            FilmStrip()
                .padding(.top, 6)
            Spacer(minLength: 0)
            bottomBar
            Spacer(minLength: 0)
        }
        .background(Theme.bg.ignoresSafeArea())
        .onAppear {
            camera.onSaved = { id, look in lab.record(id, look: look) }
            camera.load(lab.look)
            camera.start()
        }
        .onDisappear { camera.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, visit == nil { camera.start() } else if phase == .background { camera.stop() }
        }
        .onChange(of: lab.lookID) { _, _ in
            camera.load(lab.look)
            UISelectionFeedbackGenerator().selectionChanged()
            announce(lab.look)
        }
        .onChange(of: camera.shutterCount) { _, _ in
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            blink = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                withAnimation(.easeOut(duration: 0.25)) { blink = false }
            }
        }
        .fullScreenCover(item: $visit, onDismiss: { camera.start() }) { trip in
            LabView(onClose: { visit = nil }, start: trip.photo)
                .environmentObject(lab)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }

    // MARK: Viewfinder

    private var viewfinder: some View {
        GeometryReader { geo in
            ZStack {
                Theme.panel
                switch camera.state {
                case .ready, .starting:
                    FeedView(camera: camera, onShutterButton: shoot)
                case .denied:
                    notice("Negative can't use the camera.", "Turn on Camera for Negative in Settings.")
                case .unavailable:
                    notice("No camera here.", "You can still develop photos from your library.")
                }
                Color.black.opacity(blink ? 0.85 : 0)

                if let focusMark {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Theme.accent, lineWidth: 1.5)
                        .frame(width: 74, height: 74)
                        .position(focusMark)
                        .transition(.opacity.combined(with: .scale(scale: 1.25)))
                        .allowsHitTesting(false)
                }

                // A quiet mark while shots are being made from the sensor's raw data.
                if camera.shootsRaw, camera.state == .ready {
                    Text("RAW")
                        .font(.caption2.weight(.semibold))
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Theme.bg.opacity(0.45), in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(12)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Shooting from the sensor's raw data")
                }

                if let caption {
                    VStack(spacing: 4) {
                        Text(caption.name)
                            .font(Theme.display(34))
                        Text(caption.blurb)
                            .font(.footnote.weight(.medium))
                    }
                    .foregroundStyle(.white)
                    // A tight shadow for the letter edges, a wide one to calm a busy scene behind.
                    .shadow(color: .black.opacity(0.7), radius: 2, y: 1)
                    .shadow(color: .black.opacity(0.5), radius: 16)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }

                VStack {
                    if camera.bias != 0 || drag == .exposure {
                        Button {
                            camera.setBias(0)
                        } label: {
                            Label(String(format: "%+.1f", camera.bias), systemImage: "sun.max.fill")
                                .font(.footnote.monospacedDigit().weight(.semibold))
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(Theme.bg.opacity(0.7), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Exposure \(String(format: "%+.1f", camera.bias)) stops. Tap to reset.")
                        .transition(.opacity)
                    }
                    Spacer()
                    if let problem = camera.problem {
                        Text(problem)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Theme.bg.opacity(0.8), in: Capsule())
                            .onTapGesture { camera.clearProblem() }
                    }
                    lensRow
                }
                .padding(.vertical, 12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
            // Up or down: brighter or darker. Sideways: the next film. Tap: focus there.
            .gesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { value in
                        if drag == nil {
                            let sideways = abs(value.translation.width) > abs(value.translation.height)
                            drag = sideways ? .film : .exposure
                            biasAtDragStart = camera.bias
                        }
                        if drag == .exposure {
                            camera.setBias(biasAtDragStart - Float(value.translation.height / geo.size.height) * 4)
                        }
                    }
                    .onEnded { value in
                        if drag == .film, abs(value.translation.width) > 50 {
                            step(value.translation.width < 0 ? 1 : -1)
                        }
                        withAnimation(.easeOut(duration: 0.2)) { drag = nil }
                    }
            )
            .simultaneousGesture(
                SpatialTapGesture().onEnded { tap in
                    // The sensor is landscape; the screen is portrait. The picture shows the
                    // middle of the sensor's short side, so a tap across it covers only that much.
                    let across = 0.5 + (0.5 - tap.location.x / geo.size.width) * Frame.keptOfSensorShortSide
                    camera.focus(at: CGPoint(x: tap.location.y / geo.size.height, y: across))
                    mark(tap.location)
                }
            )
            .animation(.easeOut(duration: 0.2), value: camera.bias != 0)
        }
        .aspectRatio(1 / Frame.aspect, contentMode: .fit)
        .padding(.horizontal, 6)
    }

    private func notice(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(Theme.display(20)).foregroundStyle(Theme.text)
            Text(detail).font(.callout).foregroundStyle(Theme.muted)
        }
        .multilineTextAlignment(.center)
        .padding(28)
    }

    private var lensRow: some View {
        HStack(spacing: 8) {
            ForEach(camera.lenses) { lens in
                let on = camera.lens == lens
                Button {
                    camera.choose(lens)
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    Text(on ? lens.label + "×" : lens.label)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(on ? Theme.accent : .white)
                        .frame(width: on ? 42 : 36, height: on ? 42 : 36)
                        .background(Theme.bg.opacity(on ? 0.92 : 0.6), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(lens.label) times lens")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .animation(.easeOut(duration: 0.15), value: camera.lens)
    }

    // MARK: Bottom bar

    /// The shot shown on the lab button, if the library still has it. The button
    /// opens that photo; with no shot yet, it opens the contact sheet.
    private func lastShotInLibrary() -> String? {
        guard let id = camera.lastShotID else { return nil }
        // The library tells the lab about a new photo a moment after it is saved.
        if !lab.has(id) { lab.reload() }
        return lab.has(id) ? id : nil
    }

    private var bottomBar: some View {
        HStack {
            Button {
                camera.stop()
                visit = LabVisit(photo: lastShotInLibrary())
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.raise)
                    if let shot = camera.lastShot {
                        Image(uiImage: shot).resizable().scaledToFill()
                    } else {
                        Image(systemName: "square.grid.2x2").font(.title3).foregroundStyle(Theme.muted)
                    }
                    if camera.pending > 0 {
                        Theme.bg.opacity(0.45)
                        ProgressView().tint(Theme.text)
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("openLab")
            .accessibilityLabel(camera.lastShot == nil ? "Your photos" : "The photo you just took")
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: shoot) {
                ZStack {
                    Circle().stroke(Theme.text, lineWidth: 3).frame(width: 80, height: 80)
                    Circle().fill(Theme.text).frame(width: 66, height: 66)
                }
            }
            .buttonStyle(ShutterStyle())
            .disabled(camera.state != .ready)
            .accessibilityIdentifier("shutter")
            .accessibilityLabel("Take photo")

            Button {
                camera.flip()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(Theme.text)
                    .frame(width: 56, height: 56)
                    .background(Theme.raise, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(camera.state != .ready)
            .accessibilityIdentifier("flip")
            .accessibilityLabel(camera.facingFront ? "Switch to back camera" : "Switch to selfie camera")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 30)
    }

    // MARK: Actions

    private func shoot() {
        camera.shoot(recipe: Recipe(look: lab.lookID))
    }

    /// Loads the next or previous film.
    private func step(_ by: Int) {
        let all = Look.all
        guard let index = all.firstIndex(where: { $0.id == lab.lookID }) else { return }
        lab.lookID = all[(index + by + all.count) % all.count].id
    }

    /// Shows the film's name over the picture for a moment.
    private func announce(_ look: Look) {
        captionID += 1
        let id = captionID
        withAnimation(.easeOut(duration: 0.15)) { caption = look }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            guard id == captionID else { return }
            withAnimation(.easeIn(duration: 0.4)) { caption = nil }
        }
    }

    private func mark(_ point: CGPoint) {
        focusID += 1
        let id = focusID
        withAnimation(.easeOut(duration: 0.18)) { focusMark = point }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            guard id == focusID else { return }
            withAnimation(.easeIn(duration: 0.3)) { focusMark = nil }
        }
    }
}

/// The films by name, on a strip that slides sideways. The film resting in the
/// middle is the loaded one, so sliding the strip changes film, and so does
/// tapping a name. Used on the camera and in the photo viewer.
struct FilmStrip: View {
    @EnvironmentObject private var lab: Lab
    /// The film to show as chosen. Defaults to the loaded film.
    var chosen: String?
    /// What choosing a film does. Defaults to loading it.
    var onChoose: ((Look) -> Void)?
    /// Start of each button's test name, so two strips on screen can be told apart.
    var testName = "film"

    /// The film resting in the middle of the strip.
    @State private var centred: String?
    /// True while the strip moves on its own to catch up with a film chosen
    /// somewhere else. The films it passes on the way are not choices.
    @State private var catchingUp = false
    @State private var catchUpID = 0

    private static let itemWidth: CGFloat = 88

    private var current: String { chosen ?? lab.lookID }

    var body: some View {
        GeometryReader { geo in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Look.all) { look in
                        item(look)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $centred, anchor: .center)
            // Room at both ends, so the first and last film can reach the middle.
            .contentMargins(.horizontal, max(0, (geo.size.width - Self.itemWidth) / 2), for: .scrollContent)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.16),
                        .init(color: .black, location: 0.84),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .leading, endPoint: .trailing)
            }
        }
        .frame(height: 50)
        .onAppear { centred = current }
        .onChange(of: centred) { _, id in
            guard !catchingUp, let id, id != current,
                  let look = Look.all.first(where: { $0.id == id }) else { return }
            choose(look)
        }
        .onChange(of: current) { _, id in
            guard id != centred else { return }
            catchUpID += 1
            let turn = catchUpID
            catchingUp = true
            withAnimation(.easeOut(duration: 0.25)) { centred = id }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                guard turn == catchUpID else { return }
                catchingUp = false
            }
        }
    }

    private func item(_ look: Look) -> some View {
        let on = current == look.id
        return Button {
            choose(look)
        } label: {
            VStack(spacing: 5) {
                Text(look.name)
                    .font(.system(size: 17, weight: .semibold, design: .serif))
                    .foregroundStyle(on ? Theme.accent : Theme.muted)
                    .lineLimit(1)
                Circle()
                    .fill(on ? Theme.accent : .clear)
                    .frame(width: 4, height: 4)
            }
            .frame(width: Self.itemWidth, height: 50)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.15), value: on)
        }
        .buttonStyle(.plain)
        .id(look.id)
        .accessibilityIdentifier("\(testName)-\(look.id)")
        .accessibilityLabel("\(look.name). \(look.blurb)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func choose(_ look: Look) {
        if let onChoose {
            onChoose(look)
            UISelectionFeedbackGenerator().selectionChanged()
        } else {
            // The camera gives its own tick when the loaded film changes.
            lab.lookID = look.id
        }
    }
}

private struct ShutterStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Hosts the viewfinder picture. Also turns the volume buttons and the Camera
/// Control button into the shutter while the app is open.
private struct FeedView: UIViewRepresentable {
    let camera: Camera
    let onShutterButton: () -> Void

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.backgroundColor = .clear
        // The plain camera picture sits underneath. If the film picture ever
        // fails to draw, there is still a viewfinder.
        view.plain.session = camera.session
        view.plain.videoGravity = .resizeAspectFill
        view.layer.addSublayer(view.plain)
        view.film = camera.feed.layer
        view.layer.addSublayer(camera.feed.layer)
        if #available(iOS 17.2, *) {
            let press = onShutterButton
            view.addInteraction(AVCaptureEventInteraction { event in
                if event.phase == .ended { press() }
            })
        }
        return view
    }

    func updateUIView(_ view: Host, context: Context) {}

    final class Host: UIView {
        let plain = AVCaptureVideoPreviewLayer()
        var film: CALayer?

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            plain.frame = bounds
            film?.frame = bounds
            CATransaction.commit()
        }
    }
}
