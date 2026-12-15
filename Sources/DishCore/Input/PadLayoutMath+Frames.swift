// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

public extension PadLayoutMath {
    /// Computes exact bounding boxes for every control in `(0, 0, width, band ?? height)`.
    static func resolveFrames(
        width: Double,
        height: Double,
        features: PadSkinFeatures = .xbox,
        hasPill: Bool = true
    ) -> [PadControlFrame] {
        let spec = compute(width: width, height: height, features: features)
        let layoutH = spec.bandHeight ?? height
        switch spec.mode {
        case .landscape:
            return landscapeFrames(spec: spec, width: width, height: layoutH, features: features, hasPill: hasPill)
        case .upright:
            return uprightFrames(spec: spec, width: width, height: layoutH, features: features, hasPill: hasPill)
        }
    }

    private static func landscapeFrames(
        spec: PadLayoutSpec,
        width: Double,
        height: Double,
        features: PadSkinFeatures,
        hasPill: Bool
    ) -> [PadControlFrame] {
        var frames: [PadControlFrame] = []
        let topBarH = max(spec.roundButton, spec.shoulderHeight)
        let railTop = spec.verticalPadding + spec.shoulderHeight + spec.rowGap
        let railH = max(1, height - spec.verticalPadding - railTop)
        let leftRailX = spec.horizontalPadding
        let rightRailX = width - spec.horizontalPadding - spec.rail
        frames.append(PadControlFrame(name: "leftTrigger", rect: PadRect(x: leftRailX, y: railTop, width: spec.rail, height: railH)))
        frames.append(PadControlFrame(name: "rightTrigger", rect: PadRect(x: rightRailX, y: railTop, width: spec.rail, height: railH)))

        let midX = leftRailX + spec.rail + spec.outerGap
        let midW = rightRailX - spec.outerGap - midX
        frames += landscapeTopBarFrames(spec: spec, midX: midX, midW: midW, topY: spec.verticalPadding, topBarH: topBarH, hasPill: hasPill)

        let bodyY = spec.verticalPadding + topBarH + spec.rowGap
        let bodyH = height - spec.verticalPadding - bodyY
        frames += landscapeBodyFrames(spec: spec, midX: midX, midW: midW, bodyY: bodyY, bodyH: bodyH, features: features)
        return frames
    }

    private static func landscapeTopBarFrames(
        spec: PadLayoutSpec,
        midX: Double,
        midW: Double,
        topY: Double,
        topBarH: Double,
        hasPill: Bool
    ) -> [PadControlFrame] {
        let shoulderY = topY + (topBarH - spec.shoulderHeight) / 2
        let roundY = topY + (topBarH - spec.roundButton) / 2
        var frames = [
            PadControlFrame(
                name: "leftShoulder",
                rect: PadRect(x: midX, y: shoulderY, width: spec.shoulderWidth, height: spec.shoulderHeight)
            ),
            PadControlFrame(
                name: "rightShoulder",
                rect: PadRect(x: midX + midW - spec.shoulderWidth, y: shoulderY, width: spec.shoulderWidth, height: spec.shoulderHeight)
            )
        ]
        let arrangeX = midX + midW - spec.shoulderWidth - spec.clusterGap - spec.roundButton
        frames.append(PadControlFrame(
            name: "arrange",
            rect: PadRect(x: arrangeX, y: roundY, width: spec.roundButton, height: spec.roundButton)
        ))
        let freeStart = midX + spec.shoulderWidth + spec.clusterGap
        let freeWidth = arrangeX - spec.clusterGap - freeStart
        let pillW = hasPill ? min(max(spec.minPillWidth, freeWidth - spec.roundButton - spec.clusterGap), 220) : 0
        let groupW = spec.roundButton + (hasPill ? spec.clusterGap + pillW : 0)
        let backX = freeStart + max(0, (freeWidth - groupW) / 2)
        frames.append(PadControlFrame(name: "back", rect: PadRect(x: backX, y: roundY, width: spec.roundButton, height: spec.roundButton)))
        if hasPill {
            let pillX = backX + spec.roundButton + spec.clusterGap
            frames.append(PadControlFrame(name: "pill", rect: PadRect(x: pillX, y: roundY, width: pillW, height: spec.roundButton)))
        }
        return frames
    }

