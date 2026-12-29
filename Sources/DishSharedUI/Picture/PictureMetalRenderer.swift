// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import DishEngine
import Foundation
import Metal
import QuartzCore

/// Thread-confined mutable Metal texture/cache state owned either by the
/// main-thread fallback renderer or by one `PictureRenderDriver` RT thread so
/// overlapping teardown & restart NEVER touch shared mutable state concurrently.
final class PictureMetalRenderState {
    private static let cacheFlushStride = 30
    private static let textureRingCapacity = 4

    let textureCache: CVMetalTextureCache
    let renderPassDescriptor: MTLRenderPassDescriptor
    var customCursorTexture: MTLTexture?
    var customCursorGen: UInt16 = 0
    var customCursorWidth = 0
    var customCursorHeight = 0
    var retainedTextures: [(CVMetalTexture, CVMetalTexture)?] = Array(repeating: nil, count: textureRingCapacity)
    var textureRingIndex = 0
    var framesSinceFlush = 0

    init?(device: MTLDevice) {
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else { return nil }
        textureCache = cache
        renderPassDescriptor = PictureMetalRenderer.makeRenderPassDescriptor()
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

    func retainAndFlushIfNeeded(yTex: CVMetalTexture, uvTex: CVMetalTexture) {
        retainedTextures[textureRingIndex] = (yTex, uvTex)
        textureRingIndex = (textureRingIndex + 1) & (Self.textureRingCapacity - 1)
        framesSinceFlush += 1
        if framesSinceFlush >= Self.cacheFlushStride {
            framesSinceFlush = 0
            CVMetalTextureCacheFlush(textureCache, 0)
        }
    }
}

/// Zero-copy Metal video + single-pass hardware cursor renderer supporting
/// 8-bit BT.709 (NV12 / YUV 4:4:4), 10-bit BT.2020 PQ HDR10 (P010 / YUV 4:4:4
/// 10-bit), SDR tone-map fallback, and Protocol 7 hardware cursor compositing
/// (`cursorFragment` for SDR, 203-nit BT.2020 `cursorPqFragment` for HDR10).
/// All immutable Metal pipeline & color-space state is safe to share across
/// render threads when each thread supplies its own `PictureMetalRenderState`.
final class PictureMetalRenderer {
    struct VideoVertexUniforms {
        var uvOriginAndSize: SIMD4<Float>
        var fitAndPan: SIMD4<Float>
    }

    struct CursorUniforms {
        var originAndSize: SIMD4<Float>
        var fitAndPan: SIMD4<Float>
    }

    let device: MTLDevice
    let prefersBgr10a2: Bool
    private let commandQueue: MTLCommandQueue
    private let sdrPipeline: MTLRenderPipelineState
    private let hdrP010EdrPipeline: MTLRenderPipelineState
    private let hdrP010ToneMapPipeline: MTLRenderPipelineState
    private let hdrNv12EdrPipeline: MTLRenderPipelineState
    private let cursorSdrPipeline: MTLRenderPipelineState
    private let cursorHdrPipeline: MTLRenderPipelineState
    private let mainState: PictureMetalRenderState
    private let srgbColorSpace: CGColorSpace?
    private let pqColorSpace: CGColorSpace?
    #if !os(tvOS)
    private let hdr10EdrMetadata: CAEDRMetadata
    #endif
    private let standardCursors: [StandardCursorShape: MTLTexture]

    init?() {
        let preferBgr10 = PictureMetalSurfaceMode.defaultPreferBgr10a2
        let hdrFormat: MTLPixelFormat = preferBgr10 ? .bgr10a2Unorm : .rgba16Float
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let sdr = Self.makeVideoPipeline(device: device, library: library, fragment: "nv12SdrFragment", format: .bgra8Unorm),
              let p010Edr = Self.makeVideoPipeline(device: device, library: library, fragment: "p010PqFragment", format: hdrFormat),
              let p010Sdr = Self.makeVideoPipeline(device: device, library: library, fragment: "p010ToneMapFragment", format: .bgra8Unorm),
              let nv12Edr = Self.makeVideoPipeline(device: device, library: library, fragment: "nv12PqFragment", format: hdrFormat),
              let curSdr = Self.makeCursorPipeline(device: device, library: library, fragment: "cursorFragment", format: .bgra8Unorm),
              let curHdr = Self.makeCursorPipeline(device: device, library: library, fragment: "cursorPqFragment", format: hdrFormat),
              let mainState = PictureMetalRenderState(device: device) else
        {
            return nil
        }
        self.device = device
        prefersBgr10a2 = preferBgr10
        commandQueue = queue
        sdrPipeline = sdr
        hdrP010EdrPipeline = p010Edr
        hdrP010ToneMapPipeline = p010Sdr
        hdrNv12EdrPipeline = nv12Edr
        cursorSdrPipeline = curSdr
        cursorHdrPipeline = curHdr
        self.mainState = mainState
        srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        pqColorSpace = CGColorSpace(name: CGColorSpace.itur_2100_PQ)
        #if !os(tvOS)
        hdr10EdrMetadata = CAEDRMetadata.hdr10(minLuminance: 0.005, maxLuminance: 1000.0, opticalOutputScale: 10000.0)
        #endif
        standardCursors = Self.buildStandardCursorTextures(device: device)
    }

