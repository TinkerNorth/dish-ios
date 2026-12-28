// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Pure `Foundation`-only 10-slot touch input reducer over live PC video (`D-108`).
/// Drives:
/// - **Trackpad mode**: ballistic relative cursor motion, tap LMB, double-tap-drag,
///   2-finger tap RMB, 2-finger V+H scroll, pinch zoom/pan via `ViewportCoordinateMapper`,
///   and 3-finger tap overlay summon.
/// - **Direct Touch mode**: direct absolute pointer (`MSG_POINTER_ABS`) OR native
///   multi-touch (`MSG_TOUCH` up to 10 simultaneous fingers).
package struct ScreenMouseTouchEngine: Sendable {
    package static let maxSlots = 10
    package static let tapMaxSlopPx: Double = 14.0
    package static let tapMaxDurationSec: Double = 0.28
    package static let doubleTapWindowSec: Double = 0.30

    package enum Mode: Equatable, Sendable {
        case trackpad
        case directMouse
        case nativeMultiTouch
    }

    package struct TouchPoint: Equatable, Sendable {
        package let id: Int
        package let posX: Double
        package let posY: Double
        package let originX: Double
        package let originY: Double
        package let landedAt: Double
        package let radiusPx: Double

        package init(
            id: Int,
            posX: Double,
            posY: Double,
            originX: Double,
            originY: Double,
            landedAt: Double,
            radiusPx: Double = 10.0
        ) {
            self.id = id
            self.posX = posX
            self.posY = posY
            self.originX = originX
            self.originY = originY
            self.landedAt = landedAt
            self.radiusPx = radiusPx
        }
    }

    package struct TouchLift: Equatable, Sendable {
        package let originX: Double
        package let originY: Double
        package let liftedX: Double
        package let liftedY: Double
        package let heldSec: Double

        package init(originX: Double, originY: Double, liftedX: Double, liftedY: Double, heldSec: Double) {
            self.originX = originX
            self.originY = originY
            self.liftedX = liftedX
            self.liftedY = liftedY
            self.heldSec = heldSec
        }
    }

    package struct Output: Equatable, Sendable {
        package var relDx: Int16 = 0
        package var relDy: Int16 = 0
        package var relButtons: UInt8 = 0
        package var scrollV: Int16 = 0
        package var scrollH: Int16 = 0
        package var sendRel: Bool = false
        package var tapLeftClick: Bool = false
        package var tapRightClick: Bool = false
        package var absX: Float = 0
        package var absY: Float = 0
        package var absButtons: UInt8 = 0
        package var sendAbs: Bool = false
        package var summonOverlay: Bool = false
        package var viewportChanged: Bool = false
    }

    package var mode: Mode
    package var viewport = ViewportCoordinateMapper()
    package var dragLocked = false

    private var lastSingleX: Double = 0
    private var lastSingleY: Double = 0
    private var hasLastSingle = false
    private var lastTwoMidX: Double = 0
    private var lastTwoMidY: Double = 0
    private var lastTwoDist: Double = 0
    private var twoFingerHadMovement = false
    private var twoFingerActive = false
    private var threeFingerCandidate = false
    private var lastTapLiftTime: Double = -10.0
    private var doubleTapDragging = false
    private var residualDx: Double = 0
    private var residualDy: Double = 0

    package init(mode: Mode = .trackpad) {
        self.mode = mode
    }

    package mutating func resetGestures() {
        hasLastSingle = false
        twoFingerActive = false
        twoFingerHadMovement = false
        threeFingerCandidate = false
        doubleTapDragging = false
        residualDx = 0
        residualDy = 0
    }

    package mutating func step(
        fingers: [TouchPoint],
        lifts: [TouchLift],
        timestamp: Double,
        viewWidth: Double,
        viewHeight: Double,
        videoWidth: Double,
        videoHeight: Double
    ) -> Output {
        var out = Output()
        if handleThreeFingerSummon(fingers: fingers, lifts: lifts, into: &out) {
            return out
        }
        switch mode {
        case .trackpad:
            stepTrackpad(
                fingers: fingers,
                lifts: lifts,
                timestamp: timestamp,
                viewWidth: viewWidth,
                viewHeight: viewHeight,
                videoWidth: videoWidth,
                videoHeight: videoHeight,
                into: &out
            )
        case .directMouse:
            stepDirectMouse(
                fingers: fingers,
                lifts: lifts,
                viewWidth: viewWidth,
                viewHeight: viewHeight,
                videoWidth: videoWidth,
                videoHeight: videoHeight,
                into: &out
            )
        case .nativeMultiTouch:
            break
        }
        return out
    }
}

