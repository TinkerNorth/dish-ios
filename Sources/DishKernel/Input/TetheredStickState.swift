// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Pure `Foundation`-only tethered floating thumbstick state (`D-108`).
/// On initial touchdown, sets the virtual anchor to the finger's exact landing
/// point (zero jump!). Dragging past `radius` smoothly pulls the anchor along
/// (`tethered`) while reporting normalized `[-1, 1]` stick axes and discrete
/// haptic boundary transitions (deadzone exit, rim contact).
package struct TetheredStickState: Equatable, Sendable {
    package static let defaultDeadzone: Double = 0.08
    package static let defaultRimThreshold: Double = 0.96

    package private(set) var active: Bool = false
    package private(set) var floating: Bool
    package private(set) var radius: Double
    package private(set) var centerX: Double = 0
    package private(set) var centerY: Double = 0
    package private(set) var thumbX: Double = 0
    package private(set) var thumbY: Double = 0
    package private(set) var axisX: Double = 0
    package private(set) var axisY: Double = 0
    package private(set) var outsideDeadzone: Bool = false
    package private(set) var atRim: Bool = false

    package struct StepResult: Equatable, Sendable {
        package let axisX: Double
        package let axisY: Double
        package let centerX: Double
        package let centerY: Double
        package let thumbX: Double
        package let thumbY: Double
        package let crossedDeadzoneOut: Bool
        package let hitRim: Bool
    }

    package init(floating: Bool = true, radius: Double = 60.0) {
        self.floating = floating
        self.radius = max(radius, 1.0)
    }

    package mutating func configure(floating: Bool, radius: Double) {
        self.floating = floating
        self.radius = max(radius, 1.0)
    }

    /// Starts a touch at `(posX, posY)` inside bounds of size `(boundsW, boundsH)`.
    /// In `.floating` mode, anchors directly under the finger -> exact `(0, 0)` axis!
    @discardableResult
    package mutating func begin(
        posX: Double,
        posY: Double,
        boundsW: Double,
        boundsH: Double
    ) -> StepResult {
        active = true
        outsideDeadzone = false
        atRim = false
        if floating {
            centerX = posX
            centerY = posY
            thumbX = posX
            thumbY = posY
            axisX = 0
            axisY = 0
            return StepResult(
                axisX: 0,
                axisY: 0,
                centerX: centerX,
                centerY: centerY,
                thumbX: thumbX,
                thumbY: thumbY,
                crossedDeadzoneOut: false,
                hitRim: false
            )
        }
        centerX = boundsW * 0.5
        centerY = boundsH * 0.5
        return move(posX: posX, posY: posY, boundsW: boundsW, boundsH: boundsH)
    }

    /// Moves the finger to `(posX, posY)`. Pulls the anchor in `.floating` mode
    /// if the finger drags past `radius`, keeping the anchor inside `[radius, bounds - radius]`.
    @discardableResult
    package mutating func move(
        posX: Double,
        posY: Double,
        boundsW: Double,
        boundsH: Double
    ) -> StepResult {
        guard active else {
            return begin(posX: posX, posY: posY, boundsW: boundsW, boundsH: boundsH)
        }
        pullTetherIfNeeded(posX: posX, posY: posY, boundsW: boundsW, boundsH: boundsH)
        let dx = posX - centerX
        let dy = posY - centerY
        let dist = hypot(dx, dy)
        let normMag = min(dist / radius, 1.0)
        if dist > 1e-6 {
            let nx = dx / dist
            let ny = dy / dist
            let clamped = min(dist, radius)
            thumbX = centerX + nx * clamped
            thumbY = centerY + ny * clamped
            axisX = nx * normMag
            axisY = ny * normMag
        } else {
            thumbX = centerX
            thumbY = centerY
            axisX = 0
            axisY = 0
        }
        let wasOutside = outsideDeadzone
        let wasAtRim = atRim
        outsideDeadzone = normMag >= Self.defaultDeadzone
        atRim = normMag >= Self.defaultRimThreshold
        return StepResult(
            axisX: axisX,
            axisY: axisY,
            centerX: centerX,
            centerY: centerY,
            thumbX: thumbX,
            thumbY: thumbY,
            crossedDeadzoneOut: !wasOutside && outsideDeadzone,
            hitRim: !wasAtRim && atRim
        )
    }

    private mutating func pullTetherIfNeeded(posX: Double, posY: Double, boundsW: Double, boundsH: Double) {
        guard floating else { return }
        let dx = posX - centerX
        let dy = posY - centerY
        let dist = hypot(dx, dy)
        guard dist > radius, dist > 1e-6 else { return }
        let excess = dist - radius
        let minX = min(radius, boundsW * 0.5)
        let maxX = max(minX, boundsW - minX)
        let minY = min(radius, boundsH * 0.5)
        let maxY = max(minY, boundsH - minY)
        centerX = min(max(centerX + (dx / dist) * excess, minX), maxX)
        centerY = min(max(centerY + (dy / dist) * excess, minY), maxY)
    }

    /// Resets the stick back to neutral center on finger lift or cancel.
    @discardableResult
    package mutating func end(boundsW: Double, boundsH: Double) -> StepResult {
        active = false
        outsideDeadzone = false
        atRim = false
        centerX = boundsW * 0.5
        centerY = boundsH * 0.5
        thumbX = centerX
        thumbY = centerY
        axisX = 0
        axisY = 0
        return StepResult(
            axisX: 0,
            axisY: 0,
            centerX: centerX,
            centerY: centerY,
            thumbX: thumbX,
            thumbY: thumbY,
            crossedDeadzoneOut: false,
            hitRim: false
        )
    }
}
