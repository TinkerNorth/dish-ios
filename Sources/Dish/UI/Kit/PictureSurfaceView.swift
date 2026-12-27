// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import Foundation
import Metal
import QuartzCore
import SwiftUI
import UIKit

/// Resolved Metal layer and shader configuration for one decoded video frame.
/// Selects 8-bit BT.709 SDR, 10-bit P010 BT.2020 PQ EDR (`CAMetalLayer`
/// `wantsExtendedDynamicRangeContent = true` + `CGColorSpace.itur_2100_PQ`),
/// or BT.2020 PQ -> BT.709 SDR tone-mapping fallback on SDR-only displays.
struct PictureMetalSurfaceMode: Equatable {
    let layerPixelFormat: MTLPixelFormat
    let wantsExtendedDynamicRange: Bool
    let usesPqColorSpace: Bool
    let usesTenBitInput: Bool
    let toneMapsHdrToSdr: Bool

    static var defaultPreferBgr10a2: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    static let sdr = PictureMetalSurfaceMode(
        layerPixelFormat: .bgra8Unorm,
        wantsExtendedDynamicRange: false,
        usesPqColorSpace: false,
        usesTenBitInput: false,
        toneMapsHdrToSdr: false
    )

    static func resolve(
        pixelFormat: OSType,
        isHdr10Flag: Bool,
        edrHeadroom: CGFloat,
        preferBgr10a2: Bool = defaultPreferBgr10a2
    ) -> PictureMetalSurfaceMode {
        let tenBit = pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        guard tenBit || isHdr10Flag else { return .sdr }
        if edrHeadroom > 1.0 {
            return PictureMetalSurfaceMode(
                layerPixelFormat: preferBgr10a2 ? .bgr10a2Unorm : .rgba16Float,
                wantsExtendedDynamicRange: true,
                usesPqColorSpace: true,
                usesTenBitInput: tenBit,
                toneMapsHdrToSdr: false
            )
        }
        return PictureMetalSurfaceMode(
            layerPixelFormat: .bgra8Unorm,
            wantsExtendedDynamicRange: false,
            usesPqColorSpace: false,
            usesTenBitInput: tenBit,
            toneMapsHdrToSdr: true
        )
    }
}

/// Zero-copy Metal surface presenting SDR NV12 (BT.709) and HDR10 P010
/// (BT.2020 PQ / EDR) `CVPixelBuffer` frames aspect-fit over `#000000`.
///
/// Pure kit component: imports only UIKit, Metal, QuartzCore, CoreVideo,
/// SwiftUI, and Foundation — never reads any engine or model type directly.
struct PictureSurfaceView: UIViewRepresentable {
    let takeLatestFrame: @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?
    let maxFps: Int
    let isActive: Bool

    func makeUIView(context: Context) -> PictureMetalUIView {
        PictureMetalUIView(takeLatestPictureFrame: takeLatestFrame, maxFps: maxFps, active: isActive)
    }

    func updateUIView(_ view: PictureMetalUIView, context: Context) {
        view.takeLatestPictureFrame = takeLatestFrame
        view.updateDisplayRate(maxFps: maxFps, active: isActive)
    }
}

/// Host `UIView` backed directly by `CAMetalLayer` with a `CVMetalTextureCache`
/// and pre-compiled BT.709 NV12 + BT.2020 PQ P010 EDR / tone-map shaders.
final class PictureMetalUIView: UIView {

    override static var layerClass: AnyClass {
        CAMetalLayer.self
    }

    var takeLatestPictureFrame: @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?
    private let renderer: PictureMetalRenderer?
    private var displayLink: CADisplayLink?
    private var lastFrame: (buffer: CVPixelBuffer, isHdr10: Bool)?
    private var lastDrawableSize: CGSize = .zero
    private var currentMaxFps: Int
    private var isActive: Bool
    private(set) var currentSurfaceMode: PictureMetalSurfaceMode = .sdr

    var attachedToWindowOverrideForTesting: Bool?
    var edrHeadroomOverrideForTesting: CGFloat?

    init(
        takeLatestPictureFrame: @escaping @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?,
        maxFps: Int,
        active: Bool = true
    ) {
        self.takeLatestPictureFrame = takeLatestPictureFrame
        currentMaxFps = max(maxFps, 60)
        isActive = active
        renderer = PictureMetalRenderer()
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = true
        configureLayer()
    }