    private static func landscapeBodyFrames(
        spec: PadLayoutSpec,
        midX: Double,
        midW: Double,
        bodyY: Double,
        bodyH: Double,
        features: PadSkinFeatures
    ) -> [PadControlFrame] {
        var frames: [PadControlFrame] = []
        let leftClickY = bodyY + (spec.stick - spec.clickStick) / 2
        frames.append(PadControlFrame(name: "leftStick", rect: PadRect(x: midX, y: bodyY, width: spec.stick, height: spec.stick)))
        frames.append(PadControlFrame(
            name: "leftClickStick",
            rect: PadRect(x: midX + spec.stick + spec.clusterGap, y: leftClickY, width: spec.clickStick, height: spec.clickStick)
        ))
        frames.append(PadControlFrame(
            name: "dpad",
            rect: PadRect(x: midX + spec.dpadIndent, y: bodyY + bodyH - spec.dpadSide, width: spec.dpadSide, height: spec.dpadSide)
        ))

        let rightEdge = midX + midW
        frames.append(PadControlFrame(
            name: "faceDiamond",
            rect: PadRect(x: rightEdge - spec.faceDiamondWidth, y: bodyY, width: spec.faceDiamondWidth, height: spec.faceDiamondHeight)
        ))
        let rightStickY = bodyY + bodyH - spec.stick
        let rightClickY = rightStickY + (spec.stick - spec.clickStick) / 2
        let rightStickX = rightEdge - spec.stick
        frames.append(PadControlFrame(
            name: "rightStick",
            rect: PadRect(x: rightStickX, y: rightStickY, width: spec.stick, height: spec.stick)
        ))
        frames.append(PadControlFrame(
            name: "rightClickStick",
            rect: PadRect(
                x: rightStickX - spec.clusterGap - spec.clickStick,
                y: rightClickY,
                width: spec.clickStick,
                height: spec.clickStick
            )
        ))

        let leftEnd = midX + max(spec.stick + spec.clusterGap + spec.clickStick, spec.dpadIndent + spec.dpadSide)
        let rightStart = rightEdge - max(spec.faceDiamondWidth, spec.stick + spec.clusterGap + spec.clickStick)
        let centreMidX = (leftEnd + rightStart) / 2
        frames += landscapeCentreFrames(spec: spec, centreMidX: centreMidX, bodyY: bodyY, bodyH: bodyH, features: features)
        return frames
    }

    private static func landscapeCentreFrames(
        spec: PadLayoutSpec,
        centreMidX: Double,
        bodyY: Double,
        bodyH: Double,
        features: PadSkinFeatures
    ) -> [PadControlFrame] {
        var frames: [PadControlFrame] = []
        var cursorY = bodyY
        if features.hasLightbar {
            frames.append(PadControlFrame(
                name: "lightbar",
                rect: PadRect(x: centreMidX - spec.lightbarWidth / 2, y: cursorY, width: spec.lightbarWidth, height: spec.lightbarHeight)
            ))
            cursorY += spec.lightbarHeight + spec.rowGap
        }
        if features.hasTrackpad {
            frames.append(PadControlFrame(
                name: "trackpad",
                rect: PadRect(x: centreMidX - spec.trackpadWidth / 2, y: cursorY, width: spec.trackpadWidth, height: spec.trackpadHeight)
            ))
            cursorY += spec.trackpadHeight + spec.rowGap
        }
        if features.hasMicMute {
            frames.append(PadControlFrame(
                name: "micMute",
                rect: PadRect(x: centreMidX - spec.micMuteSize / 2, y: cursorY, width: spec.micMuteSize, height: spec.micMuteSize)
            ))
            cursorY += spec.micMuteSize + spec.rowGap
        }
        let buttonsY = max(cursorY, bodyY + (bodyH - spec.roundButton) * 0.5)
        let clampedY = min(buttonsY, bodyY + bodyH - spec.roundButton)
        frames.append(PadControlFrame(
            name: "centerButtons",
            rect: PadRect(
                x: centreMidX - spec.centerButtonsWidth / 2,
                y: clampedY,
                width: spec.centerButtonsWidth,
                height: spec.roundButton
            )
        ))
        return frames
    }

