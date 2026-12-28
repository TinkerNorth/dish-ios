// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// The palette, backed directly by generated `DishTokens.DishColor` (D-2, D-60,
/// D-73, D-76). Every colour resolves dynamically with Dark/Light appearance
/// and Increase Contrast (`muted`, `outlineSubtle` / `cardStroke`).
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

    /// The brand glyphs' fill, from the brand book rather than the UI accent.
    package static let brandGlyph = DishColor.brandGlyph
    /// The tile behind a warning glyph and persistent error banners.
    package static let errorDim = DishColor.errorFill
    /// A BEST or FASTEST chip's ground under its `success` word.
    package static let successFill = DishColor.successFill
    /// Tonal action fill and active selection wash.
    package static let primaryFill = DishColor.primaryFill
    /// Tonal action label ink (holds 4.5:1 across dark and light).
    package static let onPrimaryFill = DishColor.onPrimaryFill
    /// Warning fill for callouts, banners and ADAPTER chips.
    package static let warningFill = DishColor.warningFill
    /// The low-power dim: true black (`#000000`) in either appearance (D-73).
    package static let dimBackground = DishColor.dimBackground
    /// Warm OLED dim foreground (`#8F8A80`, B <= R && B <= G, 6.12:1 on black, D-73).
    package static let dimText = DishColor.dimText
    /// Support Dish heart (`#FF6FB5` dark, `#B83B77` light, D-2).
    package static let pulse = DishColor.pulse
    /// The dim's session card ground, a shade off black.
    package static let dimCard = DishColor.dimCard
    /// Pure black ground behind a PC's fitted picture in every theme (D-91).
    package static let pictureGround = DishColor.pictureGround
    /// Modal scrim behind ApplyOverlay and play link-loss guard.
    package static let scrim = DishColor.scrim
    /// D-96 top & bottom command overlay gradient scrim over live PC video.
    package static let overlayScrim = Color.black.opacity(0.68)
    /// D-96 opt-in Live Telemetry HUD badge background (`rgba(6, 8, 24, 0.74)`).
    package static let telemetryHudFill = Color(red: 6.0 / 255.0, green: 8.0 / 255.0, blue: 24.0 / 255.0, opacity: 0.74)
    /// D-96 top-center summon handle over active touch layers (`28%` white).
    package static let summonHandle = Color.white.opacity(0.28)
    /// D-104 artwork bottom legibility scrim (`#060818` at `80%` alpha in dark and light).
    package static let artScrim = DishColor.artScrim
    /// D-104 invariant light ink drawn over `artScrim` (`#E6ECFF`, >= 4.5:1 over white art).
    package static let artOnScrim = DishColor.artOnScrim

    /// The on-screen gamepad's face buttons (play screens are always dark).
    package static let padGreen = DishColor.padFaceGreen
    package static let padRed = DishColor.padFaceRed
    package static let padBlue = DishColor.padFaceBlue
    package static let padYellow = DishColor.padFaceYellow
    package static let padPink = DishColor.padFacePink
    /// A stick's thumb over its base.
    package static let padThumb = DishColor.padThumb
    /// The glow around a held control and the pointer's trail on the mouse.
    package static let padGlow = DishColor.padGlow
    /// The wash laid over a control's surface while the finger is down.
    package static let pressWash = DishColor.pressWash
}

/// How a control moves under the finger (D-76: `.snappy` press, `.smooth` transition).
package enum DishMotion {
    package static let pressIn: Animation = DishTokens.DishMotion.press
    package static let pressOut: Animation = DishTokens.DishMotion.transition
    package static let pressScale: CGFloat = DishTokens.DishMotion.pressScale
    package static let trackpadTapWindow: TimeInterval = 0.2
}

/// The one opacity a state sets.
package enum DishOpacity {
    package static let disabled = DishTokens.DishMotion.disabledOpacity
}

