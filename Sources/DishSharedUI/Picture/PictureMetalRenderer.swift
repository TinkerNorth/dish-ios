// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishEngine
import Foundation
import Metal
import QuartzCore

/// Zero-copy Metal video + single-pass hardware cursor renderer supporting
/// 8-bit BT.709 (NV12 / YUV 4:4:4), 10-bit BT.2020 PQ HDR10 (P010 / YUV 4:4:4
/// 10-bit), SDR tone-map fallback, and Protocol 7 hardware cursor compositing
/// (`0x07` custom RGBA32 bitmaps + `0x04` standard cursor shapes).
final class PictureMetalRenderer {
    private static let cacheFlushStride = 30
    /// 4-slot `CVMetalTexture` retention ring (exceeds the 2-drawable swapchain)
    /// keeping textures alive until GPU completion without per-frame handler closures.
    private static let textureRingCapacity = 4

    struct CursorUniforms {
        var originAndSize: SIMD4<Float>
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
    private let textureCache: CVMetalTextureCache
    private let renderPassDescriptor: MTLRenderPassDescriptor
    private let srgbColorSpace: CGColorSpace?
    private let pqColorSpace: CGColorSpace?
    #if !os(tvOS)
    private let hdr10EdrMetadata: CAEDRMetadata
    #endif
    private let standardCursors: [StandardCursorShape: MTLTexture]
    private var customCursorTexture: MTLTexture?
    private var customCursorGen: UInt16 = 0
    private var customCursorWidth = 0
    private var customCursorHeight = 0
    private var retainedTextures: [(CVMetalTexture, CVMetalTexture)?] = Array(repeating: nil, count: textureRingCapacity)
    private var textureRingIndex = 0
    private var framesSinceFlush = 0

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
              let curSdr = Self.makeCursorPipeline(device: device, library: library, format: .bgra8Unorm),
              let curHdr = Self.makeCursorPipeline(device: device, library: library, format: hdrFormat) else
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
        cursorSdrPipeline = curSdr
        cursorHdrPipeline = curHdr
        textureCache = cache
        renderPassDescriptor = Self.makeRenderPassDescriptor()
        srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        pqColorSpace = CGColorSpace(name: CGColorSpace.itur_2100_PQ)
        #if !os(tvOS)
        hdr10EdrMetadata = CAEDRMetadata.hdr10(minLuminance: 0.005, maxLuminance: 1000.0, opticalOutputScale: 10000.0)
        #endif
        standardCursors = Self.buildStandardCursorTextures(device: device)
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.pixelFormat = mode.layerPixelFormat
        layer.colorspace = mode.usesPqColorSpace ? pqColorSpace : srgbColorSpace
        layer.preferredDynamicRange = mode.wantsExtendedDynamicRange ? .high : .standard
        layer.toneMapMode = mode.usesPqColorSpace ? .never : .ifSupported
        #if !os(tvOS)
        layer.wantsExtendedDynamicRangeContent = mode.wantsExtendedDynamicRange
        layer.edrMetadata = mode.wantsExtendedDynamicRange ? hdr10EdrMetadata : nil
        #endif
    }

    func uploadCustomCursorIfNeeded(_ bitmap: CursorShapeBitmap?) {
        guard let bitmap, bitmap.width > 0, bitmap.height > 0,
              bitmap.rgbaBytes.count >= bitmap.width * bitmap.height * 4 else { return }
        if customCursorGen == bitmap.shapeGen,
           customCursorWidth == bitmap.width,
           customCursorHeight == bitmap.height,
           customCursorTexture != nil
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
        customCursorTexture = texture
        customCursorGen = bitmap.shapeGen
        customCursorWidth = bitmap.width
        customCursorHeight = bitmap.height
    }

    func draw(
        pixelBuffer: CVPixelBuffer,
        into layer: CAMetalLayer,
        mode: PictureMetalSurfaceMode,
        cursorState: CursorRenderState = CursorRenderState()
    ) {
        autoreleasepool {
            let srcW = CVPixelBufferGetWidth(pixelBuffer)
            let srcH = CVPixelBufferGetHeight(pixelBuffer)
            let uvW = max(CVPixelBufferGetWidthOfPlane(pixelBuffer, 1), srcW / 2)
            let uvH = max(CVPixelBufferGetHeightOfPlane(pixelBuffer, 1), srcH / 2)
            let yFmt: MTLPixelFormat = mode.usesTenBitInput ? .r16Unorm : .r8Unorm
            let uvFmt: MTLPixelFormat = mode.usesTenBitInput ? .rg16Unorm : .rg8Unorm
            guard srcW > 0, srcH > 0,
                  let drawable = layer.nextDrawable(),
                  let yTex = makeTexture(pixelBuffer, plane: 0, format: yFmt, planeW: srcW, planeH: srcH),
                  let uvTex = makeTexture(pixelBuffer, plane: 1, format: uvFmt, planeW: uvW, planeH: uvH),
                  let cmdBuffer = commandQueue.makeCommandBuffer() else { return }

            renderPassDescriptor.colorAttachments[0].texture = drawable.texture
            defer { renderPassDescriptor.colorAttachments[0].texture = nil }
            guard let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else { return }
            let viewport = aspectFitViewport(
                sourceW: Double(srcW),
                sourceH: Double(srcH),
                targetW: Double(drawable.texture.width),
                targetH: Double(drawable.texture.height)
            )
            encoder.setViewport(viewport)
            encoder.setRenderPipelineState(videoPipeline(for: mode))
            encoder.setFragmentTexture(CVMetalTextureGetTexture(yTex), index: 0)
            encoder.setFragmentTexture(CVMetalTextureGetTexture(uvTex), index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encodeCursorIfVisible(encoder: encoder, cursor: cursorState, srcW: srcW, srcH: srcH, mode: mode)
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

    private func encodeCursorIfVisible(
        encoder: MTLRenderCommandEncoder,
        cursor: CursorRenderState,
        srcW: Int,
        srcH: Int,
        mode: PictureMetalSurfaceMode
    ) {
        guard cursor.visible, srcW > 0, srcH > 0,
              let resolved = resolveCursorTexture(for: cursor) else { return }
        let left = Float(cursor.x - cursor.hotspotX) / Float(srcW)
        let top = Float(cursor.y - cursor.hotspotY) / Float(srcH)
        let width = Float(resolved.width) / Float(srcW)
        let height = Float(resolved.height) / Float(srcH)
        var uniforms = CursorUniforms(originAndSize: SIMD4<Float>(left, top, width, height))
        encoder.setRenderPipelineState(mode.wantsExtendedDynamicRange ? cursorHdrPipeline : cursorSdrPipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<CursorUniforms>.size, index: 0)
        encoder.setFragmentTexture(resolved.texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func resolveCursorTexture(for cursor: CursorRenderState) -> (texture: MTLTexture, width: Int, height: Int)? {
        if cursor.standardShape == .custom, let custom = customCursorTexture, customCursorWidth > 0, customCursorHeight > 0 {
            return (custom, customCursorWidth, customCursorHeight)
        }
        if let standard = standardCursors[cursor.standardShape] ?? standardCursors[.arrow] {
            return (standard, Self.standardCursorSize, Self.standardCursorSize)
        }
        return nil
    }

    private func videoPipeline(for mode: PictureMetalSurfaceMode) -> MTLRenderPipelineState {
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
}