private extension ScreenMouseTouchEngine {
    mutating func handleThreeFingerSummon(
        fingers: [TouchPoint],
        lifts: [TouchLift],
        into out: inout Output
    ) -> Bool {
        if fingers.count >= 3 {
            threeFingerCandidate = true
            hasLastSingle = false
            twoFingerActive = false
            return true
        }
        guard threeFingerCandidate else { return false }
        if fingers.isEmpty {
            threeFingerCandidate = false
            if let lift = lifts.first, isTapLift(lift) {
                out.summonOverlay = true
            }
        }
        return true
    }

    private mutating func stepTrackpad(
        fingers: [TouchPoint],
        lifts: [TouchLift],
        timestamp: Double,
        viewWidth: Double,
        viewHeight: Double,
        videoWidth: Double,
        videoHeight: Double,
        into out: inout Output
    ) {
        if fingers.count >= 2 {
            handleTwoFingerTrackpad(
                first: fingers[0],
                second: fingers[1],
                viewWidth: viewWidth,
                viewHeight: viewHeight,
                videoWidth: videoWidth,
                videoHeight: videoHeight,
                into: &out
            )
            return
        }
        if twoFingerActive {
            if fingers.isEmpty {
                if !twoFingerHadMovement, lifts.contains(where: isTapLift) {
                    out.tapRightClick = true
                }
                twoFingerActive = false
                twoFingerHadMovement = false
            }
            return
        }
        handleSingleFingerTrackpad(fingers: fingers, lifts: lifts, timestamp: timestamp, into: &out)
    }

    private mutating func handleTwoFingerTrackpad(
        first: TouchPoint,
        second: TouchPoint,
        viewWidth: Double,
        viewHeight: Double,
        videoWidth: Double,
        videoHeight: Double,
        into out: inout Output
    ) {
        let midX = (first.posX + second.posX) * 0.5
        let midY = (first.posY + second.posY) * 0.5
        let dist = hypot(second.posX - first.posX, second.posY - first.posY)
        if twoFingerActive {
            applyTwoFingerDelta(
                midX: midX,
                midY: midY,
                dist: dist,
                viewWidth: viewWidth,
                viewHeight: viewHeight,
                videoWidth: videoWidth,
                videoHeight: videoHeight,
                into: &out
            )
        } else {
            twoFingerActive = true
            twoFingerHadMovement = false
            hasLastSingle = false
        }
        lastTwoMidX = midX
        lastTwoMidY = midY
        lastTwoDist = dist
    }

    private mutating func applyTwoFingerDelta(
        midX: Double,
        midY: Double,
        dist: Double,
        viewWidth: Double,
        viewHeight: Double,
        videoWidth: Double,
        videoHeight: Double,
        into out: inout Output
    ) {
        let dMidX = midX - lastTwoMidX
        let dMidY = midY - lastTwoMidY
        let distRatio = lastTwoDist > 12.0 ? (dist / lastTwoDist) : 1.0
        if abs(distRatio - 1.0) > 0.015 {
            twoFingerHadMovement = true
            viewport.applyPinch(
                scaleFactor: distRatio,
                anchorViewX: viewWidth > 0 ? midX / viewWidth : 0.5,
                anchorViewY: viewHeight > 0 ? midY / viewHeight : 0.5,
                viewWidth: viewWidth,
                viewHeight: viewHeight,
                videoWidth: videoWidth,
                videoHeight: videoHeight
            )
            out.viewportChanged = true
        } else if hypot(dMidX, dMidY) > 1.5 {
            twoFingerHadMovement = true
            if viewport.isZoomed {
                viewport.panBy(
                    deltaScreenX: dMidX,
                    deltaScreenY: dMidY,
                    viewWidth: viewWidth,
                    viewHeight: viewHeight,
                    videoWidth: videoWidth,
                    videoHeight: videoHeight
                )
                out.viewportChanged = true
            } else {
                out.scrollV = Int16(clamping: Int(dMidY * 6.0))
                out.scrollH = Int16(clamping: Int(dMidX * 6.0))
                out.sendRel = out.scrollV != 0 || out.scrollH != 0
            }
        }
    }

