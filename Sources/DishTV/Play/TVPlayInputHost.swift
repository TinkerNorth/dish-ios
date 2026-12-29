// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if os(tvOS)
import CoreMedia
import DishCore
import DishEngine
import DishSharedUI
import GameController
import SwiftUI
import UIKit

/// Callbacks wired from `TVPlayCover` into `TVPlayInputHostController`.
package struct TVPlayHostCallbacks {
    package let onMenuPress: @MainActor () -> Void
    package let onSummonOverlay: @MainActor () -> Void
    package let onToggleInputMode: @MainActor () -> Void
    package let onModeSwitchChanged: @MainActor (Bool) -> Void
    package let onPointerRel: @MainActor (Int16, Int16, UInt8, Int16, Int16) -> Void
    package let onToggleKeyboard: @MainActor () -> Void
    package let takeFormatDescription: @MainActor () -> (format: CMVideoFormatDescription, refreshHz: Int, isHdr10: Bool)?
}

/// `GCEventViewController` hosting the edge-to-edge Metal `PictureMetalUIView`
/// on Apple TV (`D-96`, `D-97`, `D-99`, `D-101`, `D-109`):
/// - Dual-layer `UIPress.PressType.menu` interception (`pressesBegan` + `UITapGestureRecognizer`)
/// - Event-driven `TVChordInputMonitor` on `.input` queue (0 Hz idle in Game Mode!)
/// - `CADisplayLink` active ONLY in Desktop Mode for virtual cursor & Siri Remote trackpad
/// - Event-driven `TVDisplayModeController` (`AVDisplayManager` / `AVDisplayCriteria`).
@MainActor
package final class TVPlayInputHostController: GCEventViewController {
    private let metalView: PictureMetalUIView
    private let displayModeController = TVDisplayModeController()
    private let chordMonitor = TVChordInputMonitor()
    private var callbacks: TVPlayHostCallbacks
    private var currentMaxFps: Int
    private var overlayVisible = false
    private var drawerOrDialogOpen = false
    private var inputMode: SessionInputMode = .game
    private var virtualMice: [ObjectIdentifier: ControllerVirtualMouse] = [:]
    private var lastVirtualMouseButtons: [ObjectIdentifier: UInt8] = [:]
    private var remoteCursor = TVSiriRemoteCursorTracker()
    private var desktopDisplayLink: CADisplayLink?
    private var lastTickUptimeMs: UInt64 = 0
    private var lastMenuHandledMs: UInt64 = 0
    private var connectObserver: NSObjectProtocol?
    private var disconnectObserver: NSObjectProtocol?

    init(
        frameSource: PictureFrameSource?,
        takeLatestFrame: @escaping @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?,
        maxFps: Int,
        callbacks: TVPlayHostCallbacks
    ) {
        currentMaxFps = max(maxFps, 24)
        metalView = PictureMetalUIView(
            frameSource: frameSource,
            takeLatestPictureFrame: takeLatestFrame,
            maxFps: maxFps,
            active: true
        )
        self.callbacks = callbacks
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(DishTheme.pictureGround)
        metalView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(metalView)
        NSLayoutConstraint.activate([
            metalView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            metalView.topAnchor.constraint(equalTo: view.topAnchor),
            metalView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        installMenuGestureGuard()
        displayModeController.onModeSwitchStateChanged = { [weak self] switching in
            guard let self else { return }
            callbacks.onModeSwitchChanged(switching)
            if !switching {
                refreshMetalHdrCriteria()
            }
        }
        displayModeController.onCriteriaChanged = { [weak self] _ in
            self?.refreshMetalHdrCriteria()
        }
        syncInteractionPolicy()
    }

    override package func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        displayModeController.attach(to: view.window)
        syncDisplayCriteriaIfAvailable()
        startInputMonitoring()
    }

    override package func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopInputMonitoring()
        displayModeController.detach()
        metalView.updateHdrDisplayCriteria(active: false)
        controllerUserInteractionEnabled = true
    }

    override package func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if handlePresses(presses) {
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override package func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let intercepted = presses.contains { press in
            press.type == .menu || (!overlayVisible && !drawerOrDialogOpen && (press.type == .playPause || press.type == .select))
        }
        if intercepted {
            return
        }
        super.pressesEnded(presses, with: event)
    }

    func update(
        frameSource: PictureFrameSource?,
        takeLatestFrame: @escaping @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?,
        maxFps: Int,
        overlayVisible: Bool,
        drawerOrDialogOpen: Bool,
        inputMode: SessionInputMode,
        callbacks: TVPlayHostCallbacks
    ) {
        self.callbacks = callbacks
        let monitor = chordMonitor
        let summon = callbacks.onSummonOverlay
        let toggle = callbacks.onToggleInputMode
        let suppressed = overlayVisible || drawerOrDialogOpen
        Task {
            await monitor.configure(onSummonOverlay: summon, onToggleInputMode: toggle)
            await monitor.setSuppressed(suppressed)
        }
        currentMaxFps = max(maxFps, 24)
        self.overlayVisible = overlayVisible
        self.drawerOrDialogOpen = drawerOrDialogOpen
        if self.inputMode != inputMode {
            releaseAnyHeldVirtualMouseButtons()
            self.inputMode = inputMode
            virtualMice.removeAll(keepingCapacity: true)
            remoteCursor.reset()
        }
        metalView.takeLatestPictureFrame = takeLatestFrame
        metalView.updateFrameSource(frameSource)
        metalView.updateDisplayRate(maxFps: currentMaxFps, active: true)
        syncInteractionPolicy()
        syncDesktopDisplayLink()
        syncDisplayCriteriaIfAvailable()
    }

    private func installMenuGestureGuard() {
        let menuTap = UITapGestureRecognizer(target: self, action: #selector(handleMenuTap))
        menuTap.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(menuTap)
    }

    @objc private func handleMenuTap() {
        triggerMenuPressOnce()
    }

    private func triggerMenuPressOnce() {
        let now = currentUptimeMs()
        guard now &- lastMenuHandledMs >= 180 else { return }
        lastMenuHandledMs = now
        callbacks.onMenuPress()
    }

    private func handlePresses(_ presses: Set<UIPress>) -> Bool {
        for press in presses {
            if press.type == .menu {
                triggerMenuPressOnce()
                return true
            }
            guard !overlayVisible, !drawerOrDialogOpen else { continue }
            if press.type == .playPause {
                if inputMode == .desktop {
                    callbacks.onPointerRel(0, 0, ProtocolConstants.pointerButtonRight, 0, 0)
                    callbacks.onPointerRel(0, 0, 0, 0, 0)
                } else {
                    callbacks.onSummonOverlay()
                }
                return true
            }
            if press.type == .select {
                if inputMode == .desktop {
                    callbacks.onPointerRel(0, 0, ProtocolConstants.pointerButtonLeft, 0, 0)
                    callbacks.onPointerRel(0, 0, 0, 0, 0)
                } else {
                    callbacks.onSummonOverlay()
                }
                return true
            }
        }
        return false
    }

    private func syncInteractionPolicy() {
        controllerUserInteractionEnabled = TVPlayInputPolicy.shouldEnableControllerUserInteraction(
            overlayVisible: overlayVisible,
            drawerOrDialogOpen: drawerOrDialogOpen,
            inputMode: inputMode
        )
    }

    private func refreshMetalHdrCriteria() {
        metalView.updateHdrDisplayCriteria(active: displayModeController.isHdr10CriteriaActive)
        metalView.updateDisplayRate(maxFps: currentMaxFps, active: true)
    }

    private func syncDisplayCriteriaIfAvailable() {
        guard let info = callbacks.takeFormatDescription() else { return }
        _ = displayModeController.apply(
            refreshHz: info.refreshHz,
            isHdr10: info.isHdr10,
            formatDescription: info.format
        )
    }

    private func startInputMonitoring() {
        let monitor = chordMonitor
        let summon = callbacks.onSummonOverlay
        let toggle = callbacks.onToggleInputMode
        let suppressed = overlayVisible || drawerOrDialogOpen
        Task {
            await monitor.configure(onSummonOverlay: summon, onToggleInputMode: toggle)
            await monitor.setSuppressed(suppressed)
        }
        for controller in GCController.controllers() {
            attachControllerChords(controller)
        }
        let center = NotificationCenter.default
        connectObserver = center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            MainActor.assumeIsolated { self?.attachControllerChords(controller) }
        }
        disconnectObserver = center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            MainActor.assumeIsolated {
                self?.detachControllerChords(controller)
                self?.handleControllerDisconnected(controller)
            }
        }
        syncDesktopDisplayLink()
    }

    private func attachControllerChords(_ controller: GCController) {
        Self.installChordHandlers(on: controller, monitor: chordMonitor)
    }

    private nonisolated static func installChordHandlers(
        on controller: GCController,
        monitor: TVChordInputMonitor
    ) {
        guard let pad = controller.extendedGamepad else { return }
        let id = ObjectIdentifier(controller)
        pad.leftShoulder.pressedChangedHandler = { _, _, pressed in
            Task { await monitor.setButton(id: id, bit: 0x01, pressed: pressed) }
        }
        pad.rightShoulder.pressedChangedHandler = { _, _, pressed in
            Task { await monitor.setButton(id: id, bit: 0x02, pressed: pressed) }
        }
        pad.buttonOptions?.pressedChangedHandler = { _, _, pressed in
            Task { await monitor.setButton(id: id, bit: 0x04, pressed: pressed) }
        }
        pad.buttonMenu.pressedChangedHandler = { _, _, pressed in
            Task { await monitor.setButton(id: id, bit: 0x08, pressed: pressed) }
        }
    }

    private func detachControllerChords(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        if let pad = controller.extendedGamepad {
            pad.leftShoulder.pressedChangedHandler = nil
            pad.rightShoulder.pressedChangedHandler = nil
            pad.buttonOptions?.pressedChangedHandler = nil
            pad.buttonMenu.pressedChangedHandler = nil
        }
        let monitor = chordMonitor
        Task { await monitor.detach(id: id) }
    }

    private func stopInputMonitoring() {
        stopDesktopDisplayLink()
        if let connectObserver {
            NotificationCenter.default.removeObserver(connectObserver)
            self.connectObserver = nil
        }
        if let disconnectObserver {
            NotificationCenter.default.removeObserver(disconnectObserver)
            self.disconnectObserver = nil
        }
        for controller in GCController.controllers() {
            detachControllerChords(controller)
        }
        let monitor = chordMonitor
        Task { await monitor.stopAll() }
        releaseAnyHeldVirtualMouseButtons()
        virtualMice.removeAll()
        lastVirtualMouseButtons.removeAll()
        remoteCursor.reset()
    }
}

