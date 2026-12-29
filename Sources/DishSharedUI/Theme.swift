// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// The palette, backed directly by generated `DishTokens.DishColor` (D-2, D-60,
/// D-73, D-76, D-105..D-109). Every colour resolves dynamically with Dark/Light
/// appearance and Increase Contrast.
package enum DishTheme {
    package static let background = DishColor.background
    package static let surface = DishColor.surface
    package static let surfaceDim = DishColor.surfaceDim
    package static let surfaceFloating = DishColor.surfaceFloating
    package static let floatingShadow = DishTokens.DishShadow.floating
    package static let primary = DishColor.primary
    package static let primaryDark = DishColor.primaryStrong
    package static let onPrimary = DishColor.onPrimary
    package static let onSurface = DishColor.onSurface
    package static let muted = DishColor.muted
    package static let mutedStrong = DishColor.mutedStrong
    package static let disabled = DishColor.disabled
    package static let disabledFill = DishColor.disabledFill
    package static let outline = DishColor.outline
    package static let outlineStrong = DishColor.outlineStrong
    package static let success = DishColor.success
    package static let error = DishColor.error
    package static let warning = DishColor.warning
    package static let cardStroke = DishColor.outlineSubtle

    package static let brandGlyph = DishColor.brandGlyph
    package static let errorDim = DishColor.errorFill
    package static let successFill = DishColor.successFill
    package static let primaryFill = DishColor.primaryFill
    package static let onPrimaryFill = DishColor.onPrimaryFill
    package static let warningFill = DishColor.warningFill
    package static let dimBackground = DishColor.dimBackground
    package static let dimText = DishColor.dimText
    package static let pulse = DishColor.pulse
    package static let dimCard = DishColor.dimCard
    package static let pictureGround = DishColor.pictureGround
    package static let scrim = DishColor.scrim
    package static let overlayScrim = DishColor.playOverlayScrim
    package static let telemetryHudScrim = DishColor.telemetryHudScrim
    package static let telemetryHudBorder = DishColor.telemetryHudBorder
    package static let telemetryHudText = DishColor.telemetryHudText
    package static let telemetryHudMuted = DishColor.telemetryHudMuted
    package static let summonHandle = DishColor.playSummonHandle
    package static let artScrim = DishColor.artScrim
    package static let artTopScrim = DishColor.artTopScrim
    package static let artOnScrim = DishColor.artOnScrim
    package static let padArrangeScrim = DishColor.padArrangeScrim
    package static let touchCursorReticle = DishColor.touchCursorReticle
    package static let padOverlayFill = DishColor.padOverlayFill
    package static let padOverlayStroke = DishColor.padOverlayStroke
    package static let padOverlayHalo = DishColor.padOverlayHalo
    package static let padOverlayActiveFill = DishColor.padOverlayActiveFill
    package static let qrQuietZone = DishColor.qrQuietZone
    package static let playPillSurface = DishPlayPillColors.surface
    package static let playPillText = DishPlayPillColors.text
    package static let playPillMuted = DishPlayPillColors.muted
    package static let playPillSuccess = DishPlayPillColors.success
    package static let playPillDisabled = DishPlayPillColors.disabled
    package static let playPillKeySurface = DishPlayPillColors.keySurface
    package static let playPillBorder = DishPlayPillColors.border

    package static let padGreen = DishColor.padFaceGreen
    package static let padRed = DishColor.padFaceRed
    package static let padBlue = DishColor.padFaceBlue
    package static let padYellow = DishColor.padFaceYellow
    package static let padPink = DishColor.padFacePink
    package static let padThumb = DishColor.padThumb
    package static let padGlow = DishColor.padGlow
    package static let pressWash = DishColor.pressWash

    /// Returns one of the 8 dark-cinema fallback art gradient stop pairs (`DishFallbackPalette.stops`).
    package static func fallbackStop(for index: Int) -> DishFallbackStop {
        let stops = DishFallbackPalette.stops
        return stops[index & 7]
    }
}