/// The SF Symbols the setup chrome draws on its own; a row's glyph comes
/// from its mapper.
package enum DishSymbol {
    /// The trailing chevron of a row that moves on.
    package static let disclosure = "chevron.forward"
    /// The toolbar's Back.
    package static let back = "chevron.backward"
    /// Between the phone and the PC over the Local Network primer.
    package static let wifi = "wifi"
    /// A link that leaves Dish.
    package static let external = "arrow.up.right"
    /// The phone over the Local Network primer.
    package static let phone = "iphone"
    /// The PC over the Local Network primer.
    package static let pc = "desktopcomputer"
    /// From the pad down to the PC on the review card.
    package static let linkArrow = "arrow.down"
    /// Route arrow between controller and destination on a binding card.
    package static let routeArrow = "arrow.right"
    /// Binding glyph for empty binding cards and bind actions.
    package static let link = "link"
    /// Error status mark cross glyph on cards.
    package static let statusCross = "xmark.circle.fill"
    /// Add a PC by address.
    package static let add = "plus"
    /// Scan beside the Connections list on an iPad.
    package static let rescan = "arrow.clockwise"
    /// Settings › Setup & help › Diagnostics.
    package static let diagnostics = "waveform.path.ecg"
    /// The X that closes the pair sheet.
    package static let close = "xmark"
    /// A warning glyph on banners and callouts.
    package static let warning = "exclamationmark.triangle.fill"
    /// A critical error glyph on banners and blockers.
    package static let error = "exclamationmark.circle.fill"
    /// An informational glyph on inline callouts.
    package static let info = "info.circle"
    /// Rename a controller or device.
    package static let edit = "pencil"
    /// Arrange the on-screen gamepad's controls.
    package static let arrange = "slider.horizontal.3"
    /// Open mouse control.
    package static let mouse = "computermouse.fill"
    /// DualSense mic-mute button on the on-screen pad.
    package static let micMute = "mic.slash"
    /// A confirmation toast's checkmark.
    package static let check = "checkmark.circle.fill"
    /// The skin picker on the on-screen pad.
    package static let skin = "gamecontroller.fill"
    /// Playnite app tile glyph.
    package static let appPlaynite = "square.grid.3x2.fill"
    /// Unknown-kind app tile glyph.
    package static let appGeneric = "app"
    /// Overflow "All apps" tile glyph.
    package static let allApps = "circle.grid.3x3.fill"
    /// Stop picture or sound on a Play card.
    package static let stop = "stop.fill"
    /// Sound here toggle (off), on, and muted/off-everywhere.
    package static let soundIdle = "speaker.fill"
    package static let soundActive = "speaker.wave.2.fill"
    package static let soundOff = "speaker.slash.fill"
    /// Picture display glyph (Show here, No controls).
    package static let picture = "tv"
    /// D-96 Command Overlay Resume button.
    package static let resume = "play.fill"
    /// D-96 Command Overlay Leave stream button.
    package static let leaveStream = "rectangle.portrait.and.arrow.right"
    /// D-96 Command Overlay Telemetry HUD toggle.
    package static let telemetry = "gauge.with.dots.needle.33percent"
    /// D-96 Command Overlay Controls layer picker.
    package static let controls = "gamecontroller"
    /// D-96 Command Overlay Close app / Force close action.
    package static let closeApp = "xmark.app.fill"
    /// D-99 Desktop Mode / virtual cursor toggle glyph.
    package static let desktopMode = "cursorarrow.click.2"
    /// D-99 Soft keyboard accessory toggle glyph.
    package static let keyboard = "keyboard"
    /// D-101 Stream Quick Settings glyph.
    package static let quality = "slider.horizontal.below.rectangle"
    /// D-99 Switch app strip glyph.
    package static let switchApp = "rectangle.stack"
    /// D-101 Wake-on-LAN action glyph.
    package static let wake = "power"
    /// D-101 Put PC to sleep action glyph.
    package static let sleep = "moon.fill"
    /// D-104 Game Library grid & filter glyph.
    package static let library = "square.grid.2x2"
    /// D-104 Library sort picker glyph.
    package static let sort = "arrow.up.arrow.down"
}

