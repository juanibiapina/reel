// Path trace the app icon: a film reel wound with light, with YouTube's play button for a hub.
// Run `swift mac/icon.swift` after a change here: it writes mac/Reel.icns, which app.sh copies.
import AppKit
import Metal

let shader = """
#include <metal_stdlib>
using namespace metal;

struct Params { uint size; uint first; uint count; uint total; };
struct Hit { float d; int id; };
enum { TILE, FLANGE, FILM, BADGE };

uint next(thread uint &s) { s = s * 747796405u + 2891336453u; uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u; return (w >> 22u) ^ w; }
float rnd(thread uint &s) { return float(next(s) >> 8) / 16777216.0; }

constant float R = 0.725;       // flange
constant float PACK = 0.695;    // wound film
constant float HALF = 0.115;    // half the film's width
constant float PLATE = 0.032;   // half a flange's thickness

float3x3 tilt() {
    float a = -0.36, b = -0.40;
    float3x3 y = float3x3(float3(cos(a), 0, -sin(a)), float3(0, 1, 0), float3(sin(a), 0, cos(a)));
    float3x3 x = float3x3(float3(1, 0, 0), float3(0, cos(b), sin(b)), float3(0, -sin(b), cos(b)));
    // Turned back in its own plane, so the badge sits level.
    float c = -0.148;
    float3x3 z = float3x3(float3(cos(c), sin(c), 0), float3(-sin(c), cos(c), 0), float3(0, 0, 1));
    return x * y * z;
}
constant float3 CENTRE = float3(-0.035, 0.05, 0.50);

// The outline of a macOS icon, with continuous corners.
float squircle(float2 p) {
    float2 q = abs(p) - (1.0 - 0.56);
    float2 m = max(q, 0.0);
    return pow(pow(m.x, 2.55) + pow(m.y, 2.55), 1.0 / 2.55) + min(max(q.x, q.y), 0.0) - 0.56;
}

float play(float2 p) {
    const float k = sqrt(3.0), r = 0.112;
    p = float2(p.y, p.x + 0.018);
    p.x = abs(p.x) - r;
    p.y = p.y + r / k;
    if (p.x + k * p.y > 0.0) p = float2(p.x - k * p.y, -k * p.x - p.y) / 2.0;
    p.x -= clamp(p.x, -2.0 * r, 0.0);
    return -length(p) * sign(p.y) - 0.014;
}

float badge(float2 p) {
    float2 q = max(abs(p) - float2(0.335, 0.236) + 0.135, 0.0);
    return pow(pow(q.x, 2.4) + pow(q.y, 2.4), 1.0 / 2.4) - 0.135;
}

float holes(float2 p) {
    const float n = 6.0, step = 2.0 * M_PI_F / n;
    float a = atan2(p.y, p.x) - step * 0.5;
    a = a - step * round(a / step);
    float2 q = length(p) * float2(cos(a), sin(a));
    return length(q - float2(0.555, 0.0)) - 0.105;
}

float extrude(float flat, float z, float half_depth, float bevel) {
    float2 w = float2(flat + bevel, abs(z) - half_depth + bevel);
    return min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - bevel;
}

Hit scene(float3 w, float3x3 back) {
    Hit h = { extrude(squircle(w.xy), w.z + 0.12, 0.12, 0.035), TILE };
    float3 p = back * (w - CENTRE);
    float r = length(p.xy);

    float cut = min(holes(p.xy), play(p.xy));
    float face = max(r - R, -cut);
    float front = extrude(face, p.z - HALF - PLATE, PLATE, 0.018);
    float rear = extrude(r - R, p.z + HALF + PLATE, PLATE, 0.018);
    float plates = min(front, rear) * 0.9;
    if (plates < h.d) h = { plates, FLANGE };

    float hub = extrude(max(badge(p.xy), -play(p.xy)), p.z - HALF - 2.0 * PLATE - 0.02, 0.035, 0.016) * 0.9;
    if (hub < h.d) h = { hub, BADGE };

    float film = extrude(r - PACK, p.z, HALF - 0.012, 0.004);
    // The loose end runs off the bottom of the reel and out of the tile.
    float2 t = float2(p.x, p.y + PACK - 0.012);
    float bend = 0.13 * max(t.x, 0.0) * max(t.x, 0.0);
    float strip = max(abs(t.y - bend) - 0.004, -t.x);
    float tail = max(strip, abs(p.z) - HALF + 0.012);
    tail = max(tail, squircle(w.xy * 9.0 / (9.0 - w.z)) + 0.004) * 0.8;
    film = min(film, tail);
    if (film < h.d) h = { film, FILM };
    return h;
}

// The film is too thin and too steep to see through its perforations, so they are printed on it.
bool perforation(float3 p) {
    return p.x > 0.06 && abs(fract(p.x / 0.078) - 0.5) * 0.078 < 0.021 && abs(abs(p.z) - 0.073) < 0.017;
}

float3 normal(float3 p, float3x3 back) {
    const float2 e = float2(0.0006, -0.0006);
    return normalize(e.xyy * scene(p + e.xyy, back).d + e.yyx * scene(p + e.yyx, back).d +
                     e.yxy * scene(p + e.yxy, back).d + e.xxx * scene(p + e.xxx, back).d);
}

// Lamp white at the hub, through amber, to vermilion at the outer turns.
float3 lamp(float3 p) {
    float r = length(p.xy);
    float3 hub = float3(3.6, 3.3, 3.0), amber = float3(2.5, 0.52, 0.035), outer = float3(1.9, 0.10, 0.06);
    float3 c = mix(hub, amber, smoothstep(0.24, 0.42, r));
    c = mix(c, outer, smoothstep(0.42, 0.66, r));
    float turns = 0.90 + 0.10 * sin(r * 190.0);
    return c * turns;
}

// A studio: a soft light above, a cool one at the left, and darkness where the reel's face looks.
float3 studio(float3 d) {
    float3 c = float3(0.030, 0.038, 0.065);
    float top = smoothstep(0.86, 0.95, dot(d, normalize(float3(0.22, 0.93, 0.32))));
    float side = smoothstep(0.88, 0.96, dot(d, normalize(float3(-0.95, -0.05, 0.30))));
    return c + top * float3(7.0, 7.2, 7.8) + side * float3(1.6, 2.6, 5.0);
}

float3 lobe(float3 n, float power, thread uint &s) {
    float a = 2.0 * M_PI_F * rnd(s), c = pow(rnd(s), 1.0 / (power + 1.0)), q = sqrt(max(0.0, 1.0 - c * c));
    float3 u = normalize(cross(abs(n.x) > 0.5 ? float3(0, 1, 0) : float3(1, 0, 0), n));
    return u * (cos(a) * q) + cross(n, u) * (sin(a) * q) + n * c;
}

kernel void trace(texture2d<float, access::read_write> image [[texture(0)]],
                  constant Params &k [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    float3x3 pose = tilt(), back = transpose(pose);
    uint seed = at.x * 1973u + at.y * 9277u + k.first * 26699u + 1u;
    next(seed);
    float4 sum = float4(0);
    for (uint i = 0; i < k.count; i++) {
        float2 px = (float2(at) + float2(rnd(seed), rnd(seed))) / float(k.size) * 2.0 - 1.0;
        px *= float2(1.0, -1.0) * (1024.0 / 824.0);
        float3 eye = float3(0, 0, 9), d = normalize(float3(px, 0) - eye), o = eye + d * 7.4;
        float3 light = float3(0), through = float3(1);
        float alpha = 0;
        for (int bounce = 0; bounce < 6; bounce++) {
            float t = 0; Hit h = { 1, -1 }; bool hit = false;
            for (int j = 0; j < 160 && t < 5.0; j++) {
                h = scene(o + d * t, back);
                if (h.d < 0.0004) { hit = true; break; }
                t += h.d * 0.92;
            }
            if (!hit) { if (bounce > 0) light += through * studio(d); break; }
            if (bounce == 0) alpha = 1;
            float3 p = o + d * t, n = normal(p, back);
            if (dot(n, d) > 0) n = -n;
            if (h.id == FILM) {
                float3 q = back * (p - CENTRE);
                light += through * lamp(q) * (length(q.xy) > PACK + 0.01 && perforation(q) ? 0.03 : 1.0);
                break;
            }

            float3 base; float power, f0;
            if (h.id == TILE) { base = mix(float3(0.018, 0.022, 0.045), float3(0.05, 0.062, 0.115), smoothstep(-1.0, 1.0, p.y)); power = 60; f0 = 0.04; }
            else if (h.id == BADGE) { base = float3(0.75, 0.004, 0.012); power = 900; f0 = 0.04; light += through * float3(0.60, 0.001, 0.008) * mix(0.45, 1.25, smoothstep(-0.25, 0.25, (back * (p - CENTRE)).y)); }
            else {
                base = float3(0.022, 0.024, 0.034); power = 300; f0 = 0.34;
                // Turned metal: fine grooves around the hub spread its reflections into rays.
                float3 q = back * (p - CENTRE), m = back * n;
                if (abs(m.z) > 0.9) {
                    float g = sqrt(-2.0 * log(max(rnd(seed), 1e-5))) * cos(2.0 * M_PI_F * rnd(seed));
                    n = normalize(n + pose * float3(normalize(q.xy), 0) * g * 0.24);
                }
            }
            float fresnel = f0 + (1.0 - f0) * pow(1.0 - saturate(-dot(n, d)), 5.0);
            if (rnd(seed) < fresnel) {
                d = lobe(reflect(d, n), power, seed);
                if (dot(d, n) <= 0) break;
            } else {
                d = lobe(n, 1.0, seed);
                through *= base;
            }
            o = p + n * 0.002;
        }
        sum += float4(min(light, 12.0), alpha);
    }
    float4 old = k.first == 0 ? float4(0) : image.read(at);
    image.write(old + sum / float(k.total), at);
}
"""

