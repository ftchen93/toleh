import simd

/// Laid out exactly like `Scene` in the shader: only four-float rows, so there is no padding to get wrong.
struct SceneUniforms {
    typealias Row = SIMD4<Float>

    struct Lens {
        var fromRig0 = Row(), fromRig1 = Row(), fromRig2 = Row()
        /// Centre and focal length, in lens pictures.
        var place = Row()
        /// Which part of the texture is this lens's picture.
        var area = Row()
        var bends0 = Row(), bends1 = Row(), bends2 = Row()
        /// The last bend, the mirror parameter, and which texture pair.
        var rest = Row()
    }

    /// Lens axes from the picture's (or the sphere's).
    var rig0 = Row(), rig1 = Row(), rig2 = Row()
    /// Half width, half height, bend; and 1 to draw the whole sphere instead of a picture.
    var flat = Row()
    /// How far the camera turned during the readout; and the kind of input: 0 sphere, 1 lenses.
    var roll = Row()
    /// Output size in pixels, samples along each side of a pixel, and 1 for sharper enlarging.
    var output = Row()
    /// Half the width of the crossfade between the lenses in radians; 1 for colour input; and how much noise to add.
    var options = Row()
    /// Turns the stored brightness and colour differences into red, green and blue; the last column is added.
    var red = Row(), green = Row(), blue = Row()
    /// How brightness is coded (0 ordinary, 1 HLG, 2 PQ), and 1 for BT.2020 colours.
    var tone = Row()
    /// How far the view turns while the shutter is open, in radians around the picture's own axes; and how many samples
    /// that takes, 0 when it stands still.
    var spin = Row()
    /// By how much half width, half height and bend change meanwhile.
    var zoom = Row()
    var lens0 = Lens(), lens1 = Lens()
}

/// Compiled when the app starts, so that the package also builds and tests without Xcode.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Lens { float4 fromRig[3]; float4 place, area, bends[3], rest; };
struct Scene { float4 rig[3]; float4 flat, roll, output, options, colour[3], tone, spin, zoom; Lens lens[2]; };

vertex float4 corners(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }

static float3 turned(constant float4 *m, float3 d) { return float3(dot(m[0].xyz, d), dot(m[1].xyz, d), dot(m[2].xyz, d)); }

// The same as PictureMap.ray.
static float3 lookingAt(float2 p, float4 flat) {
    if (flat.w > 0.5) {
        float a = (p.x - 0.5) * 2 * M_PI_F, b = (0.5 - p.y) * M_PI_F;
        return float3(cos(b) * sin(a), -sin(b), cos(b) * cos(a));
    }
    float2 q = (p * 2 - 1) * flat.xy / (1 + flat.z);
    float k = dot(q, q), c = (sqrt(1 + k * (1 - flat.z * flat.z)) - k * flat.z) / (1 + k);
    return float3(q * (flat.z + c), c);
}

// The same as LensRig.Lens.project.
static float2 projected(float3 d, constant Lens &l) {
    float2 m = d.xy / (l.rest.y * length(d) + d.z);
    float r2 = dot(m, m);
    float r = 1 + r2 * (l.bends[0].x + r2 * (l.bends[0].y + r2 * (l.bends[0].z + r2 * (l.bends[0].w + r2 * l.bends[1].x))));
    float2 t = l.bends[1].yz + float2(l.bends[1].w, l.bends[2].x) * r2;
    float2 o = m * r + (r2 + 2 * m * m) * t + 2 * m.x * m.y * t.yx + l.bends[2].yz * r2 + float2(l.bends[2].w, l.rest.x) * r2 * r2;
    return l.place.xy + l.place.zw * o;
}

constexpr sampler edged(filter::linear, address::clamp_to_edge);
constexpr sampler around(filter::linear, s_address::repeat, t_address::clamp_to_edge);

