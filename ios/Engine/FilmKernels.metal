// Core Image kernels for the film look. A straight port of src/film/shaders.ts.
// Core Image hands every kernel linear-light pixels (the context's working space
// is linear sRGB), so nothing here encodes or decodes.
//
// This file is built with -fcikernel (see the project's Metal build settings).

#include <CoreImage/CoreImage.h>
using namespace metal;

extern "C" { namespace coreimage {

static inline float lumaOf(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

// How much of a light source a point of the photo is, as shot. White light is judged by
// its luminance. A saturated light, a red tail lamp or a neon sign, is judged by its
// strongest channel, since it can be clipped and still have little luminance.
static inline float lightLevel(float3 c) {
    float hi = max(c.r, max(c.g, c.b));
    float lo = min(c.r, min(c.g, c.b));
    return mix(lumaOf(c), hi, (hi - lo) / max(hi, 1e-4f));
}

static inline float3 toOklab(float3 c) {
    float l = 0.4122214708f * c.r + 0.5363325363f * c.g + 0.0514459929f * c.b;
    float m = 0.2119034982f * c.r + 0.6806995451f * c.g + 0.1073969566f * c.b;
    float s = 0.0883024619f * c.r + 0.2817188376f * c.g + 0.6299787005f * c.b;
    l = pow(max(l, 0.0f), 1.0f / 3.0f);
    m = pow(max(m, 0.0f), 1.0f / 3.0f);
    s = pow(max(s, 0.0f), 1.0f / 3.0f);
    return float3(
        0.2104542553f * l + 0.7936177850f * m - 0.0040720468f * s,
        1.9779984951f * l - 2.4285922050f * m + 0.4505937099f * s,
        0.0259040371f * l + 0.7827717662f * m - 0.8086757660f * s);
}

static inline float3 fromOklab(float3 c) {
    float l = c.x + 0.3963377774f * c.y + 0.2158037573f * c.z;
    float m = c.x - 0.1055613458f * c.y - 0.0638541728f * c.z;
    float s = c.x - 0.0894841775f * c.y - 1.2914855480f * c.z;
    l = l * l * l; m = m * m * m; s = s * s * s;
    return float3(
         4.0767416621f * l - 3.3077115913f * m + 0.2309699292f * s,
        -1.2684380046f * l + 2.6097574011f * m - 0.3413193965f * s,
        -0.0041960863f * l - 0.7034186147f * m + 1.7076147010f * s);
}

// Soft-shouldered curve with adjustable slope around a pivot.
// curve = (contrast, pivot, knee, white)
static inline float3 curveOf(float3 x, float4 curve) {
    float contrast = curve.x, pivot = curve.y, knee = curve.z, white = curve.w;
    float3 y = pivot * pow(x / pivot, float3(contrast));
    float range = white - knee;
    float3 over = max(y - float3(knee), float3(0.0f));
    float3 shoulder = float3(knee) + range * (float3(1.0f) - exp(-over / range));
    return mix(y, shoulder, step(float3(knee), y));
}

// The curve run on each channel alone squeezes bright colours toward grey, which is how a
// pale sky ends up white. Run on the strongest channel, with the others kept in proportion,
// it holds the colour all the way up. `keep` mixes the two.
static inline float3 toneCurve(float3 x, float4 curve, float keep) {
    x = max(x, float3(0.0f));
    float3 each = curveOf(x, curve);
    float top = max(x.r, max(x.g, x.b));
    float3 kept = x * (curveOf(float3(top), curve).r / max(top, 1e-5f));
    return mix(each, kept, keep);
}

// A shoulder that leaves everything under `knee` alone and eases what is above it in:
// the slope starts at 1 and falls away, and the curve never rises more than `length` above the knee.
static inline float3 shoulderOf(float3 x, float knee, float length) {
    float3 over = max(x - float3(knee), float3(0.0f));
    return mix(x, float3(knee) + length * over / (float3(length) + over), step(float3(knee), x));
}

// The base render for a raw frame: sensor light in, an ordinary picture out, ready for a film.
// It does what a lab scanner does with a negative, with numbers worked out per frame (see Scan):
// one exposure, a black level, contrast, and a shoulder that eases the highlights in.
// Nothing is sharpened and nothing is brightened area by area.
// p = (gain, black, contrast, extra contrast above the pivot), q = (knee, shoulder length, saturation, keep)
float4 filmBase(sample_t s, float4 p, float4 q) {
    const float pivot = 0.18f;
    float3 x = max(s.rgb, float3(0.0f)) * p.x;
    x = max(x - float3(p.y), float3(0.0f)) / (1.0f - p.y);
    float l = max(lumaOf(x), 1e-6f);
    float power = (l > pivot ? p.z * p.w : p.z) - 1.0f;
    x *= pow(l / pivot, power);
    // Highlights: part channel by channel (which pales them, as film does), part in proportion (which keeps their colour).
    float mx = max(max(x.r, max(x.g, x.b)), 1e-6f);
    float3 each = shoulderOf(x, q.x, q.y);
    float3 kept = x * (shoulderOf(float3(mx), q.x, q.y).r / mx);
    float3 y = mix(each, kept, q.w);
    float yl = lumaOf(y);
    y = float3(yl) + (y - float3(yl)) * q.z;
    return float4(clamp(y, float3(0.0f), float3(1.0f)), 1.0f);
}

// Stages 3 and 4: exposure, white balance, tone curve, film colour, black floor.
// misc = (gain, shadowRange, saturation, density)
// hue*/chroma*/light* hold the eight hue bands, four per vector.
// keep = how much of their colour bright areas hold through the shoulder.
// lens = (frame width, frame height, stops of falloff at the corners, unused)
float4 filmDevelop(sample_t s, float4 misc, float3 wb, float4 curve, float3 black,
                   float3 shadowTint, float3 highTint,
                   float4 hueA, float4 hueB, float4 chromaA, float4 chromaB,
                   float4 lightA, float4 lightB, float keep, float4 lens, destination dest) {
    const float centers[8] = { 25.0f, 55.0f, 100.0f, 140.0f, 195.0f, 255.0f, 305.0f, 345.0f };
    float3 bands[8] = {
        float3(hueA.x, chromaA.x, lightA.x), float3(hueA.y, chromaA.y, lightA.y),
        float3(hueA.z, chromaA.z, lightA.z), float3(hueA.w, chromaA.w, lightA.w),
        float3(hueB.x, chromaB.x, lightB.x), float3(hueB.y, chromaB.y, lightB.y),
        float3(hueB.z, chromaB.z, lightB.z), float3(hueB.w, chromaB.w, lightB.w)
    };
    float gain = misc.x, shadowRange = misc.y, sat = misc.z, density = misc.w;

    // Lens falloff: less light reaches the corners of the frame. It goes in ahead of the
    // curve, as light, so corners darken the way underexposed film does.
    float2 fromCentre = dest.coord() - 0.5f * lens.xy;
    float r2 = dot(fromCentre, fromCentre) / (0.25f * dot(lens.xy, lens.xy));
    float falloff = exp2(-lens.z * smoothstep(0.25f, 1.0f, r2));

    float3 c = s.rgb * gain * wb * falloff;
    c = toneCurve(c, curve, keep);

    // Per-hue shifts and chroma in OKLCh.
    float3 lab = toOklab(c);
    float chroma = length(lab.yz);
    float hue = atan2(lab.z, lab.y);
    float h = hue * 57.29577951f;
    if (h < 0.0f) h += 360.0f;
    if (h < centers[0]) h += 360.0f;
    float3 adj = bands[7];
    for (int i = 0; i < 8; i++) {
        int j = (i + 1) % 8;
        float c0 = centers[i];
        float c1 = centers[j] + (j == 0 ? 360.0f : 0.0f);
        if (h >= c0 && h < c1) {
            float t = smoothstep(0.0f, 1.0f, (h - c0) / (c1 - c0));
            adj = mix(bands[i], bands[j], t);
        }
    }
    float gate = smoothstep(0.0f, 0.03f, chroma);   // leave neutrals alone
    hue += adj.x * gate;
    // A band that mutes a colour mutes it where it is strong. Pale colour, such as an
    // overcast sky, keeps the little it has instead of being scrubbed to grey.
    float muting = smoothstep(0.02f, 0.18f, chroma);
    float chroma2 = chroma * mix(1.0f, adj.y, adj.y < 1.0f ? muting : gate) * sat;
    lab.x *= mix(1.0f, adj.z, gate * smoothstep(0.0f, 0.08f, chroma));
    lab.yz = chroma2 * float2(cos(hue), sin(hue));
    c = max(fromOklab(lab), float3(0.0f));

    // Density-style saturation: push the weaker channels down in log space,
    // so colour gets richer by getting darker, the way dye layers do.
    float3 d = -log(max(c, float3(1e-5f)));
    float dmin = min(d.r, min(d.g, d.b));
    c = exp(-(float3(dmin) + (d - float3(dmin)) * (1.0f + density)));

    // Split toning.
    float y = lumaOf(c);
    float sh = 1.0f - smoothstep(0.0f, shadowRange, y);
    float hi = smoothstep(0.25f, 0.85f, y);
    c *= mix(float3(1.0f), shadowTint, sh) * mix(float3(1.0f), highTint, hi);

    // Lifted toe: blacks sit on a tinted floor instead of zero.
    c = black + (float3(1.0f) - black) * c;

    return float4(c, s.a);
}

// Keeps only the light sources, ready to be blurred into the halation map.
// `s` is the developed frame, `shot` the same frame as the camera made it. Halation
// comes from what the camera clipped: lamps, the sun, glints. A pale sky that the
// film has merely brightened is not a light source.
float4 filmIsolate(sample_t s, sample_t shot, float threshold, float knee) {
    float3 c = max(s.rgb, float3(0.0f));
    c *= smoothstep(threshold, threshold + knee, lightLevel(max(shot.rgb, float3(0.0f))));
    return float4(c, s.a);
}

static inline uint pcg(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}

static inline float4 hash4(int2 c, uint seed) {
    uint h = pcg(uint(c.x) + pcg(uint(c.y) + seed));
    uint a = pcg(h);
    uint b = pcg(a);
    uint d = pcg(b);
    return float4(float(h), float(a), float(b), float(d)) * (1.0f / 4294967295.0f);
}

// Random value per cell, spread with a small Gaussian so neighbouring cells
// merge into soft clumps. Unit variance in x (shared) and yzw (per channel).
static inline float4 grainLayer(float2 p, uint seed) {
    float2 fl = floor(p);
    int2 ip = int2(fl);
    float2 fr = p - fl;
    float4 acc = float4(0.0f);
    float w2 = 0.0f;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            float2 d = float2(float(i), float(j)) + float2(0.5f) - fr;
            float w = exp(-dot(d, d) * 2.0f);
            acc += w * (hash4(ip + int2(i, j), seed) - float4(0.5f));
            w2 += w * w;
        }
    }
    return acc * rsqrt(w2 / 12.0f);
}

// Stages 5 and 6: halation, bloom, grain, then the blend with the original.
// bloomS = a softly blurred copy of the developed frame, bloom = how much of it to mix in
// halP   = (tint r, tint g, tint b, amount)
// grainA = (amount, cells, chroma, seed)
// grainB = (shadows, highlights, frame long edge in pixels, strength)
float4 filmFinish(sample_t filmS, sample_t halS, sample_t bloomS, sample_t origS,
                  float4 halP, float4 grainA, float4 grainB, float halThreshold, float bloom,
                  destination dest) {
    float3 film = filmS.rgb;
    float frameLong = grainB.z;
    float strength = grainB.w;

    if (halP.w > 0.0f) {
        // The map holds blurred highlights. Subtract what this pixel already
        // contributes so only the spill past a bright edge is added.
        float spread = lumaOf(halS.rgb);
        float fl = lumaOf(film);
        // 0.14 is the ramp the halation map is built with (FilmEngine.halationKnee).
        float own = fl * smoothstep(halThreshold, halThreshold + 0.14f, lightLevel(max(origS.rgb, float3(0.0f))));
        film += halP.rgb * max(spread - own, 0.0f) * halP.w;
    }

    if (bloom > 0.0f) {
        // Part of the light spreads a short way, as it does inside an emulsion. It takes the
        // hard edge off phone detail and lets bright areas glow into their surroundings.
        film = mix(film, max(bloomS.rgb, float3(0.0f)), bloom);
    }

    if (grainA.x > 0.0f) {
        // Grain lives in frame coordinates, so it is the same size relative to
        // the picture at any output resolution.
        float2 fp = dest.coord() / frameLong;
        uint seed = uint(grainA.w);
        const float2 layers[3] = { float2(1.0f, 0.9f), float2(0.45f, 0.4f), float2(3.0f, 0.3f) };
        float4 g = float4(0.0f);
        float norm = 0.0f;
        for (int k = 0; k < 3; k++) {
            float cells = grainA.y * layers[k].x;
            float pxPerCell = frameLong / cells;
            float fade = min(1.0f, pxPerCell);
            float eff = min(cells, frameLong);
            float w = layers[k].y * fade;
            norm += layers[k].y * layers[k].y;
            if (w > 0.02f) g += w * grainLayer(fp * eff, uint(k) * 7919u + seed);
        }
        g *= rsqrt(norm);
        float cm = grainA.z;
        float3 grain = mix(float3(g.x), g.yzw, cm) * rsqrt((1.0f - cm) * (1.0f - cm) + cm * cm);

        // Apply in a display-encoded domain so the strength reads evenly, with
        // an envelope that peaks in the midtones.
        float3 enc = pow(max(film, float3(0.0f)), float3(1.0f / 2.2f));
        float l = lumaOf(enc);
        float env = mix(grainB.x, 1.0f, smoothstep(0.02f, 0.32f, l));
        env *= mix(1.0f, grainB.y, smoothstep(0.55f, 0.95f, l));
        enc += grain * grainA.x * env;
        film = pow(max(enc, float3(0.0f)), float3(2.2f));
    }

    float3 orig = clamp(origS.rgb, float3(0.0f), float3(1.0f));
    float3 outc = mix(orig, clamp(film, float3(0.0f), float3(1.0f)), strength);
    return float4(outc, origS.a);
}

}}