/// How a control moves under the finger (D-76: `.snappy` press, `.smooth` transition).
package enum DishMotion {
    package static let pressIn: Animation = DishTokens.DishMotion.press
    package static let pressOut: Animation = DishTokens.DishMotion.transition
    package static let pressScale: CGFloat = DishTokens.DishMotion.pressScale
    package static let trackpadTapWindow: TimeInterval = 0.2
}

/// State & superimposed control opacities (`DishTokens.DishMotion`).
package enum DishOpacity {
    package static let disabled = DishTokens.DishMotion.disabledOpacity
    package static let touchOverlayDefault = DishTokens.DishMotion.touchOverlayDefaultOpacity
    package static let touchOverlayActive = DishTokens.DishMotion.touchOverlayActiveOpacity
    package static let touchPillIdle = DishTokens.DishMotion.touchPillIdleOpacity
}

/// The SF Symbols the setup and play chrome draw on their own.
package enum DishSymbol {
    package static let disclosure = "chevron.forward"
    package static let back = "chevron.backward"
    package static let wifi = "wifi"
    package static let external = "arrow.up.right"
    package static let phone = "iphone"
    package static let pc = "desktopcomputer"
    package static let linkArrow = "arrow.down"
    package static let routeArrow = "arrow.right"
    package static let link = "link"
    package static let statusCross = "xmark.circle.fill"
    package static let add = "plus"
    package static let rescan = "arrow.clockwise"
    package static let diagnostics = "waveform.path.ecg"
    package static let close = "xmark"
    package static let warning = "exclamationmark.triangle.fill"
    package static let error = "exclamationmark.circle.fill"
    package static let info = "info.circle"
    package static let edit = "pencil"
    package static let arrange = "slider.horizontal.3"
    package static let mouse = "computermouse.fill"
    package static let micMute = "mic.slash"
    package static let check = "checkmark.circle.fill"
    package static let skin = "gamecontroller.fill"
    package static let appPlaynite = "square.grid.3x2.fill"
    package static let appGeneric = "app"
    package static let allApps = "circle.grid.3x3.fill"
    package static let stop = "stop.fill"
    package static let soundIdle = "speaker.fill"
    package static let soundActive = "speaker.wave.2.fill"
    package static let soundOff = "speaker.slash.fill"
    package static let picture = "tv"
    package static let resume = "play.fill"
    package static let leaveStream = "rectangle.portrait.and.arrow.right"
    package static let telemetry = "gauge.with.dots.needle.33percent"
    package static let controls = "gamecontroller"
    package static let closeApp = "xmark.app.fill"
    package static let desktopMode = "cursorarrow.click.2"
    package static let keyboard = "keyboard"
    package static let quality = "slider.horizontal.below.rectangle"
    package static let switchApp = "rectangle.stack"
    package static let wake = "power"
    package static let sleep = "moon.fill"
    package static let library = "square.grid.2x2"
    package static let sort = "arrow.up.arrow.down"
    package static let audioStream = "waveform"
    package static let moveScreen = "airplayvideo"
    package static let viewers = "person.2.fill"
    package static let directTouch = "hand.point.up.left.fill"
    package static let hybridControls = "rectangle.split.2x1.fill"
    package static let heart = "heart.fill"
}

/// The images the views draw from the package's asset catalog.
package enum DishImage {
    package static let mark = Image("DishMark", bundle: .module)
    package static let adapter = Image("LightningAdapter", bundle: .module)
    package static let appBigPicture = Image("AppBigPicture", bundle: .module)
}

