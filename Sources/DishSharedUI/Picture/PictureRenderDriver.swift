// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CDishSimd
import CoreFoundation
import CoreVideo
import Darwin
import DishEngine
import Foundation
import Metal
import QuartzCore
import Synchronization

/// Shared lock-free control block bridging `@MainActor` `PictureMetalUIView`
/// lifecycle/configuration updates to the dedicated off-main RT render thread.
final class PictureRenderControl: Sendable {
    let running = Atomic<Bool>(true)
    let maxFps = Atomic<Int>(60)
    let edrHeadroomBits = Atomic<UInt64>(Double(1.0).bitPattern)
    let surfaceModeRaw = Atomic<UInt64>(0)
    let wakeReadFd: Int32
    let wakeWriteFd: Int32

    init(maxFps: Int, edrHeadroom: CGFloat) {
        self.maxFps.store(max(maxFps, 60), ordering: .relaxed)
        edrHeadroomBits.store(Double(edrHeadroom).bitPattern, ordering: .relaxed)
        var fds: [Int32] = [-1, -1]
        if Darwin.pipe(&fds) == 0 {
            _ = Darwin.fcntl(fds[0], F_SETFL, O_NONBLOCK)
            _ = Darwin.fcntl(fds[1], F_SETFL, O_NONBLOCK)
            _ = Darwin.fcntl(fds[0], F_SETFD, FD_CLOEXEC)
            _ = Darwin.fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        }
        wakeReadFd = fds[0]
        wakeWriteFd = fds[1]
    }

    deinit {
        if wakeReadFd >= 0 {
            Darwin.close(wakeReadFd)
        }
        if wakeWriteFd >= 0 {
            Darwin.close(wakeWriteFd)
        }
    }

    func signalWake() {
        guard wakeWriteFd >= 0 else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWriteFd, &byte, 1)
    }

    func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        var buf: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        withUnsafeMutableBytes(of: &buf) { raw in
            guard let ptr = raw.baseAddress else { return }
            while Darwin.read(wakeReadFd, ptr, raw.count) > 0 {}
        }
    }

    var edrHeadroom: CGFloat {
        CGFloat(Double(bitPattern: edrHeadroomBits.load(ordering: .relaxed)))
    }
}

/// Owns the dedicated off-main real-time presentation thread
/// (`THREAD_TIME_CONSTRAINT_POLICY`) running `CADisplayLink` + immediate pipe
/// wakeup from `PictureFrameMailbox`, completely eliminating `@MainActor` /
/// `@Observable` vsync polling at 60–120 Hz.
final class PictureRenderDriver {
    private let control: PictureRenderControl
    private let frameSource: PictureFrameSource
    private var thread: pthread_t?

    init?(
        layer: CAMetalLayer,
        renderer: PictureMetalRenderer,
        frameSource: PictureFrameSource,
        maxFps: Int,
        edrHeadroom: CGFloat
    ) {
        let control = PictureRenderControl(maxFps: maxFps, edrHeadroom: edrHeadroom)
        self.control = control
        self.frameSource = frameSource
        frameSource.frames.setRenderWakeFd(control.wakeWriteFd)

        let context = PictureRenderThreadContext(
            layer: layer,
            renderer: renderer,
            frameSource: frameSource,
            control: control
        )
        let opaque = Unmanaged.passRetained(context).toOpaque()
        var tid: pthread_t?
        let rc = pthread_create(&tid, nil, pictureRenderThreadEntry, opaque)
        guard rc == 0, let tid else {
            Unmanaged<PictureRenderThreadContext>.fromOpaque(opaque).release()
            frameSource.frames.setRenderWakeFd(-1)
            return nil
        }
        thread = tid
    }

    deinit {
        stop()
    }

    func update(maxFps: Int, edrHeadroom: CGFloat) {
        control.maxFps.store(max(maxFps, 60), ordering: .relaxed)
        control.edrHeadroomBits.store(Double(edrHeadroom).bitPattern, ordering: .relaxed)
        control.signalWake()
    }

    func stop() {
        frameSource.frames.setRenderWakeFd(-1)
        let wasRunning = control.running.exchange(false, ordering: .acquiringAndReleasing)
        guard wasRunning else { return }
        control.signalWake()
        if let tid = thread {
            pthread_join(tid, nil)
            thread = nil
        }
    }
}

/// Thread-confined render loop state owned exclusively by the RT render pthread.
private final class PictureRenderThreadContext: NSObject {
    let layer: CAMetalLayer
    let renderer: PictureMetalRenderer
    let frameSource: PictureFrameSource
    let control: PictureRenderControl
    var runLoop: CFRunLoop?
    var displayLink: CADisplayLink?
    var wakeFdSource: CFRunLoopSource?
    var wakeCfFd: CFFileDescriptor?
    var lastFrame: (buffer: CVPixelBuffer, isHdr10: Bool)?
    var lastCursorSeq: UInt32 = 0
    var appliedMaxFps = 0
    var currentMode: PictureMetalSurfaceMode = .sdr

    init(
        layer: CAMetalLayer,
        renderer: PictureMetalRenderer,
        frameSource: PictureFrameSource,
        control: PictureRenderControl
    ) {
        self.layer = layer
        self.renderer = renderer
        self.frameSource = frameSource
        self.control = control
        super.init()
    }

    func run() {
        let fps = max(control.maxFps.load(ordering: .relaxed), 60)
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
        control.drainWakePipe()
        if let wakeCfFd {
            CFFileDescriptorEnableCallBacks(wakeCfFd, kCFFileDescriptorReadCallBack)
        }
        tick()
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
                renderer.uploadCustomCursorIfNeeded(pendingBitmap)
            }
            let cursorSeq = frameSource.cursor.updateSequence
            let cursorChanged = cursorSeq != lastCursorSeq || pendingBitmap != nil
            if let newFrame {
                lastFrame = newFrame
            }
            guard newFrame != nil || cursorChanged, let frame = lastFrame else { return }
            lastCursorSeq = cursorSeq
            let cursorState = frameSource.cursor.readState()
            let mode = PictureMetalSurfaceMode.resolve(
                pixelFormat: CVPixelBufferGetPixelFormatType(frame.buffer),
                isHdr10Flag: frame.isHdr10,
                edrHeadroom: control.edrHeadroom,
                preferBgr10a2: renderer.prefersBgr10a2
            )
            if mode != currentMode {
                currentMode = mode
                renderer.applySurfaceMode(mode, to: layer)
            }
            renderer.draw(pixelBuffer: frame.buffer, into: layer, mode: mode, cursorState: cursorState)
        }
    }

    private func syncFrameRateIfChanged() {
        let target = max(control.maxFps.load(ordering: .relaxed), 60)
        guard target != appliedMaxFps, let displayLink else { return }
        appliedMaxFps = target
        let high = Float(target)
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: high, preferred: high)
    }

    private func installDisplayLink(on runLoop: RunLoop, fps: Int) {
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink))
        appliedMaxFps = fps
        let high = Float(fps)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: high, preferred: high)
        link.add(to: runLoop, forMode: .common)
        displayLink = link
    }

    private func installWakePipe(on cfRunLoop: CFRunLoop) {
        guard control.wakeReadFd >= 0 else { return }
        var ctx = CFFileDescriptorContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        guard let cfFd = CFFileDescriptorCreate(kCFAllocatorDefault, control.wakeReadFd, false, pictureRenderWakeCallback, &ctx) else {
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
        if currentMode != .sdr {
            currentMode = .sdr
            renderer.applySurfaceMode(.sdr, to: layer)
        }
        renderer.flushCache()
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
