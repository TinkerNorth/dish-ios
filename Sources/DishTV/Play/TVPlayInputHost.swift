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
/// on Apple TV (`D-96`, `D-97`, `D-99`, `D-101`):
/// 1. Dual-layer `UIPress.PressType.menu` interception (`pressesBegan` +
///    `UITapGestureRecognizer`) so Menu/Back ALWAYS summons/dismisses the
///    Command Overlay and NEVER drops to Apple TV Home mid-stream.
/// 2. Toggles `controllerUserInteractionEnabled = false` while unobstructed so
///    gamepads never trigger UIKit Focus Engine mid-game, flipping to `true`
///    the moment the Command Overlay or Quick Settings drawer opens.
/// 3. Manages `TVDisplayModeController` (`AVDisplayManager` / `AVDisplayCriteria`)
///    lifecycle, refreshes Metal EDR swapchain on `AVDisplayManagerModeSwitchEnd`,
///    and resets HDMI display criteria to `nil` on exit or background.
/// 4. Drives per-controller `LB+RB+Select+Start` Overlay chord & `Hold Start 800 ms`
///    mode toggle, Siri Remote Clickpad virtual cursor, and per-controller virtual
///    mouse with clean button-release tracking.
@MainActor
package final class TVPlayInputHostController: GCEventViewController {
    private static let displayCriteriaPollIntervalMs: UInt64 = 500

    private let metalView: PictureMetalUIView
    private let displayModeController = TVDisplayModeController()
    private var callbacks: TVPlayHostCallbacks
    private var currentMaxFps: Int
    private var overlayVisible = false
    private var drawerOrDialogOpen = false
    private var inputMode: SessionInputMode = .game
    private var chordMachines: [ObjectIdentifier: TVControllerChordMachine] = [:]
    private var virtualMice: [ObjectIdentifier: ControllerVirtualMouse] = [:]
    private var lastVirtualMouseButtons: [ObjectIdentifier: UInt8] = [:]
    private var remoteCursor = TVSiriRemoteCursorTracker()
    private var pollTimer: Timer?
    private var lastTickUptimeMs: UInt64 = 0
    private var lastDisplayCheckMs: UInt64 = 0
    private var lastMenuHandledMs: UInt64 = 0

    init(
        frameSource: PictureFrameSource?,
        takeLatestFrame: @escaping @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?,
        maxFps: Int,
        callbacks: TVPlayHostCallbacks
    ) {
        currentMaxFps = max(maxFps, 60)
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
        syncDisplayCriteriaIfAvailable(force: true)
        startPollingLoop()
    }

    override package func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopPollingLoop()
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
        currentMaxFps = max(maxFps, 60)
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
        syncDisplayCriteriaIfAvailable(force: true)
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

    private func syncDisplayCriteriaIfAvailable(force: Bool = false) {
        let nowMs = currentUptimeMs()
        guard force || nowMs &- lastDisplayCheckMs >= Self.displayCriteriaPollIntervalMs else { return }
        lastDisplayCheckMs = nowMs
        guard let info = callbacks.takeFormatDescription() else { return }
        _ = displayModeController.apply(
            refreshHz: info.refreshHz,
            isHdr10: info.isHdr10,
            formatDescription: info.format
        )
    }

    private func startPollingLoop() {
        guard pollTimer == nil else { return }
        lastTickUptimeMs = currentUptimeMs()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollControllersAndDisplay()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPollingLoop() {
        pollTimer?.invalidate()
        pollTimer = nil
        releaseAnyHeldVirtualMouseButtons()
        chordMachines.removeAll()
        virtualMice.removeAll()
        lastVirtualMouseButtons.removeAll()
        remoteCursor.reset()
    }

    private func releaseAnyHeldVirtualMouseButtons() {
        let hadHeld = lastVirtualMouseButtons.values.contains { $0 != 0 }
        lastVirtualMouseButtons.removeAll(keepingCapacity: true)
        if hadHeld {
            callbacks.onPointerRel(0, 0, 0, 0, 0)
        }
    }

    private func pollControllersAndDisplay() {
        syncDisplayCriteriaIfAvailable()
        let nowMs = currentUptimeMs()
        let dt = Float(max(nowMs &- lastTickUptimeMs, 1)) / 1000.0
        lastTickUptimeMs = nowMs
        guard !overlayVisible, !drawerOrDialogOpen else { return }
        let controllers = GCController.controllers()
        guard !controllers.isEmpty else { return }
        pollGamepads(controllers: controllers, nowMs: nowMs, dtSeconds: dt)
        if inputMode == .desktop {
            pollSiriRemoteCursor(controllers: controllers)
        }
    }

    private func currentUptimeMs() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }
}