    private static func uprightFrames(
        spec: PadLayoutSpec,
        width: Double,
        height: Double,
        features: PadSkinFeatures,
        hasPill: Bool
    ) -> [PadControlFrame] {
        var frames: [PadControlFrame] = []
        let padX = spec.horizontalPadding
        let innerW = width - padX * 2
        var cursorY = spec.verticalPadding

        frames += uprightTopBarFrames(spec: spec, padX: padX, innerW: innerW, y: cursorY, hasPill: hasPill)
        cursorY += spec.roundButton + spec.rowGap

        frames += uprightShoulderRowFrames(spec: spec, padX: padX, innerW: innerW, y: cursorY)
        cursorY += spec.shoulderHeight + spec.rowGap

        let trackpadStep = uprightTrackpadFrames(spec: spec, width: width, y: cursorY, features: features)
        frames += trackpadStep.frames
        if trackpadStep.height > 0 {
            cursorY += trackpadStep.height + spec.rowGap
        }

        let row3H = max(spec.dpadSide, spec.faceDiamondHeight)
        let remaining = max(
            0,
            height - spec.verticalPadding - cursorY - (row3H + spec.rowGap + spec.stick + spec.rowGap + spec.roundButton)
        )
        cursorY += remaining

        frames += uprightActionRowFrames(spec: spec, padX: padX, innerW: innerW, y: cursorY, rowH: row3H)
        cursorY += row3H + spec.rowGap

        frames += uprightStickRowFrames(spec: spec, padX: padX, innerW: innerW, y: cursorY)
        cursorY += spec.stick + spec.rowGap

        let centerX = (width - spec.centerButtonsWidth) / 2
        frames.append(PadControlFrame(
            name: "centerButtons",
            rect: PadRect(x: centerX, y: cursorY, width: spec.centerButtonsWidth, height: spec.roundButton)
        ))
        return frames
    }

    private static func uprightTopBarFrames(
        spec: PadLayoutSpec,
        padX: Double,
        innerW: Double,
        y: Double,
        hasPill: Bool
    ) -> [PadControlFrame] {
        var frames = [
            PadControlFrame(name: "back", rect: PadRect(x: padX, y: y, width: spec.roundButton, height: spec.roundButton)),
            PadControlFrame(
                name: "arrange",
                rect: PadRect(x: padX + innerW - spec.roundButton, y: y, width: spec.roundButton, height: spec.roundButton)
            )
        ]
        if hasPill {
            let pillX = padX + spec.roundButton + spec.clusterGap
            let pillW = max(spec.minPillWidth, innerW - spec.roundButton * 2 - spec.clusterGap * 2)
            frames.append(PadControlFrame(name: "pill", rect: PadRect(x: pillX, y: y, width: pillW, height: spec.roundButton)))
        }
        return frames
    }

    private static func uprightShoulderRowFrames(spec: PadLayoutSpec, padX: Double, innerW: Double, y: Double) -> [PadControlFrame] {
        let rightEdge = padX + innerW
        return [
            PadControlFrame(name: "leftTrigger", rect: PadRect(x: padX, y: y, width: spec.rail, height: spec.shoulderHeight)),
            PadControlFrame(
                name: "leftShoulder",
                rect: PadRect(x: padX + spec.rail + spec.clusterGap, y: y, width: spec.shoulderWidth, height: spec.shoulderHeight)
            ),
            PadControlFrame(
                name: "rightShoulder",
                rect: PadRect(
                    x: rightEdge - spec.rail - spec.clusterGap - spec.shoulderWidth,
                    y: y,
                    width: spec.shoulderWidth,
                    height: spec.shoulderHeight
                )
            ),
            PadControlFrame(
                name: "rightTrigger",
                rect: PadRect(x: rightEdge - spec.rail, y: y, width: spec.rail, height: spec.shoulderHeight)
            )
        ]
    }

