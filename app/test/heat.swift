// Draws a made-up room on a Mac to check the heat view without a phone:
// mkdir -p /tmp/gr && cp test/heat.swift /tmp/gr/main.swift
// swiftc -O -o /tmp/gr/heat /tmp/gr/main.swift graverobber/HeatPipeline.swift && /tmp/gr/heat /tmp/gr/heat.png
import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd

let device = MTLCreateSystemDefaultDevice()!
let pipe = try! HeatPipeline(device: device, format: .bgra8Unorm)

// Room 5 x 2.7 x 6 m with a box in it. The camera holds the phone upright,
// so the sensor's x axis points down, as on an iPhone.
let eye = SIMD3<Float>(-0.4, 1.5, 2.4)
let camera = simd_float4x4([0, -1, 0, 0], [1, 0, 0, 0], [0, 0, 1, 0], SIMD4(eye, 1))
let fx: Float = 0.75, fy: Float = 1.0
func slab(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> (Float, Float) {
    let a = (lo - o) / d, b = (hi - o) / d
    return (simd_min(a, b).max(), simd_max(a, b).min())
}
func trace(_ u: Float, _ v: Float) -> (depth: Float, p: SIMD3<Float>) {
    let c = SIMD4<Float>((u - 0.5) / fx, -(v - 0.5) / fy, -1, 0)
    let r = camera * c + SIMD4(1e-6, 1e-6, 1e-6, 0), d = SIMD3(r.x, r.y, r.z)
    var t = slab(eye, d, [-2.5, 0, -3], [2.5, 2.7, 3]).1
    let b = slab(eye, d, [-1.6, 0, -1.6], [-0.6, 0.8, -0.8])
    if b.0 < b.1, b.0 > 0 { t = b.0 }
    return (t, eye + d * t)
}
func texture(_ w: Int, _ h: Int, _ f: MTLPixelFormat, _ data: UnsafeRawPointer, _ row: Int) -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
    d.usage = .shaderRead
    let t = device.makeTexture(descriptor: d)!
    t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: row)
    return t
}
var depth = [Float](), luma = [UInt8]()
for y in 0..<192 { for x in 0..<256 { depth.append(trace((Float(x) + 0.5) / 256, (Float(y) + 0.5) / 192).depth) } }
for y in 0..<720 { for x in 0..<960 {
    let p = trace((Float(x) + 0.5) / 960, (Float(y) + 0.5) / 720).p
    let tile = (Int((p.x * 2).rounded(.down)) + Int((p.y * 2).rounded(.down)) + Int((p.z * 2).rounded(.down))) & 1
    luma.append(UInt8(95 + 70 * tile))
} }

// A walk past a transmitter in the far right corner, falling 20 dB per decade.
let source = SIMD3<Float>(2.2, 1.2, -2.7)
var points = [SIMD4<Float>]()
for i in 0..<60 {
    let f = Float(i) / 59, p = SIMD3<Float>(-1.8 + 3.6 * f, 1.3, 1.5 - 3.6 * f + sin(f * 9) * 0.5)
    points.append(SIMD4(p, -35 - 20 * log10(max(simd_distance(p, source), 0.2))))
}
pipe.setPoints(points)

let W = 660, H = 1434
let aspect = Float(W) / Float(H), crop = aspect / 0.75
var u = FrameUniforms()
u.cameraToWorld = camera
u.worldToCamera = camera.inverse
u.viewToImage = [0, -crop, 1, 0]
u.viewToImageOffset = [0, 0.5 + crop / 2, 0, 0]
u.imageToView = [0, 1, -1 / crop, 0]
u.imageToViewOffset = [(0.5 + crop / 2) / crop, 0, 0, 0]
u.intrinsics = [fx, fy, 0.5, 0.5]
u.range = [-55, -30, aspect, 0]
u.peak = SIMD4(-0.9, 1.9, -2.0, 1)
u.guess = SIMD4(0.4, 1.3, -2.4, 0.9)

let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
td.usage = .renderTarget
td.storageMode = .shared
let target = device.makeTexture(descriptor: td)!
let pass = MTLRenderPassDescriptor()
pass.colorAttachments[0].texture = target
pass.colorAttachments[0].storeAction = .store
let lt = texture(960, 720, .r8Unorm, luma, 960), dt = texture(256, 192, .r32Float, depth, 1024)
let cb = pipe.queue.makeCommandBuffer()!
pipe.encode(into: cb, pass: pass, luma: lt, depth: dt, uniforms: u)
cb.commit()
cb.waitUntilCompleted()
if let e = cb.error { print("FAILED: \(e)"); exit(1) }
print(String(format: "graphics time %.1f ms on this Mac", (cb.gpuEndTime - cb.gpuStartTime) * 1000))

var px = [UInt8](repeating: 0, count: W * H * 4)
target.getBytes(&px, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
func red(_ x: Float, _ y: Float) -> Int {
    var sum = 0
    for dy in -20..<20 { for dx in -20..<20 { sum += Int(px[((Int(y * Float(H)) + dy) * W + Int(x * Float(W)) + dx) * 4 + 2]) } }
    return sum / 1600
}
let near = red(0.88, 0.5), far = red(0.12, 0.5)
print("red near the transmitter \(near), far from it \(far)")
if near < far + 60 { print("FAILED: heat is not where the transmitter is"); exit(1) }

let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
let image = CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info,
                    provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(out, image, nil)
CGImageDestinationFinalize(out)
print("heat view test passed")
