// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import Foundation
import Metal
import QuartzCore
import SwiftUI
import UIKit

/// Zero-copy Metal surface presenting BT.709 limited-range NV12 `CVPixelBuffer`
/// video frames aspect-fit over `#000000` (`DishTheme.pictureGround`).
///
/// Pure kit component: imports only UIKit, Metal, QuartzCore, CoreVideo,
/// SwiftUI, and Foundation — never reads any engine or model type directly.
struct PictureSurfaceView: UIViewRepresentable {
    let takeLatestFrame: @MainActor () -> CVPixelBuffer?
    let maxFps: Int
    let isActive: Bool

    func makeUIView(context: Context) -> PictureMetalUIView {
        PictureMetalUIView(takeLatestFrame: takeLatestFrame, maxFps: maxFps, active: isActive)
    }

    func updateUIView(_ view: PictureMetalUIView, context: Context) {
        view.takeLatestFrame = takeLatestFrame
        view.updateDisplayRate(maxFps: maxFps, active: isActive)
    }
}

/// Host `UIView` backed directly by `CAMetalLayer` with a `CVMetalTextureCache`
/// and inline BT.709 limited-range NV12 fragment shader.
final class PictureMetalUIView: UIView {

    override static var layerClass: AnyClass {
        CAMetalLayer.self
    }

    var takeLatestFrame: @MainActor () -> CVPixelBuffer?
    private let renderer: NV12MetalRenderer?
    private var displayLink: CADisplayLink?
    private var lastBuffer: CVPixelBuffer?
    private var lastDrawableSize: CGSize = .zero
    private var currentMaxFps: Int
    private var isActive: Bool

    init(takeLatestFrame: @escaping @MainActor () -> CVPixelBuffer?, maxFps: Int, active: Bool = true) {
        self.takeLatestFrame = takeLatestFrame
        currentMaxFps = max(maxFps, 60)
        isActive = active
        renderer = NV12MetalRenderer()
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = true
        configureLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Optional window-attachment override for headless unit tests without a UIWindowScene.
    var attachedToWindowOverrideForTesting: Bool?

    private var isAttachedToWindow: Bool {
        attachedToWindowOverrideForTesting ?? (window != nil)
    }

    /// Exposed for unit tests verifying attach/deactivate lifecycle behavior.
    var isDisplayLinkRunning: Bool {
        displayLink != nil
    }

    /// Exposed for unit tests verifying stale frame eviction on deactivate/detach.
    var hasRetainedFrame: Bool {
        lastBuffer != nil
    }

    private var metalLayer: CAMetalLayer? {
        layer as? CAMetalLayer
    }

    private func configureLayer() {
        guard let metalLayer, let renderer else { return }
        metalLayer.device = renderer.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.presentsWithTransaction = false
        metalLayer.allowsNextDrawableTimeout = false
        metalLayer.backgroundColor = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncDrawableSize()
        if isActive, let lastBuffer {
            render(buffer: lastBuffer)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if !isAttachedToWindow {
            stopDisplayLink()
            lastBuffer = nil
            renderer?.flushCache()
        } else {
            syncDrawableSize()
            if isActive {
                startDisplayLinkIfNeeded()
            }
        }
    }

    func updateDisplayRate(maxFps: Int, active: Bool) {
        isActive = active
        let clamped = max(maxFps, 60)
        if clamped != currentMaxFps {
            currentMaxFps = clamped
            applyPreferredFrameRate()
        }
        if active, isAttachedToWindow {
            startDisplayLinkIfNeeded()
        } else if !active {
            stopDisplayLink()
            lastBuffer = nil
            renderer?.flushCache()
        }
    }

    /// Test seam exercising a single frame poll + retain cycle.
    func pollFrameForTesting() {
        handleDisplayLink()
    }

    private func syncDrawableSize() {
        guard let metalLayer else { return }
        let scale = window?.screen.scale ?? traitCollection.displayScale
        let effectiveScale = scale > 0 ? scale : 2
        metalLayer.contentsScale = effectiveScale
        let size = CGSize(width: max(bounds.width * effectiveScale, 1), height: max(bounds.height * effectiveScale, 1))
        if size != lastDrawableSize {
            lastDrawableSize = size
            metalLayer.drawableSize = size
        }
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink))
        displayLink = link
        applyPreferredFrameRate()
        link.add(to: .main, forMode: .common)
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func applyPreferredFrameRate() {
        guard let displayLink else { return }
        let high = Float(currentMaxFps)
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: high, preferred: high)
    }

    @objc private func handleDisplayLink() {
        guard isActive, let buffer = takeLatestFrame() else { return }
        lastBuffer = buffer
        render(buffer: buffer)
    }

    private func render(buffer: CVPixelBuffer) {
        guard let metalLayer, let renderer else { return }
        if lastDrawableSize == .zero {
            syncDrawableSize()
        }
        renderer.draw(pixelBuffer: buffer, into: metalLayer)
    }
}