/// The type scale, every name a Dynamic Type style backed by `DishTokens.DishFont`.
package enum DishFont {
    package static let largeTitle = DishTokens.DishFont.display
    package static let title = DishTokens.DishFont.title
    package static let body = DishTokens.DishFont.body
    package static let headline = DishTokens.DishFont.heading
    package static let subheadline = DishTokens.DishFont.subheadline
    package static let detail = DishTokens.DishFont.detail
    package static let fix = Font.footnote.weight(.semibold)
    package static let caption = DishTokens.DishFont.caption
    package static let mono = DishTokens.DishFont.mono
    package static let monoDetail = DishTokens.DishFont.monoDetail
    package static let numeric = DishTokens.DishFont.numeric
    package static let feature = Font.title2
    package static let columnTitle = Font.footnote.weight(.semibold)
    package static let eyebrow = DishTokens.DishFont.eyebrow
    package static let padLabel = Font.system(.headline, design: .monospaced).weight(.bold)
    package static let padFace = Font.title2.bold()
    package static let padSmall = Font.system(.subheadline, design: .monospaced).weight(.semibold)
    package static let dimClock = Font.system(.largeTitle, design: .monospaced).weight(.light)
    package static let pinDigit = Font.system(.title, design: .monospaced).weight(.semibold)
    package static let clientPin = Font.system(.largeTitle, design: .monospaced).weight(.bold)
}

