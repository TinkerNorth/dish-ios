// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController
import Synchronization

/// Lock-free desktop input sink shared via `WaitFreeBox<DesktopInputTarget>`
/// between `@MainActor` and high-frequency `GCKeyboard` / `GCMouse` callbacks
/// (ZERO `Task { @MainActor }` hops at 1,000 Hz, ZERO locks).
/// Tracks `lastMoonlightButtons` atomically so multi-button holds and releases
/// emit exact per-button `sendMouseButton(down:button:)` diffs on Moonlight.
package final class DesktopInputTarget: Sendable {
    private enum Sink: Sendable {
        case satellite(SatelliteClient)
        case moonlight(MoonlightControlSession)
    }

    private let sink: Sink
    private let lastMoonlightButtons = Atomic<UInt32>(0)

    init(satellite: SatelliteClient) {
        sink = .satellite(satellite)
    }

    init(moonlight: MoonlightControlSession) {
        sink = .moonlight(moonlight)
    }

    func matches(satellite client: SatelliteClient) -> Bool {
        if case let .satellite(existing) = sink {
            return existing === client
        }
        return false
    }

    func matches(moonlight session: MoonlightControlSession) -> Bool {
        if case let .moonlight(existing) = sink {
            return existing === session
        }
        return false
    }

    package func sendKeyboard(down: Bool, hidUsage: UInt16, modifiers: UInt8) {
        let vk = HidToWin32Vk.win32Vk(forHidUsage: hidUsage) ?? 0
        switch sink {
        case let .satellite(client):
            let flags: UInt8 = down ? Protocol7Wire.KeyboardEvent.flagKeyDown : 0
            client.sendKeyboard(Protocol7Wire.KeyboardEvent(
                flags: flags,
                hidUsage: hidUsage,
                modifiers: modifiers,
                keyCode: vk
            ))
        case let .moonlight(mlSession):
            if vk > 0 {
                mlSession.sendKeyboard(down: down, keyCode: vk, modifiers: modifiers)
            }
        }
    }

    package func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        switch sink {
        case let .satellite(client):
            client.sendText(text)
        case let .moonlight(mlSession):
            mlSession.sendUtf8Text(text)
        }
    }

    package func sendPointerAbs(xNorm: Float, yNorm: Float, buttons: UInt8) {
        let clampedX = min(max(xNorm, 0), 1)
        let clampedY = min(max(yNorm, 0), 1)
        switch sink {
        case let .satellite(client):
            let wireX = UInt16((clampedX * 65535.0).rounded())
            let wireY = UInt16((clampedY * 65535.0).rounded())
            client.sendPointerAbs(Protocol7Wire.PointerAbsEvent(buttons: buttons, xNorm: wireX, yNorm: wireY))
        case let .moonlight(mlSession):
            let refW: Int16 = 1920
            let refH: Int16 = 1080
            mlSession.sendMouseMoveAbs(
                x: Int16((clampedX * Float(refW)).rounded()),
                y: Int16((clampedY * Float(refH)).rounded()),
                refWidth: refW,
                refHeight: refH
            )
            emitMoonlightButtonDiffs(newButtons: buttons, on: mlSession)
        }
    }

    package func sendPointerRel(dx: Int16, dy: Int16, buttons: UInt8, scrollV: Int16, scrollH: Int16) {
        switch sink {
        case let .satellite(client):
            client.sendPointerRel(Protocol7Wire.PointerRelEvent(
                buttons: buttons,
                dx: dx,
                dy: dy,
                scrollV: scrollV,
                scrollH: scrollH
            ))
        case let .moonlight(mlSession):
            if dx != 0 || dy != 0 {
                mlSession.sendMouseMoveRel(deltaX: dx, deltaY: dy)
            }
            emitMoonlightButtonDiffs(newButtons: buttons, on: mlSession)
            if scrollV != 0 {
                mlSession.sendMouseScroll(amount: scrollV)
            }
            if scrollH != 0 {
                mlSession.sendMouseHScroll(amount: scrollH)
            }
        }
    }

    private func emitMoonlightButtonDiffs(newButtons: UInt8, on mlSession: MoonlightControlSession) {
        let prev = UInt8(truncatingIfNeeded: lastMoonlightButtons.exchange(UInt32(newButtons), ordering: .acquiringAndReleasing))
        let changed = prev ^ newButtons
        guard changed != 0 else { return }
        let mapping: [(UInt8, UInt8)] = [
            (ProtocolConstants.pointerButtonLeft, 0x01),
            (ProtocolConstants.pointerButtonMiddle, 0x02),
            (ProtocolConstants.pointerButtonRight, 0x03),
            (0x08, 0x04), // X1 (Back)
            (0x10, 0x05) // X2 (Forward)
        ]
        for (bit, mlButton) in mapping where (changed & bit) != 0 {
            mlSession.sendMouseButton(down: (newButtons & bit) != 0, button: mlButton)
        }
    }
}