    private mutating func handleSingleFingerTrackpad(
        fingers: [TouchPoint],
        lifts: [TouchLift],
        timestamp: Double,
        into out: inout Output
    ) {
        if let lead = fingers.first {
            if !hasLastSingle {
                if (timestamp - lastTapLiftTime) <= Self.doubleTapWindowSec {
                    doubleTapDragging = true
                }
                lastSingleX = lead.posX
                lastSingleY = lead.posY
                hasLastSingle = true
                return
            }
            let rawDx = lead.posX - lastSingleX
            let rawDy = lead.posY - lastSingleY
            lastSingleX = lead.posX
            lastSingleY = lead.posY
            let gain = ballisticGain(speedPx: hypot(rawDx, rawDy))
            residualDx += rawDx * gain
            residualDy += rawDy * gain
            let stepX = Int16(clamping: Int(residualDx.rounded(.towardZero)))
            let stepY = Int16(clamping: Int(residualDy.rounded(.towardZero)))
            residualDx -= Double(stepX)
            residualDy -= Double(stepY)
            if stepX != 0 || stepY != 0 {
                out.relDx = stepX
                out.relDy = stepY
                out.relButtons = (doubleTapDragging || dragLocked) ? 0x01 : 0x00
                out.sendRel = true
            }
            return
        }
        hasLastSingle = false
        if doubleTapDragging {
            doubleTapDragging = false
            out.relButtons = dragLocked ? 0x01 : 0x00
            out.sendRel = true
            return
        }
        if let lift = lifts.first, isTapLift(lift) {
            lastTapLiftTime = timestamp
            out.tapLeftClick = true
        }
    }

    private mutating func stepDirectMouse(
        fingers: [TouchPoint],
        lifts: [TouchLift],
        viewWidth: Double,
        viewHeight: Double,
        videoWidth: Double,
        videoHeight: Double,
        into out: inout Output
    ) {
        if fingers.count >= 2 {
            handleTwoFingerTrackpad(
                first: fingers[0],
                second: fingers[1],
                viewWidth: viewWidth,
                viewHeight: viewHeight,
                videoWidth: videoWidth,
                videoHeight: videoHeight,
                into: &out
            )
            return
        }
        twoFingerActive = false
        if let lead = fingers.first {
            let norm = viewport.screenToVideo(
                screenX: lead.posX,
                screenY: lead.posY,
                viewWidth: viewWidth,
                viewHeight: viewHeight,
                videoWidth: videoWidth,
                videoHeight: videoHeight
            )
            out.absX = Float(norm.x)
            out.absY = Float(norm.y)
            out.absButtons = 0x01
            out.sendAbs = true
        } else if let lift = lifts.first {
            let norm = viewport.screenToVideo(
                screenX: lift.liftedX,
                screenY: lift.liftedY,
                viewWidth: viewWidth,
                viewHeight: viewHeight,
                videoWidth: videoWidth,
                videoHeight: videoHeight
            )
            out.absX = Float(norm.x)
            out.absY = Float(norm.y)
            out.absButtons = dragLocked ? 0x01 : 0x00
            out.sendAbs = true
        }
    }

    /// Subtle ballistic cursor curve: 1.0x precision below 2 px/frame, smoothly scaling up to 2.6x on flicks.
    private func ballisticGain(speedPx: Double) -> Double {
        if speedPx <= 2.0 {
            return 1.0
        }
        return min(1.0 + (speedPx - 2.0) * 0.08, 2.6)
    }

    private func isTapLift(_ lift: TouchLift) -> Bool {
        let travel = hypot(lift.liftedX - lift.originX, lift.liftedY - lift.originY)
        return travel <= Self.tapMaxSlopPx && lift.heldSec <= Self.tapMaxDurationSec
    }
}
