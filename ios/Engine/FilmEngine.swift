import CoreImage
import Foundation
import simd

/// Turns a photo into its film version. One shared instance; safe to call from any thread.
final class FilmEngine {
    static let shared = FilmEngine()

    static let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Long edge of the halation map, in pixels. The glow is wide and soft, so it is
    /// built small and scaled up, which also keeps tiny specular dots from glowing.
    private static let halationLongEdge: CGFloat = 384
    /// Width of the ramp above a look's halation threshold. The finish kernel uses the same number.
    private static let halationKnee: Float = 0.14
    /// Long edge of the bloom map. Finer than the halation map, since the bloom is a narrow blur.
    private static let bloomLongEdge: CGFloat = 768

    let context: CIContext
    private let developKernel: CIColorKernel
    private let isolateKernel: CIColorKernel
    private let finishKernel: CIColorKernel
    private let baseKernel: CIColorKernel

    init() {
        let bundle = Bundle(for: FilmEngine.self)
        guard let url = bundle.url(forResource: "default", withExtension: "metallib"),
              let data = try? Data(contentsOf: url)
        else { fatalError("The film kernels (default.metallib) are missing from the bundle.") }
        do {
            developKernel = try CIColorKernel(functionName: "filmDevelop", fromMetalLibraryData: data)
            isolateKernel = try CIColorKernel(functionName: "filmIsolate", fromMetalLibraryData: data)
            finishKernel = try CIColorKernel(functionName: "filmFinish", fromMetalLibraryData: data)
            baseKernel = try CIColorKernel(functionName: "filmBase", fromMetalLibraryData: data)
        } catch {
            fatalError("The film kernels failed to load: \(error)")
        }
        context = CIContext(options: [
            .workingColorSpace: Self.linearSRGB,
            .workingFormat: NSNumber(value: CIFormat.RGBAh.rawValue),
            .cacheIntermediates: false,
        ])
    }

    /// The film version of `source`. Nothing is rendered until the result is drawn or written.
    /// - Parameters:
    ///   - seed: Changes the grain pattern. Use a different value per video frame.
    ///   - draft: Skips the softening blur. For the live viewfinder, where frames are
    ///     small enough that it wouldn't show and every pass costs frame rate.
    ///   - balance: The photo's own colour correction, from `Balance`. Goes in ahead of the film.
    ///   - soften: How much of the look's softening to apply. Less than 1 for pictures that were never sharpened.
    func develop(
        _ source: CIImage, look: Look, adjust: Adjust = Adjust(), seed: UInt32 = 17, draft: Bool = false,
        balance: SIMD3<Float> = Balance.none, soften: Float = 1
    ) -> CIImage {
        let placed = source.extent
        guard !placed.isInfinite, placed.width >= 1, placed.height >= 1 else { return source }

        // Work with the frame's corner at zero, so grain coordinates start there.
        let origin = CGAffineTransform(translationX: -placed.minX, y: -placed.minY)
        let src = source.transformed(by: origin)
        let extent = CGRect(x: 0, y: 0, width: placed.width, height: placed.height)
        let frameLong = Float(max(extent.width, extent.height))

        // Stage 2: take the edge off phone sharpening.
        var soft = src
        let softSigma = look.soften * soften * frameLong
        if softSigma > 0.3, !draft {
            soft = src.clampedToExtent().applyingGaussianBlur(sigma: Double(softSigma)).cropped(to: extent)
        }

        // Stages 3 and 4: tone and colour.
        let u = Uniforms(look: look, adjust: adjust, balance: balance)
        guard let dev = developKernel.apply(extent: extent, arguments: [
            soft, u.misc, u.wb, u.curve, u.black, u.shadowTint, u.highTint,
            u.hueA, u.hueB, u.chromaA, u.chromaB, u.lightA, u.lightB, look.keep,
            CIVector(x: extent.width, y: extent.height, z: CGFloat(look.vignette), w: 0),
        ]) else { return source }

        // Stage 5: the halation map. Isolate highlights at low resolution, blur them wide.
        let halAmount = look.halation.amount * adjust.halation
        var hal = CIImage(color: .black).cropped(to: extent)
        if halAmount > 0 {
            let scale = min(1, Self.halationLongEdge / CGFloat(frameLong))
            // The developed frame gives the glow its colour. The frame as shot says where the light sources are.
            let small = Self.shrunk(dev, by: scale), shot = Self.shrunk(src, by: scale)
            let mapLong = Float(max(small.extent.width, small.extent.height))
            // Two blurs in a row, the second 1.6 times wider, are one blur of this size.
            let sigma = max(0.5, look.halation.radius * mapLong) * (1 + 1.6 * 1.6).squareRoot()
            if let isolated = isolateKernel.apply(extent: small.extent, arguments: [small, shot, look.halation.threshold, Self.halationKnee]) {
                let blurred = isolated.clampedToExtent().applyingGaussianBlur(sigma: Double(sigma)).cropped(to: small.extent)
                hal = blurred.clampedToExtent()
                    .transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
                    .cropped(to: extent)
            }
        }

        // Bloom: a softly blurred copy of the developed frame. The finish kernel mixes some of it back in.
        var glow = dev
        if look.bloom.amount > 0 {
            let scale = min(1, Self.bloomLongEdge / CGFloat(frameLong))
            let small = Self.shrunk(dev, by: scale)
            let mapLong = Float(max(small.extent.width, small.extent.height))
            let sigma = max(0.5, look.bloom.radius * mapLong)
            glow = small.clampedToExtent().applyingGaussianBlur(sigma: Double(sigma)).cropped(to: small.extent)
                .clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
                .cropped(to: extent)
        }

        // Stage 6 and the blend with the original.
        let halP = CIVector(x: CGFloat(look.halation.tint.x), y: CGFloat(look.halation.tint.y), z: CGFloat(look.halation.tint.z), w: CGFloat(halAmount))
        let grainA = CIVector(x: CGFloat(look.grain.amount * adjust.grain), y: CGFloat(look.grain.cells), z: CGFloat(look.grain.chroma), w: CGFloat(seed % 65536))
        let grainB = CIVector(x: CGFloat(look.grain.shadows), y: CGFloat(look.grain.highlights), z: CGFloat(frameLong), w: CGFloat(min(max(adjust.strength, 0), 1)))
        guard let out = finishKernel.apply(extent: extent, arguments: [
            dev, hal, glow, src, halP, grainA, grainB, look.halation.threshold, look.bloom.amount,
        ]) else { return source }

        return out.cropped(to: extent).transformed(by: origin.inverted())
    }