// Catmull-Rom in nine bilinear reads: keeps edges crisp when the footage has fewer pixels than the output.
static float sharp(texture2d<float> t, sampler s, float2 uv) {
    float2 size = float2(t.get_width(), t.get_height()), p = uv * size, c = floor(p - 0.5) + 0.5, f = p - c;
    float2 w0 = f * (-0.5 + f * (1 - 0.5 * f)), w1 = 1 + f * f * (-2.5 + 1.5 * f), w2 = f * (0.5 + f * (2 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f);
    float2 w = w1 + w2, a = (c - 1) / size, b = (c + w2 / w) / size, e = (c + 2) / size;
    float low = t.sample(s, float2(b.x, a.y)).x * w.x * w0.y + t.sample(s, float2(a.x, b.y)).x * w0.x * w.y + t.sample(s, float2(e.x, b.y)).x * w3.x * w.y
        + t.sample(s, float2(b.x, e.y)).x * w.x * w3.y + t.sample(s, b).x * w.x * w.y;
    float ends = t.sample(s, a).x * w0.x * w0.y + t.sample(s, float2(e.x, a.y)).x * w3.x * w0.y + t.sample(s, float2(a.x, e.y)).x * w0.x * w3.y + t.sample(s, e).x * w3.x * w3.y;
    return low + ends;
}

static float3 read(texture2d<float> y, texture2d<float> c, sampler s, float2 uv, constant Scene &scene) {
    if (scene.options.y > 0.5) { return y.sample(s, uv).rgb; }
    float luma = scene.output.w > 0.5 ? sharp(y, s, uv) : y.sample(s, uv).x;
    float4 v = float4(luma, c.sample(s, uv).xy, 1);
    return float3(dot(scene.colour[0], v), dot(scene.colour[1], v), dot(scene.colour[2], v));
}

static float3 throughLens(float3 d, constant Lens &l, texture2d<float> y, texture2d<float> c, constant Scene &s) {
    float2 uv = projected(turned(l.fromRig, d), l);
    // Lower rows were read later, when the camera had turned a little further.
    if (any(s.roll.xyz != 0)) { uv = projected(turned(l.fromRig, d - (clamp(uv.y, 0.0, 1.0) - 0.5) * cross(s.roll.xyz, d)), l); }
    if (any(uv < 0) || any(uv > 1)) { return 0; }
    return read(y, c, edged, l.area.xy + uv * l.area.zw, s);
}

static float3 seen(float3 d, constant Scene &s, texture2d<float> y0, texture2d<float> c0, texture2d<float> y1, texture2d<float> c1) {
    if (s.roll.w < 0.5) { return read(y0, c0, around, float2(atan2(d.x, d.z) / (2 * M_PI_F) + 0.5, acos(clamp(-d.y, -1.0, 1.0)) / M_PI_F), s); }
    // How much nearer to the middle of lens 0 than of lens 1.
    float a = acos(clamp(dot(s.lens[0].fromRig[2].xyz, d), -1.0, 1.0)), b = acos(clamp(dot(s.lens[1].fromRig[2].xyz, d), -1.0, 1.0));
    float w = smoothstep(-s.options.x, s.options.x, (b - a) / 2);
    float3 v = 0;
    if (w > 0) { v += w * throughLens(d, s.lens[0], s.lens[0].rest.z < 0.5 ? y0 : y1, s.lens[0].rest.z < 0.5 ? c0 : c1, s); }
    if (w < 1) { v += (1 - w) * throughLens(d, s.lens[1], s.lens[1].rest.z < 0.5 ? y0 : y1, s.lens[1].rest.z < 0.5 ? c0 : c1, s); }
    return v;
}

// Brings bright HDR footage into the ordinary range: everyday tones stay put, highlights are rolled off.
static float3 ordinary(float3 v, float4 tone) {
    if (tone.x < 0.5) { return v; }
    v = clamp(v, 0.0, 1.0);
    float3 light;   // 1 is reference white, 203 nits
    if (tone.x < 1.5) {
        float3 e = select((exp((v - 0.55991073) / 0.17883277) + 0.28466892) / 12, v * v / 3, v <= 0.5);
        light = e * pow(max(dot(e, float3(0.2627, 0.678, 0.0593)), 1e-6), 0.2) * (1000.0 / 203);
    } else {
        float3 p = pow(v, 1 / 78.84375);
        light = pow(max(p - 0.8359375, 0.0) / (18.8515625 - 18.6875 * p), 1 / 0.1593017578125) * (10000.0 / 203);
    }
    if (tone.y > 0.5) {
        light = float3(dot(light, float3(1.6605, -0.5876, -0.0728)), dot(light, float3(-0.1246, 1.1329, -0.0083)), dot(light, float3(-0.0182, -0.1006, 1.1187)));
    }
    light = max(light, 0.0);
    float top = max(max(light.r, light.g), max(light.b, 1e-6)), knee = 0.6, room = 1 - knee;
    float held = top <= knee ? top : knee + room * (1 - exp(-(top - knee) / room));
    return pow(light * held / top, 1 / 2.2);
}

// The same for every frame, and different for every pixel next to another.
static float speckle(float2 at) { return fract(52.9829189 * fract(dot(at, float2(0.06711056, 0.00583715)))); }

fragment float4 paint(float4 at [[position]], constant Scene &s [[buffer(0)]], texture2d<float> y0 [[texture(0)]], texture2d<float> c0 [[texture(1)]],
                      texture2d<float> y1 [[texture(2)]], texture2d<float> c1 [[texture(3)]]) {
    int n = int(s.output.z), all = n * n;
    float3 sum = 0;
    if (s.spin.w > 0.5) {
        // A quick turn is blurred, as it is in a real camera, whose shutter is open for part of every frame. Without that
        // it stutters. Every sample is of another instant, and of another place in the pixel.
        all = int(s.spin.w);
        float angle = length(s.spin.xyz), first = speckle(at.xy);
        float3 axis = angle > 0 ? s.spin.xyz / angle : float3(0, 0, 1);
        for (int k = 0; k < all; k++) {
            float t = (k + first) / all - 0.5, a = t * angle;
            float2 p = (at.xy - 0.5 + fract(float2(0.7548776662, 0.5698402910) * (k + 1))) / s.output.xy;
            float3 d = lookingAt(p, s.flat + t * s.zoom);
            d = d * cos(a) + cross(axis, d) * sin(a) + axis * dot(axis, d) * (1 - cos(a));
            sum += seen(turned(s.rig, d), s, y0, c0, y1, c1);
        }
    } else {
        for (int j = 0; j < n; j++) {
            for (int i = 0; i < n; i++) {
                float2 p = (at.xy - 0.5 + (float2(i, j) + 0.5) / n) / s.output.xy;
                sum += seen(turned(s.rig, lookingAt(p, s.flat)), s, y0, c0, y1, c1);
            }
        }
    }
    float3 v = ordinary(sum / all, s.tone);
    // Half a step of fine noise, so a clear sky from ten-bit footage doesn't show bands.
    v += (speckle(at.xy) - 0.5) * s.options.z;
    return float4(clamp(v, 0.0, 1.0), 1);
}

// MARK: Finishing

struct Finish { float4 size, tone, look, fix, gains, dark, bright; };

static float brightness(float3 v) { return dot(v, float3(0.2126, 0.7152, 0.0722)); }

// A small version of the picture: only its brightness, and the square of that.
fragment float4 shrunk(float4 at [[position]], constant float4 &size [[buffer(0)]], texture2d<float> t [[texture(0)]]) {
    float2 sum = 0;
    for (int j = 0; j < 4; j++) {
        for (int i = 0; i < 4; i++) {
            float l = brightness(t.sample(edged, (at.xy - 0.5 + (float2(i, j) + 0.5) / 4) / size.xy).rgb);
            sum += float2(l, l * l);
        }
    }
    return float4(sum / 16, 0, 1);
}

static float2 around9(texture2d<float> t, float2 at) {
    int2 most = int2(t.get_width(), t.get_height()) - 1;
    float2 sum = 0;
    float all = 0;
    for (int j = -4; j <= 4; j++) {
        for (int i = -4; i <= 4; i++) {
            float w = exp(-(i * i + j * j) / 9.7);
            sum += w * t.read(uint2(clamp(int2(at) + int2(i, j), int2(0), most))).xy;
            all += w;
        }
    }
    return sum / all;
}

// How bright it is around here, leaving out what lies across an edge: a face isn't as bright as the sky behind it. This is
// He and Sun's guided filter. Two numbers say how to get that from the brightness of any pixel: times this, plus that.
fragment float4 gathered(float4 at [[position]], texture2d<float> t [[texture(0)]]) {
    float2 m = around9(t, at.xy);
    float spread = max(m.y - m.x * m.x, 0.0), part = spread / (spread + 0.012);
    return float4(part, m.x * (1 - part), 0, 1);
}

fragment float4 calmed(float4 at [[position]], texture2d<float> t [[texture(0)]]) { return float4(around9(t, at.xy), 0, 1); }

fragment float4 finished(float4 at [[position]], constant Finish &f [[buffer(0)]], texture2d<float> t [[texture(0)]], texture2d<float> near [[texture(1)]]) {
    float2 uv = at.xy / f.size.xy, px = f.size.z / f.size.xy;
    float3 v = t.sample(edged, uv).rgb;
    float c = brightness(v);
    float2 ab = near.sample(edged, uv).xy;

    // Dark parts are about to get brighter, and their noise with them. Even it out first, but not across edges.
    float quiet = f.fix.y * (1 - smoothstep(0.12, 0.4, c));
    if (quiet > 0.01) {
        float3 sum = v;
        float all = 1;
        for (int k = 0; k < 16; k++) {
            float a = k * 2.39996, r = 0.7 + 0.85 * sqrt(float(k) + 0.5);
            float3 o = t.sample(edged, uv + px * r * float2(cos(a), sin(a))).rgb;
            float off = (brightness(o) - c) / 0.03, w = exp(-off * off);
            sum += w * o;
            all += w;
        }
        v = mix(v, sum / all, quiet);
        c = brightness(v);
    }

    // Sharper, but never so much that something turns black or white. After AMD's RCAS. How far away the neighbours are
    // depends on how much the footage was blown up. Along a hard edge it leaves a line too thin to see, not a halo.
    float n = brightness(t.sample(edged, uv - float2(0, px.y)).rgb), s = brightness(t.sample(edged, uv + float2(0, px.y)).rgb);
    float w = brightness(t.sample(edged, uv - float2(px.x, 0)).rgb), e = brightness(t.sample(edged, uv + float2(px.x, 0)).rgb);
    float low = min(min(n, s), min(w, e)), high = max(max(n, s), max(w, e));
    float most = max(-min(low, c) / (4 * high + 1e-4), (1 - max(high, c)) / (4 * low - 4 - 1e-4));
    float lobe = max(-0.1875, min(most, 0.0)) * f.look.z * (1 - quiet);
    // A single pixel that differs from all others is noise.
    float odd = abs(0.25 * (n + s + w + e) - c) / max(max(high, c) - min(low, c), 1e-4);
    lobe *= 1 - 0.5 * clamp(odd, 0.0, 1.0);
    v += (lobe * (n + s + w + e) + c) / (4 * lobe + 1) - c;

    // From here on black is 0 and white is 1.
    v = max(v - f.tone.x, 0.0) * f.tone.y;
    float b = clamp((ab.x * c + ab.y - f.tone.x) * f.tone.y, 0.0, 1.0);
    float dark = f.fix.x * (1 - smoothstep(0.25, 0.6, b));
    v.r += dark * v.g;
    v.b *= 1 - 0.25 * dark;
    v *= f.gains.rgb;

    // The brightness around decides how much brighter a place gets, all of it alike, so nothing in it goes flat.
    float l = brightness(v), y = f.tone.z * b / (1 + (f.tone.z - 1) * b);
    y = mix(y, y * y * (3 - 2 * y), f.tone.w);
    float shape = clamp(l / max(b, 0.004), 0.3, 3.0);
    v *= y / max(b, 0.004) * pow(shape, f.look.y * (1 - quiet) * smoothstep(0.02, 0.12, b));

    // Weak colours get stronger, strong ones hardly. Skin has the colour it should have.
    l = brightness(v);
    float top = max(max(v.r, v.g), v.b), bottom = min(min(v.r, v.g), v.b), strong = (top - bottom) / max(top, 1e-3);
    float hue = v.r >= v.g && v.g >= v.b ? 60 * (v.g - v.b) / max(v.r - v.b, 1e-4) : -1;
    float skin = smoothstep(2.0, 12.0, hue) * (1 - smoothstep(36.0, 48.0, hue)) * smoothstep(0.08, 0.2, strong);
    v = l + (v - l) * (1 + f.look.x * (f.look.x > 0 ? (1 - strong) * (1 - 0.65 * skin) : 1));
    v += f.dark.rgb * (1 - l) * (1 - l) * smoothstep(0.0, 0.12, l) + f.bright.rgb * l * l * (1 - smoothstep(0.85, 1.0, l));

    float2 out = (uv - 0.5) * 2 * f.size.xy / length(f.size.xy);
    v *= 1 - f.look.w * smoothstep(0.35, 1.0, dot(out, out));
    v = f.fix.z + v * (1 - f.fix.z);
    // A flash: what is bright goes first, then everything. The colours fade before that, or the sky would turn green.
    v = mix(v, float3(brightness(v)), 0.9 * f.fix.w * (2 - f.fix.w)) * (1 + 2.5 * f.fix.w);
    v += max(1 - v, 0.0) * f.fix.w * f.fix.w;
    // The brightest parts run into white slowly instead of all at once.
    v = select(v, 0.88 + 0.12 * (1 - exp((0.88 - v) / 0.12)), v > 0.88);
    return float4(clamp(v + (speckle(at.xy) - 0.5) * f.size.w, 0.0, 1.0), 1);
}
"""
