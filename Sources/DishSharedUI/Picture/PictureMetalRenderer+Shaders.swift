// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import Foundation
import Metal

/// Metal shader source, pipeline builders, and standard cursor shape textures
/// for `PictureMetalRenderer`.
extension PictureMetalRenderer {
    static let standardCursorSize = 24

    static func makeRenderPassDescriptor() -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        return pass
    }

    static func makeVideoPipeline(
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

    static func makeCursorPipeline(
        device: MTLDevice, library: MTLLibrary, fragment: String, format: MTLPixelFormat
    ) -> MTLRenderPipelineState? {
        guard let vertex = library.makeFunction(name: "cursorVertex"),
              let frag = library.makeFunction(name: fragment) else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = frag
        let attachment = desc.colorAttachments[0]
        attachment?.pixelFormat = format
        attachment?.isBlendingEnabled = true
        attachment?.sourceRGBBlendFactor = .sourceAlpha
        attachment?.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment?.sourceAlphaBlendFactor = .one
        attachment?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try? device.makeRenderPipelineState(descriptor: desc)
    }

    static func buildStandardCursorTextures(device: MTLDevice) -> [StandardCursorShape: MTLTexture] {
        var result: [StandardCursorShape: MTLTexture] = [:]
        let shapes: [StandardCursorShape] = [
            .arrow, .ibeam, .hand, .wait, .crosshair, .resizeNS, .resizeEW, .resizeNESW, .resizeNWSE, .move, .notAllowed
        ]
        for shape in shapes {
            if let tex = makeStandardCursorTexture(device: device, shape: shape) {
                result[shape] = tex
            }
        }
        return result
    }

    private static func makeStandardCursorTexture(device: MTLDevice, shape: StandardCursorShape) -> MTLTexture? {
        let size = standardCursorSize
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        rasterizeStandardCursor(shape: shape, size: size, into: &pixels)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            tex.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: base, bytesPerRow: size * 4)
        }
        return tex
    }

    private static func rasterizeStandardCursor(shape: StandardCursorShape, size: Int, into pixels: inout [UInt8]) {
        for py in 0 ..< size {
            for px in 0 ..< size {
                let sample = cursorPixelColor(shape: shape, x: px, y: py, size: size)
                guard sample.a > 0 else { continue }
                let idx = (py * size + px) * 4
                pixels[idx] = sample.r
                pixels[idx + 1] = sample.g
                pixels[idx + 2] = sample.b
                pixels[idx + 3] = sample.a
            }
        }
    }

    private static func cursorPixelColor(
        shape: StandardCursorShape, x: Int, y: Int, size: Int
    ) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let mid = size / 2
        switch shape {
        case .ibeam:
            let stem = abs(x - mid) <= 1 && y >= 2 && y <= size - 3
            let cap = abs(x - mid) <= 4 && (y == 2 || y == size - 3)
            return (stem || cap) ? (255, 255, 255, 245) : (0, 0, 0, 0)
        case .crosshair, .move:
            let bar = (abs(x - mid) <= 1 && y >= 2 && y <= size - 3) || (abs(y - mid) <= 1 && x >= 2 && x <= size - 3)
            return bar ? (255, 255, 255, 245) : (0, 0, 0, 0)
        case .resizeNS:
            return (abs(x - mid) <= 1 && y >= 2 && y <= size - 3) ? (255, 255, 255, 245) : (0, 0, 0, 0)
        case .resizeEW:
            return (abs(y - mid) <= 1 && x >= 2 && x <= size - 3) ? (255, 255, 255, 245) : (0, 0, 0, 0)
        default:
            return arrowCursorColor(x: x, y: y)
        }
    }

    private static func arrowCursorColor(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        guard y >= 0, y < 18, x >= 0, x <= min(y, 12) else { return (0, 0, 0, 0) }
        let border = x == 0 || x == min(y, 12) || y == 17
        return border ? (12, 16, 24, 255) : (255, 255, 255, 255)
    }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;
    struct VertexOut { float4 position [[position]]; float2 uv; };
    struct VideoVertexUniforms { float4 uvOriginAndSize; float4 fitAndPan; };
    struct CursorUniforms { float4 originAndSize; float4 fitAndPan; };
    vertex VertexOut pictureVertex(uint vid [[vertex_id]], constant VideoVertexUniforms& u [[buffer(0)]]) {
        constexpr float2 pos[4] = { {-1,-1}, {1,-1}, {-1,1}, {1,1} };
        constexpr float2 baseUv[4] = { {0,1}, {1,1}, {0,0}, {1,0} };
        float2 uv = u.uvOriginAndSize.xy + baseUv[vid] * u.uvOriginAndSize.zw;
        float2 scaledPos = pos[vid] * u.fitAndPan.xy + u.fitAndPan.zw;
        return VertexOut { float4(scaledPos, 0.0, 1.0), uv };
    }
    vertex VertexOut cursorVertex(uint vid [[vertex_id]], constant CursorUniforms& u [[buffer(0)]]) {
        constexpr float2 corner[4] = { {0,1}, {1,1}, {0,0}, {1,0} };
        float2 c = corner[vid];
        float2 norm = u.originAndSize.xy + c * u.originAndSize.zw;
        float2 baseNdc = float2(norm.x * 2.0 - 1.0, 1.0 - norm.y * 2.0);
        float2 ndc = baseNdc * u.fitAndPan.xy + u.fitAndPan.zw;
        return VertexOut { float4(ndc, 0.0, 1.0), c };
    }
    fragment float4 cursorFragment(VertexOut i [[stage_in]], texture2d<float> cur [[texture(0)]]) {
        constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
        return cur.sample(s, i.uv);
    }
    fragment float4 cursorPqFragment(VertexOut i [[stage_in]], texture2d<float> cur [[texture(0)]]) {
        constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
        float4 c = cur.sample(s, i.uv);
        float3 lin709 = select(pow((c.rgb + 0.055) / 1.055, 2.4), c.rgb / 12.92, c.rgb <= 0.04045);
        float3 lin2020 = max(float3(
            0.6274040 * lin709.r + 0.3292820 * lin709.g + 0.0433136 * lin709.b,
            0.0690970 * lin709.r + 0.9195400 * lin709.g + 0.0113612 * lin709.b,
            0.0163916 * lin709.r + 0.0880132 * lin709.g + 0.8955950 * lin709.b
        ), 0.0);
        float3 y = lin2020 * (203.0 / 10000.0);
        float3 ym = pow(y, 0.1593017578125);
        float3 pq = pow((0.8359375 + 18.8515625 * ym) / (1.0 + 18.6875 * ym), 78.84375);
        return float4(pq, c.a);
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
