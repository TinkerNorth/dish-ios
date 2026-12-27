// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController

/// Lock-free hardware keyboard (`GCKeyboard.coalesced` on iOS + tvOS) and
/// external mouse (`GCMouse.current` on iPadOS/iOS, unavailable on tvOS)
/// bridge feeding Desktop Mode (`D-99`) on both Protocol 7 and Moonlight.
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

    private var active = false
    private var observers: [NSObjectProtocol] = []
    private let buttonMaskWord = AtomicInt(0)

    package init() {}

    package func start() {
        guard !active else { return }
        active = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.attachKeyboard() }
        })
        #if !os(tvOS)
        observers.append(center.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.attachMouse() }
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
        buttonMaskWord.set(0)
    }

    private func attachKeyboard() {
        guard active, let keyboardInput = GCKeyboard.coalesced?.keyboardInput else { return }
        let callback = onKeyEvent
        keyboardInput.keyChangedHandler = { input, _, keyCode, pressed in
            guard let callback else { return }
            let usage = UInt16(truncatingIfNeeded: keyCode.rawValue)
            let vk = HidToWin32Vk.win32Vk(forHidUsage: usage) ?? 0
            let mods = Self.modifiersMask(from: input)
            callback(KeyCallbackEvent(isDown: pressed, hidUsage: usage, win32Vk: vk, modifiers: mods))
        }
    }

    #if !os(tvOS)
    private func attachMouse() {
        guard active, let mouseInput = GCMouse.current?.mouseInput ?? GCMouse.mice().first?.mouseInput else { return }
        let callback = onMouseEvent
        let maskWord = buttonMaskWord
        mouseInput.mouseMovedHandler = { _, deltaX, deltaY in
            guard let callback else { return }
            let buttons = UInt8(truncatingIfNeeded: maskWord.get())
            // GCMouse deltaY is positive-up; wire pointer dy is positive-down.
            callback(MouseCallbackEvent(
                dx: Int16(clamping: Int(deltaX.rounded())),
                dy: Int16(clamping: Int((-deltaY).rounded())),
                scrollV: 0,
                scrollH: 0,
                buttons: buttons
            ))
        }
        mouseInput.leftButton.pressedChangedHandler = { _, _, pressed in
            Self.updateButton(ProtocolConstants.pointerButtonLeft, pressed: pressed, maskWord: maskWord, callback: callback)
        }
        mouseInput.rightButton?.pressedChangedHandler = { _, _, pressed in
            Self.updateButton(ProtocolConstants.pointerButtonRight, pressed: pressed, maskWord: maskWord, callback: callback)
        }
        mouseInput.middleButton?.pressedChangedHandler = { _, _, pressed in
            Self.updateButton(ProtocolConstants.pointerButtonMiddle, pressed: pressed, maskWord: maskWord, callback: callback)
        }
        mouseInput.scroll.valueChangedHandler = { _, xVal, yVal in
            guard let callback else { return }
            let buttons = UInt8(truncatingIfNeeded: maskWord.get())
            let sv = Int16(clamping: Int((yVal * Float(ProtocolConstants.scrollUnitsPerNotch)).rounded()))
            let sh = Int16(clamping: Int((xVal * Float(ProtocolConstants.scrollUnitsPerNotch)).rounded()))
            guard sv != 0 || sh != 0 else { return }
            callback(MouseCallbackEvent(dx: 0, dy: 0, scrollV: sv, scrollH: sh, buttons: buttons))
        }
    }

    private nonisolated static func updateButton(
        _ bit: UInt8,
        pressed: Bool,
        maskWord: AtomicInt,
        callback: (@Sendable (MouseCallbackEvent) -> Void)?
    ) {
        let cur = UInt8(truncatingIfNeeded: maskWord.get())
        let next = pressed ? (cur | bit) : (cur & ~bit)
        maskWord.set(Int(next))
        callback?(MouseCallbackEvent(dx: 0, dy: 0, scrollV: 0, scrollH: 0, buttons: next))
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