/// Zero-copy NV12 (`IOSurface` -> `CVMetalTextureCache`) to BGRA8 Metal renderer
/// using ITU-R BT.709 limited-range conversion and aspect-fit framing on `#000000`.
private final class NV12MetalRenderer {
    private static let cacheFlushStride = 30
    /// 4-slot retention ring exceeds `CAMetalLayer`'s 3 in-flight drawables so
    /// each `CVMetalTexture` pair outlives GPU sampling without allocating a
    /// per-frame `addCompletedHandler` closure/ObjC block at 60–120 Hz.
    private static let textureRingCapacity = 4

    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache
    private let renderPassDescriptor: MTLRenderPassDescriptor
    private var retainedTextures: [(CVMetalTexture, CVMetalTexture)?] = Array(repeating: nil, count: textureRingCapacity)
    private var textureRingIndex = 0
    private var framesRendered = 0

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let pipeline = Self.buildPipeline(device: device) else { return nil }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        self.device = device
        commandQueue = queue
        pipelineState = pipeline
        textureCache = cache
        renderPassDescriptor = pass
    }

    deinit {
        flushCache()
    }

    func flushCache() {
        var idx = 0
        while idx < retainedTextures.count {
            retainedTextures[idx] = nil
            idx += 1
        }
        textureRingIndex = 0
        CVMetalTextureCacheFlush(textureCache, 0)
    }

    func draw(pixelBuffer: CVPixelBuffer, into layer: CAMetalLayer) {
        autoreleasepool {
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            guard width > 0, height > 0,
                  let drawable = layer.nextDrawable(),
                  let yTex = makeTexture(pixelBuffer, plane: 0, format: .r8Unorm, width: width, height: height),
                  let uvTex = makeTexture(pixelBuffer, plane: 1, format: .rg8Unorm, width: width / 2, height: height / 2),
                  let cmdBuffer = commandQueue.makeCommandBuffer() else { return }

            renderPassDescriptor.colorAttachments[0].texture = drawable.texture
            guard let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
                renderPassDescriptor.colorAttachments[0].texture = nil
                return
            }
            let viewport = aspectFitViewport(
                sourceWidth: Double(width),
                sourceHeight: Double(height),
                targetWidth: Double(drawable.texture.width),
                targetHeight: Double(drawable.texture.height)
            )
            encoder.setViewport(viewport)
            encoder.setRenderPipelineState(pipelineState)
            encoder.setFragmentTexture(CVMetalTextureGetTexture(yTex), index: 0)
            encoder.setFragmentTexture(CVMetalTextureGetTexture(uvTex), index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
            renderPassDescriptor.colorAttachments[0].texture = nil

            retainedTextures[textureRingIndex] = (yTex, uvTex)
            textureRingIndex = (textureRingIndex + 1) & (Self.textureRingCapacity - 1)
            cmdBuffer.present(drawable)
            cmdBuffer.commit()
            framesRendered += 1
            if framesRendered >= Self.cacheFlushStride {
                framesRendered = 0
                CVMetalTextureCacheFlush(textureCache, 0)
            }
        }
    }

    private func makeTexture(
        _ pixelBuffer: CVPixelBuffer,
        plane: Int,
        format: MTLPixelFormat,
        width: Int,
        height: Int
    ) -> CVMetalTexture? {
        var textureOut: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            format,
            width,
            height,
            plane,
            &textureOut
        )
        return status == kCVReturnSuccess ? textureOut : nil
    }

    private func aspectFitViewport(
        sourceWidth: Double,
        sourceHeight: Double,
        targetWidth: Double,
        targetHeight: Double
    ) -> MTLViewport {
        guard sourceWidth > 0, sourceHeight > 0, targetWidth > 0, targetHeight > 0 else {
            return MTLViewport(originX: 0, originY: 0, width: targetWidth, height: targetHeight, znear: 0, zfar: 1)
        }
        let sourceAspect = sourceWidth / sourceHeight
        let targetAspect = targetWidth / targetHeight
        let drawWidth: Double
        let drawHeight: Double
        if sourceAspect > targetAspect {
            drawWidth = targetWidth
            drawHeight = targetWidth / sourceAspect
        } else {
            drawHeight = targetHeight
            drawWidth = targetHeight * sourceAspect
        }
        return MTLViewport(
            originX: (targetWidth - drawWidth) * 0.5,
            originY: (targetHeight - drawHeight) * 0.5,
            width: drawWidth,
            height: drawHeight,
            znear: 0,
            zfar: 1
        )
    }

    private static func buildPipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        guard let library = try? device.makeLibrary(source: shaderSource, options: nil),
              let vertex = library.makeFunction(name: "nv12Vertex"),
              let fragment = library.makeFunction(name: "nv12Fragment") else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try? device.makeRenderPipelineState(descriptor: desc)
    }

    /// BT.709 limited-range NV12 -> RGB shader compiled on device init.
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut nv12Vertex(uint vid [[vertex_id]]) {
        constexpr float2 pos[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        constexpr float2 uv[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };
        VertexOut out;
        out.position = float4(pos[vid], 0.0, 1.0);
        out.uv = uv[vid];
        return out;
    }

    fragment float4 nv12Fragment(
        VertexOut in [[stage_in]],
        texture2d<float> yPlane [[texture(0)]],
        texture2d<float> uvPlane [[texture(1)]]
    ) {
        constexpr sampler linearSampler(coord::normalized, filter::linear, address::clamp_to_edge);
        float y = (yPlane.sample(linearSampler, in.uv).r - (16.0 / 255.0)) * (255.0 / 219.0);
        float2 cbcr = uvPlane.sample(linearSampler, in.uv).rg - float2(128.0 / 255.0);
        float r = clamp(y + 1.792741 * cbcr.y, 0.0, 1.0);
        float g = clamp(y - 0.213249 * cbcr.x - 0.532909 * cbcr.y, 0.0, 1.0);
        float b = clamp(y + 2.112402 * cbcr.x, 0.0, 1.0);
        return float4(r, g, b, 1.0);
    }
    """
}
