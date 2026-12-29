import Foundation
import Metal
import simd

/// Values the shader needs for one frame. Only 16-byte members, so the
/// layout is the same in Swift and Metal.
struct FrameUniforms {
    var cameraToWorld = matrix_identity_float4x4
    var worldToCamera = matrix_identity_float4x4
    var viewToImage = SIMD4<Float>(1, 0, 0, 1)      // a b c d
    var viewToImageOffset = SIMD4<Float>()          // tx ty
    var imageToView = SIMD4<Float>(1, 0, 0, 1)
    var imageToViewOffset = SIMD4<Float>()
    var intrinsics = SIMD4<Float>()                 // fx fy cx cy, as fractions of the image
    var boxMin = SIMD4<Float>()                     // xyz, w: 1 when there is a map
    var boxSize = SIMD4<Float>(1, 1, 1, 0)
    var range = SIMD4<Float>(-80, -40, 1, 0)        // weakest, strongest, view width/height, has depth
    var peak = SIMD4<Float>()                       // strongest place, w: 1 to draw it
    var guess = SIMD4<Float>()                      // likely transmitter, w: radius in m, 0 for none
}

/// Weak to strong, like a thermal camera. Brightness rises steadily, so it
/// also reads correctly with color blindness. The screen legend uses it too.
enum Palette {
    static let stops: [SIMD4<Float>] = [
        [0.11, 0.06, 0.38, 1], [0.43, 0.06, 0.56, 1], [0.80, 0.16, 0.36, 1],
        [0.97, 0.46, 0.10, 1], [1.00, 0.80, 0.22, 1], [1.00, 1.00, 0.86, 1]
    ]
}

/// Turns the readings into a smooth 3D field and paints it on what the
/// camera sees. Knows nothing about ARKit, so it can be tested on a Mac.
final class HeatPipeline {
    static let grid = MTLSize(width: 72, height: 36, depth: 72)

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let fieldPipeline: MTLComputePipelineState
    private let screenPipeline: MTLRenderPipelineState
    private let field: MTLTexture
    private var pending: [SIMD4<Float>]?
    private(set) var boxMin = SIMD3<Float>()
    private(set) var boxSize = SIMD3<Float>(1, 1, 1)
    private(set) var hasField = false

    init(device: MTLDevice, format: MTLPixelFormat) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw HeatError.noQueue }
        self.queue = queue
        /* Compiled when the app starts, so Xcode's separate Metal toolchain
           is not needed to build this project. */
        let library = try device.makeLibrary(source: heatShader, options: nil)
        guard let f = library.makeFunction(name: "build_field"),
              let v = library.makeFunction(name: "screen_vertex"),
              let p = library.makeFunction(name: "screen_fragment") else { throw HeatError.noFunction }
        fieldPipeline = try device.makeComputePipelineState(function: f)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = v
        d.fragmentFunction = p
        d.colorAttachments[0].pixelFormat = format
        screenPipeline = try device.makeRenderPipelineState(descriptor: d)

        let t = MTLTextureDescriptor()
        t.textureType = .type3D
        t.pixelFormat = .rg16Float
        t.width = Self.grid.width
        t.height = Self.grid.height
        t.depth = Self.grid.depth
        t.usage = [.shaderRead, .shaderWrite]
        t.storageMode = .private
        guard let field = device.makeTexture(descriptor: t) else { throw HeatError.noTexture }
        self.field = field
    }

    /// Each point is x, y, z in meters and the level in dBm.
    func setPoints(_ points: [SIMD4<Float>]) {
        guard let first = points.first else {
            pending = nil
            hasField = false
            return
        }
        var lo = SIMD3(first.x, first.y, first.z), hi = lo
        for p in points {
            lo = simd_min(lo, SIMD3(p.x, p.y, p.z))
            hi = simd_max(hi, SIMD3(p.x, p.y, p.z))
        }
        /* Room for the 3.5 m that heat reaches, and more for a larger map. */
        boxMin = lo - 4
        boxSize = hi + 4 - boxMin
        pending = points
    }

    func encode(into commands: MTLCommandBuffer, pass: MTLRenderPassDescriptor,
                luma: MTLTexture, depth: MTLTexture?, uniforms: FrameUniforms) {
        if let points = pending, let c = commands.makeComputeCommandEncoder() {
            pending = nil
            var box = [SIMD4<Float>(boxMin, 0), SIMD4<Float>(boxSize, Float(points.count))]
            c.setComputePipelineState(fieldPipeline)
            c.setTexture(field, index: 0)
            c.setBuffer(device.makeBuffer(bytes: points, length: MemoryLayout<SIMD4<Float>>.stride * points.count),
                        offset: 0, index: 0)
            c.setBytes(&box, length: MemoryLayout<SIMD4<Float>>.stride * 2, index: 1)
            c.dispatchThreads(Self.grid, threadsPerThreadgroup: MTLSize(width: 8, height: 4, depth: 4))
            c.endEncoding()
            hasField = true
        }
        guard let r = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var u = uniforms
        u.boxMin = SIMD4(boxMin, hasField ? 1 : 0)
        u.boxSize = SIMD4(boxSize, 0)
        u.range.w = depth == nil ? 0 : 1
        r.setRenderPipelineState(screenPipeline)
        r.setFragmentBytes(&u, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        r.setFragmentBytes(Palette.stops, length: MemoryLayout<SIMD4<Float>>.stride * Palette.stops.count, index: 1)
        r.setFragmentTexture(luma, index: 0)
        r.setFragmentTexture(depth ?? luma, index: 1)
        r.setFragmentTexture(field, index: 2)
        r.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        r.endEncoding()
    }
}