    func makeRenderState() -> PictureMetalRenderState? {
        PictureMetalRenderState(device: device)
    }

    func flushCache() {
        mainState.flushCache()
    }

    /// Must be invoked strictly on `@MainActor` so `CAMetalLayer` property
    /// updates never race CoreAnimation commits or deadlock teardown.
    /// Applies real mastering luminance `CAEDRMetadata` when HDR10 is active
    /// and cleanly reverts every EDR/PQ property back to 8-bit BT.709 sRGB on SDR.
    @MainActor
    func applySurfaceMode(
        _ mode: PictureMetalSurfaceMode,
        hdrMetadata: HdrLuminanceMetadata? = nil,
        to layer: CAMetalLayer
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.pixelFormat = mode.layerPixelFormat
        layer.colorspace = mode.usesPqColorSpace ? pqColorSpace : srgbColorSpace
        layer.preferredDynamicRange = mode.wantsExtendedDynamicRange ? .high : .standard
        layer.toneMapMode = mode.usesPqColorSpace ? .never : .ifSupported
        #if !os(tvOS)
        layer.wantsExtendedDynamicRangeContent = mode.wantsExtendedDynamicRange
        if mode.wantsExtendedDynamicRange {
            layer.edrMetadata = makeEdrMetadata(for: hdrMetadata)
        } else {
            layer.edrMetadata = nil
        }
        #endif
    }

    #if !os(tvOS)
    private func makeEdrMetadata(for metadata: HdrLuminanceMetadata?) -> CAEDRMetadata {
        guard let metadata else { return hdr10EdrMetadata }
        let minLum = max(metadata.minLuminanceNits, 0.0001)
        let maxLum = max(metadata.maxLuminanceNits, minLum + 1.0)
        return CAEDRMetadata.hdr10(minLuminance: minLum, maxLuminance: maxLum, opticalOutputScale: 10000.0)
    }
    #endif

    func uploadCustomCursorIfNeeded(_ bitmap: CursorShapeBitmap?, into state: PictureMetalRenderState? = nil) {
        let target = state ?? mainState
        guard let bitmap, bitmap.width > 0, bitmap.height > 0,
              bitmap.rgbaBytes.count >= bitmap.width * bitmap.height * 4 else { return }
        if target.customCursorGen == bitmap.shapeGen,
           target.customCursorWidth == bitmap.width,
           target.customCursorHeight == bitmap.height,
           target.customCursorTexture != nil
        {
            return
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: bitmap.width,
            height: bitmap.height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return }
        bitmap.rgbaBytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(0, 0, bitmap.width, bitmap.height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: bitmap.width * 4
            )
        }
        target.customCursorTexture = texture
        target.customCursorGen = bitmap.shapeGen
        target.customCursorWidth = bitmap.width
        target.customCursorHeight = bitmap.height
    }

    func draw(
        pixelBuffer: CVPixelBuffer,
        into layer: CAMetalLayer,
        mode: PictureMetalSurfaceMode,
        cursorState: CursorRenderState = CursorRenderState(),
        viewportTransform: ViewportTransformMailbox.Snapshot = ViewportTransformMailbox.Snapshot(
            scale: 1, panNdcX: 0, panNdcY: 0, sequence: 0
        ),
        state: PictureMetalRenderState? = nil
    ) {
        let target = state ?? mainState
        autoreleasepool {
            drawAutoreleased(
                pixelBuffer: pixelBuffer,
                into: layer,
                mode: mode,
                cursorState: cursorState,
                viewportTransform: viewportTransform,
                target: target
            )
        }
    }

