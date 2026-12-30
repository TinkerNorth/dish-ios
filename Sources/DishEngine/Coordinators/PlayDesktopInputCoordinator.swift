// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator owning D-99 Game/Desktop mode,
/// hardware `GCKeyboard`/`GCMouse` routing, tvOS Desktop virtual mouse
/// ownership arbitration (`LH-XPLAT-10`), and per-PC `DesktopInputTarget` caching.
@MainActor
package final class PlayDesktopInputCoordinator {
    package let hardwareInput = HardwareKeyboardMouseInput()
    package let desktopVirtualMouse: DesktopVirtualMouseDriver
    let sessionInputModes = StateSource<[String: SessionInputMode]>(initial: [:])

    private let pads: ControllerStack
    private let network: NetworkStack
    private let screen: ScreenSessionManager
    private let playOverlay: PlayOverlayController
    private var desktopTargetsByPc: [String: DesktopInputTarget] = [:]
    private var tvOverlayOrShellFocused = true
    private var onDesktopVirtualMouseToggleKeyboard: (@MainActor () -> Void)?

    var readPlatformFamily: (@MainActor () -> DishPlatformFamily)?
    var readIsSceneActive: (@MainActor () -> Bool)?

    package init(
        pads: ControllerStack,
        network: NetworkStack,
        screen: ScreenSessionManager,
        playOverlay: PlayOverlayController
    ) {
        self.pads = pads
        self.network = network
        self.screen = screen
        self.playOverlay = playOverlay
        desktopVirtualMouse = DesktopVirtualMouseDriver(processor: pads.source.processor)
        wireDesktopVirtualMouse()
    }

    var activePictureStreamPcId: String? {
        network.moonlight.activeVideoHostId ?? screen.activePicturePcId
    }

    func sessionInputMode(for pcId: String) -> SessionInputMode {
        if let explicit = sessionInputModes.state[pcId] {
            return explicit
        }
        if ConnectionHub.isMoonlight(pcId), network.moonlight.activeVideoHostId == pcId {
            let name = network.moonlight.activeVideoAppName ?? ""
            return name.localizedCaseInsensitiveContains("desktop") ? .desktop : .game
        }
        if let hostMode = screen.snapshot(for: pcId).state?.sessionMode {
            return hostMode
        }
        let appId = screen.snapshot(for: pcId).state?.app?.id
        return appId == ScreenDecisions.desktopAppId ? .desktop : .game
    }

    func resolveSatelliteInputMode(pcId: String?, fact: PcScreenFact?, isDesktop: Bool) -> SessionInputMode {
        pcId.flatMap { sessionInputModes.state[$0] } ?? fact?.state?.sessionMode ?? (isDesktop ? .desktop : .game)
    }

    @discardableResult
    func reconcileInputOwnership(tvOverlayOrShellFocused focusedOverride: Bool? = nil) -> InputOwnershipPlan {
        if let focusedOverride {
            tvOverlayOrShellFocused = focusedOverride
        }
        let activePcId = activePictureStreamPcId
        let isPlayActive = activePcId != nil
        let mode: SessionInputMode = activePcId.map { sessionInputMode(for: $0) } ?? .game
        let overlayBlocking = playOverlay.isOverlayVisible
            || !playOverlay.stack.isEmpty
            || hardwareInput.overlayVisibleWord.get()
        let platform = readPlatformFamily?() ?? .iPhone
        let plan = resolveInputOwnership(InputOwnershipFacts(
            platform: platform,
            isPlaySurfaceActive: isPlayActive,
            isSceneActive: readIsSceneActive?() ?? false,
            sessionMode: mode,
            overlayBlockingInput: overlayBlocking,
            shellHasModalOrFocus: platform == .tvOS && tvOverlayOrShellFocused,
            hasPhysicalController: pads.slots.contains(where: \.readable),
            hasOnScreenPadBound: activePcId != nil && network.hub.bindings[onScreenSlotId] == activePcId
        ))
        pads.source.processor.setOwnershipMode(plan.padFeedMode)
        desktopVirtualMouse.setActive(plan.desktopVirtualMouseEnabled)
        return plan
    }

    func setTvOverlayOrShellFocused(_ focused: Bool) {
        _ = reconcileInputOwnership(tvOverlayOrShellFocused: focused)
    }

    func setDesktopVirtualMouseKeyboardHandler(_ handler: (@MainActor () -> Void)?) {
        onDesktopVirtualMouseToggleKeyboard = handler
    }

    func setSessionInputMode(_ mode: SessionInputMode, for pcId: String) {
        sessionInputModes.updateState { current in
            var next = current
            next[pcId] = mode
            return next
        }
        if pcId == activePictureStreamPcId {
            _ = reconcileInputOwnership()
            refreshHardwareDesktopInputTarget(for: pcId)
        }
        if let client = network.wifi.get(pcId)?.client {
            client.sendSessionMode(Protocol7Wire.SessionModeMessage(mode: mode))
        }
        playOverlay.noteInteraction()
    }

    func clearExplicitSessionInputMode(for pcId: String) {
        guard sessionInputModes.state[pcId] != nil else { return }
        sessionInputModes.updateState { current in
            var next = current
            next.removeValue(forKey: pcId)
            return next
        }
        if pcId == activePictureStreamPcId {
            _ = reconcileInputOwnership()
            refreshHardwareDesktopInputTarget(for: pcId)
        }
    }

    func toggleSessionInputMode(for pcId: String? = nil) {
        guard let targetId = pcId ?? activePictureStreamPcId else { return }
        setSessionInputMode(sessionInputMode(for: targetId).toggled, for: targetId)
    }

    func perform(_ intent: DesktopInputIntent) {
        switch intent {
        case let .keyboard(down, hidUsage, modifiers):
            sendDesktopKeyboard(down: down, hidUsage: hidUsage, modifiers: modifiers)
        case let .text(text):
            sendDesktopText(text)
        case let .pointerAbs(xNorm, yNorm, buttons):
            sendDesktopPointerAbs(xNorm: xNorm, yNorm: yNorm, buttons: buttons)
        case let .pointerRel(dx, dy, buttons, scrollV, scrollH):
            sendDesktopPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: scrollV, scrollH: scrollH)
        case let .touch(contacts):
            sendDesktopTouch(contacts)
        case let .pen(event):
            sendDesktopPen(event)
        case .toggleSessionInputMode:
            toggleSessionInputMode()
        case .startHardware:
            startHardwareKeyboardMouse()
        case .stopHardware:
            stopHardwareKeyboardMouse()
        case let .setHardwareOverlayVisible(visible):
            setHardwareOverlayVisible(visible)
        case let .setTvOverlayOrShellFocused(focused):
            setTvOverlayOrShellFocused(focused)
        case let .setVirtualMouseKeyboardHandler(handler):
            setDesktopVirtualMouseKeyboardHandler(handler)
        }
    }

    func sendDesktopKeyboard(down: Bool, hidUsage: UInt16, modifiers: UInt8 = 0, to pcId: String? = nil) {
        guard let target = resolveDesktopInputTarget(for: pcId) else { return }
        target.sendKeyboard(down: down, hidUsage: hidUsage, modifiers: modifiers)
    }

    func sendDesktopText(_ text: String, to pcId: String? = nil) {
        guard !text.isEmpty, let target = resolveDesktopInputTarget(for: pcId) else { return }
        target.sendText(text)
    }

    func sendDesktopPointerAbs(xNorm: Float, yNorm: Float, buttons: UInt8 = 0, to pcId: String? = nil) {
        guard let target = resolveDesktopInputTarget(for: pcId) else { return }
        target.sendPointerAbs(xNorm: xNorm, yNorm: yNorm, buttons: buttons)
    }

    func sendDesktopPointerRel(
        dx: Int16,
        dy: Int16,
        buttons: UInt8 = 0,
        scrollV: Int16 = 0,
        scrollH: Int16 = 0,
        to pcId: String? = nil
    ) {
        guard let target = resolveDesktopInputTarget(for: pcId) else { return }
        target.sendPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: scrollV, scrollH: scrollH)
    }

    func sendDesktopTouch(_ contacts: [Protocol7Wire.TouchContact], to pcId: String? = nil) {
        guard !contacts.isEmpty, let target = resolveDesktopInputTarget(for: pcId) else { return }
        contacts.withUnsafeBufferPointer { target.sendTouch(contacts: $0) }
    }

    func sendDesktopPen(_ event: Protocol7Wire.PenEvent, to pcId: String? = nil) {
        guard let target = resolveDesktopInputTarget(for: pcId) else { return }
        target.sendPen(event)
    }

    func startHardwareKeyboardMouse() {
        let activePcId = activePictureStreamPcId
        refreshHardwareDesktopInputTarget(for: activePcId)
        hardwareInput.onKeyEvent = nil
        hardwareInput.onMouseEvent = nil
        hardwareInput.setOverlayVisible(playOverlay.isOverlayVisible || !playOverlay.stack.isEmpty)
        hardwareInput.onToggleOverlayChord = { [weak self] in
            Task { @MainActor in self?.playOverlay.toggle() }
        }
        hardwareInput.onEscapePressed = { [weak self] in
            Task { @MainActor in self?.playOverlay.popBack(summonWhenEmpty: false) }
        }
        pads.source.processor.setPlayChordHandlers(
            onOverlayChord: { [weak self] in self?.playOverlay.toggle() },
            onModeToggleChord: { [weak self] in self?.toggleSessionInputMode() },
            onDesktopActivity: { [weak self] in self?.desktopVirtualMouse.wake() }
        )
        hardwareInput.start()
        _ = reconcileInputOwnership()
    }

    func setHardwareOverlayVisible(_ visible: Bool) {
        hardwareInput.setOverlayVisible(visible)
        _ = reconcileInputOwnership()
    }

    func stopHardwareKeyboardMouse() {
        desktopVirtualMouse.stop()
        pads.source.processor.setPlayChordHandlers(onOverlayChord: nil, onModeToggleChord: nil)
        hardwareInput.onToggleOverlayChord = nil
        hardwareInput.onEscapePressed = nil
        hardwareInput.setOverlayVisible(false)
        hardwareInput.stop()
        hardwareInput.targetBox.store(nil)
        desktopTargetsByPc.removeAll()
        _ = reconcileInputOwnership(tvOverlayOrShellFocused: true)
    }

    func teardownForLeavePlayCover() {
        desktopVirtualMouse.stop()
        pads.source.processor.setPlayChordHandlers(onOverlayChord: nil, onModeToggleChord: nil)
        tvOverlayOrShellFocused = true
        _ = reconcileInputOwnership(tvOverlayOrShellFocused: true)
        hardwareInput.targetBox.store(nil)
        desktopTargetsByPc.removeAll()
    }

    private func wireDesktopVirtualMouse() {
        desktopVirtualMouse.onPointerRel = { [weak self] dx, dy, buttons, scrollV, scrollH in
            self?.sendDesktopPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: scrollV, scrollH: scrollH)
        }
        desktopVirtualMouse.onKeyboard = { [weak self] down, hidUsage, modifiers in
            self?.sendDesktopKeyboard(down: down, hidUsage: hidUsage, modifiers: modifiers)
        }
        desktopVirtualMouse.onToggleKeyboard = { [weak self] in
            self?.onDesktopVirtualMouseToggleKeyboard?()
        }
    }

    private func refreshHardwareDesktopInputTarget(for pcId: String?) {
        hardwareInput.targetBox.store(resolveDesktopInputTarget(for: pcId))
    }

    private func resolveDesktopInputTarget(for pcId: String?) -> DesktopInputTarget? {
        guard let targetId = pcId ?? activePictureStreamPcId else { return nil }
        if let client = network.wifi.get(targetId)?.client {
            if let existing = desktopTargetsByPc[targetId], existing.matches(satellite: client) {
                return existing
            }
            let created = DesktopInputTarget(satellite: client)
            desktopTargetsByPc[targetId] = created
            return created
        }
        if let mlSession = moonlightControlSession(for: targetId) {
            if let existing = desktopTargetsByPc[targetId], existing.matches(moonlight: mlSession) {
                return existing
            }
            let created = DesktopInputTarget(moonlight: mlSession)
            desktopTargetsByPc[targetId] = created
            return created
        }
        desktopTargetsByPc.removeValue(forKey: targetId)
        return nil
    }

    private func moonlightControlSession(for pcId: String) -> MoonlightControlSession? {
        guard ConnectionHub.isMoonlight(pcId) else { return nil }
        return network.moonlight.attempts[pcId]?.session as? MoonlightControlSession
    }
}
