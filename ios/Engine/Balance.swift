import CoreImage
import Foundation
import ImageIO
import simd

/// The lab's colour correction. A film lab balances every frame before printing;
/// without that step, a photo taken under warm room lamps carries the lamp's
/// yellow into every film and they all come out looking the same.
///
/// This looks at a small copy of the photo, works out the colour of the light
/// from the bright, nearly colourless areas (walls, sheets, paper), and gives
/// back gains that take half of a warm cast out. It only acts on dim scenes, and
/// only on a lamp-coloured cast, so daylight, golden hour and sunsets are left
/// exactly as shot.
///
/// src/film/balance.ts is the same code. Change both together.
enum Balance {
    /// Gains that change nothing.
    static let none = SIMD3<Float>(1, 1, 1)

    /// How much of the cast comes out when everything says "room lamp".
    private static let strength = 0.5
    /// Scene brightness (APEX Bv) below which a scene counts as dim, and above which it never does.
    private static let dimFull = 1.5, dimNone = 3.5
    /// A cast weaker than the first value (OKLab chroma) is left alone; by the second it is fully treated.
    private static let castMin = 0.03, castFull = 0.06
    /// Lamp light on a white wall sits around hue 65 to 85. Skin (about 50) and green casts are outside.
    private static let hueLow = (52.0, 64.0), hueHigh = (95.0, 110.0)
    /// Long edge of the small copy the light is measured on.
    private static let sampleEdge: CGFloat = 64

    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    private static func luma(_ r: Double, _ g: Double, _ b: Double) -> Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// Linear sRGB to OKLab.
    private static func oklab(_ r: Double, _ g: Double, _ b: Double) -> (l: Double, a: Double, b: Double) {
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (
            0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s
        )
    }

    private static let toLinear: [Double] = (0..<256).map { i in
        let c = Double(i) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    /// Whether a scene this bright can be corrected at all. Lets callers skip the measuring.
    static func applies(brightness: Float?) -> Bool {
        guard let brightness, brightness.isFinite else { return false }
        return Double(brightness) < dimNone
    }

    /// Gains for a photo, from a small sRGB copy of it (RGBA bytes, about 64 pixels on the long edge).
    /// - Parameter brightness: The scene brightness the camera recorded. Without it there is
    ///   no telling a lamp-lit room from a sunset, so nothing is changed.
    static func gains(rgba: [UInt8], brightness: Float?) -> SIMD3<Float> {
        guard let brightness, applies(brightness: brightness) else { return none }
        let dim = 1 - smoothstep(dimFull, dimNone, Double(brightness))
        guard dim > 0 else { return none }

        let count = rgba.count / 4
        var n = 0
        var sr = 0.0, sg = 0.0, sb = 0.0
        for i in 0..<count {
            let R = rgba[i * 4], G = rgba[i * 4 + 1], B = rgba[i * 4 + 2]
            if max(R, G, B) >= 250 { continue } // blown out: the colour is gone
            let r = toLinear[Int(R)], g = toLinear[Int(G)], b = toLinear[Int(B)]
            let lab = oklab(r, g, b)
            if lab.l <= 0.5 || hypot(lab.a, lab.b) >= 0.1 { continue } // bright and nearly colourless only
            n += 1
            sr += r
            sg += g
            sb += b
        }
        guard Double(n) >= Double(count) * 0.05, n > 0 else { return none }

        // The colour of the light, at luminance 1.
        let y = luma(sr, sg, sb)
        let e = (r: sr / y, g: sg / y, b: sb / y)
        let lab = oklab(e.r, e.g, e.b)
        let cast = hypot(lab.a, lab.b)
        let hue = (atan2(lab.b, lab.a) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        let warm = smoothstep(hueLow.0, hueLow.1, hue) * (1 - smoothstep(hueHigh.0, hueHigh.1, hue))
        let s = strength * dim * warm * smoothstep(castMin, castFull, cast)
        guard s > 0 else { return none }

        // Take that share of the cast out, keeping the brightness of the light where it was.
        let g = (r: pow(e.r, -s), g: pow(e.g, -s), b: pow(e.b, -s))
        let k = 1 / luma(g.r * e.r, g.g * e.g, g.b * e.b)
        return SIMD3<Float>(Float(g.r * k), Float(g.g * k), Float(g.b * k))
    }

    /// Gains for an image of any size. Draws a small copy of it, so call this off the main thread.
    static func gains(for image: CIImage, brightness: Float?, context: CIContext) -> SIMD3<Float> {
        guard applies(brightness: brightness) else { return none }
        let extent = image.extent
        guard !extent.isInfinite, extent.width >= 1, extent.height >= 1 else { return none }

        let scale = sampleEdge / max(extent.width, extent.height)
        // Edges are extended before shrinking, so the border pixels aren't mixed with nothing.
        let small = scale < 1
            ? image.clampedToExtent()
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
                .cropped(to: CGRect(x: extent.minX * scale, y: extent.minY * scale, width: extent.width * scale, height: extent.height * scale))
            : image
        let box = small.extent
        let width = max(1, Int(box.width)), height = max(1, Int(box.height))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(
                small, toBitmap: base, rowBytes: width * 4,
                bounds: CGRect(x: box.minX, y: box.minY, width: CGFloat(width), height: CGFloat(height)),
                format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }
        return gains(rgba: pixels, brightness: brightness)
    }

    /// Scene brightness from the exposure the camera chose: f-number, shutter time in seconds, ISO.
    static func brightness(aperture: Float, seconds: Double, iso: Float) -> Float? {
        guard aperture > 0, seconds > 0, iso > 0, seconds.isFinite else { return nil }
        return Float(log2(Double(aperture * aperture) / seconds) - log2(Double(iso) / 3.125))
    }

    /// Scene brightness from a photo's metadata (`CIImage.properties` or an image source's),
    /// or nil when the file carries none: screenshots, photos that passed through a chat app.
    static func brightness(from properties: [String: Any]) -> Float? {
        guard let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] else { return nil }
        func number(_ key: CFString) -> Double? { (exif[key as String] as? NSNumber)?.doubleValue }
        if let recorded = number(kCGImagePropertyExifBrightnessValue) { return Float(recorded) }
        guard let seconds = number(kCGImagePropertyExifExposureTime),
              let aperture = number(kCGImagePropertyExifFNumber),
              let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.floatValue
        else { return nil }
        return brightness(aperture: Float(aperture), seconds: seconds, iso: iso)
    }
}
