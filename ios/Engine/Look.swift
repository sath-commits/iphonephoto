import Foundation
import simd

/// One hue band: how far to turn the hue, and what to do to chroma and lightness there.
struct Band {
    /// Degrees.
    var hueShift: Float
    var chroma: Float
    var lightness: Float

    init(_ hueShift: Float = 0, _ chroma: Float = 1, _ lightness: Float = 1) {
        self.hueShift = hueShift
        self.chroma = chroma
        self.lightness = lightness
    }
}

/// A film. Every look is a set of constants for the same pipeline.
/// These are the same numbers as `src/film/looks.ts` in the web app, which is
/// where looks are tuned against the film scans. Colour values are linear light.
struct Look: Identifiable {
    /// Light spreading a short way inside the film. Softens phone detail and makes brights glow.
    struct Bloom {
        /// Share of the light that spreads, 0 to 1.
        var amount: Float
        /// Blur sigma as a fraction of the frame's long edge.
        var radius: Float
    }

    struct Halation {
        var amount: Float
        /// How bright a point has to be in the photo as shot (linear, 0 to 1) before it
        /// starts to bleed. It counts fully as a light source 0.14 above this.
        var threshold: Float
        /// Blur sigma as a fraction of the frame's long edge.
        var radius: Float
        var tint: SIMD3<Float>
    }

    struct Grain {
        /// Standard deviation in display-encoded units at midtones.
        var amount: Float
        /// Fine grain cells across the frame's long edge.
        var cells: Float
        /// 0 = pure luminance grain, 1 = fully independent per channel.
        var chroma: Float
        /// Relative strength in deep shadows and in highlights (midtones are 1).
        var shadows: Float
        var highlights: Float
    }

    let id: String
    let name: String
    let blurb: String

    /// Gaussian sigma as a fraction of the frame's long edge.
    var soften: Float
    /// Exposure offset in stops, applied before the curve.
    var exposure: Float
    var wb: SIMD3<Float>
    var contrast: Float
    var pivot: Float
    var knee: Float
    var white: Float
    /// How much of their colour bright areas keep through the shoulder: 0 fades them toward grey, 1 holds it all.
    var keep: Float
    var black: SIMD3<Float>
    /// Lens falloff: how many stops darker the corners of the frame are than its middle.
    var vignette: Float
    var shadowTint: SIMD3<Float>
    var shadowRange: Float
    var highlightTint: SIMD3<Float>
    var saturation: Float
    var density: Float
    /// red, orange, yellow, green, aqua, blue, purple, magenta
    var bands: [Band]
    var bloom: Bloom
    var halation: Halation
    var grain: Grain
}

extension Look {
    /// Muted mountain and forest film. Olive greens, pale cyan skies, cream highlights.
    static let alpine = Look(
        id: "alpine", name: "Moss", blurb: "Muted mountain film. Olive greens, pale cyan sky.",
        soften: 0.00055, exposure: 0.1, wb: [1.04, 1.0, 0.93],
        contrast: 1.16, pivot: 0.19, knee: 0.42, white: 0.92, keep: 0.6,
        black: [0.0046, 0.0036, 0.0031], vignette: 0.4,
        shadowTint: [0.95, 1.02, 1.02], shadowRange: 0.22,
        highlightTint: [1.03, 1.0, 0.93],
        saturation: 0.98, density: 0.2,
        bands: [
            Band(4, 0.88, 1.0), Band(2, 0.88, 1.0), Band(-4, 1.0, 0.98), Band(-12, 0.8, 0.92),
            Band(-6, 0.7, 1.0), Band(-28, 0.5, 1.08), Band(-12, 0.65, 1.0), Band(0, 0.85, 1.0),
        ],
        bloom: .init(amount: 0.1, radius: 0.004),
        halation: .init(amount: 0.5, threshold: 0.86, radius: 0.006, tint: [1.0, 0.3, 0.08]),
        grain: .init(amount: 0.034, cells: 2600, chroma: 0.28, shadows: 0.45, highlights: 0.28))

    /// Vivid lake film. Turquoise sky and water, golden greens, true blacks.
    static let riviera = Look(
        id: "riviera", name: "Lagoon", blurb: "Vivid lake film. Turquoise water, golden greens.",
        soften: 0.0005, exposure: 0.0, wb: [1.0, 1.0, 1.0],
        contrast: 1.24, pivot: 0.2, knee: 0.45, white: 0.96, keep: 0.6,
        black: [0.0012, 0.0012, 0.0014], vignette: 0.4,
        shadowTint: [0.96, 1.0, 1.05], shadowRange: 0.12,
        highlightTint: [1.0, 1.0, 1.0],
        saturation: 1.08, density: 0.34,
        bands: [
            Band(4, 0.9, 1.0), Band(-2, 0.88, 1.02), Band(-4, 1.04, 0.98), Band(-4, 1.0, 0.9),
            Band(6, 0.85, 1.03), Band(-34, 0.72, 1.08), Band(-20, 0.82, 1.0), Band(0, 0.95, 1.0),
        ],
        bloom: .init(amount: 0.08, radius: 0.004),
        halation: .init(amount: 0.4, threshold: 0.86, radius: 0.006, tint: [1.0, 0.3, 0.08]),
        grain: .init(amount: 0.03, cells: 2600, chroma: 0.36, shadows: 0.6, highlights: 0.25))