/// The images the views draw from the package's asset catalog.
package enum DishImage {
    /// The app mark, version B: the dish tilted 28 degrees.
    package static let mark = Image("DishMark", bundle: .module)
    /// Apple's Lightning to USB Camera Adapter, drawn as a template in the
    /// accent: the Lightning plug, the body with its USB port and its power
    /// port, and the controller's USB plug coming in.
    package static let adapter = Image("LightningAdapter", bundle: .module)
    /// Dish's own template glyph for Steam Big Picture (a gamepad on a screen).
    package static let appBigPicture = Image("AppBigPicture", bundle: .module)
}

/// The type scale, every name a Dynamic Type style so the words grow with
/// the person's setting. SF Pro for prose, SF Mono for a PC's name, an
/// address, a rate or a latency, as the boards draw them.
package enum DishFont {
    /// A cover's headline and a tab's own large title.
    package static let largeTitle = DishTokens.DishFont.display
    /// A notice's top heading on the licenses page, and Support Dish's name
    /// under its heart.
    package static let title = DishTokens.DishFont.title
    /// A row's name.
    package static let body = DishTokens.DishFont.body
    /// A row's name with weight, a feature's name on the welcome.
    package static let headline = DishTokens.DishFont.heading
    /// A card fact value and secondary control label.
    package static let subheadline = DishTokens.DishFont.subheadline
    /// A row's second line.
    package static let detail = DishTokens.DishFont.detail
    /// An inline fix action button on a card.
    package static let fix = Font.footnote.weight(.semibold)
    /// A hint under a list.
    package static let caption = DishTokens.DishFont.caption
    /// A PC's name in a row.
    package static let mono = DishTokens.DishFont.mono
    /// A PC's address, a latency, a rate, the session line.
    package static let monoDetail = DishTokens.DishFont.monoDetail
    /// Tabular numeric counter.
    package static let numeric = DishTokens.DishFont.numeric
    /// The glyph in a Local Network primer tile, and a welcome feature's symbol.
    package static let feature = Font.title2
    /// A column's title over its rows: Sends to PC, Gets back.
    package static let columnTitle = Font.footnote.weight(.semibold)
    /// A section's eyebrow, drawn upper-cased and tracked.
    package static let eyebrow = DishTokens.DishFont.eyebrow
    /// A shoulder, a rail or a session pill's name on the play screens.
    package static let padLabel = Font.system(.headline, design: .monospaced).weight(.bold)
    /// A face button's letter or glyph.
    package static let padFace = Font.title2.bold()
    /// L3, R3 and the small round buttons.
    package static let padSmall = Font.system(.subheadline, design: .monospaced).weight(.semibold)
    /// The dim's clock.
    package static let dimClock = Font.system(.largeTitle, design: .monospaced).weight(.light)
    /// A typed PIN's digit in its cell.
    package static let pinDigit = Font.system(.title, design: .monospaced).weight(.semibold)
    /// This iPhone's code to accept on the PC.
    package static let clientPin = Font.system(.largeTitle, design: .monospaced).weight(.bold)
}

