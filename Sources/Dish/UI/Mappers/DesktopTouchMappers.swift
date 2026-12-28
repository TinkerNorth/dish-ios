// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import DishSharedUI
import SwiftUI

/// Pure conversion & formatting helpers for `DesktopTouchOverlay` (keeping the
/// SwiftUI view strictly V1–V14 compliant: zero `??`, `&&`, `||`, or `String(format:)`).
func makeTouchPoints(from fingers: [Finger]) -> [ScreenMouseTouchEngine.TouchPoint] {
    fingers.map { finger in
        ScreenMouseTouchEngine.TouchPoint(
            id: finger.id,
            posX: Double(finger.location.x),
            posY: Double(finger.location.y),
            originX: Double(finger.origin.x),
            originY: Double(finger.origin.y),
            landedAt: finger.landedAt,
            radiusPx: Double(max(finger.majorRadius, 8))
        )
    }
}

func makeTouchLifts(from lifts: [FingerLift]) -> [ScreenMouseTouchEngine.TouchLift] {
    lifts.map { lift in
        ScreenMouseTouchEngine.TouchLift(
            originX: Double(lift.origin.x),
            originY: Double(lift.origin.y),
            liftedX: Double(lift.lifted.x),
            liftedY: Double(lift.lifted.y),
            heldSec: lift.held
        )
    }
}

func makeProtocol7TouchContacts(
    from fingers: [Finger],
    size: CGSize,
    viewport: ViewportCoordinateMapper
) -> [Protocol7Wire.TouchContact] {
    let viewW = Double(max(size.width, 1))
    let viewH = Double(max(size.height, 1))
    return fingers.prefix(ScreenMouseTouchEngine.maxSlots).map { finger in
        let norm = viewport.screenToVideo(
            screenX: Double(finger.location.x),
            screenY: Double(finger.location.y),
            viewWidth: viewW,
            viewHeight: viewH,
            videoWidth: viewW,
            videoHeight: viewH
        )
        let xNorm = UInt16(clamping: Int((min(max(norm.x, 0), 1) * 65535.0).rounded()))
        let yNorm = UInt16(clamping: Int((min(max(norm.y, 0), 1) * 65535.0).rounded()))
        let pressure = finger.maxForce > 0
            ? UInt16(clamping: Int((finger.force / finger.maxForce) * 65535.0))
            : UInt16(0xFFFF)
        return Protocol7Wire.TouchContact(
            pointerId: UInt32(clamping: finger.id),
            eventType: 1,
            rotationDeg: ProtocolConstants.touchRotationUnknown,
            xNorm: xNorm,
            yNorm: yNorm,
            pressure: pressure,
            contactRadius: UInt16(clamping: Int(max(finger.majorRadius, 0)))
        )
    }
}

func makeProtocol7PenEvent(
    from finger: Finger,
    inContact: Bool,
    size: CGSize,
    viewport: ViewportCoordinateMapper
) -> Protocol7Wire.PenEvent {
    let viewW = Double(max(size.width, 1))
    let viewH = Double(max(size.height, 1))
    let norm = viewport.screenToVideo(
        screenX: Double(finger.location.x),
        screenY: Double(finger.location.y),
        viewWidth: viewW,
        viewHeight: viewH,
        videoWidth: viewW,
        videoHeight: viewH
    )
    let xNorm = UInt16(clamping: Int((min(max(norm.x, 0), 1) * 65535.0).rounded()))
    let yNorm = UInt16(clamping: Int((min(max(norm.y, 0), 1) * 65535.0).rounded()))
    let pressure = finger.maxForce > 0
        ? UInt16(clamping: Int((finger.force / finger.maxForce) * 65535.0))
        : (inContact ? UInt16(32768) : 0)
    let tiltFactor = cos(Double(finger.altitudeAngle))
    let tiltX = Int16(clamping: Int(tiltFactor * cos(Double(finger.azimuthAngle)) * 90.0))
    let tiltY = Int16(clamping: Int(tiltFactor * sin(Double(finger.azimuthAngle)) * 90.0))
    let eventType: UInt8 = inContact ? 2 : 0
    let toolAndButtons: UInt8 = inContact ? 0x11 : 0x01
    return Protocol7Wire.PenEvent(
        eventType: eventType,
        toolAndButtons: toolAndButtons,
        xNorm: xNorm,
        yNorm: yNorm,
        pressure: pressure,
        tiltXDeg: tiltX,
        tiltYDeg: tiltY,
        rotationDeg: ProtocolConstants.penRotationUnknown
    )
}

func formattedZoomResetLabel(zoom: Double, locale: Locale = .current, words: L10n = .app) -> String {
    let ratio = String(format: "%.1f×", locale: locale, zoom)
    return "\(ratio) · \(words.resetZoomAction)"
}

func mouseDockOpacity(base: Double, dragLocked: Bool) -> Double {
    dragLocked ? DishOpacity.touchOverlayActive : base
}

func mouseDockButtonFill(active: Bool) -> Color {
    active ? DishTheme.padOverlayActiveFill : DishTheme.padOverlayFill
}

func mouseDockButtonInk(active: Bool) -> Color {
    active ? DishTheme.primary : DishTheme.onSurface
}

func pictureOverlayAnyModalOpenExtended(
    closingDialog: Bool,
    controlsOpen: Bool,
    quickSettingsOpen: Bool,
    switchAppOpen: Bool,
    audioSheetOpen: Bool,
    destinationOpen: Bool,
    rosterOpen: Bool
) -> Bool {
    closingDialog || controlsOpen || quickSettingsOpen || switchAppOpen || audioSheetOpen || destinationOpen || rosterOpen
}