    /// Golden and earthy. Heavy warm balance, brown shadows, matte whites.
    static let dune = Look(
        id: "dune", name: "Ochre", blurb: "Golden and earthy. Brown shadows, matte whites.",
        soften: 0.0004, exposure: 0.08, wb: [1.17, 0.975, 0.76],
        contrast: 1.2, pivot: 0.2, knee: 0.36, white: 0.84, keep: 0.5,
        black: [0.0022, 0.001, 0.0004], vignette: 0.4,
        shadowTint: [1.14, 0.97, 0.8], shadowRange: 0.2,
        highlightTint: [0.98, 1.01, 1.08],
        saturation: 0.97, density: 0.34,
        bands: [
            Band(8, 0.88, 1.0), Band(0, 0.9, 1.0), Band(-12, 0.9, 0.98), Band(-20, 0.62, 0.9),
            Band(-4, 0.4, 1.04), Band(-18, 0.3, 1.08), Band(-10, 0.5, 1.0), Band(4, 0.8, 1.0),
        ],
        bloom: .init(amount: 0.1, radius: 0.004),
        halation: .init(amount: 0.25, threshold: 0.86, radius: 0.007, tint: [1.0, 0.42, 0.14]),
        grain: .init(amount: 0.02, cells: 2800, chroma: 0.2, shadows: 0.4, highlights: 0.2))

    /// Sun-bleached seaside. Dusty teal sky, sand, peach whites that never hit pure white.
    static let coast = Look(
        id: "coast", name: "Salt", blurb: "Sun-bleached seaside. Dusty teal, sand, peach whites.",
        soften: 0.00045, exposure: 0.18, wb: [1.03, 1.0, 0.95],
        contrast: 1.18, pivot: 0.19, knee: 0.34, white: 0.8, keep: 0.5,
        black: [0.0026, 0.0015, 0.0008], vignette: 0.35,
        shadowTint: [1.1, 0.98, 0.86], shadowRange: 0.16,
        highlightTint: [1.075, 0.975, 0.935],
        saturation: 1.04, density: 0.36,
        bands: [
            Band(6, 0.88, 1.0), Band(0, 0.9, 1.0), Band(-14, 1.02, 0.98), Band(-18, 0.68, 0.92),
            Band(4, 0.62, 1.0), Band(-22, 0.48, 1.04), Band(-14, 0.62, 1.0), Band(0, 0.85, 1.0),
        ],
        bloom: .init(amount: 0.1, radius: 0.004),
        halation: .init(amount: 0.3, threshold: 0.86, radius: 0.006, tint: [1.0, 0.36, 0.12]),
        grain: .init(amount: 0.024, cells: 2700, chroma: 0.25, shadows: 0.45, highlights: 0.3))

    /// Bright safari film, tuned to a set of film scans of open grassland in daylight.
    /// Light sky that leans cyan, vivid yellow-green grass, warm red earth, visible grain.
    static let acacia = Look(
        id: "acacia", name: "Acacia", blurb: "Bright safari film. Lime grass, light cyan sky, red earth.",
        soften: 0.0005, exposure: 0.18, wb: [1.02, 1.0, 0.97],
        contrast: 1.16, pivot: 0.18, knee: 0.4, white: 0.96, keep: 0.6,
        black: [0.0016, 0.0018, 0.0022], vignette: 0.5,
        shadowTint: [0.98, 1.0, 1.02], shadowRange: 0.16,
        highlightTint: [1.02, 1.0, 0.97],
        saturation: 1.08, density: 0.18,
        bands: [
            Band(4, 0.88, 1.0), Band(0, 0.82, 1.02), Band(2, 1.15, 1.03), Band(-4, 1.32, 1.06),
            Band(-2, 1.0, 1.04), Band(-18, 0.68, 1.12), Band(-10, 0.75, 1.04), Band(0, 0.95, 1.0),
        ],
        bloom: .init(amount: 0.1, radius: 0.004),
        halation: .init(amount: 0.3, threshold: 0.86, radius: 0.006, tint: [1.0, 0.34, 0.1]),
        grain: .init(amount: 0.036, cells: 2600, chroma: 0.35, shadows: 0.55, highlights: 0.4))