private extension TVPlayInputHostController {
    func syncDesktopDisplayLink() {
        let needsDesktopLoop = inputMode == .desktop && !overlayVisible && !drawerOrDialogOpen
        if needsDesktopLoop {
            guard desktopDisplayLink == nil else { return }
            lastTickUptimeMs = currentUptimeMs()
            let link = CADisplayLink(target: self, selector: #selector(tickDesktopMouse))
            link.add(to: .main, forMode: .common)
            desktopDisplayLink = link
        } else {
            stopDesktopDisplayLink()
        }
    }

    func stopDesktopDisplayLink() {
        desktopDisplayLink?.invalidate()
        desktopDisplayLink = nil
    }

    @objc func tickDesktopMouse() {
        let nowMs = currentUptimeMs()
        let dt = Float(max(nowMs &- lastTickUptimeMs, 1)) / 1000.0
        lastTickUptimeMs = nowMs
        let controllers = GCController.controllers()
        guard !controllers.isEmpty else { return }
        for controller in controllers {
            if let pad = controller.extendedGamepad {
                stepVirtualMouse(id: ObjectIdentifier(controller), pad: pad, dtSeconds: dt)
            } else if let micro = controller.microGamepad {
                pollSiriRemote(micro: micro)
            }
        }
    }

    func handleControllerDisconnected(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        virtualMice.removeValue(forKey: id)
        if let prev = lastVirtualMouseButtons.removeValue(forKey: id), prev != 0 {
            let remaining = lastVirtualMouseButtons.values.reduce(UInt8(0)) { $0 | $1 }
            callbacks.onPointerRel(0, 0, remaining, 0, 0)
        }
    }

    func releaseAnyHeldVirtualMouseButtons() {
        let hadHeld = lastVirtualMouseButtons.values.contains { $0 != 0 }
        lastVirtualMouseButtons.removeAll(keepingCapacity: true)
        if hadHeld {
            callbacks.onPointerRel(0, 0, 0, 0, 0)
        }
    }

    func stepVirtualMouse(id: ObjectIdentifier, pad: GCExtendedGamepad, dtSeconds: Float) {
        let prevButtons = lastVirtualMouseButtons[id] ?? 0
        let report = makeDesktopGamepadReport(pad)
        guard reportHasActiveInput(report) || prevButtons != 0 else { return }
        var mouse = virtualMice[id] ?? ControllerVirtualMouse()
        let output = mouse.step(report: report, dtSeconds: dtSeconds)
        virtualMice[id] = mouse
        if output.toggleKeyboard {
            callbacks.onToggleKeyboard()
        }
        if output.hasMovementOrScroll || output.buttons != prevButtons {
            lastVirtualMouseButtons[id] = output.buttons
            let combinedButtons = lastVirtualMouseButtons.values.reduce(UInt8(0)) { $0 | $1 }
            callbacks.onPointerRel(output.dx, output.dy, combinedButtons, output.scrollV, output.scrollH)
        }
    }

    func reportHasActiveInput(_ report: GamepadReport) -> Bool {
        report.buttons != 0 || report.lt != 0 || report.rt != 0
            || report.lx != 0 || report.ly != 0 || report.rx != 0 || report.ry != 0
    }

    func pollSiriRemote(micro: GCMicroGamepad) {
        micro.reportsAbsoluteDpadValues = true
        let xVal = micro.dpad.xAxis.value
        let yVal = micro.dpad.yAxis.value
        let touching = abs(xVal) > 0.001 || abs(yVal) > 0.001
        if let delta = remoteCursor.update(x: xVal, y: yVal, touching: touching) {
            callbacks.onPointerRel(delta.dx, delta.dy, 0, 0, 0)
        }
    }

    func makeDesktopGamepadReport(_ pad: GCExtendedGamepad) -> GamepadReport {
        var buttons: UInt16 = 0
        if pad.buttonA.isPressed {
            buttons |= 0x1000
        }
        if pad.buttonB.isPressed {
            buttons |= 0x2000
        }
        if pad.buttonX.isPressed {
            buttons |= 0x4000
        }
        if pad.buttonY.isPressed {
            buttons |= 0x8000
        }
        return GamepadReport(
            buttons: buttons,
            lt: UInt8(clamping: Int((pad.leftTrigger.value * 255).rounded())),
            rt: UInt8(clamping: Int((pad.rightTrigger.value * 255).rounded())),
            lx: Int16(clamping: Int((pad.leftThumbstick.xAxis.value * 32767).rounded())),
            ly: Int16(clamping: Int((pad.leftThumbstick.yAxis.value * 32767).rounded())),
            rx: Int16(clamping: Int((pad.rightThumbstick.xAxis.value * 32767).rounded())),
            ry: Int16(clamping: Int((pad.rightThumbstick.yAxis.value * 32767).rounded()))
        )
    }

    func currentUptimeMs() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }
}

/// SwiftUI wrapper around `TVPlayInputHostController` for full-bleed tvOS streaming.
package struct TVPlayInputHostView: UIViewControllerRepresentable {
    let frameSource: PictureFrameSource?
    let takeLatestFrame: @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?
    let maxFps: Int
    let overlayVisible: Bool
    let drawerOrDialogOpen: Bool
    let inputMode: SessionInputMode
    let callbacks: TVPlayHostCallbacks

    package func makeUIViewController(context _: Context) -> TVPlayInputHostController {
        TVPlayInputHostController(
            frameSource: frameSource,
            takeLatestFrame: takeLatestFrame,
            maxFps: maxFps,
            callbacks: callbacks
        )
    }

    package func updateUIViewController(_ controller: TVPlayInputHostController, context _: Context) {
        controller.update(
            frameSource: frameSource,
            takeLatestFrame: takeLatestFrame,
            maxFps: maxFps,
            overlayVisible: overlayVisible,
            drawerOrDialogOpen: drawerOrDialogOpen,
            inputMode: inputMode,
            callbacks: callbacks
        )
    }
}
#endif
