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
    /// The library id of that shot, so the lab button can open it.
    @Published private(set) var lastShotID: String?
    /// Shots taken but not yet saved to the library.
    @Published private(set) var pending = 0
    /// Goes up by one each time the shutter fires. The viewfinder blinks on it.
    @Published private(set) var shutterCount = 0
    @Published private(set) var problem: String?
    /// True while this camera's shots are made from the sensor's raw data. See `Scan`.
    @Published private(set) var shootsRaw = false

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
    /// The size raw frames are taken at, or nil when this camera has none. See `Scan`.
    private var rawSize: CMVideoDimensions?
    /// Raw shots in a row that came to nothing: no frame, or one that couldn't be used. After
    /// two, this camera takes the phone's picture alone until the app restarts or the camera is flipped.
    private var rawMisses = 0
    /// Lets one shot develop at a time.
    private static let darkroom = Darkroom()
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

        // Raw frames, on the phones that have them (the Pro models): the sensor's light before
        // the phone sharpens and brightens it, which is what the films are best made from.
        // 12 megapixels is the size every lens gives, and more than 35mm film resolves.
        output.isAppleProRAWEnabled = output.isAppleProRAWSupported
        rawMisses = 0
        rawSize = output.isAppleProRAWEnabled
            ? sizes.filter({ Int($0.width) * Int($0.height) <= 13_000_000 })
                .max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) })
            : nil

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
        let hasRaw = rawSize != nil
        DispatchQueue.main.async {
            self.shootsRaw = hasRaw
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
            develop(data, raw: nil, recipe: recipe, location: spot)
        } else {
            pending -= 1
        }
        #else
        queue.async {
            // A raw frame and the phone's own picture of the same instant, where the camera has raw.
            let settings: AVCapturePhotoSettings
            if let raw = self.rawFormat() {
                settings = AVCapturePhotoSettings(rawPixelFormatType: raw.format, processedFormat: [AVVideoCodecKey: AVVideoCodecType.hevc])
                settings.maxPhotoDimensions = raw.size
            } else {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                settings.maxPhotoDimensions = self.output.maxPhotoDimensions
            }
            let wantsRaw = settings.rawPhotoPixelFormatType != 0
            settings.photoQualityPrioritization = .balanced
            settings.flashMode = .off
            if let connection = self.output.connection(with: .video), let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture,
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            let shot = Shot(
                onShutter: { [weak self] in
                    DispatchQueue.main.async { self?.shutterCount += 1 }
                },
                onDone: { [weak self] id, photo, raw in
                    guard let self else { return }
                    self.queue.async {
                        self.shots[id] = nil
                        if wantsRaw, raw == nil { self.rawCame(false) }
                    }
                    guard photo != nil || raw != nil else {
                        DispatchQueue.main.async {
                            self.pending -= 1
                            self.problem = "That shot didn't come out. Try again."
                        }
                        return
                    }
                    self.develop(photo, raw: raw, recipe: recipe, location: spot)
                })
            self.shots[settings.uniqueID] = shot
            self.output.capturePhoto(with: settings, delegate: shot)
        }
        #endif
    }

    /// Keeps count of raw frames that came to nothing. Call on `queue`.
    private func rawCame(_ worked: Bool) {
        rawMisses = worked ? 0 : rawMisses + 1
        if rawMisses >= 2 {
            DispatchQueue.main.async { self.shootsRaw = false }
        }
    }

    /// The raw format and size to shoot with, or nil to take the phone's picture alone.
    /// Everything is asked of the output at the moment of the shot, since asking the camera
    /// for a format it doesn't have right now is a crash, not an error.
    private func rawFormat() -> (format: OSType, size: CMVideoDimensions)? {
        guard rawMisses < 2, output.isAppleProRAWEnabled, let size = rawSize,
              output.availablePhotoCodecTypes.contains(.hevc),
              size.width <= output.maxPhotoDimensions.width, size.height <= output.maxPhotoDimensions.height,
              let format = output.availableRawPhotoPixelFormatTypes.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) })
        else { return nil }
        return (format, size)
    }

    /// Develops the shot and saves it as one library photo: the film version on
    /// top, the plain picture underneath, so Revert in Photos brings it back.
    ///
    /// With a raw frame, the plain picture is the app's own scan of it and the film is made
    /// from that. Without one, or if the raw frame can't be trusted, both come from the
    /// phone's picture, as they always did.
    private func develop(_ photo: Data?, raw: Data?, recipe: Recipe, location: CLLocation?) {
        Task.detached(priority: .userInitiated) {
            // One at a time: each holds a whole frame in memory, and a burst of shots all
            // developing together is how an app gets closed by the system.
            await Camera.darkroom.enter()
            let engine = FilmEngine.shared
            var thumbnail: UIImage?
            var failure: String?
            var savedID: String?
            do {
                let phone = photo.flatMap { CIImage(data: $0, options: [.applyOrientationProperty: true]) }
                let scanned = raw.flatMap { Camera.scan($0, like: phone, engine: engine) }
                if raw != nil {
                    let worked = scanned != nil
                    self.queue.async { self.rawCame(worked) }
                }
                let plain = scanned ?? phone.flatMap { Camera.trimmed($0, engine: engine) }
                // If the plain picture can't be written at the film's shape, the phone's file is kept as it came.
                guard let original = plain?.file ?? photo, let source = plain?.image ?? phone else { throw DevelopError.unreadable }
                let type = plain?.type ?? "heic"

                // Dim rooms are measured on the saved plain picture, which is what the lab would measure later.
                let saved = plain.flatMap { CIImage(data: $0.file, options: [.applyOrientationProperty: true]) } ?? source
                let balance = Balance.gains(for: saved, brightness: Balance.brightness(from: source.properties), context: engine.context)
                let film = Developer.film(from: source, recipe: recipe, engine: engine, balance: balance, note: plain?.note ?? "photo, untrimmed")
                guard let jpeg = engine.jpegData(film) else { throw DevelopError.unreadable }

                // The little picture on the lab button: develop a small copy, which is quick.
                let scale = 240 / max(saved.extent.width, saved.extent.height)
                let small = saved.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                if let picture = engine.cgImage(engine.develop(small, look: Look.named(recipe.look), adjust: recipe.adjust, balance: balance)) {
                    thumbnail = UIImage(cgImage: picture)
                }

                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + type)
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
            await Camera.darkroom.leave()
            let shown = thumbnail, message = failure, id = savedID
            await MainActor.run {
                self.pending -= 1
                if let shown, message == nil {
                    self.lastShot = shown
                    self.lastShotID = id
                }
                if let message { self.problem = message }
                if let id { self.onSaved?(id, recipe.look) }
            }
        }
    }

    /// The app's own scan of a raw frame: the picture to make the film from, the file to keep
    /// as the original, and a short note on how it went. Nil when the frame can't be trusted.
    private static func scan(_ raw: Data, like phone: CIImage?, engine: FilmEngine) -> Plain? {
        let started = Date()
        guard let reference = phone ?? Scan.preview(from: raw),
              let result = Scan.render(raw, like: reference, engine: engine)
        else { return nil }
        let properties = Scan.marked(upright(phone?.properties ?? Scan.properties(from: raw)))
        // Rendered once here. The file and the film are both made from it, and decoding a raw frame twice is slow.
        let frame = Frame.crop(result.image)
        let image = (engine.settled(frame) ?? frame).settingProperties(properties)
        guard let file = engine.fileData(image) else { return nil }
        let plan = result.plan
        let note = String(
            format: "raw gain %.2f like %.2f black %.3f high %.2f shoulder %.2f in %.1fs",
            plan.gain, plan.likeness, plan.black, plan.highlights, min(plan.length, 99), Date().timeIntervalSince(started))
        return Plain(image: image, file: file.data, type: file.type, note: note)
    }

    /// The phone's own picture at the film's shape, for cameras and shots without a raw frame.
    private static func trimmed(_ phone: CIImage, engine: FilmEngine) -> Plain? {
        let image = Frame.crop(phone).settingProperties(upright(phone.properties))
        guard let file = engine.fileData(image) else { return nil }
        return Plain(image: image, file: file.data, type: file.type, note: "photo")
    }

    /// The camera's metadata for a picture whose pixels are already upright.
    private static func upright(_ properties: [String: Any]) -> [String: Any] {
        var properties = properties
        properties[kCGImagePropertyOrientation as String] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            properties[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        return properties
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

/// The plain picture a film is made from, and that Photos keeps underneath as the original.
private struct Plain {
    let image: CIImage
    /// The picture as a file, and the file's type ("heic" or "jpg").
    let file: Data
    let type: String
    /// A few words on how it was made, kept in the photo for troubleshooting.
    let note: String
}

/// A queue of one for developing shots.
private actor Darkroom {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}

/// What a save produced, carried out of the Photos change block.
private final class SaveResult: @unchecked Sendable {
    var id: String?
    var developed = false
}

/// Receives one capture's callbacks.
private final class Shot: NSObject, AVCapturePhotoCaptureDelegate {
    private let onShutter: () -> Void
    private let onDone: (Int64, Data?, Data?) -> Void
    /// The phone's own picture, and the raw frame when one was asked for.
    private var photo: Data?, raw: Data?

    /// - Parameter onDone: Called once per shot with its id, the phone's picture and the raw frame. Either can be missing.
    init(onShutter: @escaping () -> Void, onDone: @escaping (Int64, Data?, Data?) -> Void) {
        self.onShutter = onShutter
        self.onDone = onDone
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        onShutter()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else { return }
        if photo.isRawPhoto { raw = data } else { self.photo = data }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        onDone(resolvedSettings.uniqueID, photo, raw)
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
