import CoreImage
import Foundation
import ImageIO

/// Develops a raw frame from the camera into an ordinary picture a film can take.
///
/// The phone's finished photos are sharpened and brightened area by area, and a film laid
/// over that still reads as a phone photo. A raw frame has neither: it is the light the
/// sensor caught, with its full highlights. This reads it the way a lab scanner reads a
/// negative: one exposure for the whole frame, a gentle shoulder for the highlights, a
/// little contrast and colour, and nothing sharpened.
///
/// The exposure is not guessed. The phone's own picture of the same shot is the reference:
/// the raw frame is brought to the same overall brightness, and if the two don't look like
/// the same scene the raw frame is not trusted and the caller keeps the phone's picture.
enum Scan {
    /// What a scan produced, and the numbers that say how it went.
    struct Result {
        /// An ordinary upright picture with its corner at zero, values 0 to 1.
        let image: CIImage
        let plan: Plan
    }

    /// How one frame is to be rendered. Worked out per frame, the way a lab scanner sets
    /// exposure, black and white for each negative it is handed.
    struct Plan: Equatable {
        /// How much the raw light is multiplied by.
        var gain: Float
        /// The level taken off as black, after the gain. Haze and lens flare sit here.
        var black: Float
        /// Contrast for the whole frame, and how much more of it the brighter half gets when
        /// the frame has nothing near white in it.
        var contrast: Float
        var highlights: Float
        /// Where the highlight shoulder starts, and how long it is. A frame with a very bright
        /// sky gets a long one, so the sky is eased in and not clipped.
        var knee: Float
        var length: Float
        /// How alike the raw frame and the phone's picture are, 1 being the same scene.
        var likeness: Float
    }

    /// The numbers the base render is built from.
    struct Settings {
        /// How much of the phone's own area-by-area brightening to keep, 0 to 1.
        var localToneMap: Float = 0.3
        /// Exposure relative to the phone's picture, in stops.
        var offset: Float = 0
        /// The exposure is matched on the middle of the phone's picture: this share of it, from
        /// darkest to brightest. The phone darkens skies and that should not darken the subject.
        var band: ClosedRange<Float> = 0.25...0.75
        /// The most the middle may be lifted over a match of the whole frame, in stops.
        var maxLift: Float = 1
        /// How much of the frame's darkest level is taken off as black, and the most that can be.
        var blackShare: Float = 0.6
        var blackCap: Float = 0.025
        var contrast: Float = 1.15
        /// A frame whose brightest parts fall short of `bright` has its upper half stretched
        /// toward it, by at most `maxStretch` times the contrast.
        var bright: Float = 0.9
        var maxStretch: Float = 1.3
        /// Where the highlight shoulder starts, and where the frame's brightest parts end up.
        var knee: Float = 0.45
        var white: Float = 0.95
        var saturation: Float = 1.18
        /// How much of their colour highlights keep through the shoulder.
        var keep: Float = 0.6
    }

    static let standard = Settings()

    /// What a scan's file says in its metadata, so it can be told from a phone's photo later.
    static let mark = "Negative scan"
    /// How much of a film's softening a scan gets. The softening is there to take the edge
    /// off a phone's sharpening, and a scan was never sharpened.
    static let softening: Float = 0.4

    /// A picture's metadata with the scan's mark added.
    static func marked(_ properties: [String: Any]) -> [String: Any] {
        var properties = properties
        var exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        exif[kCGImagePropertyExifUserComment as String] = mark
        properties[kCGImagePropertyExifDictionary as String] = exif
        return properties
    }

    /// True for a picture this app scanned from a raw frame, going by its metadata.
    static func made(_ properties: [String: Any]) -> Bool {
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let comment = exif?[kCGImagePropertyExifUserComment as String] as? String
        return comment?.hasPrefix(mark) == true
    }

    /// Below this the raw frame and the phone's picture are not the same scene.
    static let minLikeness: Float = 0.78
    /// Gains outside this range mean something is wrong with the frame, not that it is dark.
    static let gainRange: ClosedRange<Float> = 0.4...24
    /// The grid both pictures are measured on.
    private static let grid = 64
    static let pivot: Float = 0.18

