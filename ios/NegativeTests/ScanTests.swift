import CoreImage
import ImageIO
import UIKit
import XCTest
@testable import Negative

/// Checks the raw path: how a raw frame is exposed against the phone's own picture, what the
/// base render does to light, and the film frame's shape. Real raw files are read when the
/// workflow puts some in `NEG_RAW`; without them those tests have nothing to do and pass.
final class ScanTests: XCTestCase {
    private let engine = FilmEngine.shared

    /// A made-up scene on a grid: light at the top, dark at the bottom, a bright patch on one side.
    private func scene(_ size: Int = 64) -> [Float] {
        var grid = [Float](repeating: 0, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                var v = 0.02 + 0.3 * Float(size - y) / Float(size)
                if x > size / 2, y > size / 3, y < size / 2 { v += 0.4 }
                grid[y * size + x] = v
            }
        }
        return grid
    }

    func testExposureIsHowMuchBrighterThePhonesPictureIs() throws {
        let raw = scene()
        let plan = try XCTUnwrap(Scan.plan(raw: raw, phone: raw.map { $0 * 3 }))
        XCTAssertEqual(plan.gain, 3, accuracy: 0.2)
        XCTAssertGreaterThan(plan.likeness, 0.99)
    }

    /// The phone darkens bright skies. That must not make the raw scan expose its subject darker.
    func testExposureFollowsTheSubjectNotTheSky() throws {
        let raw = scene()
        let phone = raw.map { $0 < 0.2 ? $0 * 3 : 0.6 + ($0 - 0.2) * 0.5 }
        let plan = try XCTUnwrap(Scan.plan(raw: raw, phone: phone))
        let whole = Scan.ratio(raw: raw, phone: phone, over: Array(0..<raw.count))
        XCTAssertGreaterThan(plan.gain, whole * 1.05)
        XCTAssertEqual(plan.gain, 2.82, accuracy: 0.25)
    }

    func testADifferentSceneIsNotTrusted() {
        let raw = scene()
        let upsideDown = Array(raw.reversed())
        XCTAssertLessThan(Scan.likeness(raw: raw, phone: upsideDown), Scan.minLikeness)
        XCTAssertNil(Scan.plan(raw: raw, phone: upsideDown))
        // Locally brightened shadows, as the phone does, are still the same scene.
        let lifted = raw.map { powf($0, 0.6) }
        XCTAssertGreaterThan(Scan.likeness(raw: raw, phone: lifted), 0.9)
        // A raw frame that decoded to nothing is not a dark scene.
        let nothing = [Float](repeating: 0, count: raw.count)
        XCTAssertNil(Scan.plan(raw: nothing, phone: raw))
        XCTAssertEqual(Scan.likeness(raw: [Float](repeating: 0.2, count: raw.count), phone: raw), 0)
    }

    /// Black and white are set per frame: a hazy frame is stretched, a frame with a bright sky gets a long shoulder.
    func testLevelsAreSetPerFrame() throws {
        var hazy = [Float](repeating: 0, count: 4096)
        for i in 0..<hazy.count { hazy[i] = 0.05 + 0.25 * Float(i % 64) / 63 }
        let flat = try XCTUnwrap(Scan.plan(raw: hazy, phone: hazy))
        XCTAssertEqual(flat.gain, 1, accuracy: 0.01)
        XCTAssertEqual(flat.highlights, Scan.standard.maxStretch, accuracy: 0.001)
        XCTAssertEqual(flat.black, Scan.standard.blackCap, accuracy: 0.001)
        XCTAssertGreaterThan(flat.length, 1000)

        var sky = hazy
        for i in 0..<(sky.count / 3) { sky[i] = 1.5 }
        let bright = try XCTUnwrap(Scan.plan(raw: sky, phone: sky.map { min($0, 0.8) }))
        XCTAssertEqual(bright.highlights, 1)
        XCTAssertLessThan(bright.length, 2)
        // The sky itself lands just under white.
        var top: Float = (1.5 * bright.gain - bright.black) / (1 - bright.black)
        top = Scan.pivot * powf(top / Scan.pivot, bright.contrast)
        let over: Float = top - bright.knee
        let landed: Float = bright.knee + bright.length * over / (bright.length + over)
        XCTAssertEqual(landed, Scan.standard.white, accuracy: 0.01)
    }

    /// One row of pixels of the base render of a grey ramp from 0 to 1, as linear values.
    private func baseOfRamp(plan: Scan.Plan) throws -> [Float] {
        let width = 256
        let ramp = try XCTUnwrap(CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: CGFloat(width), y: 0),
            "inputColor0": try XCTUnwrap(CIColor(red: 0, green: 0, blue: 0, colorSpace: FilmEngine.linearSRGB)),
            "inputColor1": try XCTUnwrap(CIColor(red: 1, green: 1, blue: 1, colorSpace: FilmEngine.linearSRGB)),
        ])?.outputImage).cropped(to: CGRect(x: 0, y: 0, width: width, height: 4))
        let image = try XCTUnwrap(engine.base(ramp, plan: plan, settings: Scan.standard))
        var pixels = [Float](repeating: 0, count: width * 4)
        pixels.withUnsafeMutableBytes { buffer in
            engine.context.render(
                image, toBitmap: buffer.baseAddress!, rowBytes: width * 4 * MemoryLayout<Float>.size,
                bounds: CGRect(x: 0, y: 1, width: width, height: 1), format: .RGBAf, colorSpace: FilmEngine.linearSRGB)
        }
        return stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] }
    }

    func testBaseRenderEasesHighlightsIn() throws {
        let plan = Scan.Plan(gain: 4, black: 0, contrast: 1, highlights: 1, knee: 0.45, length: 0.58, likeness: 1)
        let out = try baseOfRamp(plan: plan)
        // Never brighter than white and never going back down.
        for i in 1..<out.count {
            XCTAssertGreaterThanOrEqual(out[i], out[i - 1] - 0.002, "the ramp turned back at \(i)")
            XCTAssertLessThanOrEqual(out[i], 1.001)
        }
        // Light four times over white comes in just under white instead of clipping.
        XCTAssertEqual(try XCTUnwrap(out.last), 0.948, accuracy: 0.02)
        // Under the knee, light is simply multiplied: raw 0.05 becomes 0.2.
        let expected: Float = 13.0 / 255 * 4
        XCTAssertEqual(out[13], expected, accuracy: 0.03)
        // Above it, the same step in light makes a smaller and smaller step in the picture.
        XCTAssertLessThan(out[250] - out[200], (out[100] - out[50]) * 0.5)
    }

    func testBaseRenderTakesBlackOff() throws {
        let plan = Scan.Plan(gain: 1, black: 0.02, contrast: 1, highlights: 1, knee: 0.45, length: 1e6, likeness: 1)
        let out = try baseOfRamp(plan: plan)
        XCTAssertEqual(out[2], 0, accuracy: 0.002)
        // Raw 0.2 with 0.02 taken off, rescaled so white stays white.
        let expected: Float = (51.5 / 256 - 0.02) / 0.98
        XCTAssertEqual(out[51], expected, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(out.last), 1, accuracy: 0.01)
    }

    /// A scan says so in its file, which is how the lab later knows to soften it less.
    func testAScanIsMarkedInItsFile() throws {
        let picture = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48))
        XCTAssertFalse(Scan.made(picture.properties))
        let scan = picture.settingProperties(Scan.marked([:]))
        XCTAssertTrue(Scan.made(scan.properties))
        let file = try XCTUnwrap(engine.fileData(scan))
        let back = try XCTUnwrap(CIImage(data: file.data))
        print("RAWSCAN mark kept in a \(file.type) file: \(Scan.made(back.properties))")
        XCTAssertTrue(Scan.made(back.properties), "the mark was lost when the scan was written as \(file.type)")
    }

    func testFilmFrameIsThreeByTwo() {
        let landscape = Frame.crop(CIImage(color: .gray).cropped(to: CGRect(x: 10, y: 20, width: 4032, height: 3024)))
        XCTAssertEqual(landscape.extent, CGRect(x: 0, y: 0, width: 4032, height: 2688))
        let portrait = Frame.crop(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 3024, height: 4032)))
        XCTAssertEqual(portrait.extent, CGRect(x: 0, y: 0, width: 2688, height: 4032))
        let already = Frame.crop(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 3000, height: 2000)))
        XCTAssertEqual(already.extent, CGRect(x: 0, y: 0, width: 3000, height: 2000))
        let panorama = Frame.crop(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 4000, height: 1000)))
        XCTAssertEqual(panorama.extent, CGRect(x: 0, y: 0, width: 4000, height: 1000))
    }

    // MARK: Real raw files

    private var rawFiles: [URL] {
        guard let dir = ProcessInfo.processInfo.environment["NEG_RAW"],
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        return names.filter { $0.lowercased().hasSuffix(".dng") }.sorted().map { URL(fileURLWithPath: dir).appendingPathComponent($0) }
    }

    private func keep(_ image: CIImage, as name: String, edge: CGFloat = 1600) {
        guard let dir = ProcessInfo.processInfo.environment["NEG_OUT"] else { return }
        let scale = min(1, edge / max(image.extent.width, image.extent.height))
        let small = scale < 1
            ? image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
            : image
        guard let picture = engine.cgImage(small), let data = UIImage(cgImage: picture).jpegData(compressionQuality: 0.92) else { return }
        try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".jpg"))
    }

    /// Brightness at a few percentiles of a grid, for the log.
    private func spread(_ grid: [Float]) -> String {
        let sorted = grid.sorted()
        let shares: [Double] = [0.01, 0.1, 0.5, 0.9, 0.99]
        var parts: [String] = []
        for share in shares {
            let index = min(sorted.count - 1, Int(Double(sorted.count) * share))
            parts.append(String(format: "%.4f", sorted[index]))
        }
        return parts.joined(separator: " ")
    }

    /// A full-size square from the middle of a picture, to judge sharpening and texture by.
    private func keepMiddle(_ image: CIImage, as name: String, size: CGFloat = 900) {
        let e = image.extent
        let square = CGRect(x: (e.midX - size / 2).rounded(), y: (e.midY - size / 2).rounded(), width: size, height: size).intersection(e)
        keep(image.cropped(to: square), as: name, edge: size)
    }

    /// The raw light itself as a 16-bit linear file at half brightness, so values up to 2 survive.
    /// Lets the base render be worked on away from the phone with the decoder's real output.
    private func keepLight(_ light: CIImage, as name: String) {
        guard let dir = ProcessInfo.processInfo.environment["NEG_OUT"], let space = CGColorSpace(name: CGColorSpace.linearSRGB) else { return }
        let halved = light.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -1.0])
        let data = engine.context.pngRepresentation(of: halved, format: .RGBA16, colorSpace: space, options: [:])
        try? data?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    /// The average colour of a picture in linear light, for the log.
    private func average(_ image: CIImage) -> String {
        let mean = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
        var pixel = [Float](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            engine.context.render(
                mean, toBitmap: buffer.baseAddress!, rowBytes: 4 * MemoryLayout<Float>.size,
                bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: FilmEngine.linearSRGB)
        }
        return String(format: "%.4f %.4f %.4f", pixel[0], pixel[1], pixel[2])
    }

    /// What the phone's raw decoder makes of a file before anything is asked of it, for the log.
    private func describe(_ data: Data, as name: String) {
        guard let filter = CIRAWFilter(imageData: data, identifierHint: "com.adobe.raw-image") else {
            print("RAWSCAN \(name) decoder: can't read this file here")
            return
        }
        print("RAWSCAN \(name) decoder: native=\(filter.nativeSize.width)x\(filter.nativeSize.height) orientation=\(filter.orientation.rawValue) version=\(filter.decoderVersion.rawValue)")
        print("RAWSCAN \(name) decoder: baseline=\(filter.baselineExposure) exposure=\(filter.exposure) boost=\(filter.boostAmount) boostShadow=\(filter.boostShadowAmount) shadowBias=\(filter.shadowBias)")
        print("RAWSCAN \(name) decoder: local=\(filter.isLocalToneMapSupported)/\(filter.localToneMapAmount) sharp=\(filter.isSharpnessSupported)/\(filter.sharpnessAmount)")
        print("RAWSCAN \(name) decoder: contrast=\(filter.isContrastSupported)/\(filter.contrastAmount) detail=\(filter.isDetailSupported)/\(filter.detailAmount)")
        print("RAWSCAN \(name) decoder: lumaNR=\(filter.isLuminanceNoiseReductionSupported)/\(filter.luminanceNoiseReductionAmount) colourNR=\(filter.isColorNoiseReductionSupported)/\(filter.colorNoiseReductionAmount)")
        print("RAWSCAN \(name) decoder: lens=\(filter.isLensCorrectionSupported)/\(filter.isLensCorrectionEnabled) gamut=\(filter.isGamutMappingEnabled) edr=\(filter.extendedDynamicRangeAmount)")
        print("RAWSCAN \(name) decoder: temperature=\(filter.neutralTemperature) tint=\(filter.neutralTint)")
        if let out = filter.outputImage { print("RAWSCAN \(name) decoder: as it comes, picture=\(out.extent.width)x\(out.extent.height)") }
        if let preview = filter.previewImage { print("RAWSCAN \(name) decoder: preview=\(preview.extent.width)x\(preview.extent.height)") }
    }

    /// Every raw file goes through the same steps the camera uses: scanned against the phone's
    /// own picture (each file carries one), trimmed, developed. The pictures are saved so they
    /// can be looked at; the checks are that the scan was trusted and came out sanely exposed.
    func testRawFilesBecomePictures() throws {
        let files = rawFiles
        print("RAWSCAN files=\(files.count)")
        for (index, url) in files.enumerated() {
            let name = String(format: "raw%02d", index)
            let data = try Data(contentsOf: url)
            describe(data, as: name)
            // How the decoder's own settings behave, for tuning: the raw light at three shares of the phone's local brightening.
            for share: Float in [0, 0.3, 1] {
                var settings = Scan.standard
                settings.localToneMap = share
                guard let light = Scan.light(from: data, scale: 0.25, settings: settings), let grid = engine.brightnessGrid(light, size: 64) else {
                    print(String(format: "RAWLIGHT %@ local=%.1f no light", name, share))
                    continue
                }
                print(String(
                    format: "RAWLIGHT %@ local=%.1f size=%.0fx%.0f percentiles(1,10,50,90,99)=%@ max=%.3f average=%@",
                    name, share, light.extent.width, light.extent.height, spread(grid), grid.max() ?? 0, average(light)))
                keepLight(light, as: String(format: "%@-light-local%.0f", name, share * 10))
            }
            guard let phone = Scan.preview(from: data) else {
                print("RAWSCAN \(name) \(url.lastPathComponent): no preview inside, skipped")
                continue
            }
            if let small = Scan.light(from: data, scale: 0.125), let raw = engine.brightnessGrid(small, size: 64), let reference = engine.brightnessGrid(phone, size: 64) {
                let whole = Scan.ratio(raw: raw, phone: reference, over: Array(0..<raw.count))
                let alike = Scan.likeness(raw: raw, phone: reference)
                print(String(
                    format: "RAWSCAN %@ measured ratio=%.3f likeness=%.3f light=%.0fx%.0f phone=%.0fx%.0f",
                    name, whole, alike, small.extent.width, small.extent.height, phone.extent.width, phone.extent.height))
                print("RAWSCAN \(name) phone-percentiles=\(spread(reference)) phone-average=\(average(phone))")
            }
            let started = Date()
            let result = try XCTUnwrap(Scan.render(data, like: phone, engine: engine), "\(url.lastPathComponent) was not trusted")
            let scan = Frame.crop(result.image)
            let film = engine.develop(scan, look: .acacia)
            _ = try XCTUnwrap(engine.jpegData(film))
            let seconds = Date().timeIntervalSince(started)
            print("RAWSCAN \(name) heic=\(engine.heicData(scan).map { "\($0.count / 1024) KB" } ?? "not written here")")

            // The scan should sit near the phone's picture in overall brightness: that is the whole point of anchoring.
            let after = try XCTUnwrap(engine.brightnessGrid(result.image, size: 64)), reference = try XCTUnwrap(engine.brightnessGrid(phone, size: 64))
            let compared = Scan.ratio(raw: after, phone: reference, over: Array(0..<after.count))
            let plan = result.plan
            print(String(
                format: "RAWSCAN %@ %@ size=%.0fx%.0f gain=%.2f likeness=%.3f black=%.3f highlights=%.2f shoulder=%.2f scan-vs-phone=%.2f seconds=%.1f",
                name, url.lastPathComponent, result.image.extent.width, result.image.extent.height,
                plan.gain, plan.likeness, plan.black, plan.highlights, min(plan.length, 99), compared, seconds))
            print("RAWSCAN \(name) scan-percentiles=\(spread(after))")
            XCTAssertGreaterThan(compared, 0.6, "\(name) came out far brighter than the phone's picture")
            XCTAssertLessThan(compared, 2.2, "\(name) came out far darker than the phone's picture")

            keep(phone, as: "\(name)-phone")
            keep(scan, as: "\(name)-scan")
            keep(film, as: "\(name)-acacia")
            keep(engine.develop(Frame.crop(phone), look: .acacia), as: "\(name)-acacia-from-phone")
            keep(engine.develop(scan, look: .garden), as: "\(name)-linen")
            print("RAWSCAN \(name) scan-average=\(average(result.image))")
            keepMiddle(phone, as: "\(name)-middle-phone")
            keepMiddle(result.image, as: "\(name)-middle-scan")
            keepMiddle(engine.develop(result.image, look: .acacia), as: "\(name)-middle-acacia")
            keepMiddle(engine.develop(phone, look: .acacia), as: "\(name)-middle-acacia-from-phone")

            // The same scan with none and with all of the phone's local brightening, to compare.
            for share: Float in [0, 1] {
                var settings = Scan.standard
                settings.localToneMap = share
                if let other = Scan.render(data, like: phone, engine: engine, settings: settings) {
                    keep(Frame.crop(other.image), as: String(format: "%@-scan-local%.0f", name, share * 10))
                }
            }
        }
    }
}