    private func drawAutoreleased(
        pixelBuffer: CVPixelBuffer,
        into layer: CAMetalLayer,
        mode: PictureMetalSurfaceMode,
        cursorState: CursorRenderState,
        viewportTransform: ViewportTransformMailbox.Snapshot,
        target: PictureMetalRenderState
    ) {
        let codedW = CVPixelBufferGetWidth(pixelBuffer)
        let codedH = CVPixelBufferGetHeight(pixelBuffer)
        let uvW = max(CVPixelBufferGetWidthOfPlane(pixelBuffer, 1), codedW / 2)
        let uvH = max(CVPixelBufferGetHeightOfPlane(pixelBuffer, 1), codedH / 2)
        let yFmt: MTLPixelFormat = mode.usesTenBitInput ? .r16Unorm : .r8Unorm
        let uvFmt: MTLPixelFormat = mode.usesTenBitInput ? .rg16Unorm : .rg8Unorm
        guard codedW > 0, codedH > 0,
              let drawable = layer.nextDrawable(),
              let yTex = makeTexture(pixelBuffer, plane: 0, format: yFmt, planeW: codedW, planeH: codedH, cache: target.textureCache),
              let uvTex = makeTexture(pixelBuffer, plane: 1, format: uvFmt, planeW: uvW, planeH: uvH, cache: target.textureCache),
              let cmdBuffer = commandQueue.makeCommandBuffer() else { return }

        let aperture = computeCleanAperture(pixelBuffer: pixelBuffer, codedW: codedW, codedH: codedH)
        target.renderPassDescriptor.colorAttachments[0].texture = drawable.texture
        defer { target.renderPassDescriptor.colorAttachments[0].texture = nil }
        guard let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: target.renderPassDescriptor) else { return }
        let pass = DrawablePassInputs(
            aperture: aperture,
            viewportTransform: viewportTransform,
            yTex: yTex,
            uvTex: uvTex,
            mode: mode,
            cursorState: cursorState
        )
        encodeDrawablePasses(encoder: encoder, drawableTexture: drawable.texture, pass: pass, target: target)
        encoder.endEncoding()
        target.retainAndFlushIfNeeded(yTex: yTex, uvTex: uvTex)
        cmdBuffer.present(drawable)
        cmdBuffer.commit()
    }
}

private extension PictureMetalRenderer {
    struct DrawablePassInputs {
        let aperture: ScreenCleanAperture
        let viewportTransform: ViewportTransformMailbox.Snapshot
        let yTex: CVMetalTexture
        let uvTex: CVMetalTexture
        let mode: PictureMetalSurfaceMode
        let cursorState: CursorRenderState
    }

    func encodeDrawablePasses(
        encoder: MTLRenderCommandEncoder,
        drawableTexture: MTLTexture,
        pass: DrawablePassInputs,
        target: PictureMetalRenderState
    ) {
        let targetW = Double(drawableTexture.width)
        let targetH = Double(drawableTexture.height)
        let fitAndPan = computeFitAndPan(
            sourceW: Double(pass.aperture.visibleWidth),
            sourceH: Double(pass.aperture.visibleHeight),
            targetW: targetW,
            targetH: targetH,
            transform: pass.viewportTransform
        )
        let viewport = MTLViewport(originX: 0, originY: 0, width: targetW, height: targetH, znear: 0, zfar: 1)
        encodeVideoPass(
            encoder: encoder,
            viewport: viewport,
            aperture: pass.aperture,
            fitAndPan: fitAndPan,
            yTex: pass.yTex,
            uvTex: pass.uvTex,
            mode: pass.mode
        )
        encodeCursorIfVisible(
            encoder: encoder,
            cursor: pass.cursorState,
            visibleW: pass.aperture.visibleWidth,
            visibleH: pass.aperture.visibleHeight,
            fitAndPan: fitAndPan,
            mode: pass.mode,
            state: target
        )
    }

    func computeCleanAperture(
        pixelBuffer: CVPixelBuffer,
        codedW: Int,
        codedH: Int
    ) -> ScreenCleanAperture {
        let cleanRect = CVImageBufferGetCleanRect(pixelBuffer)
        return ScreenCleanAperture.compute(
            cleanX: cleanRect.origin.x,
            cleanY: cleanRect.origin.y,
            cleanW: cleanRect.width,
            cleanH: cleanRect.height,
            codedWidth: codedW,
            codedHeight: codedH
        )
    }