    /// A smaller copy of an image, for the maps that are built small and scaled back up.
    private static func shrunk(_ image: CIImage, by scale: CGFloat) -> CIImage {
        scale < 1
            ? image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
            : image
    }

    /// The base render of a raw frame's light to its plan (see `Scan`): exposure, black,
    /// contrast, and a shoulder that eases the highlights in instead of clipping them.
    func base(_ light: CIImage, plan: Scan.Plan, settings: Scan.Settings) -> CIImage? {
        let (p, q) = Scan.kernelArguments(plan: plan, settings: settings)
        return baseKernel.apply(extent: light.extent, arguments: [light, p, q])
    }

    /// Renders an image once and hands back the finished pixels. For a picture that feeds
    /// several outputs (a raw frame costs a lot to decode), so the work isn't repeated for each.
    func settled(_ image: CIImage) -> CIImage? {
        let extent = image.extent
        guard !extent.isInfinite, extent.width >= 1, extent.height >= 1,
              let space = CGColorSpace(name: CGColorSpace.linearSRGB),
              let pixels = context.createCGImage(image, from: extent, format: .RGBA16, colorSpace: space)
        else { return nil }
        return CIImage(cgImage: pixels).transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
    }

    /// The brightness of an image on a `size` by `size` grid, in linear light, row by row.
    /// The image is squeezed to fit, so two pictures of one scene give grids that line up.
    func brightnessGrid(_ image: CIImage, size: Int) -> [Float]? {
        let extent = image.extent
        guard !extent.isInfinite, extent.width >= 1, extent.height >= 1, size > 0 else { return nil }
        let sy = CGFloat(size) / extent.height, sx = CGFloat(size) / extent.width
        // Edges are extended before shrinking, so the border pixels aren't mixed with nothing.
        let small = image.clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
        let bounds = CGRect(x: (extent.minX * sx).rounded(), y: (extent.minY * sy).rounded(), width: CGFloat(size), height: CGFloat(size))
        var pixels = [Float](repeating: 0, count: size * size * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(small, toBitmap: base, rowBytes: size * 4 * MemoryLayout<Float>.size, bounds: bounds, format: .RGBAf, colorSpace: Self.linearSRGB)
        }
        var grid = [Float](repeating: 0, count: size * size)
        for i in 0..<(size * size) {
            let o = i * 4
            let r = pixels[o], g = pixels[o + 1], b = pixels[o + 2]
            let y: Float = 0.2126 * r + 0.7152 * g + 0.0722 * b
            guard y.isFinite else { return nil }
            grid[i] = max(y, 0)
        }
        return grid
    }