/// Lock-free 256-bit held-key bitmask so `GCKeyboardDidDisconnect` and `stop()`
/// release every held HID key without locking or main-thread hops.
private final class HeldKeysBitmask: Sendable {
    private let w0 = Atomic<UInt64>(0)
    private let w1 = Atomic<UInt64>(0)
    private let w2 = Atomic<UInt64>(0)
    private let w3 = Atomic<UInt64>(0)

    func set(usage: UInt16, down: Bool) {
        let idx = Int(usage)
        guard idx >= 0, idx < 256 else { return }
        let bit = UInt64(1) << (idx & 63)
        switch idx >> 6 {
        case 0: _ = down ? w0.bitwiseOr(bit, ordering: .relaxed) : w0.bitwiseAnd(~bit, ordering: .relaxed)
        case 1: _ = down ? w1.bitwiseOr(bit, ordering: .relaxed) : w1.bitwiseAnd(~bit, ordering: .relaxed)
        case 2: _ = down ? w2.bitwiseOr(bit, ordering: .relaxed) : w2.bitwiseAnd(~bit, ordering: .relaxed)
        default: _ = down ? w3.bitwiseOr(bit, ordering: .relaxed) : w3.bitwiseAnd(~bit, ordering: .relaxed)
        }
    }

    func drainAllHeld(_ onUsage: (UInt16) -> Void) {
        let words: [UInt64] = [
            w0.exchange(0, ordering: .acquiringAndReleasing),
            w1.exchange(0, ordering: .acquiringAndReleasing),
            w2.exchange(0, ordering: .acquiringAndReleasing),
            w3.exchange(0, ordering: .acquiringAndReleasing)
        ]
        for (wordIdx, rawWord) in words.enumerated() {
            var word = rawWord
            while word != 0 {
                let bit = word.trailingZeroBitCount
                onUsage(UInt16(wordIdx * 64 + bit))
                word &= word &- 1
            }
        }
    }
}

/// Lock-free atomic mouse button bitmask shared by `GCMouse` callbacks.
private final class AtomicButtonMask: Sendable {
    private let bits = Atomic<UInt32>(0)

    func load() -> UInt8 {
        UInt8(truncatingIfNeeded: bits.load(ordering: .relaxed))
    }

    func update(bit: UInt8, pressed: Bool) -> UInt8 {
        let word = UInt32(bit)
        let next: UInt32 = if pressed {
            bits.bitwiseOr(word, ordering: .acquiringAndReleasing).newValue
        } else {
            bits.bitwiseAnd(~word, ordering: .acquiringAndReleasing).newValue
        }
        return UInt8(truncatingIfNeeded: next)
    }

    func clearAll() -> UInt32 {
        bits.exchange(0, ordering: .acquiringAndReleasing)
    }
}

