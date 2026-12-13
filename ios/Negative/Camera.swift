import AVFoundation
import CoreImage
import CoreLocation
import Photos
import UIKit

/// One of the phone's back lenses, as a zoom stop.
struct Lens: Identifiable, Equatable {
    /// What the button says: "0.5", "1", "2", "5".
    let label: String
    /// The zoom factor to set on the capture device.
    let zoom: CGFloat

    var id: String { label }
}

/// The camera: a viewfinder, a shutter, and photos that land in the library as film
/// with the untouched original kept underneath.
final class Camera: NSObject, ObservableObject {
    enum State {
        case starting
        /// No camera on this device (the simulator, for one).
        case unavailable
        case denied
        case ready
    }

    /// True when this device has a camera at all.
    static var isSupported: Bool {
        AVCaptureDevice.default(for: .video) != nil
    }

    @Published private(set) var state: State = .starting
    @Published private(set) var lenses: [Lens] = []
    @Published private(set) var lens: Lens?
    /// Exposure compensation in stops.
    @Published private(set) var bias: Float = 0
    /// The most recent shot, developed.
    @Published private(set) var lastShot: UIImage?
    /// Shots taken but not yet saved to the library.
    @Published private(set) var pending = 0
    /// Goes up by one each time the shutter fires. The viewfinder blinks on it.
    @Published private(set) var shutterCount = 0
    @Published private(set) var problem: String?