    /// The raw file's light, linear and untouched: no tone curve, no sharpening, white at 1.
    /// - Parameter scale: 1 for the full frame. Smaller is much quicker, for measuring.
    static func light(from data: Data, scale: Float = 1, settings: Settings = standard) -> CIImage? {
        guard let filter = CIRAWFilter(imageData: data, identifierHint: "com.adobe.raw-image") else { return nil }
        filter.scaleFactor = min(max(scale, 0.05), 1)
        filter.baselineExposure = 0
        filter.shadowBias = 0
        filter.boostAmount = 0
        filter.isGamutMappingEnabled = false
        filter.extendedDynamicRangeAmount = 0
        if filter.isLocalToneMapSupported { filter.localToneMapAmount = settings.localToneMap }
        if filter.isSharpnessSupported { filter.sharpnessAmount = 0 }
        if filter.isContrastSupported { filter.contrastAmount = 0 }
        if filter.isDetailSupported { filter.detailAmount = 0 }
        guard let image = filter.outputImage, !image.extent.isInfinite, image.extent.width >= 1, image.extent.height >= 1 else { return nil }
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    /// The picture the phone itself made of a raw file's shot, which such files carry, upright.
    static func preview(from data: Data) -> CIImage? {
        guard let filter = CIRAWFilter(imageData: data, identifierHint: "com.adobe.raw-image"),
              let preview = filter.previewImage, let full = filter.outputImage,
              !preview.extent.isInfinite, !full.extent.isInfinite
        else { return nil }
        // The raw picture comes out upright. The preview may or may not: if it is lying on
        // its side next to the raw picture, the file's orientation is what turns it.
        let tall = full.extent.height > full.extent.width, previewTall = preview.extent.height > preview.extent.width
        let upright = tall == previewTall ? preview : preview.oriented(filter.orientation)
        return upright.transformed(by: CGAffineTransform(translationX: -upright.extent.minX, y: -upright.extent.minY))
    }

    /// The camera's metadata from a raw file.
    static func properties(from data: Data) -> [String: Any] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let found = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else { return [:] }
        return found
    }

    /// How to render a raw frame so it sits with the phone's own picture of the same shot.
    /// Returns nil when the raw frame can't be trusted; the caller then uses the phone's picture.
    /// - Parameter light: The raw frame's light. A small copy is enough.
    static func plan(light: CIImage, like reference: CIImage, engine: FilmEngine = .shared, settings: Settings = standard) -> Plan? {
        let a = light.extent, b = reference.extent
        guard !a.isInfinite, !b.isInfinite, a.width >= 1, a.height >= 1, b.width >= 1, b.height >= 1 else { return nil }
        // Same shape, or it is not the same frame (a different crop or a turned picture).
        guard abs(a.width / a.height - b.width / b.height) < 0.03 * (b.width / b.height) else { return nil }
        guard let raw = engine.brightnessGrid(light, size: grid), let phone = engine.brightnessGrid(reference, size: grid) else { return nil }
        return Scan.plan(raw: raw, phone: phone, settings: settings)
    }

    /// The base render of a raw frame, matched to the phone's own picture of the same shot.
    /// Returns nil when the raw frame can't be trusted; the caller then uses the phone's picture.
    static func render(_ data: Data, like reference: CIImage, engine: FilmEngine = .shared, settings: Settings = standard) -> Result? {
        guard let small = light(from: data, scale: 0.125, settings: settings),
              let found = Scan.plan(light: small, like: reference, engine: engine, settings: settings),
              let full = light(from: data, settings: settings),
              let image = engine.base(full, plan: found, settings: settings)
        else { return nil }
        return Result(image: image, plan: found)
    }

    // MARK: Measuring

