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

/// The camera: a viewfinder that shows the loaded film, a shutter, and photos that
/// land in the library as film with the untouched original kept underneath.
final class Camera: NSObject, ObservableObject {
    enum State {
        case starting
        case unavailable
        case denied
        case ready
    }

    /// True when there is a camera to show. The simulator has none, so it gets a
    /// stand-in picture instead and the rest of the app behaves the same.
    static var isSupported: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return AVCaptureDevice.default(for: .video) != nil
        #endif
    }

    @Published private(set) var state: State = .starting
    @Published private(set) var lenses: [Lens] = []
    @Published private(set) var lens: Lens?
    @Published private(set) var facingFront = false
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
    /// The viewfinder picture, already in the loaded film.
    let feed = FilmFeed()
    /// Called on the main thread with the new photo's library id and its film.
    var onSaved: ((String, String) -> Void)?

    private let output = AVCapturePhotoOutput()
    private let video = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "negative.camera")
    private let frames = DispatchQueue(label: "negative.camera.frames", qos: .userInteractive)
    private var device: AVCaptureDevice?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var configured = false
    private var shots: [Int64: Shot] = [:]
    private let place = Place()
    #if targetEnvironment(simulator)
    private var standIn: StandIn?
    #endif

    /// The film the viewfinder shows.
    func load(_ look: Look) {
        feed.look = look
    }

    // MARK: Starting and stopping

    func start() {
        #if targetEnvironment(simulator)
        startStandIn()
        #else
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
        #endif
    }

    func stop() {
        #if targetEnvironment(simulator)
        standIn?.stop()
        #endif
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func run() {
        place.start()
        queue.async {
            if !self.configured { self.configure() }
            guard self.configured else {
                DispatchQueue.main.async { self.state = .unavailable }
                return
            }
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async { self.state = .ready }
        }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .photo
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return
        }
        session.addOutput(output)
        output.maxPhotoQualityPrioritization = .quality

        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(feed, queue: frames)
        if session.canAddOutput(video) { session.addOutput(video) }

        configured = attach(front: false)
        session.commitConfiguration()
    }

    /// Points the session at the back or front camera. Call inside a configuration block.
    private func attach(front: Bool) -> Bool {
        let types: [AVCaptureDevice.DeviceType] = front
            ? [.builtInWideAngleCamera]
            : [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: front ? .front : .back).devices.first
        guard let device = found, let input = try? AVCaptureDeviceInput(device: device) else { return false }

        for old in session.inputs { session.removeInput(old) }
        guard session.canAddInput(input) else { return false }
        session.addInput(input)

        // 24 megapixels where the phone offers it. Bigger files add time, not much else.
        let sizes = device.activeFormat.supportedMaxPhotoDimensions
        if let best = sizes.filter({ Int($0.width) * Int($0.height) <= 25_000_000 })
            .max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
            output.maxPhotoDimensions = best
        }

        // Viewfinder frames arrive upright, and mirrored for selfies like a mirror would show.
        if let connection = video.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = front
            }
        }

        self.device = device
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        // The viewfinder corrects lamp light the way the saved photo will, and needs to know how dim it is.
        feed.brightness = { [weak device] in
            guard let device else { return nil }
            return Balance.brightness(aperture: device.lensAperture, seconds: device.exposureDuration.seconds, iso: device.iso)
        }

        let stops = front ? [] : Self.lenses(of: device)
        let normal = stops.first { $0.label == "1" } ?? stops.first
        if let normal { apply(zoom: normal.zoom, to: device) }
        DispatchQueue.main.async {
            self.lenses = stops
            self.lens = normal
            self.facingFront = front
            self.bias = 0
        }
        return true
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

    /// Switches between the back and the selfie camera.
    func flip() {
        #if targetEnvironment(simulator)
        facingFront.toggle()
        #else
        let front = !facingFront
        queue.async {
            guard self.configured else { return }
            self.session.beginConfiguration()
            let ok = self.attach(front: front)
            self.session.commitConfiguration()
            if !ok {
                DispatchQueue.main.async { self.problem = "That camera isn't available." }
            }
        }
        #endif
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

        #if targetEnvironment(simulator)
        shutterCount += 1
        if let data = standIn?.original {
            develop(data, recipe: recipe, location: spot)
        } else {
            pending -= 1
        }
        #else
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
                    guard let self else { return }
                    self.queue.async { self.shots[id] = nil }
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
        #endif
    }

    /// Develops the shot and saves it as one library photo: the film version on
    /// top, the camera's original underneath, so Revert in Photos brings it back.
    private func develop(_ original: Data, recipe: Recipe, location: CLLocation?) {
        Task.detached(priority: .userInitiated) {
            let engine = FilmEngine.shared
            var thumbnail: UIImage?
            var failure: String?
            var savedID: String?
            do {
                guard let source = CIImage(data: original, options: [.applyOrientationProperty: true]) else { throw DevelopError.unreadable }
                let balance = Developer.balance(for: source, engine: engine)
                let film = Developer.film(from: source, recipe: recipe, engine: engine, balance: balance)
                guard let jpeg = engine.jpegData(film) else { throw DevelopError.unreadable }

                // The little picture on the lab button: develop a small copy, which is quick.
                let scale = 240 / max(source.extent.width, source.extent.height)
                let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                if let picture = engine.cgImage(engine.develop(small, look: Look.named(recipe.look), adjust: recipe.adjust, balance: balance)) {
                    thumbnail = UIImage(cgImage: picture)
                }

                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".heic")
                try original.write(to: file)
                let adjustment = PHAdjustmentData(
                    formatIdentifier: Recipe.formatIdentifier, formatVersion: Recipe.formatVersion,
                    data: try JSONEncoder().encode(recipe))
                let result = SaveResult()
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = true
                    request.addResource(with: .photo, fileURL: file, options: options)
                    request.location = location
                    guard let placeholder = request.placeholderForCreatedAsset else { return }
                    result.id = placeholder.localIdentifier
                    // Attaching the film version here, while the photo is being created,
                    // is what lets Photos keep both without asking the user anything.
                    let output = PHContentEditingOutput(placeholderForCreatedAsset: placeholder)
                    output.adjustmentData = adjustment
                    do {
                        try jpeg.write(to: output.renderedContentURL)
                        request.contentEditingOutput = output
                        result.developed = true
                    } catch {
                        // The original still saves; it just isn't developed.
                    }
                }
                if result.developed {
                    savedID = result.id
                } else {
                    failure = "Saved the photo, but couldn't develop it."
                }
            } catch {
                failure = "That photo couldn't be saved."
            }
            let shown = thumbnail, message = failure, id = savedID
            await MainActor.run {
                self.pending -= 1
                if let shown, message == nil { self.lastShot = shown }
                if let message { self.problem = message }
                if let id { self.onSaved?(id, recipe.look) }
            }
        }
    }

    func clearProblem() {
        problem = nil
    }

    // MARK: Simulator stand-in

    #if targetEnvironment(simulator)
    private func startStandIn() {
        if standIn == nil { standIn = StandIn(feed: feed) }
        standIn?.start()
        lenses = [Lens(label: "0.5", zoom: 1), Lens(label: "1", zoom: 2), Lens(label: "2", zoom: 4), Lens(label: "5", zoom: 10)]
        if lens == nil { lens = lenses[1] }
        state = .ready
    }
    #endif
}