enum HeatError: Error { case noQueue, noFunction, noTexture }

let heatShader = """
#include <metal_stdlib>
using namespace metal;

struct FrameUniforms {
    float4x4 cameraToWorld, worldToCamera;
    float4 viewToImage, viewToImageOffset, imageToView, imageToViewOffset;
    float4 intrinsics, boxMin, boxSize, range, peak, guess;
};

/* Weighted average of every reading, nearest first. The second channel says
   how much to trust it: 1 close to a reading, 0 beyond 3.5 m from any. */
kernel void build_field(texture3d<float, access::write> field [[texture(0)]],
                        constant float4 *points [[buffer(0)]],
                        constant float4 *box [[buffer(1)]],
                        uint3 id [[thread_position_in_grid]]) {
    float3 size = float3(field.get_width(), field.get_height(), field.get_depth());
    float3 p = box[0].xyz + (float3(id) + 0.5) / size * box[1].xyz;
    uint count = uint(box[1].w);
    float sum = 0, total = 0, nearest = 1e6;
    for (uint i = 0; i < count; i++) {
        float3 d = points[i].xyz - p;
        float d2 = dot(d, d);
        float w = 1 / ((d2 + 0.2) * (d2 + 0.2));
        sum += w * points[i].w;
        total += w;
        nearest = min(nearest, d2);
    }
    field.write(float4(sum / total, 1 - smoothstep(1.5, 3.5, sqrt(nearest)), 0, 0), id);
}

struct ScreenPoint { float4 position [[position]]; float2 uv; };

vertex ScreenPoint screen_vertex(uint i [[vertex_id]]) {
    float2 uv = float2((i << 1) & 2, i & 2);
    return { float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), uv };
}

static float2 apply(float4 m, float4 t, float2 p) {
    return float2(m.x * p.x + m.z * p.y, m.y * p.x + m.w * p.y) + t.xy;
}

/* 32-bit depth cannot be filtered on every device, so blend by hand. */
static float smooth_depth(texture2d<float> t, float2 uv) {
    float2 size = float2(t.get_width(), t.get_height());
    float2 p = uv * size - 0.5, f = fract(p);
    int2 a = int2(floor(p)), top = int2(size) - 1;
    float d00 = t.read(uint2(clamp(a, int2(0), top))).r;
    float d10 = t.read(uint2(clamp(a + int2(1, 0), int2(0), top))).r;
    float d01 = t.read(uint2(clamp(a + int2(0, 1), int2(0), top))).r;
    float d11 = t.read(uint2(clamp(a + int2(1, 1), int2(0), top))).r;
    return mix(mix(d00, d10, f.x), mix(d01, d11, f.x), f.y);
}

static float3 heat(constant float4 *stops, float f) {
    float x = saturate(f) * 5;
    int i = min(int(x), 4);
    return mix(stops[i].rgb, stops[i + 1].rgb, x - i);
}

fragment float4 screen_fragment(ScreenPoint in [[stage_in]],
                                constant FrameUniforms &u [[buffer(0)]],
                                constant float4 *stops [[buffer(1)]],
                                texture2d<float> luma [[texture(0)]],
                                texture2d<float> depth [[texture(1)]],
                                texture3d<float> field [[texture(2)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = apply(u.viewToImage, u.viewToImageOffset, in.uv);

    /* Night-vision base: brightness plus outlines, no color. */
    float2 e = 1.5 / float2(luma.get_width(), luma.get_height());
    float l = luma.sample(s, uv).r;
    float gx = luma.sample(s, uv + float2(e.x, 0)).r - luma.sample(s, uv - float2(e.x, 0)).r;
    float gy = luma.sample(s, uv + float2(0, e.y)).r - luma.sample(s, uv - float2(0, e.y)).r;
    float edge = saturate(length(float2(gx, gy)) * 3);
    l = pow(l, 0.8);
    float3 color = float3(0.75, 0.88, 0.85) * (l * 0.32 + edge * 0.35);

    /* Without LiDAR, assume that everything is 2 m away. */
    float z = u.range.w > 0 ? smooth_depth(depth, uv) : 2;
    if (u.boxMin.w > 0 && z > 0) {
        float3 c = float3((uv.x - u.intrinsics.z) / u.intrinsics.x * z,
                          -(uv.y - u.intrinsics.w) / u.intrinsics.y * z, -z);
        float3 world = (u.cameraToWorld * float4(c, 1)).xyz;
        float3 q = (world - u.boxMin.xyz) / u.boxSize.xyz;
        if (all(q >= 0) && all(q <= 1)) {
            float2 v = field.sample(s, q).rg;
            float trust = v.y * (1 - smoothstep(5.0, 7.0, z));
            float f = (v.x - u.range.x) / (u.range.y - u.range.x);
            float3 hot = heat(stops, f) * (0.45 + 0.6 * l) + edge * 0.18;
            color = mix(color, hot, trust * 0.94);
        }
    }

    /* A ring at the strongest place measured so far. */
    if (u.peak.w > 0) {
        float3 c = (u.worldToCamera * float4(u.peak.xyz, 1)).xyz;
        if (c.z < -0.2) {
            float2 i = float2(c.x / -c.z * u.intrinsics.x + u.intrinsics.z,
                              c.y / c.z * u.intrinsics.y + u.intrinsics.w);
            float2 d = in.uv - apply(u.imageToView, u.imageToViewOffset, i);
            d.x *= u.range.z;
            float r = length(d), px = fwidth(r);
            float ring = 1 - smoothstep(px, px * 2.5, abs(r - 0.022));
            float dark = 1 - smoothstep(px * 3, px * 5, abs(r - 0.022));
            color = mix(color, float3(0), dark * 0.6);
            color = mix(color, float3(1), ring);
        }
    }

    /* The circle that probably holds the transmitter. */
    if (u.guess.w > 0) {
        float3 c = (u.worldToCamera * float4(u.guess.xyz, 1)).xyz;
        if (c.z < -0.3) {
            float2 i = float2(c.x / -c.z * u.intrinsics.x + u.intrinsics.z,
                              c.y / c.z * u.intrinsics.y + u.intrinsics.w);
            float2 d = in.uv - apply(u.imageToView, u.imageToViewOffset, i);
            d.x *= u.range.z;
            float size = u.guess.w / -c.z * u.intrinsics.x * length(u.imageToView.xy);
            float r = length(d), px = fwidth(r), away = abs(r - size);
            color += 0.06 * (1 - smoothstep(size - px, size, r));
            color = mix(color, float3(0), (1 - smoothstep(px * 5, px * 8, away)) * 0.5);
            color = mix(color, float3(0.45, 1, 0.95), 1 - smoothstep(px * 2.5, px * 4, away));
            float arm = min(max(abs(d.x) - 0.002, abs(d.y) - 0.014), max(abs(d.y) - 0.002, abs(d.x) - 0.014));
            color = mix(color, float3(0.45, 1, 0.95), 1 - smoothstep(0, px, arm));
        }
    }
    return float4(color, 1);
}
"""
