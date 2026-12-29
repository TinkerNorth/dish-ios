// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import DishEngine
import Foundation
import Metal
import QuartzCore
import SwiftUI
import UIKit

/// Zero-copy Metal surface presenting SDR NV12 (BT.709), HDR10 P010 (BT.2020
/// PQ), YUV 4:4:4, and Protocol 7 hardware cursor frames aspect-fit over pure
/// black on both iOS 26 and tvOS 26.
///
/// When `frameSource` is provided (production path), presentation runs on a
/// dedicated off-main RT thread (`THREAD_TIME_CONSTRAINT_POLICY`) polling the
/// lock-free `PictureFrameMailbox` & `CursorStateMailbox` directly with
/// `maximumDrawableCount = 2` and zero `@MainActor` / `@Observable` vsync churn.
package struct PictureSurfaceView: UIViewRepresentable {
    package let frameSource: PictureFrameSource?
    package let takeLatestFrame: @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?
    package let maxFps: Int
    package let streamFps: Int
    package let pacingMode: StreamPacingMode
    package let isActive: Bool

    package init(
        frameSource: PictureFrameSource? = nil,
        takeLatestFrame: @escaping @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)? = { nil },
        maxFps: Int,
        streamFps: Int = 0,
        pacingMode: StreamPacingMode = .balanced,
        isActive: Bool
    ) {
        self.frameSource = frameSource
        self.takeLatestFrame = takeLatestFrame
        self.maxFps = maxFps
        self.streamFps = streamFps
        self.pacingMode = pacingMode
        self.isActive = isActive
    }

    package func makeUIView(context: Context) -> PictureMetalUIView {
        PictureMetalUIView(
            frameSource: frameSource,
            takeLatestPictureFrame: takeLatestFrame,
            maxFps: maxFps,
            streamFps: streamFps,
            pacingMode: pacingMode,
            active: isActive
        )
    }

    package func updateUIView(_ view: PictureMetalUIView, context: Context) {
        view.takeLatestPictureFrame = takeLatestFrame
        view.updateFrameSource(frameSource)
        view.updateDisplayRate(maxFps: maxFps, streamFps: streamFps, pacingMode: pacingMode, active: isActive)
    }
}

