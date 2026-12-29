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

/// Resolves actual stream video dimensions, falling back to the view size when
/// frame metadata has not arrived yet.
func resolvedDesktopVideoDimensions(
    state: DesktopOverlayState,
    viewWidth: Double,
    viewHeight: Double
) -> (width: Double, height: Double) {
    if state.videoWidth > 0, state.videoHeight > 0 {
        return (Double(state.videoWidth), Double(state.videoHeight))
    }
    return (viewWidth, viewHeight)
}

func makeProtocol7TouchContacts(
    from fingers: [Finger],
    activeIds: inout Set<UInt32>,
    activePositions: inout [UInt32: (xNorm: UInt16, yNorm: UInt16)],
    size: CGSize,
    videoWidth: Double,
    videoHeight: Double,
    viewport: ViewportCoordinateMapper
) -> [Protocol7Wire.TouchContact] {
    let viewW = Double(max(size.width, 1))
    let viewH = Double(max(size.height, 1))
    let geom = TouchViewportGeometry(viewWidth: viewW, viewHeight: viewH, videoWidth: videoWidth, videoHeight: videoHeight)
    var contacts: [Protocol7Wire.TouchContact] = []
    var currentIds: Set<UInt32> = []
    for finger in fingers.prefix(ScreenMouseTouchEngine.maxSlots) {
        let pid = UInt32(clamping: finger.id)
        currentIds.insert(pid)
        let contact = makeActiveTouchContact(
            finger: finger,
            pointerId: pid,
            wasActive: activeIds.contains(pid),
            geometry: geom,
            viewport: viewport
        )
        activePositions[pid] = (contact.xNorm, contact.yNorm)
        contacts.append(contact)
    }
    for liftedId in activeIds.subtracting(currentIds) where contacts.count < ScreenMouseTouchEngine.maxSlots {
        let last = activePositions.removeValue(forKey: liftedId) ?? (0, 0)
        contacts.append(Protocol7Wire.TouchContact(
            pointerId: liftedId,
            eventType: 2,
            rotationDeg: ProtocolConstants.touchRotationUnknown,
            xNorm: last.xNorm,
            yNorm: last.yNorm,
            pressure: 0,
            contactRadius: 0
        ))
    }
    activeIds = currentIds
    return contacts
}

private struct TouchViewportGeometry {
    let viewWidth: Double
    let viewHeight: Double
    let videoWidth: Double
    let videoHeight: Double
}

private func makeActiveTouchContact(
    finger: Finger,
    pointerId: UInt32,
    wasActive: Bool,
    geometry: TouchViewportGeometry,
    viewport: ViewportCoordinateMapper
) -> Protocol7Wire.TouchContact {
    let norm = viewport.screenToVideo(
        screenX: Double(finger.location.x),
        screenY: Double(finger.location.y),
        viewWidth: geometry.viewWidth,
        viewHeight: geometry.viewHeight,
        videoWidth: geometry.videoWidth,
        videoHeight: geometry.videoHeight
    )
    let xNorm = UInt16(clamping: Int((min(max(norm.x, 0), 1) * 65535.0).rounded()))
    let yNorm = UInt16(clamping: Int((min(max(norm.y, 0), 1) * 65535.0).rounded()))
    let pressure = finger.maxForce > 0
        ? UInt16(clamping: Int((finger.force / finger.maxForce) * 65535.0))
        : UInt16(0xFFFF)
    return Protocol7Wire.TouchContact(
        pointerId: pointerId,
        eventType: wasActive ? 1 : 0,
        rotationDeg: ProtocolConstants.touchRotationUnknown,
        xNorm: xNorm,
        yNorm: yNorm,
        pressure: pressure,
        contactRadius: UInt16(clamping: Int(max(finger.majorRadius, 0)))
    )
}

func makeProtocol7PenEvent(
    from finger: Finger,
    inContact: Bool,
    size: CGSize,
    videoWidth: Double,
    videoHeight: Double,
    viewport: ViewportCoordinateMapper
) -> Protocol7Wire.PenEvent {
    let viewW = Double(max(size.width, 1))
    let viewH = Double(max(size.height, 1))
    let norm = viewport.screenToVideo(
        screenX: Double(finger.location.x),
        screenY: Double(finger.location.y),
        viewWidth: viewW,
        viewHeight: viewH,
        videoWidth: videoWidth,
        videoHeight: videoHeight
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