    convenience init(takeLatestFrame: @escaping @MainActor () -> CVPixelBuffer?, maxFps: Int, active: Bool = true) {
        self.init(
            takeLatestPictureFrame: { takeLatestFrame().map { ($0, false) } },
            maxFps: maxFps,
            active: active
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var isAttachedToWindow: Bool {
        attachedToWindowOverrideForTesting ?? (window != nil)
    }

    private var currentEdrHeadroom: CGFloat {
        edrHeadroomOverrideForTesting ?? window?.screen.potentialEDRHeadroom ?? 1.0
    }

    var isDisplayLinkRunning: Bool {
        displayLink != nil
    }

    var hasRetainedFrame: Bool {
        lastFrame != nil
    }

    var metalLayerForTesting: CAMetalLayer? {
        metalLayer
    }

    private var metalLayer: CAMetalLayer? {
        layer as? CAMetalLayer
    }

    private func configureLayer() {
        guard let metalLayer else { return }
        if let renderer {
            metalLayer.device = renderer.device
            renderer.applySurfaceMode(.sdr, to: metalLayer)
        } else {
            metalLayer.pixelFormat = .bgra8Unorm
        }
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.presentsWithTransaction = false
        metalLayer.allowsNextDrawableTimeout = false
        metalLayer.backgroundColor = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncDrawableSize()
        if isActive, let lastFrame {
            render(buffer: lastFrame.buffer, isHdr10: lastFrame.isHdr10)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if !isAttachedToWindow {
            stopDisplayLink()
            lastFrame = nil
            resetSurfaceModeToSdr()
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
            lastFrame = nil
            resetSurfaceModeToSdr()
            renderer?.flushCache()
        }
    }

    func pollFrameForTesting() {
        handleDisplayLink()
    }

    private func resetSurfaceModeToSdr() {
        guard currentSurfaceMode != .sdr else { return }
        currentSurfaceMode = .sdr
        if let metalLayer {
            renderer?.applySurfaceMode(.sdr, to: metalLayer)
        }
    }

    private func syncDrawableSize() {
        guard let metalLayer else { return }
        let scale = window?.screen.scale ?? traitCollection.displayScale
        let effectiveScale = scale > 0 ? scale : 2
        metalLayer.contentsScale = effectiveScale
        let targetW = max(bounds.width * effectiveScale, 1)
        let targetH = max(bounds.height * effectiveScale, 1)
        let size = CGSize(width: targetW, height: targetH)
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
        guard isActive, let frame = takeLatestPictureFrame() else { return }
        lastFrame = frame
        render(buffer: frame.buffer, isHdr10: frame.isHdr10)
    }

    private func render(buffer: CVPixelBuffer, isHdr10: Bool) {
        let mode = PictureMetalSurfaceMode.resolve(
            pixelFormat: CVPixelBufferGetPixelFormatType(buffer),
            isHdr10Flag: isHdr10,
            edrHeadroom: currentEdrHeadroom,
            preferBgr10a2: renderer?.prefersBgr10a2 ?? PictureMetalSurfaceMode.defaultPreferBgr10a2
        )
        let modeChanged = mode != currentSurfaceMode
        currentSurfaceMode = mode
        guard let metalLayer else { return }
        if modeChanged {
            renderer?.applySurfaceMode(mode, to: metalLayer)
        }
        guard let renderer else { return }
        if lastDrawableSize == .zero {
            syncDrawableSize()
        }
        renderer.draw(pixelBuffer: buffer, into: metalLayer, mode: mode)
    }
}

/// Zero-copy NV12 (BT.709) and P010 (BT.2020 PQ EDR / SDR tone-map) Metal
/// renderer with pre-allocated pass descriptor, cached color spaces, and
/// strict per-frame `autoreleasepool` scoping.
private final class PictureMetalRenderer {
    private static let cacheFlushStride = 30
    /// 4-slot `CVMetalTexture` retention ring (exceeds the 3-drawable swapchain)
    /// keeping textures alive until GPU completion without allocating a per-frame
    /// `addCompletedHandler` closure/ObjC block at 60–120 Hz.
    private static let textureRingCapacity = 4

    let device: MTLDevice
    let prefersBgr10a2: Bool
    private let commandQueue: MTLCommandQueue
    private let sdrPipeline: MTLRenderPipelineState
    private let hdrP010EdrPipeline: MTLRenderPipelineState
    private let hdrP010ToneMapPipeline: MTLRenderPipelineState
    private let hdrNv12EdrPipeline: MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache
    private let renderPassDescriptor: MTLRenderPassDescriptor
    private let srgbColorSpace: CGColorSpace?
    private let pqColorSpace: CGColorSpace?
    private let hdr10EdrMetadata: CAEDRMetadata
    private var retainedTextures: [(CVMetalTexture, CVMetalTexture)?] = Array(repeating: nil, count: textureRingCapacity)
    private var textureRingIndex = 0
    private var framesSinceFlush = 0

    init?() {
        let preferBgr10 = PictureMetalSurfaceMode.defaultPreferBgr10a2
        let hdrFormat: MTLPixelFormat = preferBgr10 ? .bgr10a2Unorm : .rgba16Float
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let sdr = Self.makePipeline(device: device, library: library, fragment: "nv12SdrFragment", format: .bgra8Unorm),
              let p010Edr = Self.makePipeline(device: device, library: library, fragment: "p010PqFragment", format: hdrFormat),
              let p010Sdr = Self.makePipeline(device: device, library: library, fragment: "p010ToneMapFragment", format: .bgra8Unorm),
              let nv12Edr = Self.makePipeline(device: device, library: library, fragment: "nv12PqFragment", format: hdrFormat) else
        {
            return nil
        }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else { return nil }
        self.device = device
        prefersBgr10a2 = preferBgr10
        commandQueue = queue
        sdrPipeline = sdr
        hdrP010EdrPipeline = p010Edr
        hdrP010ToneMapPipeline = p010Sdr
        hdrNv12EdrPipeline = nv12Edr
        textureCache = cache
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        renderPassDescriptor = pass
        srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        pqColorSpace = CGColorSpace(name: CGColorSpace.itur_2100_PQ)
        hdr10EdrMetadata = CAEDRMetadata.hdr10(minLuminance: 0.005, maxLuminance: 1000.0, opticalOutputScale: 10000.0)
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
        framesSinceFlush = 0
        CVMetalTextureCacheFlush(textureCache, 0)
    }

    func applySurfaceMode(_ mode: PictureMetalSurfaceMode, to layer: CAMetalLayer) {
        layer.pixelFormat = mode.layerPixelFormat
        layer.wantsExtendedDynamicRangeContent = mode.wantsExtendedDynamicRange
        layer.colorspace = mode.usesPqColorSpace ? pqColorSpace : srgbColorSpace
        layer.edrMetadata = mode.wantsExtendedDynamicRange ? hdr10EdrMetadata : nil
    }

    func draw(pixelBuffer: CVPixelBuffer, into layer: CAMetalLayer, mode: PictureMetalSurfaceMode) {
        autoreleasepool {
            let srcW = CVPixelBufferGetWidth(pixelBuffer)
            let srcH = CVPixelBufferGetHeight(pixelBuffer)
            let yFmt: MTLPixelFormat = mode.usesTenBitInput ? .r16Unorm : .r8Unorm
            let uvFmt: MTLPixelFormat = mode.usesTenBitInput ? .rg16Unorm : .rg8Unorm
            guard srcW > 0, srcH > 0,
                  let drawable = layer.nextDrawable(),
                  let yTex = makeTexture(pixelBuffer, plane: 0, format: yFmt, planeW: srcW, planeH: srcH),
                  let uvTex = makeTexture(pixelBuffer, plane: 1, format: uvFmt, planeW: srcW / 2, planeH: srcH / 2),
                  let cmdBuffer = commandQueue.makeCommandBuffer() else { return }

            renderPassDescriptor.colorAttachments[0].texture = drawable.texture
            defer { renderPassDescriptor.colorAttachments[0].texture = nil }
            guard let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else { return }
            encoder.setViewport(aspectFitViewport(
                sourceW: Double(srcW),
                sourceH: Double(srcH),
                targetW: Double(drawable.texture.width),
                targetH: Double(drawable.texture.height)
            ))
            encoder.setRenderPipelineState(pipeline(for: mode))
            encoder.setFragmentTexture(CVMetalTextureGetTexture(yTex), index: 0)
            encoder.setFragmentTexture(CVMetalTextureGetTexture(uvTex), index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()

            retainedTextures[textureRingIndex] = (yTex, uvTex)
            textureRingIndex = (textureRingIndex + 1) & (Self.textureRingCapacity - 1)
            cmdBuffer.present(drawable)
            cmdBuffer.commit()
            framesSinceFlush += 1
            if framesSinceFlush >= Self.cacheFlushStride {
                framesSinceFlush = 0
                CVMetalTextureCacheFlush(textureCache, 0)
            }
        }
    }

    private func pipeline(for mode: PictureMetalSurfaceMode) -> MTLRenderPipelineState {
        if mode.usesTenBitInput {
            return mode.toneMapsHdrToSdr ? hdrP010ToneMapPipeline : hdrP010EdrPipeline
        }
        return mode.wantsExtendedDynamicRange ? hdrNv12EdrPipeline : sdrPipeline
    }

    private func makeTexture(_ pb: CVPixelBuffer, plane: Int, format: MTLPixelFormat, planeW: Int, planeH: Int) -> CVMetalTexture? {
        var textureOut: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, pb, nil, format, planeW, planeH, plane, &textureOut
        )
        return status == kCVReturnSuccess ? textureOut : nil
    }

    private func aspectFitViewport(sourceW: Double, sourceH: Double, targetW: Double, targetH: Double) -> MTLViewport {
        guard sourceW > 0, sourceH > 0, targetW > 0, targetH > 0 else {
            return MTLViewport(originX: 0, originY: 0, width: targetW, height: targetH, znear: 0, zfar: 1)
        }
        let sourceAspect = sourceW / sourceH
        let targetAspect = targetW / targetH
        let drawW = sourceAspect > targetAspect ? targetW : targetH * sourceAspect
        let drawH = sourceAspect > targetAspect ? targetW / sourceAspect : targetH
        return MTLViewport(
            originX: (targetW - drawW) * 0.5, originY: (targetH - drawH) * 0.5, width: drawW, height: drawH, znear: 0, zfar: 1
        )
    }

    private static func makePipeline(
        device: MTLDevice, library: MTLLibrary, fragment: String, format: MTLPixelFormat
    ) -> MTLRenderPipelineState? {
        guard let vertex = library.makeFunction(name: "pictureVertex"),
              let frag = library.makeFunction(name: fragment) else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = frag
        desc.colorAttachments[0].pixelFormat = format
        return try? device.makeRenderPipelineState(descriptor: desc)
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct VertexOut { float4 position [[position]]; float2 uv; };
    vertex VertexOut pictureVertex(uint vid [[vertex_id]]) {
        constexpr float2 pos[4] = { {-1,-1}, {1,-1}, {-1,1}, {1,1} };
        constexpr float2 uv[4] = { {0,1}, {1,1}, {0,0}, {1,0} };
        return VertexOut { float4(pos[vid], 0.0, 1.0), uv[vid] };
    }
    static float3 ycbcr2020(float y, float2 c) {
        return clamp(float3(y + 1.4746 * c.y, y - 0.16455313 * c.x - 0.57135313 * c.y, y + 1.8814 * c.x), 0.0, 1.0);
    }
    static float3 pqToLinearNits(float3 pq) {
        float3 p = pow(max(pq, 0.0), 1.0 / 78.84375);
        return pow(max(p - 0.8359375, 0.0) / max(18.8515625 - 18.6875 * p, 1e-6), 1.0 / 0.1593017578125) * 10000.0;
    }
    fragment float4 nv12SdrFragment(VertexOut i [[stage_in]], texture2d<float> yp [[texture(0)]], texture2d<float> uvp [[texture(1)]]) {
        constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
        float y = (yp.sample(s, i.uv).r - (16.0 / 255.0)) * (255.0 / 219.0);
        float2 c = uvp.sample(s, i.uv).rg - float2(128.0 / 255.0);
        return float4(clamp(float3(y + 1.792741 * c.y, y - 0.213249 * c.x - 0.532909 * c.y, y + 2.112402 * c.x), 0.0, 1.0), 1.0);
    }
    fragment float4 nv12PqFragment(VertexOut i [[stage_in]], texture2d<float> yp [[texture(0)]], texture2d<float> uvp [[texture(1)]]) {
        constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
        float y = (yp.sample(s, i.uv).r - (16.0 / 255.0)) * (255.0 / 219.0);
        float2 c = (uvp.sample(s, i.uv).rg - float2(128.0 / 255.0)) * (255.0 / 224.0);
        return float4(ycbcr2020(y, c), 1.0);
    }
    fragment float4 p010PqFragment(VertexOut i [[stage_in]], texture2d<float> yp [[texture(0)]], texture2d<float> uvp [[texture(1)]]) {
        constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
        float y = (yp.sample(s, i.uv).r * (65535.0 / 64.0) - 64.0) / 876.0;
        float2 c = (uvp.sample(s, i.uv).rg * (65535.0 / 64.0) - 512.0) / 896.0;
        return float4(ycbcr2020(y, c), 1.0);
    }
    fragment float4 p010ToneMapFragment(VertexOut i [[stage_in]], texture2d<float> yp [[texture(0)]], texture2d<float> uvp [[texture(1)]]) {
        constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
        float y = (yp.sample(s, i.uv).r * (65535.0 / 64.0) - 64.0) / 876.0;
        float2 c = (uvp.sample(s, i.uv).rg * (65535.0 / 64.0) - 512.0) / 896.0;
        float3 l2 = pqToLinearNits(ycbcr2020(y, c)) / 203.0;
        float3 l7 = max(float3(1.6604910 * l2.r - 0.5876411 * l2.g - 0.0728499 * l2.b,
            -0.1245505 * l2.r + 1.1328999 * l2.g - 0.0083494 * l2.b,
            -0.0181508 * l2.r - 0.1005789 * l2.g + 1.1187297 * l2.b), 0.0);
        return float4(pow(clamp(l7 / (1.0 + l7), 0.0, 1.0), 1.0 / 2.2), 1.0);
    }
    """
}