/// What a save produced, carried out of the Photos change block.
private final class SaveResult: @unchecked Sendable {
    var id: String?
    var developed = false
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

#if targetEnvironment(simulator)
/// The simulator has no camera. This plays the part of one with the newest photo
/// in the library, so the whole app, saving included, can run and be tested there.
private final class StandIn {
    private let feed: FilmFeed
    private var timer: Timer?
    private var frame: CIImage?
    private(set) var original: Data?

    init(feed: FilmFeed) {
        self.feed = feed
    }

    func start() {
        if original == nil { load() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, let frame = self.frame else { return }
            self.feed.show(frame, at: CMClockGetTime(CMClockGetHostTimeClock()))
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func load() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 1
        guard let asset = PHAsset.fetchAssets(with: .image, options: options).firstObject else {
            use(Self.card())
            return
        }
        let request = PHImageRequestOptions()
        request.version = .original
        request.isNetworkAccessAllowed = true
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: request) { [weak self] data, _, _, _ in
            DispatchQueue.main.async { self?.use(data ?? Self.card()) }
        }
    }

    private func use(_ data: Data?) {
        guard let data, let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return }
        original = data
        // Fill an upright 3:4 frame, the shape the real camera delivers.
        let target = CGSize(width: 1080, height: 1440)
        let scale = max(target.width / image.extent.width, target.height / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let crop = CGRect(
            x: scaled.extent.midX - target.width / 2, y: scaled.extent.midY - target.height / 2,
            width: target.width, height: target.height).integral
        frame = scaled.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
    }

    /// A plain colour card, for an empty library.
    private static func card() -> Data? {
        UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1600)).jpegData(withCompressionQuality: 0.9) { context in
            let colours = [UIColor(red: 0.42, green: 0.62, blue: 0.86, alpha: 1), UIColor(red: 0.93, green: 0.86, blue: 0.7, alpha: 1), UIColor(red: 0.28, green: 0.46, blue: 0.22, alpha: 1)]
            for (i, colour) in colours.enumerated() {
                colour.setFill()
                context.fill(CGRect(x: 0, y: CGFloat(i) * 1600 / 3, width: 1200, height: 1600 / 3 + 1))
            }
        }
    }
}
#endif