/// Lock-free hardware keyboard (`GCKeyboard.coalesced` on iOS + tvOS) and
/// external mouse (`GCMouse.current` on iPadOS/iOS, unavailable on tvOS)
/// bridge feeding Desktop Mode (`D-99`) directly into a `WaitFreeBox<DesktopInputTarget>`
/// with ZERO `Task { @MainActor }` hops, atomic button bitmask updates, and
/// automatic held-key/button release on disconnect.
@MainActor
package final class HardwareKeyboardMouseInput {
    package struct KeyCallbackEvent: Equatable, Sendable {
        package let isDown: Bool
        package let hidUsage: UInt16
        package let win32Vk: UInt16
        package let modifiers: UInt8
    }

    package struct MouseCallbackEvent: Equatable, Sendable {
        package let dx: Int16
        package let dy: Int16
        package let scrollV: Int16
        package let scrollH: Int16
        package let buttons: UInt8
    }

    package var onKeyEvent: (@Sendable (KeyCallbackEvent) -> Void)?
    package var onMouseEvent: (@Sendable (MouseCallbackEvent) -> Void)?
    package let targetBox: WaitFreeBox<DesktopInputTarget>

    private var active = false
    private var observers: [NSObjectProtocol] = []
    private let buttonMask = AtomicButtonMask()
    private let heldKeys = HeldKeysBitmask()

    package init(targetBox: WaitFreeBox<DesktopInputTarget> = WaitFreeBox(nil, name: "hardwareInput.target")) {
        self.targetBox = targetBox
    }

    package func start() {
        guard !active else { return }
        active = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.attachKeyboard() }
        })
        observers.append(center.addObserver(forName: .GCKeyboardDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.releaseAllHeldKeys() }
        })
        #if !os(tvOS)
        observers.append(center.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.attachMouse() }
        })
        observers.append(center.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.releaseAllHeldMouseButtons() }
        })
        #endif
        attachKeyboard()
        #if !os(tvOS)
        attachMouse()
        #endif
    }

    package func stop() {
        guard active else { return }
        active = false
        let center = NotificationCenter.default
        for token in observers {
            center.removeObserver(token)
        }
        observers.removeAll()
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = nil
        #if !os(tvOS)
        for mouse in GCMouse.mice() {
            guard let input = mouse.mouseInput else { continue }
            input.mouseMovedHandler = nil
            input.leftButton.pressedChangedHandler = nil
            input.rightButton?.pressedChangedHandler = nil
            input.middleButton?.pressedChangedHandler = nil
            input.scroll.valueChangedHandler = nil
        }
        #endif
        releaseAllHeldKeys()
        releaseAllHeldMouseButtons()
    }

    private func releaseAllHeldKeys() {
        let callback = onKeyEvent
        let box = targetBox
        heldKeys.drainAllHeld { usage in
            let vk = HidToWin32Vk.win32Vk(forHidUsage: usage) ?? 0
            box.withValue { $0?.sendKeyboard(down: false, hidUsage: usage, modifiers: 0) }
            callback?(KeyCallbackEvent(isDown: false, hidUsage: usage, win32Vk: vk, modifiers: 0))
        }
    }

    private func releaseAllHeldMouseButtons() {
        let prev = buttonMask.clearAll()
        guard prev != 0 else { return }
        targetBox.withValue { $0?.sendPointerRel(dx: 0, dy: 0, buttons: 0, scrollV: 0, scrollH: 0) }
        onMouseEvent?(MouseCallbackEvent(dx: 0, dy: 0, scrollV: 0, scrollH: 0, buttons: 0))
    }

    private func attachKeyboard() {
        guard active, let keyboardInput = GCKeyboard.coalesced?.keyboardInput else { return }
        let callback = onKeyEvent
        let box = targetBox
        let keys = heldKeys
        keyboardInput.keyChangedHandler = { input, _, keyCode, pressed in
            let usage = UInt16(truncatingIfNeeded: keyCode.rawValue)
            keys.set(usage: usage, down: pressed)
            let mods = Self.modifiersMask(from: input)
            box.withValue { $0?.sendKeyboard(down: pressed, hidUsage: usage, modifiers: mods) }
            if let callback {
                let vk = HidToWin32Vk.win32Vk(forHidUsage: usage) ?? 0
                callback(KeyCallbackEvent(isDown: pressed, hidUsage: usage, win32Vk: vk, modifiers: mods))
            }
        }
    }

    #if !os(tvOS)
    private func attachMouse() {
        guard active, let mouseInput = GCMouse.current?.mouseInput ?? GCMouse.mice().first?.mouseInput else { return }
        let callback = onMouseEvent
        let box = targetBox
        let mask = buttonMask
        mouseInput.mouseMovedHandler = { _, deltaX, deltaY in
            let buttons = mask.load()
            let dx = Int16(clamping: Int(deltaX.rounded()))
            let dy = Int16(clamping: Int((-deltaY).rounded()))
            box.withValue { $0?.sendPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: 0, scrollH: 0) }
            callback?(MouseCallbackEvent(dx: dx, dy: dy, scrollV: 0, scrollH: 0, buttons: buttons))
        }
        mouseInput.leftButton.pressedChangedHandler = { _, _, pressed in
            Self.updateButton(ProtocolConstants.pointerButtonLeft, pressed: pressed, mask: mask, box: box, callback: callback)
        }
        mouseInput.rightButton?.pressedChangedHandler = { _, _, pressed in
            Self.updateButton(ProtocolConstants.pointerButtonRight, pressed: pressed, mask: mask, box: box, callback: callback)
        }
        mouseInput.middleButton?.pressedChangedHandler = { _, _, pressed in
            Self.updateButton(ProtocolConstants.pointerButtonMiddle, pressed: pressed, mask: mask, box: box, callback: callback)
        }
        mouseInput.scroll.valueChangedHandler = { _, xVal, yVal in
            let buttons = mask.load()
            let sv = Int16(clamping: Int((yVal * Float(ProtocolConstants.scrollUnitsPerNotch)).rounded()))
            let sh = Int16(clamping: Int((xVal * Float(ProtocolConstants.scrollUnitsPerNotch)).rounded()))
            guard sv != 0 || sh != 0 else { return }
            box.withValue { $0?.sendPointerRel(dx: 0, dy: 0, buttons: buttons, scrollV: sv, scrollH: sh) }
            callback?(MouseCallbackEvent(dx: 0, dy: 0, scrollV: sv, scrollH: sh, buttons: buttons))
        }
    }

    private nonisolated static func updateButton(
        _ bit: UInt8,
        pressed: Bool,
        mask: AtomicButtonMask,
        box: WaitFreeBox<DesktopInputTarget>,
        callback: (@Sendable (MouseCallbackEvent) -> Void)?
    ) {
        let buttons = mask.update(bit: bit, pressed: pressed)
        box.withValue { $0?.sendPointerRel(dx: 0, dy: 0, buttons: buttons, scrollV: 0, scrollH: 0) }
        callback?(MouseCallbackEvent(dx: 0, dy: 0, scrollV: 0, scrollH: 0, buttons: buttons))
    }
    #endif

    private nonisolated static func modifiersMask(from input: GCKeyboardInput) -> UInt8 {
        var mask: UInt8 = 0
        if input.button(forKeyCode: .leftShift)?.isPressed == true || input.button(forKeyCode: .rightShift)?.isPressed == true {
            mask |= HidToWin32Vk.modifierShift
        }
        if input.button(forKeyCode: .leftControl)?.isPressed == true || input.button(forKeyCode: .rightControl)?.isPressed == true {
            mask |= HidToWin32Vk.modifierControl
        }
        if input.button(forKeyCode: .leftAlt)?.isPressed == true || input.button(forKeyCode: .rightAlt)?.isPressed == true {
            mask |= HidToWin32Vk.modifierAlt
        }
        if input.button(forKeyCode: .leftGUI)?.isPressed == true || input.button(forKeyCode: .rightGUI)?.isPressed == true {
            mask |= HidToWin32Vk.modifierMeta
        }
        return mask
    }
}
