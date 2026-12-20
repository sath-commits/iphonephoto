import CoreImage

/// The shape of the picture. 35mm film is three wide by two tall, a little longer than the
/// four by three a phone sensor gives, so the camera trims the sensor's short side to match.
enum Frame {
    /// Long side over short side.
    static let aspect: CGFloat = 3.0 / 2.0
    /// How much of a 4:3 sensor's short side the frame keeps.
    static let keptOfSensorShortSide: CGFloat = (4.0 / 3.0) / aspect

    /// The middle of an image at the film's shape, moved so its corner is at zero.
    /// An image already that shape, or longer, comes back whole.
    static func crop(_ image: CIImage) -> CIImage {
        let e = image.extent
        guard !e.isInfinite, e.width >= 2, e.height >= 2 else { return image }
        let long = max(e.width, e.height), short = min(e.width, e.height)
        // Even numbers, so video buffers and JPEG blocks line up.
        let kept = min(short, (long / aspect / 2).rounded(.down) * 2)
        guard kept < short else { return image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)) }
        let trim = ((short - kept) / 2).rounded(.down)
        let box = e.width >= e.height
            ? CGRect(x: e.minX, y: e.minY + trim, width: e.width, height: kept)
            : CGRect(x: e.minX + trim, y: e.minY, width: kept, height: e.height)
        return image.cropped(to: box).transformed(by: CGAffineTransform(translationX: -box.minX, y: -box.minY))
    }
}
