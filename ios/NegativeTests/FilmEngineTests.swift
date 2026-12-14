import CoreImage
import UIKit
import XCTest
@testable import Negative

/// Checks the native film engine against the web app it was ported from.
/// `before.jpg` is the stock demo photo; `ref-<look>.jpg` is what the web
/// pipeline makes of it (`node scripts/tune.cjs --in public/demo --edge 1600`).
final class FilmEngineTests: XCTestCase {
    private let engine = FilmEngine.shared

    private func fixture(_ name: String) throws -> CIImage {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "jpg"), "missing \(name).jpg")
        return try XCTUnwrap(CIImage(contentsOf: url))
    }

    /// Shrinks an image to a small grid of 8-bit sRGB pixels, which averages the grain away.
    private func grid(_ image: CGImage, width: Int = 96, height: Int = 64) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: FilmEngine.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    /// Mean and worst per-channel difference between two images, in 8-bit levels.
    /// The default grid is fine enough to catch a wrong region and coarse enough
    /// that grain and hard edges, which never line up exactly, average out.
    private func difference(_ a: CGImage, _ b: CGImage, width: Int = 96, height: Int = 64) -> (mean: Double, worst: Double) {
        let pa = grid(a, width: width, height: height), pb = grid(b, width: width, height: height)
        var sum = 0.0, worst = 0.0, count = 0.0
        for i in stride(from: 0, to: pa.count, by: 4) {
            for c in 0..<3 {
                let d = abs(Double(pa[i + c]) - Double(pb[i + c]))
                sum += d
                worst = max(worst, d)
                count += 1
            }
        }
        return (sum / count, worst)
    }

    /// The worst per-channel difference once both images are averaged over a
    /// 12 by 8 grid of regions. The regions are averaged from the fine grid here.
    /// Asking Core Graphics for a 12 by 8 picture samples too few pixels, so a
    /// film with coarse grain read as up to 8 levels off when the real gap was 2.
    private func worstRegion(_ a: CGImage, _ b: CGImage) -> Double {
        let width = 96, height = 64, block = 8
        let pa = grid(a, width: width, height: height), pb = grid(b, width: width, height: height)
        var worst = 0.0
        for by in 0..<(height / block) {
            for bx in 0..<(width / block) {
                for c in 0..<3 {
                    var sum = 0.0
                    for y in 0..<block {
                        for x in 0..<block {
                            let i = ((by * block + y) * width + bx * block + x) * 4 + c
                            sum += Double(pa[i]) - Double(pb[i])
                        }
                    }
                    worst = max(worst, abs(sum) / Double(block * block))
                }
            }
        }
        return worst
    }

    /// Saves a picture next to the build log when the workflow asks for it.
    private func keep(_ image: CGImage, as name: String) {
        guard let dir = ProcessInfo.processInfo.environment["NEG_OUT"],
              let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.9) else { return }
        try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".jpg"))
    }

    func testEveryLookMatchesTheWebApp() throws {
        let source = try fixture("before")
        for look in Look.all {
            let film = try XCTUnwrap(engine.cgImage(engine.develop(source, look: look)), look.id)
            keep(film, as: "native-\(look.id)")
            let reference = try XCTUnwrap(engine.cgImage(try fixture("ref-\(look.id)")))
            // Overall colour and tone, then a coarse pass that would catch one area going wrong.
            let fine = difference(film, reference)
            let region = worstRegion(film, reference)
            print(String(format: "LOOKDIFF %@ mean=%.2f region-worst=%.1f", look.id, fine.mean, region))
            XCTAssertLessThan(fine.mean, 2.5, "\(look.name) drifted from the web app")
            XCTAssertLessThan(region, 6, "\(look.name) has a region far from the web app")
        }
    }

    func testTheLookActuallyChangesThePhoto() throws {
        let source = try fixture("before")
        let original = try XCTUnwrap(engine.cgImage(source))
        for look in Look.all {
            let film = try XCTUnwrap(engine.cgImage(engine.develop(source, look: look)))
            XCTAssertGreaterThan(difference(film, original).mean, 4, "\(look.name) did nothing")
        }
    }

    func testFrameSizeAndPlacementSurvive() throws {
        let source = try fixture("before").transformed(by: CGAffineTransform(translationX: 40, y: -25))
        let film = engine.develop(source, look: .riviera)
        XCTAssertEqual(film.extent, source.extent)
    }

    func testStrengthZeroIsTheOriginal() throws {
        let source = try fixture("before")
        var adjust = Adjust()
        adjust.strength = 0
        let film = try XCTUnwrap(engine.cgImage(engine.develop(source, look: .dune, adjust: adjust)))
        let original = try XCTUnwrap(engine.cgImage(source))
        XCTAssertLessThan(difference(film, original).mean, 0.6)
    }

    func testGrainFollowsTheSeed() throws {
        let source = try fixture("before").cropped(to: CGRect(x: 400, y: 300, width: 256, height: 256))
        func pixels(_ seed: UInt32) throws -> [UInt8] {
            let image = try XCTUnwrap(engine.cgImage(engine.develop(source, look: .alpine, seed: seed)))
            return grid(image, width: 256, height: 256)
        }
        let a = try pixels(17), again = try pixels(17), b = try pixels(900)
        XCTAssertEqual(a, again, "the same seed should give the same grain")
        XCTAssertNotEqual(a, b, "a different seed should give different grain")
    }

    func testRecipeRoundTrips() throws {
        var recipe = Recipe(look: "coast")
        recipe.adjust.exposure = 0.3
        let data = try JSONEncoder().encode(recipe)
        XCTAssertEqual(try JSONDecoder().decode(Recipe.self, from: data), recipe)
    }
}
