// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CDishSimd
import CoreFoundation
import CoreVideo
import Darwin
import DishCore
import DishEngine
import Foundation
import Metal
import QuartzCore
import Synchronization

/// Serial off-main queue joining stopped `PictureRenderDriver` pthreads so
/// `@MainActor` never blocks inside `pthread_join` during navigation/teardown.
private let pictureRenderTeardownQueue = DispatchQueue(
    label: "com.tinkernorth.dish.picture.renderTeardown",
    qos: .userInitiated
)

/// Compact atomic bitmask encoding of `PictureMetalSurfaceMode` so `@MainActor`
/// and `ThreadRole.render` coordinate `CAMetalLayer` mode switches lock-free
/// without EVER mutating `CAMetalLayer` properties off the main thread.
private enum SurfaceModeMask {
    static func encode(_ mode: PictureMetalSurfaceMode) -> UInt64 {
        var bits: UInt64 = 0
        if mode.layerPixelFormat == .bgr10a2Unorm {
            bits |= 1
        } else if mode.layerPixelFormat == .rgba16Float {
            bits |= 2
        }
        if mode.wantsExtendedDynamicRange {
            bits |= (1 << 2)
        }
        if mode.usesPqColorSpace {
            bits |= (1 << 3)
        }
        if mode.usesTenBitInput {
            bits |= (1 << 4)
        }
        if mode.isChroma444 {
            bits |= (1 << 5)
        }
        if mode.toneMapsHdrToSdr {
            bits |= (1 << 6)
        }
        return bits
    }

    static func decode(_ bits: UInt64) -> PictureMetalSurfaceMode {
        let format: MTLPixelFormat = switch bits & 3 {
        case 1: .bgr10a2Unorm
        case 2: .rgba16Float
        default: .bgra8Unorm
        }
        return PictureMetalSurfaceMode(
            layerPixelFormat: format,
            wantsExtendedDynamicRange: (bits & (1 << 2)) != 0,
            usesPqColorSpace: (bits & (1 << 3)) != 0,
            usesTenBitInput: (bits & (1 << 4)) != 0,
            isChroma444: (bits & (1 << 5)) != 0,
            toneMapsHdrToSdr: (bits & (1 << 6)) != 0
        )
    }
}

/// Pure render-thread compatibility rule preventing Metal draws with mismatched
/// input pixel formats (`.r8Unorm` vs `.r16Unorm`, 4:2:0 vs 4:4:4) or drawable
/// pixel formats while `@MainActor` applies a requested `CAMetalLayer` switch.
package enum PictureRenderModePolicy {
    package static func shouldSkipDraw(
        desired: PictureMetalSurfaceMode,
        applied: PictureMetalSurfaceMode
    ) -> Bool {
        desired.layerPixelFormat != applied.layerPixelFormat
            || desired.usesTenBitInput != applied.usesTenBitInput
            || desired.isChroma444 != applied.isChroma444
    }
}

