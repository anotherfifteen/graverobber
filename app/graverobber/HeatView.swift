import ARKit
import MetalKit
import SwiftUI

/// Draws each camera frame through HeatPipeline.
struct HeatView: UIViewRepresentable {
    let model: HuntModel
    let showHeat: Bool

    func makeCoordinator() -> HeatDrawer { HeatDrawer(model: model) }

    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        v.colorPixelFormat = .bgra8Unorm
        v.framebufferOnly = true
        v.preferredFramesPerSecond = 60
        v.delegate = context.coordinator
        context.coordinator.prepare(v)
        model.start()
        return v
    }

    func updateUIView(_ view: MTKView, context: Context) { context.coordinator.showHeat = showHeat }
}

@MainActor
final class HeatDrawer: NSObject, MTKViewDelegate {
    private let model: HuntModel
    private var pipeline: HeatPipeline?
    private var cache: CVMetalTextureCache?
    var showHeat = true
    private var heat: Float = 1
    private var circle: SIMD4<Float>?
    private var fade: Float = 0
    private var last = CACurrentMediaTime()

    init(model: HuntModel) { self.model = model }

    func prepare(_ view: MTKView) {
        guard let device = view.device else { return model.fail("Not supported", "This device has no Metal graphics.") }
        do {
            pipeline = try HeatPipeline(device: device, format: view.colorPixelFormat)
        } catch {
            model.fail("Graphics did not start", error.localizedDescription)
        }
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pipeline, let frame = model.session.currentFrame,
              let luma = texture(frame.capturedImage, plane: 0, format: .r8Unorm),
              let lumaTexture = CVMetalTextureGetTexture(luma),
              view.drawableSize.width > 0, view.drawableSize.height > 0,
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commands = pipeline.queue.makeCommandBuffer() else { return }
        let depthMap = (frame.smoothedSceneDepth ?? frame.sceneDepth)?.depthMap
        let depth = depthMap.flatMap { texture($0, plane: nil, format: .r32Float) }

        if let points = model.takePoints() { pipeline.setPoints(points) }

        var u = FrameUniforms()
        u.cameraToWorld = frame.camera.transform
        u.worldToCamera = frame.camera.transform.inverse
        let toView = frame.displayTransform(for: .portrait, viewportSize: view.bounds.size)
        let toImage = toView.inverted()
        (u.imageToView, u.imageToViewOffset) = Self.pack(toView)
        (u.viewToImage, u.viewToImageOffset) = Self.pack(toImage)
        let k = frame.camera.intrinsics, size = frame.camera.imageResolution
        let w = Float(size.width), h = Float(size.height)
        u.intrinsics = SIMD4(k[0][0] / w, k[1][1] / h, k[2][0] / w, k[2][1] / h)
        u.range = SIMD4(Float(model.range.lowerBound), Float(model.range.upperBound),
                        Float(view.drawableSize.width / view.drawableSize.height), 0)
        glide(to: model.estimate)
        if let circle { u.guess = circle }
        let still = UIAccessibility.isReduceMotionEnabled
        u.look = SIMD4(heat, fade, still ? 0 : Float(last.truncatingRemainder(dividingBy: 2.4) / 2.4), 0)

        pipeline.encode(into: commands, pass: pass, luma: lumaTexture,
                        depth: depth.flatMap(CVMetalTextureGetTexture), uniforms: u)
        commands.present(drawable)
        /* The camera images must live until the graphics chip is done. */
        commands.addCompletedHandler { _ in withExtendedLifetime((luma, depth)) {} }
        commands.commit()
    }

    /// Moves the circle and fades the heat smoothly instead of in jumps.
    private func glide(to e: FoxEstimate?) {
        let now = CACurrentMediaTime(), dt = Float(min(now - last, 0.1))
        last = now
        let soft = 1 - exp(-dt / 0.6), quick = 1 - exp(-dt / 0.2)
        heat += ((showHeat ? 1 : 0) - heat) * quick
        fade += ((e == nil ? 0 : 1) - fade) * quick
        if let e {
            let goal = SIMD4(e.center, e.radius)
            circle = circle.map { $0 + (goal - $0) * soft } ?? goal
        } else if fade < 0.02 {
            circle = nil
        }
    }

    private static func pack(_ t: CGAffineTransform) -> (SIMD4<Float>, SIMD4<Float>) {
        (SIMD4(Float(t.a), Float(t.b), Float(t.c), Float(t.d)), SIMD4(Float(t.tx), Float(t.ty), 0, 0))
    }

    private func texture(_ buffer: CVPixelBuffer, plane: Int?, format: MTLPixelFormat) -> CVMetalTexture? {
        guard let cache else { return nil }
        let w = plane.map { CVPixelBufferGetWidthOfPlane(buffer, $0) } ?? CVPixelBufferGetWidth(buffer)
        let h = plane.map { CVPixelBufferGetHeightOfPlane(buffer, $0) } ?? CVPixelBufferGetHeight(buffer)
        var out: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, format, w, h, plane ?? 0, &out)
        return out
    }
}
