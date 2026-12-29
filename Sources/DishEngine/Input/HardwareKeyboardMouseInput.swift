// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController
import Synchronization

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
/// external multi-mouse (`GCMouse.mice()` on iPadOS/iOS, unavailable on tvOS)
/// bridge feeding directly into `WaitFreeBox<DesktopInputTarget>` with ZERO
/// `Task { @MainActor }` hops, atomic button bitmask updates, overlay toggle
/// chord interception (`Ctrl+Alt+Shift+O/Q` or `Cmd+Opt+Shift+O/Q`), and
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

    private nonisolated static let hidUsageO: UInt16 = 0x12
    private nonisolated static let hidUsageQ: UInt16 = 0x14
    private nonisolated static let hidUsageEscape: UInt16 = 0x29

    package var onKeyEvent: (@Sendable (KeyCallbackEvent) -> Void)?
    package var onMouseEvent: (@Sendable (MouseCallbackEvent) -> Void)?
    package var onToggleOverlayChord: (@Sendable () -> Void)?
    package var onPeripheralChanged: (@MainActor () -> Void)?
    package let overlayVisibleWord = AtomicBool(false)
    package let targetBox: WaitFreeBox<DesktopInputTarget>

    private var active = false
    private var observers: [NSObjectProtocol] = []
    private let buttonMask = AtomicButtonMask()
    private let heldKeys = HeldKeysBitmask()

    package init(targetBox: WaitFreeBox<DesktopInputTarget> = WaitFreeBox(nil, name: "hardwareInput.target")) {
        self.targetBox = targetBox
    }

    package var hasHardwareMouse: Bool {
        #if os(tvOS)
        return false
        #else
        return !GCMouse.mice().isEmpty
        #endif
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
            Task { @MainActor in
                self?.attachAllMice()
                self?.onPeripheralChanged?()
            }
        })
        observers.append(center.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.releaseAllHeldMouseButtons()
                self?.attachAllMice()
                self?.onPeripheralChanged?()
            }
        })
        #endif
        attachKeyboard()
        #if !os(tvOS)
        attachAllMice()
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
            detachMouse(mouse)
        }
        #endif
        releaseAllHeldKeys()
        releaseAllHeldMouseButtons()
    }

    package func setOverlayVisible(_ visible: Bool) {
        overlayVisibleWord.set(visible)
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
        Self.installKeyboardHandler(
            on: keyboardInput,
            box: targetBox,
            keys: heldKeys,
            overlayFlag: overlayVisibleWord,
            callback: onKeyEvent,
            toggleChord: onToggleOverlayChord
        )
    }

    private nonisolated static func installKeyboardHandler(
        on keyboardInput: GCKeyboardInput,
        box: WaitFreeBox<DesktopInputTarget>,
        keys: HeldKeysBitmask,
        overlayFlag: AtomicBool,
        callback: (@Sendable (KeyCallbackEvent) -> Void)?,
        toggleChord: (@Sendable () -> Void)?
    ) {
        keyboardInput.keyChangedHandler = { input, _, keyCode, pressed in
            let usage = UInt16(truncatingIfNeeded: keyCode.rawValue)
            let mods = Self.modifiersMask(from: input)
            if pressed, Self.isOverlayChord(usage: usage, modifiers: mods, overlayVisible: overlayFlag.get()) {
                keys.drainAllHeld { held in
                    box.withValue { $0?.sendKeyboard(down: false, hidUsage: held, modifiers: 0) }
                }
                toggleChord?()
                return
            }
            keys.set(usage: usage, down: pressed)
            box.withValue { $0?.sendKeyboard(down: pressed, hidUsage: usage, modifiers: mods) }
            if let callback {
                let vk = HidToWin32Vk.win32Vk(forHidUsage: usage) ?? 0
                callback(KeyCallbackEvent(isDown: pressed, hidUsage: usage, win32Vk: vk, modifiers: mods))
            }
        }
    }

    package nonisolated static func isOverlayChord(usage: UInt16, modifiers: UInt8, overlayVisible: Bool) -> Bool {
        if overlayVisible, usage == hidUsageEscape {
            return true
        }
        guard usage == hidUsageQ || usage == hidUsageO else { return false }
        let ctrlAltShift = HidToWin32Vk.modifierControl | HidToWin32Vk.modifierAlt | HidToWin32Vk.modifierShift
        let cmdOptShift = HidToWin32Vk.modifierMeta | HidToWin32Vk.modifierAlt | HidToWin32Vk.modifierShift
        return (modifiers & ctrlAltShift) == ctrlAltShift || (modifiers & cmdOptShift) == cmdOptShift
    }

    #if !os(tvOS)
    private func attachAllMice() {
        guard active else { return }
        for mouse in GCMouse.mice() {
            attachMouse(mouse)
        }
    }

    private func attachMouse(_ mouse: GCMouse) {
        guard let mouseInput = mouse.mouseInput else { return }
        Self.installMouseHandlers(on: mouseInput, mask: buttonMask, box: targetBox, callback: onMouseEvent)
    }

    private nonisolated static func installMouseHandlers(
        on mouseInput: GCMouseInput,
        mask: AtomicButtonMask,
        box: WaitFreeBox<DesktopInputTarget>,
        callback: (@Sendable (MouseCallbackEvent) -> Void)?
    ) {
        mouseInput.mouseMovedHandler = { _, deltaX, deltaY in
            let buttons = mask.load()
            let dx = Int16(clamping: Int(deltaX.rounded()))
            let dy = Int16(clamping: Int((-deltaY).rounded()))
            box.withValue { $0?.sendPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: 0, scrollH: 0) }
            callback?(MouseCallbackEvent(dx: dx, dy: dy, scrollV: 0, scrollH: 0, buttons: buttons))
        }
        installMouseButtonHandlers(mouseInput, mask: mask, box: box, callback: callback)
        mouseInput.scroll.valueChangedHandler = { _, xVal, yVal in
            let buttons = mask.load()
            let sv = Int16(clamping: Int((yVal * Float(ProtocolConstants.scrollUnitsPerNotch)).rounded()))
            let sh = Int16(clamping: Int((xVal * Float(ProtocolConstants.scrollUnitsPerNotch)).rounded()))
            guard sv != 0 || sh != 0 else { return }
            box.withValue { $0?.sendPointerRel(dx: 0, dy: 0, buttons: buttons, scrollV: sv, scrollH: sh) }
            callback?(MouseCallbackEvent(dx: 0, dy: 0, scrollV: sv, scrollH: sh, buttons: buttons))
        }
    }

    private nonisolated static func installMouseButtonHandlers(
        _ mouseInput: GCMouseInput,
        mask: AtomicButtonMask,
        box: WaitFreeBox<DesktopInputTarget>,
        callback: (@Sendable (MouseCallbackEvent) -> Void)?
    ) {
        mouseInput.leftButton.pressedChangedHandler = { _, _, pressed in
            Self.updateButton(ProtocolConstants.pointerButtonLeft, pressed: pressed, mask: mask, box: box, callback: callback)
        }
        mouseInput.rightButton?.pressedChangedHandler = { _, _, pressed in
            Self.updateButton(ProtocolConstants.pointerButtonRight, pressed: pressed, mask: mask, box: box, callback: callback)
        }
        mouseInput.middleButton?.pressedChangedHandler = { _, _, pressed in
            Self.updateButton(ProtocolConstants.pointerButtonMiddle, pressed: pressed, mask: mask, box: box, callback: callback)
        }
        if let aux = mouseInput.auxiliaryButtons {
            if !aux.isEmpty {
                aux[0].pressedChangedHandler = { _, _, pressed in
                    Self.updateButton(ProtocolConstants.pointerButtonX1, pressed: pressed, mask: mask, box: box, callback: callback)
                }
            }
            if aux.count > 1 {
                aux[1].pressedChangedHandler = { _, _, pressed in
                    Self.updateButton(ProtocolConstants.pointerButtonX2, pressed: pressed, mask: mask, box: box, callback: callback)
                }
            }
        }
    }

    private func detachMouse(_ mouse: GCMouse) {
        guard let input = mouse.mouseInput else { return }
        input.mouseMovedHandler = nil
        input.leftButton.pressedChangedHandler = nil
        input.rightButton?.pressedChangedHandler = nil
        input.middleButton?.pressedChangedHandler = nil
        if let aux = input.auxiliaryButtons {
            for button in aux {
                button.pressedChangedHandler = nil
            }
        }
        input.scroll.valueChangedHandler = nil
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