    func encodeVideoPass(
        encoder: MTLRenderCommandEncoder,
        viewport: MTLViewport,
        aperture: ScreenCleanAperture,
        fitAndPan: SIMD4<Float>,
        yTex: CVMetalTexture,
        uvTex: CVMetalTexture,
        mode: PictureMetalSurfaceMode
    ) {
        encoder.setViewport(viewport)
        var videoUniforms = VideoVertexUniforms(
            uvOriginAndSize: SIMD4<Float>(aperture.uvOriginX, aperture.uvOriginY, aperture.uvSizeX, aperture.uvSizeY),
            fitAndPan: fitAndPan
        )
        encoder.setRenderPipelineState(videoPipeline(for: mode))
        encoder.setVertexBytes(&videoUniforms, length: MemoryLayout<VideoVertexUniforms>.size, index: 0)
        encoder.setFragmentTexture(CVMetalTextureGetTexture(yTex), index: 0)
        encoder.setFragmentTexture(CVMetalTextureGetTexture(uvTex), index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    func encodeCursorIfVisible(
        encoder: MTLRenderCommandEncoder,
        cursor: CursorRenderState,
        visibleW: Int,
        visibleH: Int,
        fitAndPan: SIMD4<Float>,
        mode: PictureMetalSurfaceMode,
        state: PictureMetalRenderState
    ) {
        guard cursor.visible, visibleW > 0, visibleH > 0,
              let resolved = resolveCursorTexture(for: cursor, state: state) else { return }
        let left = Float(cursor.x - cursor.hotspotX) / Float(visibleW)
        let top = Float(cursor.y - cursor.hotspotY) / Float(visibleH)
        let width = Float(resolved.width) / Float(visibleW)
        let height = Float(resolved.height) / Float(visibleH)
        var uniforms = CursorUniforms(
            originAndSize: SIMD4<Float>(left, top, width, height),
            fitAndPan: fitAndPan
        )
        encoder.setRenderPipelineState(mode.wantsExtendedDynamicRange ? cursorHdrPipeline : cursorSdrPipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<CursorUniforms>.size, index: 0)
        encoder.setFragmentTexture(resolved.texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    func resolveCursorTexture(
        for cursor: CursorRenderState,
        state: PictureMetalRenderState
    ) -> (texture: MTLTexture, width: Int, height: Int)? {
        if cursor.standardShape == .custom, let custom = state.customCursorTexture,
           state.customCursorWidth > 0, state.customCursorHeight > 0
        {
            return (custom, state.customCursorWidth, state.customCursorHeight)
        }
        if let standard = standardCursors[cursor.standardShape] ?? standardCursors[.arrow] {
            return (standard, Self.standardCursorSize, Self.standardCursorSize)
        }
        return nil
    }

    func videoPipeline(for mode: PictureMetalSurfaceMode) -> MTLRenderPipelineState {
        if mode.usesTenBitInput {
            return mode.toneMapsHdrToSdr ? hdrP010ToneMapPipeline : hdrP010EdrPipeline
        }
        return mode.wantsExtendedDynamicRange ? hdrNv12EdrPipeline : sdrPipeline
    }

    func makeTexture(
        _ pb: CVPixelBuffer,
        plane: Int,
        format: MTLPixelFormat,
        planeW: Int,
        planeH: Int,
        cache: CVMetalTextureCache
    ) -> CVMetalTexture? {
        var textureOut: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pb, nil, format, planeW, planeH, plane, &textureOut
        )
        return status == kCVReturnSuccess ? textureOut : nil
    }

    func computeFitAndPan(
        sourceW: Double,
        sourceH: Double,
        targetW: Double,
        targetH: Double,
        transform: ViewportTransformMailbox.Snapshot
    ) -> SIMD4<Float> {
        guard sourceW > 0, sourceH > 0, targetW > 0, targetH > 0 else {
            return SIMD4<Float>(transform.scale, transform.scale, transform.panNdcX, transform.panNdcY)
        }
        let sourceAspect = sourceW / sourceH
        let targetAspect = targetW / targetH
        let fitScaleX: Float = sourceAspect > targetAspect ? 1.0 : Float((targetH * sourceAspect) / targetW)
        let fitScaleY: Float = sourceAspect > targetAspect ? Float((targetW / sourceAspect) / targetH) : 1.0
        return SIMD4<Float>(
            fitScaleX * transform.scale,
            fitScaleY * transform.scale,
            transform.panNdcX * fitScaleX,
            transform.panNdcY * fitScaleY
        )
    }
}
