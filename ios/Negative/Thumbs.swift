import CoreImage
import Photos
import UIKit

/// Small previews for the contact sheet, either as the photo is now or in a film.
final class Thumbs {
    static let shared = Thumbs()

    private let cache = NSCache<NSString, UIImage>()
    private let queue = DispatchQueue(label: "negative.thumbs", qos: .userInitiated, attributes: .concurrent)

    init() {
        cache.countLimit = 1200
    }

    /// - Parameters:
    ///   - look: The film to preview in, or nil for the photo as it is in the library.
    ///   - fromOriginal: Start from the untouched original instead of the current version.
    ///     Used for photos this app already developed, so the look isn't applied twice.
    ///   - whole: Fit the whole photo inside `side`, instead of filling a square of that size.
    func image(for asset: PHAsset, side: CGFloat, look: Look?, fromOriginal: Bool, whole: Bool = false) async -> UIImage? {
        let stamp = asset.modificationDate?.timeIntervalSinceReferenceDate ?? 0
        let key = "\(asset.localIdentifier)|\(Int(side))|\(look?.id ?? "-")|\(fromOriginal)|\(whole)|\(stamp)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        guard let base = await request(asset, side: side, original: fromOriginal, whole: whole) else { return nil }
        guard let look else {
            cache.setObject(base, forKey: key)
            return base
        }
        let developed: UIImage = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.develop(base, look: look) ?? base)
            }
        }
        cache.setObject(developed, forKey: key)
        return developed
    }

    func forget() {
        cache.removeAllObjects()
    }

    private static func develop(_ image: UIImage, look: Look) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let source = CIImage(cgImage: cg).oriented(CGImagePropertyOrientation(image.imageOrientation))
        let engine = FilmEngine.shared
        guard let out = engine.cgImage(engine.develop(source, look: look)) else { return nil }
        return UIImage(cgImage: out)
    }

    private func request(_ asset: PHAsset, side: CGFloat, original: Bool, whole: Bool) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = whole ? .exact : .fast
            options.isNetworkAccessAllowed = true
            options.version = original ? .original : .current
            var answered = false
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: side, height: side),
                contentMode: whole ? .aspectFit : .aspectFill, options: options
            ) { image, _ in
                // highQualityFormat calls back once, but a second call must never crash.
                guard !answered else { return }
                answered = true
                continuation.resume(returning: image)
            }
        }
    }
}

extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