    /// An image as HEIC data in Display P3. Metadata set on the image (`settingProperties`) is kept.
    func heicData(_ image: CIImage, quality: CGFloat = 0.9) -> Data? {
        guard let p3 = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        return context.heifRepresentation(
            of: image, format: .RGBA8, colorSpace: p3,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality])
    }

    /// An image as a file to keep: HEIC where the device can write it, JPEG otherwise.
    func fileData(_ image: CIImage) -> (data: Data, type: String)? {
        if let heic = heicData(image) { return (heic, "heic") }
        if let jpeg = jpegData(image, quality: 0.95) { return (jpeg, "jpg") }
        return nil
    }

    /// Draws an image into an 8-bit sRGB bitmap.
    func cgImage(_ image: CIImage) -> CGImage? {
        context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: Self.sRGB)
    }

    /// An image as sRGB JPEG data. Metadata set on the image (`settingProperties`) is kept.
    func jpegData(_ image: CIImage, quality: CGFloat = 0.92) -> Data? {
        context.jpegRepresentation(
            of: image, colorSpace: Self.sRGB,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality])
    }

    /// Writes an image as an sRGB JPEG. Metadata set on the image (`settingProperties`) is kept.
    func writeJPEG(_ image: CIImage, to url: URL, quality: CGFloat = 0.92) throws {
        try context.writeJPEGRepresentation(
            of: image, to: url, colorSpace: Self.sRGB,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality])
    }
}

/// A look and its adjustments, packed the way the kernels take them.
private struct Uniforms {
    let misc: CIVector, wb: CIVector, curve: CIVector, black: CIVector
    let shadowTint: CIVector, highTint: CIVector
    let hueA: CIVector, hueB: CIVector, chromaA: CIVector, chromaB: CIVector, lightA: CIVector, lightB: CIVector

    init(look: Look, adjust: Adjust, balance: SIMD3<Float>) {
        let gain = powf(2, look.exposure + adjust.exposure)
        misc = Self.vec4(gain, look.shadowRange, look.saturation, look.density)

        // Warmth trades red against blue around the look's own balance.
        let k = adjust.warmth * 0.16
        wb = Self.vec3([look.wb.x * (1 + k) * balance.x, look.wb.y * balance.y, look.wb.z * (1 - k) * balance.z])
        curve = Self.vec4(look.contrast, look.pivot, look.knee, look.white)

        // Shadows: 0 keeps the look's own floor (warm brown-black in every reference set).
        // Positive swings the floor and the low-mid tint to green-cyan, negative warmer.
        let t = min(1, abs(adjust.shadows))
        let cool = adjust.shadows >= 0
        func luma(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
        func atLuma(_ c: SIMD3<Float>, _ y: Float) -> SIMD3<Float> { c * (y / luma(c)) }
        // A cool floor needs a little level to read as a colour, so it never sits below 0.005.
        let floorTarget = cool
            ? atLuma([0.55, 1.0, 1.12], max(luma(look.black), 0.005))
            : atLuma([1.5, 0.92, 0.6], luma(look.black))
        let tintTarget: SIMD3<Float> = cool ? [0.88, 1.03, 1.08] : [1.12, 0.98, 0.84]
        black = Self.vec3(simd_mix(look.black, floorTarget, SIMD3(repeating: t)))
        shadowTint = Self.vec3(simd_mix(look.shadowTint, tintTarget, SIMD3(repeating: t)))
        highTint = Self.vec3(look.highlightTint)

        let b = look.bands
        let rad = Float.pi / 180
        hueA = Self.vec4(b[0].hueShift * rad, b[1].hueShift * rad, b[2].hueShift * rad, b[3].hueShift * rad)
        hueB = Self.vec4(b[4].hueShift * rad, b[5].hueShift * rad, b[6].hueShift * rad, b[7].hueShift * rad)
        chromaA = Self.vec4(b[0].chroma, b[1].chroma, b[2].chroma, b[3].chroma)
        chromaB = Self.vec4(b[4].chroma, b[5].chroma, b[6].chroma, b[7].chroma)
        lightA = Self.vec4(b[0].lightness, b[1].lightness, b[2].lightness, b[3].lightness)
        lightB = Self.vec4(b[4].lightness, b[5].lightness, b[6].lightness, b[7].lightness)
    }

    private static func vec3(_ v: SIMD3<Float>) -> CIVector {
        CIVector(x: CGFloat(v.x), y: CGFloat(v.y), z: CGFloat(v.z))
    }

    private static func vec4(_ x: Float, _ y: Float, _ z: Float, _ w: Float) -> CIVector {
        CIVector(x: CGFloat(x), y: CGFloat(y), z: CGFloat(z), w: CGFloat(w))
    }
}