extension TVPlayInputHostController {
    private func pollGamepads(controllers: [GCController], nowMs: UInt64, dtSeconds: Float) {
        var seenIds: Set<ObjectIdentifier> = []
        for controller in controllers {
            guard let pad = controller.extendedGamepad else { continue }
            let id = ObjectIdentifier(controller)
            seenIds.insert(id)
            var machine = chordMachines[id] ?? TVControllerChordMachine()
            let chord = machine.step(
                leftShoulder: pad.leftShoulder.isPressed,
                rightShoulder: pad.rightShoulder.isPressed,
                selectPressed: pad.buttonOptions?.isPressed == true,
                startPressed: pad.buttonMenu.isPressed,
                nowMs: nowMs
            )
            chordMachines[id] = machine
            if chord.summonOverlay {
                callbacks.onSummonOverlay()
                return
            }
            if chord.toggleInputMode {
                callbacks.onToggleInputMode()
                return
            }
            if inputMode == .desktop {
                stepVirtualMouse(id: id, pad: pad, dtSeconds: dtSeconds)
            }
        }
        pruneDisconnectedControllers(keeping: seenIds)
    }

    private func pruneDisconnectedControllers(keeping seenIds: Set<ObjectIdentifier>) {
        guard chordMachines.count != seenIds.count || virtualMice.count > seenIds.count else { return }
        var releasedAny = false
        for id in Array(chordMachines.keys) where !seenIds.contains(id) {
            chordMachines.removeValue(forKey: id)
            virtualMice.removeValue(forKey: id)
            if let prev = lastVirtualMouseButtons.removeValue(forKey: id), prev != 0 {
                releasedAny = true
            }
        }
        if releasedAny {
            let remainingButtons = lastVirtualMouseButtons.values.reduce(UInt8(0)) { $0 | $1 }
            callbacks.onPointerRel(0, 0, remainingButtons, 0, 0)
        }
    }

    private func stepVirtualMouse(id: ObjectIdentifier, pad: GCExtendedGamepad, dtSeconds: Float) {
        let prevButtons = lastVirtualMouseButtons[id] ?? 0
        let report = makeDesktopGamepadReport(pad)
        let hasActiveInput = report.buttons != 0 || report.lt != 0 || report.rt != 0
            || report.lx != 0 || report.ly != 0 || report.rx != 0 || report.ry != 0
        guard hasActiveInput || prevButtons != 0 else { return }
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

    private func pollSiriRemoteCursor(controllers: [GCController]) {
        for controller in controllers {
            guard controller.extendedGamepad == nil, let micro = controller.microGamepad else { continue }
            micro.reportsAbsoluteDpadValues = true
            let xVal = micro.dpad.xAxis.value
            let yVal = micro.dpad.yAxis.value
            let touching = abs(xVal) > 0.001 || abs(yVal) > 0.001
            if let delta = remoteCursor.update(x: xVal, y: yVal, touching: touching) {
                callbacks.onPointerRel(delta.dx, delta.dy, 0, 0, 0)
            }
        }
    }

    private func makeDesktopGamepadReport(_ pad: GCExtendedGamepad) -> GamepadReport {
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