/// Shared lock-free control block bridging `@MainActor` `PictureMetalUIView`
/// lifecycle/configuration updates to the dedicated off-main RT render thread.
package final class PictureRenderControl: Sendable {
    let running = Atomic<Bool>(true)
    let maxFps = Atomic<Int>(60)
    let streamFps = Atomic<Int>(0)
    let pacingModeRaw = Atomic<Int>(1)
    let edrHeadroomBits = Atomic<UInt64>(Double(1.0).bitPattern)
    let appliedModeMask = Atomic<UInt64>(SurfaceModeMask.encode(.sdr))
    let requestedModeMask = Atomic<UInt64>(SurfaceModeMask.encode(.sdr))
    let appliedHdrMetadataWord = Atomic<Int64>(0)
    let requestedHdrMetadataWord = Atomic<Int64>(0)
    let redrawPending = Atomic<Bool>(false)
    let onRequestSurfaceMode: @MainActor @Sendable (PictureMetalSurfaceMode, HdrLuminanceMetadata?) -> Void

    package init(
        maxFps: Int,
        streamFps: Int = 0,
        pacingMode: StreamPacingMode = .balanced,
        edrHeadroom: CGFloat,
        initialMode: PictureMetalSurfaceMode,
        onRequestSurfaceMode: @escaping @MainActor @Sendable (PictureMetalSurfaceMode, HdrLuminanceMetadata?) -> Void
    ) {
        self.maxFps.store(max(maxFps, 24), ordering: .relaxed)
        self.streamFps.store(max(streamFps, 0), ordering: .relaxed)
        pacingModeRaw.store(Self.encodePacing(pacingMode), ordering: .relaxed)
        edrHeadroomBits.store(Double(edrHeadroom).bitPattern, ordering: .relaxed)
        let mask = SurfaceModeMask.encode(initialMode)
        appliedModeMask.store(mask, ordering: .releasing)
        requestedModeMask.store(mask, ordering: .releasing)
        self.onRequestSurfaceMode = onRequestSurfaceMode
    }

    static func encodePacing(_ mode: StreamPacingMode) -> Int {
        switch mode {
        case .lowestLatency: 0
        case .balanced: 1
        case .smooth: 2
        }
    }

    var effectiveTargetFps: Int {
        let displayCeiling = max(maxFps.load(ordering: .relaxed), 24)
        let activeStream = streamFps.load(ordering: .relaxed)
        if activeStream >= 24 {
            return min(activeStream, displayCeiling)
        }
        return displayCeiling
    }

    var edrHeadroom: CGFloat {
        CGFloat(Double(bitPattern: edrHeadroomBits.load(ordering: .relaxed)))
    }

    package var appliedMode: PictureMetalSurfaceMode {
        SurfaceModeMask.decode(appliedModeMask.load(ordering: .acquiring))
    }

    package func noteAppliedMode(_ mode: PictureMetalSurfaceMode, hdrMetadataWord: Int64) {
        appliedModeMask.store(SurfaceModeMask.encode(mode), ordering: .releasing)
        appliedHdrMetadataWord.store(hdrMetadataWord, ordering: .releasing)
        redrawPending.store(true, ordering: .releasing)
    }

    package func consumeRedrawPending() -> Bool {
        redrawPending.exchange(false, ordering: .acquiringAndReleasing)
    }
}

/// Owns the dedicated off-main real-time presentation thread (`ThreadRole.render`,
/// `THREAD_TIME_CONSTRAINT_POLICY`) running `CADisplayLink` + immediate wake
/// from `PictureFrameMailbox`'s lifetime-owned wake pipe (shared with
/// `CursorStateMailbox`), with non-blocking `@MainActor` stop and strictly
/// main-thread `CAMetalLayer` mode updates.
@MainActor
final class PictureRenderDriver {
    private let control: PictureRenderControl
    private let frameSource: PictureFrameSource
    private var thread: pthread_t?

    init?(
        layer: CAMetalLayer,
        renderer: PictureMetalRenderer,
        frameSource: PictureFrameSource,
        maxFps: Int,
        streamFps: Int = 0,
        pacingMode: StreamPacingMode = .balanced,
        edrHeadroom: CGFloat,
        initialMode: PictureMetalSurfaceMode,
        onRequestSurfaceMode: @escaping @MainActor @Sendable (PictureMetalSurfaceMode, HdrLuminanceMetadata?) -> Void
    ) {
        guard let renderState = renderer.makeRenderState() else { return nil }
        let control = PictureRenderControl(
            maxFps: maxFps,
            streamFps: streamFps,
            pacingMode: pacingMode,
            edrHeadroom: edrHeadroom,
            initialMode: initialMode,
            onRequestSurfaceMode: onRequestSurfaceMode
        )
        self.control = control
        self.frameSource = frameSource

        let context = PictureRenderThreadContext(
            layer: layer,
            renderer: renderer,
            renderState: renderState,
            frameSource: frameSource,
            control: control
        )
        let opaque = Unmanaged.passRetained(context).toOpaque()
        var attr = pthread_attr_t()
        pthread_attr_init(&attr)
        pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INTERACTIVE, 0)
        var tid: pthread_t?
        let rc = pthread_create(&tid, &attr, pictureRenderThreadEntry, opaque)
        pthread_attr_destroy(&attr)
        guard rc == 0, let tid else {
            Unmanaged<PictureRenderThreadContext>.fromOpaque(opaque).release()
            return nil
        }
        thread = tid
    }

    func update(maxFps: Int, streamFps: Int = 0, pacingMode: StreamPacingMode = .balanced, edrHeadroom: CGFloat) {
        control.maxFps.store(max(maxFps, 24), ordering: .relaxed)
        control.streamFps.store(max(streamFps, 0), ordering: .relaxed)
        control.pacingModeRaw.store(PictureRenderControl.encodePacing(pacingMode), ordering: .relaxed)
        let newBits = Double(edrHeadroom).bitPattern
        let prevBits = control.edrHeadroomBits.exchange(newBits, ordering: .acquiringAndReleasing)
        if prevBits != newBits {
            control.redrawPending.store(true, ordering: .releasing)
        }
        frameSource.frames.signalRenderWake()
    }

    func noteAppliedSurfaceMode(_ mode: PictureMetalSurfaceMode, hdrMetadata: HdrLuminanceMetadata?) {
        control.noteAppliedMode(mode, hdrMetadataWord: hdrMetadata?.pack() ?? 0)
        frameSource.frames.signalRenderWake()
    }

    /// Non-blocking stop for `@MainActor`: clears `running`, wakes the RT thread
    /// via `PictureFrameMailbox`'s lifetime-owned pipe, and offloads `pthread_join`
    /// to serial `pictureRenderTeardownQueue` (zero main-thread stall or CA deadlock).
    func stop() {
        let wasRunning = control.running.exchange(false, ordering: .acquiringAndReleasing)
        guard wasRunning else { return }
        frameSource.frames.signalRenderWake()
        if let tid = thread {
            thread = nil
            let rawTid = Int(bitPattern: tid)
            pictureRenderTeardownQueue.async {
                if let ptr = UnsafeMutableRawPointer(bitPattern: rawTid) {
                    let handle = ptr.assumingMemoryBound(to: _opaque_pthread_t.self)
                    pthread_join(handle, nil)
                }
            }
        }
    }
}