/// Host `UIView` backed directly by `CAMetalLayer` with `maximumDrawableCount = 2`,
/// `allowsNextDrawableTimeout = false`, `CVMetalTextureCache`, and off-main RT
/// presentation when bound to a lock-free `PictureFrameSource`.
package final class PictureMetalUIView: UIView {

    override package static var layerClass: AnyClass {
        CAMetalLayer.self
    }

    package var takeLatestPictureFrame: @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?
    private var frameSource: PictureFrameSource?
    private let renderer: PictureMetalRenderer?
    private var renderDriver: PictureRenderDriver?
    private var displayLink: CADisplayLink?
    private var lastFrame: (buffer: CVPixelBuffer, isHdr10: Bool)?
    private var lastDrawableSize: CGSize = .zero
    private var currentMaxFps: Int
    private var currentStreamFps: Int
    private var currentPacingMode: StreamPacingMode
    private var isActive: Bool
    package private(set) var currentSurfaceMode: PictureMetalSurfaceMode = .sdr
    private var currentHdrMetadata: HdrLuminanceMetadata?
    private var hdrDisplayCriteriaActive = false

    package var attachedToWindowOverrideForTesting: Bool?
    package var edrHeadroomOverrideForTesting: CGFloat?

    package init(
        frameSource: PictureFrameSource? = nil,
        takeLatestPictureFrame: @escaping @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)? = { nil },
        maxFps: Int,
        streamFps: Int = 0,
        pacingMode: StreamPacingMode = .balanced,
        active: Bool = true
    ) {
        self.frameSource = frameSource
        self.takeLatestPictureFrame = takeLatestPictureFrame
        currentMaxFps = max(maxFps, 24)
        currentStreamFps = max(streamFps, 0)
        currentPacingMode = pacingMode
        isActive = active
        renderer = PictureMetalRenderer()
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = true
        isUserInteractionEnabled = false
        configureLayer()
    }

    package convenience init(takeLatestFrame: @escaping @MainActor () -> CVPixelBuffer?, maxFps: Int, active: Bool = true) {
        self.init(
            frameSource: nil,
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
        if let override = edrHeadroomOverrideForTesting {
            return override
        }
        let screen = window?.windowScene?.screen ?? window?.screen
        let screenHeadroom = max(screen?.potentialEDRHeadroom ?? 1.0, screen?.currentEDRHeadroom ?? 1.0)
        #if os(tvOS)
        if hdrDisplayCriteriaActive {
            return max(screenHeadroom, 2.0)
        }
        #endif
        return screenHeadroom
    }

    package var isDisplayLinkRunning: Bool {
        displayLink != nil || renderDriver != nil
    }

    package var isUsingRealtimeRenderThread: Bool {
        renderDriver != nil
    }

    package var hasRetainedFrame: Bool {
        lastFrame != nil
    }

    package var metalLayerForTesting: CAMetalLayer? {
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
        metalLayer.maximumDrawableCount = 2
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.presentsWithTransaction = false
        metalLayer.allowsNextDrawableTimeout = false
        metalLayer.backgroundColor = nil
    }

    override package func layoutSubviews() {
        super.layoutSubviews()
        syncDrawableSize()
        if renderDriver == nil, isActive, let lastFrame {
            renderOnMain(buffer: lastFrame.buffer, isHdr10: lastFrame.isHdr10)
        }
    }

    override package func didMoveToWindow() {
        super.didMoveToWindow()
        if !isAttachedToWindow {
            stopPresentation()
            lastFrame = nil
            resetSurfaceModeToSdr()
            renderer?.flushCache()
        } else {
            syncDrawableSize()
            if isActive {
                startPresentationIfNeeded()
            }
        }
    }

    package func updateFrameSource(_ source: PictureFrameSource?) {
        let sameFrames = frameSource?.frames === source?.frames
        let sameCursor = frameSource?.cursor === source?.cursor
        guard !(sameFrames && sameCursor) else { return }
        stopPresentation()
        frameSource = source
        if isActive, isAttachedToWindow {
            startPresentationIfNeeded()
        }
    }

    package func updateDisplayRate(
        maxFps: Int,
        streamFps: Int = 0,
        pacingMode: StreamPacingMode = .balanced,
        active: Bool
    ) {
        isActive = active
        let clamped = max(maxFps, 24)
        let clampedStream = max(streamFps, 0)
        if clamped != currentMaxFps || clampedStream != currentStreamFps {
            currentMaxFps = clamped
            currentStreamFps = clampedStream
            applyPreferredFrameRate()
        }
        currentPacingMode = pacingMode
        renderDriver?.update(
            maxFps: currentMaxFps,
            streamFps: currentStreamFps,
            pacingMode: currentPacingMode,
            edrHeadroom: currentEdrHeadroom
        )
        if active, isAttachedToWindow {
            startPresentationIfNeeded()
        } else if !active {
            stopPresentation()
            lastFrame = nil
            resetSurfaceModeToSdr()
            renderer?.flushCache()
        }
    }

    package func updateHdrDisplayCriteria(active: Bool) {
        guard hdrDisplayCriteriaActive != active else { return }
        hdrDisplayCriteriaActive = active
        renderDriver?.update(
            maxFps: currentMaxFps,
            streamFps: currentStreamFps,
            pacingMode: currentPacingMode,
            edrHeadroom: currentEdrHeadroom
        )
    }

    package func pollFrameForTesting() {
        handleMainDisplayLink()
    }

    private func resetSurfaceModeToSdr() {
        guard currentSurfaceMode != .sdr || currentHdrMetadata != nil else { return }
        currentSurfaceMode = .sdr
        currentHdrMetadata = nil
        if let metalLayer {
            renderer?.applySurfaceMode(.sdr, hdrMetadata: nil, to: metalLayer)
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

    private func startPresentationIfNeeded() {
        if let frameSource, let metalLayer, let renderer {
            stopMainDisplayLink()
            if renderDriver == nil {
                renderDriver = PictureRenderDriver(
                    layer: metalLayer,
                    renderer: renderer,
                    frameSource: frameSource,
                    maxFps: currentMaxFps,
                    streamFps: currentStreamFps,
                    pacingMode: currentPacingMode,
                    edrHeadroom: currentEdrHeadroom,
                    initialMode: currentSurfaceMode,
                    onRequestSurfaceMode: { [weak self] mode, metadata in
                        self?.applySurfaceModeOnMain(mode, hdrMetadata: metadata)
                    }
                )
            }
            return
        }
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(handleMainDisplayLink))
        displayLink = link
        applyPreferredFrameRate()
        link.add(to: .main, forMode: .common)
    }

    private func applySurfaceModeOnMain(_ mode: PictureMetalSurfaceMode, hdrMetadata: HdrLuminanceMetadata?) {
        guard let metalLayer, let renderer else { return }
        let effectiveMeta = mode.wantsExtendedDynamicRange ? hdrMetadata : nil
        if currentSurfaceMode != mode || currentHdrMetadata != effectiveMeta {
            currentSurfaceMode = mode
            currentHdrMetadata = effectiveMeta
            renderer.applySurfaceMode(mode, hdrMetadata: effectiveMeta, to: metalLayer)
        }
        renderDriver?.noteAppliedSurfaceMode(mode, hdrMetadata: effectiveMeta)
    }

    private func stopPresentation() {
        renderDriver?.stop()
        renderDriver = nil
        stopMainDisplayLink()
    }

    private func stopMainDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func applyPreferredFrameRate() {
        guard let displayLink else { return }
        let high = Float(currentMaxFps)
        let low = min(Float(24), high)
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: low, maximum: high, preferred: high)
    }

    @objc private func handleMainDisplayLink() {
        guard isActive else { return }
        if let frameSource, let frame = frameSource.frames.takeLatestFrame() {
            lastFrame = frame
            let pendingBitmap = frameSource.cursor.takePendingBitmap()
            renderer?.uploadCustomCursorIfNeeded(pendingBitmap)
            renderOnMain(buffer: frame.buffer, isHdr10: frame.isHdr10, cursor: frameSource.cursor.readState())
            return
        }
        guard let frame = takeLatestPictureFrame() else { return }
        lastFrame = frame
        renderOnMain(buffer: frame.buffer, isHdr10: frame.isHdr10)
    }

    private func renderOnMain(
        buffer: CVPixelBuffer,
        isHdr10: Bool,
        cursor: CursorRenderState = CursorRenderState()
    ) {
        let mode = PictureMetalSurfaceMode.resolve(
            pixelFormat: CVPixelBufferGetPixelFormatType(buffer),
            isHdr10Flag: isHdr10,
            edrHeadroom: currentEdrHeadroom,
            preferBgr10a2: renderer?.prefersBgr10a2 ?? PictureMetalSurfaceMode.defaultPreferBgr10a2
        )
        let meta = mode.wantsExtendedDynamicRange ? frameSource?.frames.currentHdrMetadata() : nil
        let modeChanged = mode != currentSurfaceMode || meta != currentHdrMetadata
        currentSurfaceMode = mode
        currentHdrMetadata = meta
        guard let metalLayer else { return }
        if modeChanged {
            renderer?.applySurfaceMode(mode, hdrMetadata: meta, to: metalLayer)
        }
        guard let renderer else { return }
        if lastDrawableSize == .zero {
            syncDrawableSize()
        }
        let viewport = frameSource?.viewport.read() ?? .identity
        renderer.draw(pixelBuffer: buffer, into: metalLayer, mode: mode, cursorState: cursor, viewportTransform: viewport)
    }
}