    /// Soft film for people. Low contrast, open shadows, light skin, quiet greens.
    /// Tuned by eye, not against scans.
    static let garden = Look(
        id: "garden", name: "Linen", blurb: "Soft and gentle. Kind to faces, quiet greens.",
        soften: 0.00055, exposure: 0.22, wb: [1.02, 1.0, 0.975],
        contrast: 1.06, pivot: 0.19, knee: 0.4, white: 0.93, keep: 0.5,
        black: [0.0034, 0.0031, 0.0031], vignette: 0.3,
        shadowTint: [1.0, 1.0, 1.01], shadowRange: 0.18,
        highlightTint: [1.025, 1.0, 0.965],
        saturation: 1.0, density: 0.1,
        bands: [
            Band(5, 0.84, 1.0), Band(0, 0.86, 1.04), Band(-4, 0.92, 1.0), Band(-8, 0.82, 0.98),
            Band(-4, 0.8, 1.02), Band(-10, 0.8, 1.05), Band(-8, 0.78, 1.0), Band(4, 0.85, 1.0),
        ],
        bloom: .init(amount: 0.16, radius: 0.004),
        halation: .init(amount: 0.3, threshold: 0.86, radius: 0.006, tint: [1.0, 0.36, 0.14]),
        grain: .init(amount: 0.024, cells: 2700, chroma: 0.25, shadows: 0.45, highlights: 0.28))

    /// Night film. Balanced for warm lamps, so shadows go blue-green while lights
    /// stay warm and glow red. Tuned by eye, not against scans.
    static let avenue = Look(
        id: "avenue", name: "Ember", blurb: "Night film. Cool shadows, warm lights that glow.",
        soften: 0.0005, exposure: 0.1, wb: [0.9, 1.0, 1.15],
        contrast: 1.2, pivot: 0.18, knee: 0.46, white: 0.94, keep: 0.6,
        black: [0.0018, 0.0024, 0.0034], vignette: 0.5,
        shadowTint: [0.9, 1.0, 1.08], shadowRange: 0.16,
        highlightTint: [1.05, 1.0, 0.95],
        saturation: 1.0, density: 0.28,
        bands: [
            Band(2, 0.92, 1.0), Band(0, 0.84, 1.0), Band(-6, 0.92, 1.0), Band(12, 0.86, 0.96),
            Band(4, 0.98, 1.0), Band(-6, 0.98, 1.0), Band(-6, 0.95, 1.0), Band(0, 1.05, 1.0),
        ],
        bloom: .init(amount: 0.14, radius: 0.004),
        halation: .init(amount: 0.65, threshold: 0.84, radius: 0.009, tint: [1.0, 0.26, 0.07]),
        grain: .init(amount: 0.04, cells: 2400, chroma: 0.35, shadows: 0.7, highlights: 0.25))

    /// Black and white. The band lightness acts like a colour filter over the lens:
    /// blue sky goes darker, skin a little brighter. Tuned by eye, not against scans.
    static let station = Look(
        id: "station", name: "Graphite", blurb: "Black and white. Deep sky, bright skin, heavy grain.",
        soften: 0.00045, exposure: 0.12, wb: [1.0, 1.0, 1.0],
        contrast: 1.24, pivot: 0.19, knee: 0.44, white: 0.92, keep: 0,
        black: [0.002, 0.002, 0.002], vignette: 0.5,
        shadowTint: [1.0, 1.0, 1.0], shadowRange: 0.15,
        highlightTint: [1.012, 1.0, 0.98],
        saturation: 0.0, density: 0.0,
        bands: [
            Band(0, 1.0, 1.04), Band(0, 1.0, 1.08), Band(0, 1.0, 1.04), Band(0, 1.0, 0.98),
            Band(0, 1.0, 0.9), Band(0, 1.0, 0.8), Band(0, 1.0, 0.88), Band(0, 1.0, 0.98),
        ],
        bloom: .init(amount: 0.1, radius: 0.004),
        halation: .init(amount: 0.3, threshold: 0.86, radius: 0.007, tint: [1.0, 1.0, 1.0]),
        grain: .init(amount: 0.04, cells: 2300, chroma: 0.0, shadows: 0.6, highlights: 0.35))

    /// In the order they appear in the app: the five tuned against film scans,
    /// then the three tuned by eye.
    static let all: [Look] = [.alpine, .riviera, .dune, .coast, .acacia, .garden, .avenue, .station]

    static func named(_ id: String) -> Look {
        all.first { $0.id == id } ?? .alpine
    }
}

/// Per-photo changes on top of a look. The defaults mean "the look as tuned".
struct Adjust: Codable, Equatable {
    /// 0...1. How much of the film look is mixed in.
    var strength: Float = 1
    /// Stops.
    var exposure: Float = 0
    /// -1...1. Trades red against blue around the look's own balance.
    var warmth: Float = 0
    /// Multiplier, 1 = the look's own grain.
    var grain: Float = 1
    /// Multiplier, 1 = the look's own halation.
    var halation: Float = 1
    /// -1 warmer, 0 as the scans, +1 cool green-cyan.
    var shadows: Float = 0
}

/// What gets stored with a developed photo, so it can be developed again from
/// the original instead of on top of itself.
struct Recipe: Codable, Equatable {
    static let formatIdentifier = "com.sathcommits.negative.recipe"
    static let formatVersion = "1"

    var look: String
    var adjust: Adjust = Adjust()
}