/// The measures. Every size a kit component sets is one of these names.
package enum DishSize {
    package static let rowGlyph: CGFloat = DishTokens.DishSize.glyphXl
    package static let rowGlyphCorner: CGFloat = DishTokens.DishRadius.tile
    package static let rowGlyphSymbol: CGFloat = DishTokens.DishSize.glyphMd
    package static let sessionButton: CGFloat = DishTokens.DishSize.target
    package static let sessionButtonSymbol: CGFloat = DishTokens.DishSize.glyphSm
    package static let statusDot: CGFloat = DishTokens.DishSize.statusDot
    package static let ringStroke: CGFloat = 1.5
    package static let statusMarkGlyph: CGFloat = 12
    package static let capabilityGlyph: CGFloat = 15
    package static let welcomeMark: CGFloat = 112
    package static let featureSymbol: CGFloat = 32
    package static let carryMark: CGFloat = 16
    package static let primerTile: CGFloat = 64
    package static let adapterArt: CGFloat = 48
    package static let eyebrowTracking: CGFloat = DishTokens.DishFont.eyebrowTracking
    package static let codeCorner: CGFloat = DishTokens.DishRadius.tile
    package static let padStick: CGFloat = 128
    package static let padStickThumb: CGFloat = 60
    package static let padClickStick: CGFloat = 90
    package static let padClickStickThumb: CGFloat = 42
    package static let padFace: CGFloat = 52
    package static let padRound: CGFloat = DishTokens.DishSize.target
    package static let padTrackpadWidth: CGFloat = 200
    package static let padTrackpadHeight: CGFloat = 100
    package static let trackpadTapSlop: CGFloat = 12
    package static let padDpadKey: CGFloat = DishTokens.DishSize.target
    package static let padCorner: CGFloat = 12
    package static let dpadDiagonal: CGFloat = 0.3
    package static let padRail: CGFloat = DishTokens.DishSize.target
    package static let padShoulderWidth: CGFloat = 112
    package static let padShoulderHeight: CGFloat = 36
    package static let padStroke: CGFloat = 1.5
    package static let padHeldStroke: CGFloat = 2.5
    package static let padOverlayHaloStroke: CGFloat = 3
    package static let padGlow: CGFloat = 12
    package static let lightbarWidth: CGFloat = 80
    package static let lightbarHeight: CGFloat = 4
    package static let micMuteSize: CGFloat = 28
    package static let mouseColumn: CGFloat = 180
    package static let mouseCorner: CGFloat = 28
    package static let pointerRing: CGFloat = 40
    package static let dimCardCorner: CGFloat = 20
    package static let dimCardMaxWidth: CGFloat = 440
    package static let pinCell: CGFloat = 56
    package static let pinCellCorner: CGFloat = 12
    package static let clientPinTracking: CGFloat = 4
    package static let cardCorner: CGFloat = DishTokens.DishRadius.card
    package static let tileCorner: CGFloat = DishTokens.DishRadius.tile
    package static let cardHairline: CGFloat = 0.5
    package static let contrastStroke: CGFloat = 1
    package static let cardActionHeight: CGFloat = DishTokens.DishSize.target
    package static let cardBatteryColumn: CGFloat = 68
    package static let slotMeterHeight: CGFloat = 6
    package static let slotMeterCorner: CGFloat = DishTokens.DishRadius.bar
    package static let iPadHomeColumn: CGFloat = 360
    package static let iPadSplitColumnMax: CGFloat = 440
    package static let cardMinWidth: CGFloat = DishTokens.DishLayout.cardMinWidth
    package static let contentMaxReading: CGFloat = DishTokens.DishLayout.contentMaxReading
    package static let contentMaxGrid: CGFloat = DishTokens.DishLayout.contentMaxGrid
    package static let sheetMaxWidth: CGFloat = DishTokens.DishLayout.sheetMaxWidth
    package static let sessionMultiMaxHeightCompact: CGFloat = 110
    package static let sessionMultiMaxHeight: CGFloat = 240
    package static let bannerCorner: CGFloat = DishTokens.DishRadius.tile
    package static let floatingCorner: CGFloat = DishTokens.DishRadius.floating
    package static let floatingBarMaxWidth: CGFloat = DishTokens.DishLayout.floatingBarMaxWidth
    package static let selectionCorner: CGFloat = 12
    package static let selectionStroke: CGFloat = 1.5
    package static let chipCorner: CGFloat = DishTokens.DishRadius.chip
    package static let padStickRegular: CGFloat = 200
    package static let padStickThumbRegular: CGFloat = 92
    package static let padClickStickRegular: CGFloat = 140
    package static let padClickStickThumbRegular: CGFloat = 64
    package static let padFaceRegular: CGFloat = 76
    package static let padDpadKeyRegular: CGFloat = 64
    package static let padRailRegular: CGFloat = 64
    package static let padTrackpadWidthRegular: CGFloat = 300
    package static let padTrackpadHeightRegular: CGFloat = 150
    package static let padUprightHeight: CGFloat = 440
    package static let setupColumn: CGFloat = DishTokens.DishLayout.setupColumn
    package static let appTileHeight: CGFloat = 54
    package static let appTileGlyph: CGFloat = 22
    package static let appTileBarWidth: CGFloat = 16
    package static let appTileBarHeight: CGFloat = 3
    package static let appRowBarWidth: CGFloat = 3
    package static let appRowBarHeight: CGFloat = 16
    package static let soundActiveStroke: CGFloat = 2
    package static let overlayScrimHeight: CGFloat = 96
    package static let summonHandleWidth: CGFloat = 36
    package static let summonHandleHeight: CGFloat = 4
    package static let telemetryHudOverlayOffset: CGFloat = 52
    package static let posterCardMinWidth: CGFloat = DishTokens.DishLayout.posterCardMinWidth
    package static let quickPillHeight: CGFloat = 36
    package static let mouseDockWidth: CGFloat = 52
}

/// The spacing scale, backed directly by `DishTokens.DishSpace`.
package enum DishSpace {
    package static let s1: CGFloat = DishTokens.DishSpace.s1
    package static let s2: CGFloat = DishTokens.DishSpace.s2
    package static let s3: CGFloat = DishTokens.DishSpace.s3
    package static let s4: CGFloat = DishTokens.DishSpace.s4
    package static let s5: CGFloat = DishTokens.DishSpace.s5
    package static let s6: CGFloat = DishTokens.DishSpace.s6
    package static let s8: CGFloat = DishTokens.DishSpace.s8
    package static let s12: CGFloat = DishTokens.DishSpace.s12
    package static let page: CGFloat = DishTokens.DishSpace.pageInset
    #if os(tvOS)
    package static let pageMedium: CGFloat = DishTokens.DishSpace.pageInset
    #else
    package static let pageMedium: CGFloat = DishTokens.DishSpace.pageInsetMedium
    #endif
    package static let cardInset: CGFloat = DishTokens.DishSpace.cardInset
    package static let cardGap: CGFloat = DishTokens.DishSpace.cardGap
}