    let session = AVCaptureSession()

    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "negative.camera")
    private var device: AVCaptureDevice?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var configured = false
    private var shots: [Int64: Shot] = [:]
    private let place = Place()

    // MARK: Starting and stopping

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            run()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted { self.run() } else { self.state = .denied }
                }
            }
        default:
            state = .denied
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func run() {
        place.start()
        queue.async {
            if !self.configured { self.configure() }
            guard self.configured else { return }
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async { self.state = .ready }
        }
    }

    private func configure() {
        let found = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera],
            mediaType: .video, position: .back).devices.first
        guard let device = found, let input = try? AVCaptureDeviceInput(device: device) else {
            DispatchQueue.main.async { self.state = .unavailable }
            return
        }

        session.beginConfiguration()
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.state = .unavailable }
            return
        }
        session.addInput(input)
        session.addOutput(output)
        output.maxPhotoQualityPrioritization = .quality
        // 24 megapixels where the phone offers it. Bigger files add time, not much else.
        let sizes = device.activeFormat.supportedMaxPhotoDimensions
        if let best = sizes.filter({ Int($0.width) * Int($0.height) <= 25_000_000 })
            .max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
            output.maxPhotoDimensions = best
        }
        session.commitConfiguration()

        self.device = device
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        configured = true

        let stops = Self.lenses(of: device)
        let normal = stops.first { $0.label == "1" } ?? stops.first
        if let normal { apply(zoom: normal.zoom, to: device) }
        DispatchQueue.main.async {
            self.lenses = stops
            self.lens = normal
        }
    }

    /// The zoom stops worth a button: each physical lens, plus 2x on the main sensor.
    private static func lenses(of device: AVCaptureDevice) -> [Lens] {
        // On a multi-lens device, zoom 1 is the widest lens, which the Camera app calls 0.5.
        var shown: CGFloat = device.constituentDevices.first?.deviceType == .builtInUltraWideCamera ? 0.5 : 1
        if #available(iOS 18.0, *) { shown = device.displayVideoZoomFactorMultiplier }

        var zooms: [CGFloat] = [1] + device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        let twoTimes = 2 / shown
        if twoTimes <= device.activeFormat.videoMaxZoomFactor, !zooms.contains(where: { abs($0 - twoTimes) < 0.05 }),
           zooms.contains(where: { abs($0 * shown - 1) < 0.05 }) {
            zooms.append(twoTimes)
        }
        return zooms.sorted().map { zoom in
            let value = zoom * shown
            let label = abs(value - value.rounded()) < 0.05 ? String(Int(value.rounded())) : String(format: "%.1f", value)
            return Lens(label: label, zoom: zoom)
        }
    }

    // MARK: Controls

    func choose(_ lens: Lens) {
        self.lens = lens
        queue.async {
            guard let device = self.device else { return }
            self.apply(zoom: lens.zoom, to: device)
        }
    }

    private func apply(zoom: CGFloat, to device: AVCaptureDevice) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        device.videoZoomFactor = min(max(zoom, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
        device.unlockForConfiguration()
    }

    /// Brighter or darker, in stops. Kept within two stops either way.
    func setBias(_ stops: Float) {
        let value = min(max(stops, -2), 2)
        bias = value
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            device.setExposureTargetBias(min(max(value, device.minExposureTargetBias), device.maxExposureTargetBias))
            device.unlockForConfiguration()
        }
    }

    /// Focus and meter on a point. `point` is in the capture device's own
    /// coordinates: 0...1 on both axes, with (0, 0) at the sensor's top left.
    func focus(at point: CGPoint) {
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else { return }
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = point
                if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point
                if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            }
            device.unlockForConfiguration()
        }
    }

    // MARK: Taking a photo

    func shoot(recipe: Recipe) {
        guard state == .ready else { return }
        pending += 1
        let spot = place.latest
        queue.async {
            let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            settings.photoQualityPrioritization = .balanced
            settings.maxPhotoDimensions = self.output.maxPhotoDimensions
            settings.flashMode = .off
            if let connection = self.output.connection(with: .video), let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture,
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            let shot = Shot(
                onShutter: { [weak self] in
                    DispatchQueue.main.async { self?.shutterCount += 1 }
                },
                onData: { [weak self] id, data in
                    self?.queue.async { self?.shots[id] = nil }
                    guard let self else { return }
                    guard let data else {
                        DispatchQueue.main.async {
                            self.pending -= 1
                            self.problem = "That shot didn't come out. Try again."
                        }
                        return
                    }
                    self.develop(data, recipe: recipe, location: spot)
                })
            self.shots[settings.uniqueID] = shot
            self.output.capturePhoto(with: settings, delegate: shot)
        }
    }

    /// Develops the shot and saves it as one library photo: the film version on
    /// top, the camera's original underneath, so Revert in Photos brings it back.
    private func develop(_ original: Data, recipe: Recipe, location: CLLocation?) {
        Task.detached(priority: .userInitiated) {
            let engine = FilmEngine.shared
            var thumbnail: UIImage?
            var failure: String?
            do {
                guard let source = CIImage(data: original, options: [.applyOrientationProperty: true]) else { throw DevelopError.unreadable }
                let film = Developer.film(from: source, recipe: recipe, engine: engine)
                guard let jpeg = engine.jpegData(film) else { throw DevelopError.unreadable }

                // The little picture on the lab button: develop a small copy, which is quick.
                let scale = 240 / max(source.extent.width, source.extent.height)
                let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                if let picture = engine.cgImage(engine.develop(small, look: Look.named(recipe.look), adjust: recipe.adjust)) {
                    thumbnail = UIImage(cgImage: picture)
                }

                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".heic")
                try original.write(to: file)
                let adjustment = PHAdjustmentData(
                    formatIdentifier: Recipe.formatIdentifier, formatVersion: Recipe.formatVersion,
                    data: try JSONEncoder().encode(recipe))
                let trouble = Trouble()
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = true
                    request.addResource(with: .photo, fileURL: file, options: options)
                    request.location = location
                    guard let placeholder = request.placeholderForCreatedAsset else { return }
                    let output = PHContentEditingOutput(placeholderForCreatedAsset: placeholder)
                    output.adjustmentData = adjustment
                    do {
                        try jpeg.write(to: output.renderedContentURL)
                        request.contentEditingOutput = output
                    } catch {
                        // The original still saves; it just isn't developed.
                        trouble.error = error
                    }
                }
                if trouble.error != nil { failure = "Saved the photo, but couldn't develop it." }
            } catch {
                failure = "That photo couldn't be saved."
            }
            let shown = thumbnail, message = failure
            await MainActor.run {
                self.pending -= 1
                if let shown { self.lastShot = shown }
                if let message { self.problem = message }
            }
        }
    }

    func clearProblem() {
        problem = nil
    }
}

/// Carries an error out of the Photos change block.
private final class Trouble: @unchecked Sendable {
    var error: Error?
}

/// Receives one capture's callbacks.
private final class Shot: NSObject, AVCapturePhotoCaptureDelegate {
    private let onShutter: () -> Void
    private let onData: (Int64, Data?) -> Void

    init(onShutter: @escaping () -> Void, onData: @escaping (Int64, Data?) -> Void) {
        self.onShutter = onShutter
        self.onData = onData
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        onShutter()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        onData(photo.resolvedSettings.uniqueID, error == nil ? photo.fileDataRepresentation() : nil)
    }
}

/// Where the phone is, so photos carry their place like the normal camera's do.
/// Entirely optional: if the user says no, photos just have no location.
private final class Place: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var latest: CLLocation?

    func start() {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            manager.startUpdatingLocation()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        latest = locations.last
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
