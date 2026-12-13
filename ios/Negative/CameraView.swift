import AVFoundation
import AVKit
import SwiftUI

/// The camera screen: viewfinder, lenses, shutter, the loaded film, and the way into the lab.
struct CameraView: View {
    @EnvironmentObject private var lab: Lab
    @StateObject private var camera = Camera()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showLab = false
    @State private var showFilms = false
    @State private var blink = false
    @State private var biasAtDragStart: Float?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            viewfinder
            lensRow
            Spacer(minLength: 0)
            bottomBar
        }
        .background(Theme.bg.ignoresSafeArea())
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, !showLab { camera.start() } else if phase == .background { camera.stop() }
        }
        .onChange(of: camera.shutterCount) { _, _ in
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            blink = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                withAnimation(.easeOut(duration: 0.25)) { blink = false }
            }
        }
        .fullScreenCover(isPresented: $showLab, onDismiss: { camera.start() }) {
            LabView(onClose: { showLab = false })
                .environmentObject(lab)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .sheet(isPresented: $showFilms) {
            FilmSheet()
                .environmentObject(lab)
                .presentationDetents([.height(380)])
                .presentationBackground(Theme.panel)
                .preferredColorScheme(.dark)
        }
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack {
            Text("Negative")
                .font(Theme.display(20).italic())
                .foregroundStyle(Theme.text)
            Spacer()
            if camera.bias != 0 {
                Text(String(format: "%+.1f", camera.bias))
                    .font(.footnote.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .onTapGesture { camera.setBias(0) }
                    .accessibilityLabel("Exposure \(String(format: "%+.1f", camera.bias)) stops. Tap to reset.")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 44)
    }

    private var viewfinder: some View {
        GeometryReader { geo in
            ZStack {
                Theme.panel
                switch camera.state {
                case .ready, .starting:
                    Viewfinder(session: camera.session, onShutterButton: shoot)
                case .denied:
                    notice("Negative can't use the camera.", "Turn on Camera for Negative in Settings.")
                case .unavailable:
                    notice("No camera here.", "You can still develop photos from your library.")
                }
                Color.black.opacity(blink ? 0.85 : 0)
                if let problem = camera.problem {
                    Text(problem)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Theme.bg.opacity(0.8), in: Capsule())
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 14)
                        .onTapGesture { camera.clearProblem() }
                }
            }
            .contentShape(Rectangle())
            // Drag up or down for brighter or darker. Tap to focus there.
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        let start = biasAtDragStart ?? camera.bias
                        biasAtDragStart = start
                        camera.setBias(start - Float(value.translation.height / geo.size.height) * 4)
                    }
                    .onEnded { _ in biasAtDragStart = nil }
            )
            .simultaneousGesture(
                SpatialTapGesture().onEnded { tap in
                    // The sensor is landscape; the screen is portrait.
                    camera.focus(at: CGPoint(x: tap.location.y / geo.size.height, y: 1 - tap.location.x / geo.size.width))
                }
            )
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipped()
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
        HStack(spacing: 10) {
            ForEach(camera.lenses) { lens in
                let on = camera.lens == lens
                Button {
                    camera.choose(lens)
                } label: {
                    Text(on ? lens.label + "×" : lens.label)
                        .font(.footnote.monospacedDigit().weight(.semibold))
                        .foregroundStyle(on ? Theme.accent : Theme.text)
                        .frame(width: 44, height: 44)
                        .background(Theme.raise.opacity(on ? 1 : 0.6), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(lens.label) times lens")
            }
        }
        .frame(height: 64)
    }

    private var bottomBar: some View {
        HStack {
            Button {
                camera.stop()
                showLab = true
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.raise)
                    if let shot = camera.lastShot {
                        Image(uiImage: shot).resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo.on.rectangle").foregroundStyle(Theme.muted)
                    }
                    if camera.pending > 0 {
                        ProgressView().tint(Theme.text)
                    }
                }
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("openLab")
            .accessibilityLabel("Open the lab")
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: shoot) {
                ZStack {
                    Circle().stroke(Theme.text, lineWidth: 3).frame(width: 78, height: 78)
                    Circle().fill(Theme.text).frame(width: 64, height: 64)
                }
            }
            .buttonStyle(ShutterStyle())
            .disabled(camera.state != .ready)
            .accessibilityIdentifier("shutter")
            .accessibilityLabel("Take photo")

            Button {
                showFilms = true
            } label: {
                VStack(spacing: 2) {
                    Text("FILM")
                        .font(.caption2.weight(.semibold))
                        .kerning(0.8)
                        .foregroundStyle(Theme.muted)
                    Text(lab.look.name)
                        .font(Theme.display(17))
                        .foregroundStyle(Theme.accent)
                }
                .frame(minWidth: 54, minHeight: 54)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("filmButton")
            .accessibilityLabel("Film: \(lab.look.name). Change film.")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 18)
    }

    private func shoot() {
        camera.shoot(recipe: Recipe(look: lab.lookID))
    }
}

private struct ShutterStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The films, with what each is for. Tap one to load it.
private struct FilmSheet: View {
    @EnvironmentObject private var lab: Lab
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Load a film")
                .font(Theme.display(22))
                .foregroundStyle(Theme.text)
                .padding(.bottom, 8)
            ForEach(Look.all) { look in
                let loaded = lab.lookID == look.id
                Button {
                    lab.lookID = look.id
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(loaded ? Theme.accent : .clear)
                            .overlay(Circle().stroke(loaded ? Theme.accent : Theme.line, lineWidth: 2))
                            .frame(width: 14, height: 14)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(look.name)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Theme.text)
                            Text(look.blurb)
                                .font(.footnote)
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("load-\(look.id)")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
    }
}

/// The live camera picture. Also turns the volume buttons and the Camera Control
/// button into the shutter while the app is open.
private struct Viewfinder: UIViewRepresentable {
    let session: AVCaptureSession
    let onShutterButton: () -> Void

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        if #available(iOS 17.2, *) {
            let press = onShutterButton
            view.addInteraction(AVCaptureEventInteraction { event in
                if event.phase == .ended { press() }
            })
        }
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer {
            // The layer class is set just above, so this cast always holds.
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}