/// Thread-confined render loop state owned exclusively by the RT render pthread.
private final class PictureRenderThreadContext: NSObject {
    let layer: CAMetalLayer
    let renderer: PictureMetalRenderer
    let renderState: PictureMetalRenderState
    let frameSource: PictureFrameSource
    let control: PictureRenderControl
    var runLoop: CFRunLoop?
    var displayLink: CADisplayLink?
    var wakeFdSource: CFRunLoopSource?
    var wakeCfFd: CFFileDescriptor?
    var lastFrame: (buffer: CVPixelBuffer, isHdr10: Bool)?
    var lastCursorSeq: UInt32 = 0
    var lastViewportSeq: UInt32 = 0
    var appliedMaxFps = 0

    init(
        layer: CAMetalLayer,
        renderer: PictureMetalRenderer,
        renderState: PictureMetalRenderState,
        frameSource: PictureFrameSource,
        control: PictureRenderControl
    ) {
        self.layer = layer
        self.renderer = renderer
        self.renderState = renderState
        self.frameSource = frameSource
        self.control = control
        super.init()
    }

    func run() {
        ThreadRole.render.enterThread()
        let fps = max(control.maxFps.load(ordering: .relaxed), 24)
        let periodUs = UInt32(max(1_000_000 / fps, 4000))
        dish_set_thread_realtime(periodUs, 2000, 4000)

        let rl = RunLoop.current
        runLoop = rl.getCFRunLoop()
        installDisplayLink(on: rl, fps: fps)
        installWakePipe(on: rl.getCFRunLoop())

        while control.running.load(ordering: .acquiring) {
            autoreleasepool {
                _ = CFRunLoopRunInMode(.defaultMode, 0.25, true)
            }
        }
        teardown()
    }

    @objc func handleDisplayLink() {
        tick()
    }

    func handleWakeSignal() {
        frameSource.frames.drainRenderWakePipe()
        if let wakeCfFd {
            CFFileDescriptorEnableCallBacks(wakeCfFd, kCFFileDescriptorReadCallBack)
        }
        let pacing = control.pacingModeRaw.load(ordering: .relaxed)
        if pacing == 0 || lastFrame == nil || frameSource.cursor.updateSequence != lastCursorSeq {
            tick()
        }
    }

    func tick() {
        autoreleasepool {
            guard control.running.load(ordering: .acquiring) else {
                if let runLoop {
                    CFRunLoopStop(runLoop)
                }
                return
            }
            syncFrameRateIfChanged()
            let newFrame = frameSource.frames.takeLatestFrame()
            let pendingBitmap = frameSource.cursor.takePendingBitmap()
            if let pendingBitmap {
                renderer.uploadCustomCursorIfNeeded(pendingBitmap, into: renderState)
            }
            let cursorSeq = frameSource.cursor.updateSequence
            let cursorChanged = cursorSeq != lastCursorSeq || pendingBitmap != nil
            let viewportSnap = frameSource.viewport.read()
            let viewportChanged = viewportSnap.sequence != lastViewportSeq
            let redrawRequested = control.consumeRedrawPending()
            if let newFrame {
                lastFrame = newFrame
            }
            guard newFrame != nil || cursorChanged || viewportChanged || redrawRequested, let frame = lastFrame else { return }
            lastCursorSeq = cursorSeq
            lastViewportSeq = viewportSnap.sequence
            drawOrRequestModeSwitch(frame: frame, cursorState: frameSource.cursor.readState(), viewport: viewportSnap)
        }
    }