    /// The plan for a frame, from brightness grids of its raw light and of the phone's picture.
    /// Nil when the two are not the same scene or the numbers make no sense.
    static func plan(raw: [Float], phone: [Float], settings: Settings = standard) -> Plan? {
        let count = min(raw.count, phone.count)
        guard count >= 16 else { return nil }
        // A frame with nothing in it is a decode that failed, not a dark scene.
        guard let brightest = raw.max(), brightest > 1e-5 else { return nil }
        let alike = likeness(raw: raw, phone: phone)
        guard alike >= minLikeness else { return nil }

        // Exposure. The phone's picture is the meter: match its midtones, where the subject
        // usually is, and let the highlights fall where they fall. That is exposing for the
        // subject, as a film photographer does.
        let order = (0..<count).sorted { phone[$0] < phone[$1] }
        let from = Int(Float(count) * settings.band.lowerBound), to = max(from + 1, Int(Float(count) * settings.band.upperBound))
        let whole = ratio(raw: raw, phone: phone, over: order)
        let middle = ratio(raw: raw, phone: phone, over: Array(order[from..<min(to, count)]))
        guard whole.isFinite, middle.isFinite, whole > 0, middle > 0 else { return nil }
        let gain = min(middle, whole * powf(2, settings.maxLift)) * powf(2, settings.offset)
        guard gainRange.contains(gain) else { return nil }

        // Black and white, from the frame itself.
        var levels = [Float](repeating: 0, count: count)
        for i in 0..<count { levels[i] = max(raw[i], 0) * gain }
        levels.sort()
        func level(_ share: Float) -> Float { levels[min(count - 1, Int(Float(count) * share))] }
        let black = min(settings.blackShare * level(0.005), settings.blackCap)
        var high = max(level(0.995) - black, 0) / (1 - black)
        if high > 0 { high = pivot * powf(high / pivot, settings.contrast) }

        // Nothing near white in the frame (haze, flat light): stretch the upper half toward it.
        var highlights: Float = 1
        if high < settings.bright, high > pivot * 1.2 {
            highlights = min(settings.maxStretch, logf(settings.bright / pivot) / logf(high / pivot))
            high = pivot * powf(high / pivot, highlights)
        }
        // Much brighter than white (sky, lamps): a shoulder long enough to bring it in under white.
        let room = settings.white - settings.knee, over = max(high, settings.white) - settings.knee
        let length: Float = over > room + 1e-3 ? room * over / (over - room) : 1e6

        return Plan(gain: gain, black: black, contrast: settings.contrast, highlights: highlights, knee: settings.knee, length: length, likeness: alike)
    }

    /// How many times brighter the phone's picture is than the raw light, over the given cells,
    /// by log-average (the usual measure of how bright a picture is).
    static func ratio(raw: [Float], phone: [Float], over cells: [Int]) -> Float {
        guard !cells.isEmpty else { return .nan }
        var sum = 0.0
        for i in cells {
            sum += log(Double(max(phone[i], 0)) + 0.001) - log(Double(max(raw[i], 0)) + 0.001)
        }
        return Float(exp(sum / Double(cells.count)))
    }

    /// How well the light and dark areas of two brightness grids line up: plain correlation,
    /// in log brightness. 1 is the same scene.
    static func likeness(raw: [Float], phone: [Float]) -> Float {
        let count = min(raw.count, phone.count)
        guard count > 1 else { return 0 }
        var logsA = [Double](repeating: 0, count: count), logsB = [Double](repeating: 0, count: count)
        var meanA = 0.0, meanB = 0.0
        for i in 0..<count {
            logsA[i] = log(Double(max(raw[i], 0)) + 0.004)
            logsB[i] = log(Double(max(phone[i], 0)) + 0.004)
            meanA += logsA[i]
            meanB += logsB[i]
        }
        meanA /= Double(count)
        meanB /= Double(count)
        var cov = 0.0, varA = 0.0, varB = 0.0
        for i in 0..<count {
            let da = logsA[i] - meanA, db = logsB[i] - meanB
            cov += da * db
            varA += da * da
            varB += db * db
        }
        // Two frames with no light and dark in them (a blank wall) can't disagree. One blank
        // frame against a picture with something in it is not the same scene.
        let flatA = varA < 1e-6, flatB = varB < 1e-6
        if flatA || flatB { return flatA && flatB ? 1 : 0 }
        return Float(cov / (varA * varB).squareRoot())
    }

    static func kernelArguments(plan: Plan, settings: Settings) -> (CIVector, CIVector) {
        (
            CIVector(x: CGFloat(plan.gain), y: CGFloat(plan.black), z: CGFloat(plan.contrast), w: CGFloat(plan.highlights)),
            CIVector(x: CGFloat(plan.knee), y: CGFloat(plan.length), z: CGFloat(settings.saturation), w: CGFloat(settings.keep))
        )
    }
}
