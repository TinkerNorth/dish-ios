// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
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
    private let streamRefWidth = Atomic<Int>(1920)
    private let streamRefHeight = Atomic<Int>(1080)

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

    package func updateStreamDimensions(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        streamRefWidth.store(width, ordering: .relaxed)
        streamRefHeight.store(height, ordering: .relaxed)
    }

    /// Sends a keyboard key event. `modifiers` uses Moonlight/HidToWin32Vk bit order
    /// (`0x01` Shift, `0x02` Ctrl, `0x04` Alt, `0x08` Meta) and is translated to
    /// Satellite bit order (`0x01` Ctrl, `0x02` Shift) automatically on Satellite.
    package func sendKeyboard(down: Bool, hidUsage: UInt16, modifiers: UInt8, releaseAll: Bool = false) {
        switch sink {
        case let .satellite(client):
            var flags: UInt8 = down ? ProtocolConstants.keyboardFlagDown : 0
            if releaseAll {
                flags |= ProtocolConstants.keyboardFlagReleaseAll
            }
            let satMods = Protocol7Wire.satelliteModifiers(fromMoonlightMask: modifiers)
            client.sendKeyboard(Protocol7Wire.KeyboardEvent(
                hidUsage: hidUsage,
                flags: flags,
                modifiers: satMods
            ))
        case let .moonlight(mlSession):
            if let vk = HidToWin32Vk.win32Vk(forHidUsage: hidUsage), vk > 0 {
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

    package func sendPointerAbs(
        xNorm: Float,
        yNorm: Float,
        buttons: UInt8,
        flags: UInt8? = nil,
        scrollV: Int16 = 0,
        scrollH: Int16 = 0
    ) {
        let clampedX = min(max(xNorm, 0), 1)
        let clampedY = min(max(yNorm, 0), 1)
        switch sink {
        case let .satellite(client):
            let wireX = UInt16((clampedX * 65535.0).rounded())
            let wireY = UInt16((clampedY * 65535.0).rounded())
            var wireFlags = flags ?? (ProtocolConstants.pointerAbsFlagHasMove | ProtocolConstants.pointerAbsFlagHasButtons)
            if scrollV != 0 || scrollH != 0 {
                wireFlags |= ProtocolConstants.pointerAbsFlagHasScroll
            }
            if wireFlags == 0 {
                wireFlags = ProtocolConstants.pointerAbsFlagHasMove
            }
            client.sendPointerAbs(Protocol7Wire.PointerAbsEvent(
                xNorm: wireX,
                yNorm: wireY,
                buttons: buttons,
                flags: wireFlags,
                wheelV: scrollV,
                wheelH: scrollH
            ))
        case let .moonlight(mlSession):
            let refW = Int16(clamping: max(streamRefWidth.load(ordering: .relaxed), 1))
            let refH = Int16(clamping: max(streamRefHeight.load(ordering: .relaxed), 1))
            mlSession.sendMouseMoveAbs(
                x: Int16((clampedX * Float(refW)).rounded()),
                y: Int16((clampedY * Float(refH)).rounded()),
                refWidth: refW,
                refHeight: refH
            )
            emitMoonlightButtonDiffs(newButtons: buttons, on: mlSession)
            if scrollV != 0 {
                mlSession.sendMouseScroll(amount: scrollV)
            }
            if scrollH != 0 {
                mlSession.sendMouseHScroll(amount: scrollH)
            }
        }
    }

    package func sendPointerRel(
        dx: Int16,
        dy: Int16,
        buttons: UInt8,
        scrollV: Int16,
        scrollH: Int16,
        rawGame: Bool = false,
        hasButtons: Bool = true
    ) {
        switch sink {
        case let .satellite(client):
            var wireFlags: UInt8 = hasButtons ? ProtocolConstants.pointerRelFlagHasButtons : 0
            if rawGame {
                wireFlags |= ProtocolConstants.pointerRelFlagRawGame
            }
            client.sendPointerRel(Protocol7Wire.PointerRelEvent(
                dx: dx,
                dy: dy,
                buttons: buttons,
                flags: wireFlags,
                wheelV: scrollV,
                wheelH: scrollH
            ))
        case let .moonlight(mlSession):
            if dx != 0 || dy != 0 {
                mlSession.sendMouseMoveRel(deltaX: dx, deltaY: dy)
            }
            if hasButtons {
                emitMoonlightButtonDiffs(newButtons: buttons, on: mlSession)
            }
            if scrollV != 0 {
                mlSession.sendMouseScroll(amount: scrollV)
            }
            if scrollH != 0 {
                mlSession.sendMouseHScroll(amount: scrollH)
            }
        }
    }

    package func sendTouch(contacts: UnsafeBufferPointer<Protocol7Wire.TouchContact>, flags: UInt8 = 0) {
        guard !contacts.isEmpty else { return }
        switch sink {
        case let .satellite(client):
            client.sendTouch(contacts: contacts, flags: flags)
        case let .moonlight(mlSession):
            for contact in contacts {
                mlSession.sendTouchEvent(
                    eventType: contact.eventType,
                    pointerId: contact.pointerId,
                    x: Float(contact.xNorm) / 65535.0,
                    y: Float(contact.yNorm) / 65535.0,
                    pressure: Float(contact.pressure) / 65535.0
                )
            }
        }
    }

    package func sendPen(_ event: Protocol7Wire.PenEvent) {
        switch sink {
        case let .satellite(client):
            client.sendPen(event)
        case let .moonlight(mlSession):
            let toolType = event.toolAndButtons & 0x0F
            let penButtons = (event.toolAndButtons >> 4) & 0x0F
            let tiltMag = event.tiltXDeg == ProtocolConstants.penTiltUnknown
                ? UInt8(0)
                : UInt8(clamping: Int(hypot(Double(event.tiltXDeg), Double(event.tiltYDeg)).rounded()))
            mlSession.sendPenEvent(
                eventType: event.eventType,
                toolType: toolType,
                buttons: penButtons,
                x: Float(event.xNorm) / 65535.0,
                y: Float(event.yNorm) / 65535.0,
                pressure: Float(event.pressure) / 65535.0,
                tilt: tiltMag
            )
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
            (ProtocolConstants.pointerButtonX1, 0x04),
            (ProtocolConstants.pointerButtonX2, 0x05)
        ]
        for (bit, mlButton) in mapping where (changed & bit) != 0 {
            mlSession.sendMouseButton(down: (newButtons & bit) != 0, button: mlButton)
        }
    }
}