/// The measures. Every size a kit component sets is one of these names.
package enum DishSize {
    /// The glyph tile at the head of a row.
    package static let rowGlyph: CGFloat = DishTokens.DishSize.glyphXl
    /// The tile's corner.
    package static let rowGlyphCorner: CGFloat = DishTokens.DishRadius.tile
    /// The glyph inside the tile.
    package static let rowGlyphSymbol: CGFloat = DishTokens.DishSize.glyphMd
    /// The session accessory's round Dim button.
    package static let sessionButton: CGFloat = DishTokens.DishSize.target
    /// The glyph inside a session accessory button.
    package static let sessionButtonSymbol: CGFloat = DishTokens.DishSize.glyphSm
    /// The small coloured status dot.
    package static let statusDot: CGFloat = DishTokens.DishSize.statusDot
    /// Stroke width of hollow status rings (`Connected`, `Waiting`, `Not connected`).
    package static let ringStroke: CGFloat = 1.5
    /// Warning triangle or error cross status glyph size.
    package static let statusMarkGlyph: CGFloat = 12
    /// Monochrome capability SF Symbol size on a controller card.
    package static let capabilityGlyph: CGFloat = 15
    /// The brand mark on the welcome.
    package static let welcomeMark: CGFloat = 112
    /// A welcome feature's symbol column.
    package static let featureSymbol: CGFloat = 32
    /// The check or dash column of a review carry row.
    package static let carryMark: CGFloat = 16
    /// The phone and PC tiles over the Local Network primer, and the phone and
    /// controller tiles over the adapter sheet.
    package static let primerTile: CGFloat = 64
    /// The adapter drawn between the phone and the controller on the Wired on
    /// this iPhone sheet.
    package static let adapterArt: CGFloat = 48
    /// The tracking of a section eyebrow.
    package static let eyebrowTracking: CGFloat = DishTokens.DishFont.eyebrowTracking
    /// The corner of a licence text's block on the licenses page.
    package static let codeCorner: CGFloat = DishTokens.DishRadius.tile
    /// A stick's base on the on-screen gamepad, and its thumb.
    package static let padStick: CGFloat = 128
    package static let padStickThumb: CGFloat = 60
    /// L3 and R3: a smaller stick beside each stick that presses the stick's
    /// button as it tilts, seven tenths of the stick as Android's are.
    package static let padClickStick: CGFloat = 90
    package static let padClickStickThumb: CGFloat = 42
    /// A face button.
    package static let padFace: CGFloat = 52
    /// The back button and the centre buttons.
    package static let padRound: CGFloat = DishTokens.DishSize.target
    /// The gamepad's touchpad when the emulated pad carries one, two wide by
    /// one high as a DualShock's and a DualSense's are.
    package static let padTrackpadWidth: CGFloat = 200
    package static let padTrackpadHeight: CGFloat = 100
    /// How far a finger may drift on the gamepad's touchpad and still tap it.
    package static let trackpadTapSlop: CGFloat = 12
    /// One arm of the d-pad.
    package static let padDpadKey: CGFloat = DishTokens.DishSize.target
    /// The d-pad's and a mouse button's corners.
    package static let padCorner: CGFloat = 12
    /// The share of its major axis a finger's minor axis needs before the d-pad
    /// lights a diagonal: the reducer's own `dpadDiagonalThreshold`.
    package static let dpadDiagonal: CGFloat = 0.3
    /// A trigger rail's width.
    package static let padRail: CGFloat = DishTokens.DishSize.target
    /// A shoulder button.
    package static let padShoulderWidth: CGFloat = 112
    package static let padShoulderHeight: CGFloat = 36
    /// A control's outline, and a held one's.
    package static let padStroke: CGFloat = 1.5
    package static let padHeldStroke: CGFloat = 2.5
    /// The glow around a held face button.
    package static let padGlow: CGFloat = 12
    /// The DualShock / DualSense lightbar strip above the touchpad.
    package static let lightbarWidth: CGFloat = 80
    package static let lightbarHeight: CGFloat = 4
    /// The DualSense mic-mute indicator below the touchpad.
    package static let micMuteSize: CGFloat = 28
    /// The mouse's Left, Scroll and Right column.
    package static let mouseColumn: CGFloat = 180
    /// The mouse pad's and its buttons' corners.
    package static let mouseCorner: CGFloat = 28
    /// The ring under the finger on the mouse pad.
    package static let pointerRing: CGFloat = 40
    /// The dim's session card's corner and max width (`440 pt`).
    package static let dimCardCorner: CGFloat = 20
    package static let dimCardMaxWidth: CGFloat = 440
    /// A PIN cell, and its corner.
    package static let pinCell: CGFloat = 56
    package static let pinCellCorner: CGFloat = 12
    /// The tracking of this iPhone's code on the pair sheet.
    package static let clientPinTracking: CGFloat = 4
    /// The corner of a card (`DishTokens.DishRadius.card` = 26 pt on iOS 26).
    package static let cardCorner: CGFloat = DishTokens.DishRadius.card
    /// A card's hairline border (`0.5 pt`, lifted to `contrastStroke` under Increase Contrast).
    package static let cardHairline: CGFloat = 0.5
    /// 1 pt border for Increase Contrast controls, banners and callouts.
    package static let contrastStroke: CGFloat = 1
    /// Minimum height of a card's action bar button (`44 pt` tap target).
    package static let cardActionHeight: CGFloat = DishTokens.DishSize.target
    /// Trailing battery column width on a controller card (`68 pt`).
    package static let cardBatteryColumn: CGFloat = 68
    /// Adaptive slot meter bar height and corner (`6 pt` height, `2 pt` corner).
    package static let slotMeterHeight: CGFloat = 6
    package static let slotMeterCorner: CGFloat = DishTokens.DishRadius.bar
    /// Minimum column width for iPad split lists and centered modal overlay cards (`360 pt`).
    package static let iPadHomeColumn: CGFloat = 360
    /// Maximum sidebar list column width on iPad `NavigationSplitView` (`440 pt`).
    package static let iPadSplitColumnMax: CGFloat = 440
    /// D-80 Law 1: content-space fluid card column floor (`328 pt`).
    package static let cardMinWidth: CGFloat = DishTokens.DishLayout.cardMinWidth
    /// D-80 Law 5: single-column reading and form cap (`680 pt`).
    package static let contentMaxReading: CGFloat = DishTokens.DishLayout.contentMaxReading
    /// D-80 Law 5: multi-column grid cap (`1440 pt`).
    package static let contentMaxGrid: CGFloat = DishTokens.DishLayout.contentMaxGrid
    /// D-80 Law 4: modal sheet and toast width cap (`560 pt`).
    package static let sheetMaxWidth: CGFloat = DishTokens.DishLayout.sheetMaxWidth
    /// D-80 Law 2: bounded height cap for expanded multi-PC session lists.
    package static let sessionMultiMaxHeightCompact: CGFloat = 110
    package static let sessionMultiMaxHeight: CGFloat = 240
    /// Corner radius for banners, callouts and toasts.
    package static let bannerCorner: CGFloat = DishTokens.DishRadius.tile
    /// Corner radius for floating bottom chrome (`DishRadius.floating` = 24 pt, D-82).
    package static let floatingCorner: CGFloat = DishTokens.DishRadius.floating
    /// Maximum width for centered floating bottom chrome (`DishLayout.floatingBarMaxWidth` = 520 pt, D-82).
    package static let floatingBarMaxWidth: CGFloat = DishTokens.DishLayout.floatingBarMaxWidth
    /// Corner radius for full-width clickable selection cards (`12 pt`, D-82).
    package static let selectionCorner: CGFloat = 12
    /// Accent border width for a selected destination or emulation row (`1.5 pt`, D-82).
    package static let selectionStroke: CGFloat = 1.5
    /// Corner radius for flat capability preview chips (`DishRadius.chip` = 6 pt, D-82).
    package static let chipCorner: CGFloat = DishTokens.DishRadius.chip
    /// The gamepad on an iPad on its side: a stick's base and thumb, a face
    /// button, a d-pad arm and a trigger rail.
    package static let padStickRegular: CGFloat = 200
    package static let padStickThumbRegular: CGFloat = 92
    package static let padClickStickRegular: CGFloat = 140
    package static let padClickStickThumbRegular: CGFloat = 64
    package static let padFaceRegular: CGFloat = 76
    package static let padDpadKeyRegular: CGFloat = 64
    package static let padRailRegular: CGFloat = 64
    package static let padTrackpadWidthRegular: CGFloat = 300
    package static let padTrackpadHeightRegular: CGFloat = 150
    /// The band along the bottom the gamepad stands in on an upright iPad.
    package static let padUprightHeight: CGFloat = 440
    /// The readable column setup stands in on a regular width.
    package static let setupColumn: CGFloat = DishTokens.DishLayout.setupColumn
    /// D-91 app tile height floor on iPhone/iPad (54 pt single-line, grows cleanly to 67+ pt for 2 lines).
    package static let appTileHeight: CGFloat = 54
    /// D-91 app tile glyph size on iPhone/iPad (`22 pt`).
    package static let appTileGlyph: CGFloat = 22
    /// D-91 selected app tile foot bar (`16 × 3 pt`).
    package static let appTileBarWidth: CGFloat = 16
    package static let appTileBarHeight: CGFloat = 3
    /// D-91 selected app row leading bar on PC detail (`3 × 16 pt`).
    package static let appRowBarWidth: CGFloat = 3
    package static let appRowBarHeight: CGFloat = 16
    /// Active `Sound here` toggle border width (`2 pt`, D-91).
    package static let soundActiveStroke: CGFloat = 2
    /// D-96 top & bottom command overlay gradient scrim height (`96 pt`).
    package static let overlayScrimHeight: CGFloat = 96
    /// D-96 touch-layer top-center summon capsule width (`36 pt`).
    package static let summonHandleWidth: CGFloat = 36
    /// D-96 touch-layer top-center summon capsule height (`4 pt`).
    package static let summonHandleHeight: CGFloat = 4
    /// D-96 vertical clearance shifting top-left Telemetry HUD below the command overlay top bar.
    package static let telemetryHudOverlayOffset: CGFloat = 52
    /// D-104 minimum `2:3` poster card column width (`DishLayout.posterCardMinWidth` = 156 pt).
    package static let posterCardMinWidth: CGFloat = DishTokens.DishLayout.posterCardMinWidth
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
    /// A page's inset from the screen's edges (`16 pt` compact, `24 pt` medium+).
    package static let page: CGFloat = DishTokens.DishSpace.pageInset
    #if os(tvOS)
    package static let pageMedium: CGFloat = DishTokens.DishSpace.pageInset
    #else
    package static let pageMedium: CGFloat = DishTokens.DishSpace.pageInsetMedium
    #endif
    /// A card's inner padding.
    package static let cardInset: CGFloat = DishTokens.DishSpace.cardInset
    /// Spacing between stacked cards.
    package static let cardGap: CGFloat = DishTokens.DishSpace.cardGap
}

/// A tracked, monospaced, upper-cased section eyebrow in the colour its
/// section asks for: the accent to call a section out, muted otherwise.
package struct SectionEyebrow: View {
    package let title: String
    package let color: Color

    package init(title: String, color: Color) {
        self.title = title
        self.color = color
    }

    package var body: some View {
        Text(title)
            .textCase(.uppercase)
            .font(DishFont.eyebrow)
            .tracking(DishSize.eyebrowTracking)
            .foregroundStyle(color)
    }
}

/// The small coloured status dot beside a row's second line.
package struct StatusDot: View {
    package let color: Color

    package init(color: Color) {
        self.color = color
    }

    package var body: some View {
        Circle()
            .fill(color)
            .frame(width: DishSize.statusDot, height: DishSize.statusDot)
    }
}

package extension View {
    /// D-80 Law 5: caps single-column reading and form screens at
    /// `DishSize.contentMaxReading` (`680 pt`), centered on wider viewports.
    func readingColumn() -> some View {
        frame(maxWidth: DishSize.contentMaxReading)
            .frame(maxWidth: .infinity)
            .background(DishTheme.background)
    }
}