let size = 1024
let samples = 8192

let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let pipeline = try device.makeComputePipelineState(function: device.makeLibrary(source: shader, options: nil).makeFunction(name: "trace")!)
let format = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: size, height: size, mipmapped: false)
format.usage = [.shaderRead, .shaderWrite]
format.storageMode = .shared
let texture = device.makeTexture(descriptor: format)!

struct Params { var size, first, count, total: UInt32 }
let batch = 8
for first in stride(from: 0, to: samples, by: batch) {
    var params = Params(size: UInt32(size), first: UInt32(first), count: UInt32(batch), total: UInt32(samples))
    let commands = queue.makeCommandBuffer()!
    let encoder = commands.makeComputeCommandEncoder()!
    encoder.setComputePipelineState(pipeline)
    encoder.setTexture(texture, index: 0)
    encoder.setBytes(&params, length: MemoryLayout<Params>.size, index: 0)
    encoder.dispatchThreads(MTLSize(width: size, height: size, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    encoder.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()
    if let error = commands.error { fatalError("\(error)") }
}

var linear = [Float](repeating: 0, count: size * size * 4)
texture.getBytes(&linear, bytesPerRow: size * 16, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
var bytes = [UInt8](repeating: 0, count: size * size * 4)
for i in 0..<(size * size) {
    let alpha = min(linear[i * 4 + 3], 1)
    guard alpha > 0 else { continue }
    for c in 0..<3 {
        let x = linear[i * 4 + c] / alpha * 1.15
        let mapped = x < 0.6 ? x : 0.6 + 0.4 * (1 - exp(-(x - 0.6) / 0.4 * 0.55))
        let encoded = mapped <= 0.0031308 ? 12.92 * mapped : 1.055 * pow(mapped, 1 / 2.4) - 0.055
        bytes[i * 4 + c] = UInt8(max(0, min(1, encoded * alpha)) * 255 + 0.5)
    }
    bytes[i * 4 + 3] = UInt8(alpha * 255 + 0.5)
}
let context = CGContext(data: &bytes, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let master = context.makeImage()!

let files = FileManager.default
let iconset = files.temporaryDirectory.appendingPathComponent("Reel-\(UUID().uuidString).iconset")
try files.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? files.removeItem(at: iconset) }
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let small = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                              space: context.colorSpace!, bitmapInfo: context.bitmapInfo.rawValue)!
        small.interpolationQuality = .high
        small.draw(master, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let png = NSBitmapImageRep(cgImage: small.makeImage()!).representation(using: .png, properties: [:])!
        try png.write(to: iconset.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
    }
}
let icns = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Reel.icns")
let iconutil = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", iconset.path, "-o", icns.path])
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