    private static func uprightTrackpadFrames(
        spec: PadLayoutSpec,
        width: Double,
        y: Double,
        features: PadSkinFeatures
    ) -> (frames: [PadControlFrame], height: Double) {
        guard features.hasTrackpad || features.hasLightbar || features.hasMicMute else { return ([], 0) }
        let mainW = features.hasTrackpad ? spec.trackpadWidth : (features.hasLightbar ? spec.lightbarWidth : 0)
        let totalW = mainW + (features.hasMicMute ? (mainW > 0 ? spec.clusterGap : 0) + spec.micMuteSize : 0)
        let startX = (width - totalW) / 2
        let lightbarGap = (features.hasLightbar && features.hasTrackpad) ? max(2, floor(spec.rowGap * 0.5)) : 0
        let stackH = (features.hasLightbar ? spec.lightbarHeight : 0) + lightbarGap + (features.hasTrackpad ? spec.trackpadHeight : 0)
        let rowH = max(stackH, features.hasMicMute ? spec.micMuteSize : 0)
        var frames: [PadControlFrame] = []
        var stackY = y + (rowH - stackH) / 2
        if features.hasLightbar {
            frames.append(PadControlFrame(
                name: "lightbar",
                rect: PadRect(
                    x: startX + (mainW - spec.lightbarWidth) / 2,
                    y: stackY,
                    width: spec.lightbarWidth,
                    height: spec.lightbarHeight
                )
            ))
            stackY += spec.lightbarHeight + lightbarGap
        }
        if features.hasTrackpad {
            frames.append(PadControlFrame(
                name: "trackpad",
                rect: PadRect(x: startX, y: stackY, width: spec.trackpadWidth, height: spec.trackpadHeight)
            ))
        }
        if features.hasMicMute {
            let muteX = startX + mainW + (mainW > 0 ? spec.clusterGap : 0)
            let muteY = y + (rowH - spec.micMuteSize) / 2
            frames.append(PadControlFrame(
                name: "micMute",
                rect: PadRect(x: muteX, y: muteY, width: spec.micMuteSize, height: spec.micMuteSize)
            ))
        }
        return (frames, rowH)
    }

    private static func uprightActionRowFrames(
        spec: PadLayoutSpec,
        padX: Double,
        innerW: Double,
        y: Double,
        rowH: Double
    ) -> [PadControlFrame] {
        let dpadY = y + (rowH - spec.dpadSide) / 2
        let faceY = y + (rowH - spec.faceDiamondHeight) / 2
        return [
            PadControlFrame(name: "dpad", rect: PadRect(x: padX, y: dpadY, width: spec.dpadSide, height: spec.dpadSide)),
            PadControlFrame(
                name: "faceDiamond",
                rect: PadRect(
                    x: padX + innerW - spec.faceDiamondWidth,
                    y: faceY,
                    width: spec.faceDiamondWidth,
                    height: spec.faceDiamondHeight
                )
            )
        ]
    }

    private static func uprightStickRowFrames(spec: PadLayoutSpec, padX: Double, innerW: Double, y: Double) -> [PadControlFrame] {
        let rightEdge = padX + innerW
        let clickY = y + (spec.stick - spec.clickStick) / 2
        let rightStickX = rightEdge - spec.stick
        return [
            PadControlFrame(name: "leftStick", rect: PadRect(x: padX, y: y, width: spec.stick, height: spec.stick)),
            PadControlFrame(
                name: "leftClickStick",
                rect: PadRect(x: padX + spec.stick + spec.clusterGap, y: clickY, width: spec.clickStick, height: spec.clickStick)
            ),
            PadControlFrame(
                name: "rightClickStick",
                rect: PadRect(
                    x: rightStickX - spec.clusterGap - spec.clickStick,
                    y: clickY,
                    width: spec.clickStick,
                    height: spec.clickStick
                )
            ),
            PadControlFrame(name: "rightStick", rect: PadRect(x: rightStickX, y: y, width: spec.stick, height: spec.stick))
        ]
    }
}