    private func drawOrRequestModeSwitch(
        frame: (buffer: CVPixelBuffer, isHdr10: Bool),
        cursorState: CursorRenderState,
        viewport: ViewportTransformMailbox.Snapshot
    ) {
        let desiredMode = PictureMetalSurfaceMode.resolve(
            pixelFormat: CVPixelBufferGetPixelFormatType(frame.buffer),
            isHdr10Flag: frame.isHdr10,
            edrHeadroom: control.edrHeadroom,
            preferBgr10a2: renderer.prefersBgr10a2
        )
        let desiredMetaWord: Int64 = desiredMode.wantsExtendedDynamicRange ? frameSource.frames.hdrMetadataRawWord : 0
        let appliedMode = control.appliedMode
        let appliedMetaWord = control.appliedHdrMetadataWord.load(ordering: .acquiring)
        let desiredMask = SurfaceModeMask.encode(desiredMode)
        if desiredMode != appliedMode || desiredMetaWord != appliedMetaWord {
            let prevMask = control.requestedModeMask.exchange(desiredMask, ordering: .acquiringAndReleasing)
            let prevMeta = control.requestedHdrMetadataWord.exchange(desiredMetaWord, ordering: .acquiringAndReleasing)
            if prevMask != desiredMask || prevMeta != desiredMetaWord {
                let callback = control.onRequestSurfaceMode
                let metadata = HdrLuminanceMetadata.unpack(desiredMetaWord)
                Task { @MainActor in
                    callback(desiredMode, metadata)
                }
            }
            if PictureRenderModePolicy.shouldSkipDraw(desired: desiredMode, applied: appliedMode) {
                return
            }
        }
        renderer.draw(
            pixelBuffer: frame.buffer,
            into: layer,
            mode: appliedMode,
            cursorState: cursorState,
            viewportTransform: viewport,
            state: renderState
        )
    }

    private func syncFrameRateIfChanged() {
        let target = control.effectiveTargetFps
        guard target != appliedMaxFps, let displayLink else { return }
        appliedMaxFps = target
        let high = Float(target)
        let low = min(Float(24), high)
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: low, maximum: high, preferred: high)
    }

    private func installDisplayLink(on runLoop: RunLoop, fps: Int) {
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink))
        appliedMaxFps = fps
        let high = Float(fps)
        let low = min(Float(24), high)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: low, maximum: high, preferred: high)
        link.add(to: runLoop, forMode: .common)
        displayLink = link
    }

    private func installWakePipe(on cfRunLoop: CFRunLoop) {
        let readFd = frameSource.frames.renderWakeReadFd
        guard readFd >= 0 else { return }
        var ctx = CFFileDescriptorContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        guard let cfFd = CFFileDescriptorCreate(kCFAllocatorDefault, readFd, false, pictureRenderWakeCallback, &ctx) else {
            return
        }
        CFFileDescriptorEnableCallBacks(cfFd, kCFFileDescriptorReadCallBack)
        if let source = CFFileDescriptorCreateRunLoopSource(kCFAllocatorDefault, cfFd, 0) {
            CFRunLoopAddSource(cfRunLoop, source, .commonModes)
            wakeFdSource = source
        }
        wakeCfFd = cfFd
    }

    private func teardown() {
        displayLink?.invalidate()
        displayLink = nil
        if let source = wakeFdSource, let runLoop {
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
        }
        wakeFdSource = nil
        if let cfFd = wakeCfFd {
            CFFileDescriptorInvalidate(cfFd)
        }
        wakeCfFd = nil
        lastFrame = nil
        renderState.flushCache()
    }
}

private func pictureRenderThreadEntry(_ raw: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
    pthread_setname_np("dish.picture.rt")
    let context = Unmanaged<PictureRenderThreadContext>.fromOpaque(raw).takeRetainedValue()
    context.run()
    return nil
}

private func pictureRenderWakeCallback(_: CFFileDescriptor?, _: CFOptionFlags, _ info: UnsafeMutableRawPointer?) {
    guard let info else { return }
    let context = Unmanaged<PictureRenderThreadContext>.fromOpaque(info).takeUnretainedValue()
    context.handleWakeSignal()
}
