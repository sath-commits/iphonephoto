import AVFoundation
import CoreImage
import UIKit

/// The viewfinder picture. Camera frames come in, go through the loaded film,
/// and are shown, so what you frame is what the photo will look like.
final class FilmFeed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    /// Shows the developed frames. Put this in a view.
    let layer = AVSampleBufferDisplayLayer()

    private let engine = FilmEngine.shared
    private let lock = NSLock()
    private var currentLook = Look.alpine
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    private var count: UInt32 = 0
    private var readBrightness: (() -> Float?)?
    private var balance = Balance.none
    private var balanced = false

    override init() {
        super.init()
        layer.videoGravity = .resizeAspectFill
    }

    /// The film to show. Safe to set from any thread.
    var look: Look {
        get { lock.withLock { currentLook } }
        set { lock.withLock { currentLook = newValue } }
    }

    /// Tells how bright the scene is right now, from the camera's exposure. Without it
    /// (the simulator) frames are never colour corrected. Safe to set from any thread.
    var brightness: (() -> Float?)? {
        get { lock.withLock { readBrightness } }
        set { lock.withLock { readBrightness = newValue } }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        show(CIImage(cvPixelBuffer: pixels), at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    /// Develops one frame and puts it on screen, at the shape the photo will have.
    func show(_ frame: CIImage, at time: CMTime) {
        let image = Frame.crop(frame)
        let extent = image.extent
        guard let target = buffer(width: Int(extent.width), height: Int(extent.height)) else { return }

        // A new grain pattern every frame, the way film grain shimmers when projected.
        count &+= 1

        // The same colour correction the saved photo gets, measured a few times a second
        // and eased in, so the picture doesn't flicker as the framing changes.
        if count % 10 == 1 {
            let wanted = Balance.gains(for: image, brightness: brightness?(), context: engine.context)
            balance = balanced ? balance + (wanted - balance) * 0.35 : wanted
            balanced = true
        }
        let film = engine.develop(image, look: look, seed: 17 &+ (count % 4096), draft: true, balance: balance)
        engine.context.render(film, to: target, bounds: extent, colorSpace: FilmEngine.sRGB)

        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: target, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: target, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }

        // Show it now. There is no clock to wait for.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                first,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }

        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
    }

    /// A reusable buffer to draw into, matching the frame size.
    private func buffer(width: Int, height: Int) -> CVPixelBuffer? {
        let size = CGSize(width: width, height: height)
        if pool == nil || size != poolSize {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            var made: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &made)
            pool = made
            poolSize = size
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        return out
    }
}
