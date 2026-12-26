// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// The palette, backed directly by generated `DishTokens.DishColor` (D-2, D-60,
/// D-73, D-76). Every colour resolves dynamically with Dark/Light appearance
/// and Increase Contrast (`muted`, `outlineSubtle` / `cardStroke`).
enum DishTheme {
    static let background = DishColor.background
    static let surface = DishColor.surface
    static let surfaceDim = DishColor.surfaceDim
    static let surfaceFloating = DishColor.surfaceFloating
    static let floatingShadow = DishTokens.DishShadow.floating
    static let primary = DishColor.primary
    static let primaryDark = DishColor.primaryStrong
    static let onPrimary = DishColor.onPrimary
    static let onSurface = DishColor.onSurface
    static let muted = DishColor.muted
    static let mutedStrong = DishColor.mutedStrong
    static let disabled = DishColor.disabled
    static let disabledFill = DishColor.disabledFill
    static let outline = DishColor.outline
    static let outlineStrong = DishColor.outlineStrong
    static let success = DishColor.success
    static let error = DishColor.error
    static let warning = DishColor.warning
    static let cardStroke = DishColor.outlineSubtle

    /// The brand glyphs' fill, from the brand book rather than the UI accent.
    static let brandGlyph = DishColor.brandGlyph
    /// The tile behind a warning glyph and persistent error banners.
    static let errorDim = DishColor.errorFill
    /// A BEST or FASTEST chip's ground under its `success` word.
    static let successFill = DishColor.successFill
    /// Tonal action fill and active selection wash.
    static let primaryFill = DishColor.primaryFill
    /// Tonal action label ink (holds 4.5:1 across dark and light).
    static let onPrimaryFill = DishColor.onPrimaryFill
    /// Warning fill for callouts, banners and ADAPTER chips.
    static let warningFill = DishColor.warningFill
    /// The low-power dim: true black (`#000000`) in either appearance (D-73).
    static let dimBackground = DishColor.dimBackground
    /// Warm OLED dim foreground (`#8F8A80`, B <= R && B <= G, 6.12:1 on black, D-73).
    static let dimText = DishColor.dimText
    /// Support Dish heart (`#FF6FB5` dark, `#B83B77` light, D-2).
    static let pulse = DishColor.pulse
    /// The dim's session card ground, a shade off black.
    static let dimCard = DishColor.dimCard
    /// Pure black ground behind a PC's fitted picture in every theme (D-91).
    static let pictureGround = DishColor.pictureGround
    /// Modal scrim behind ApplyOverlay and play link-loss guard.
    static let scrim = DishColor.scrim
    /// D-96 top & bottom command overlay gradient scrim over live PC video.
    static let overlayScrim = Color.black.opacity(0.68)
    /// D-96 opt-in Live Telemetry HUD badge background (`rgba(6, 8, 24, 0.74)`).
    static let telemetryHudFill = Color(red: 6.0 / 255.0, green: 8.0 / 255.0, blue: 24.0 / 255.0, opacity: 0.74)
    /// D-96 top-center summon handle over active touch layers (`28%` white).
    static let summonHandle = Color.white.opacity(0.28)

    /// The on-screen gamepad's face buttons (play screens are always dark).
    static let padGreen = DishColor.padFaceGreen
    static let padRed = DishColor.padFaceRed
    static let padBlue = DishColor.padFaceBlue
    static let padYellow = DishColor.padFaceYellow
    static let padPink = DishColor.padFacePink
    /// A stick's thumb over its base.
    static let padThumb = DishColor.padThumb
    /// The glow around a held control and the pointer's trail on the mouse.
    static let padGlow = DishColor.padGlow
    /// The wash laid over a control's surface while the finger is down.
    static let pressWash = DishColor.pressWash
}

/// How a control moves under the finger (D-76: `.snappy` press, `.smooth` transition).
enum DishMotion {
    static let pressIn: Animation = DishTokens.DishMotion.press
    static let pressOut: Animation = DishTokens.DishMotion.transition
    static let pressScale: CGFloat = DishTokens.DishMotion.pressScale
    static let trackpadTapWindow: TimeInterval = 0.2
}

/// The one opacity a state sets.
enum DishOpacity {
    static let disabled = DishTokens.DishMotion.disabledOpacity
}

/// The SF Symbols the setup chrome draws on its own; a row's glyph comes
/// from its mapper.
enum DishSymbol {
    /// The trailing chevron of a row that moves on.
    static let disclosure = "chevron.forward"
    /// The toolbar's Back.
    static let back = "chevron.backward"
    /// Between the phone and the PC over the Local Network primer.
    static let wifi = "wifi"
    /// A link that leaves Dish.
    static let external = "arrow.up.right"
    /// The phone over the Local Network primer.
    static let phone = "iphone"
    /// The PC over the Local Network primer.
    static let pc = "desktopcomputer"
    /// From the pad down to the PC on the review card.
    static let linkArrow = "arrow.down"
    /// Route arrow between controller and destination on a binding card.
    static let routeArrow = "arrow.right"
    /// Binding glyph for empty binding cards and bind actions.
    static let link = "link"
    /// Error status mark cross glyph on cards.
    static let statusCross = "xmark.circle.fill"
    /// Add a PC by address.
    static let add = "plus"
    /// Scan beside the Connections list on an iPad.
    static let rescan = "arrow.clockwise"
    /// Settings › Setup & help › Diagnostics.
    static let diagnostics = "waveform.path.ecg"
    /// The X that closes the pair sheet.
    static let close = "xmark"
    /// A warning glyph on banners and callouts.
    static let warning = "exclamationmark.triangle.fill"
    /// A critical error glyph on banners and blockers.
    static let error = "exclamationmark.circle.fill"
    /// An informational glyph on inline callouts.
    static let info = "info.circle"
    /// Rename a controller or device.
    static let edit = "pencil"
    /// Arrange the on-screen gamepad's controls.
    static let arrange = "slider.horizontal.3"
    /// Open mouse control.
    static let mouse = "computermouse.fill"
    /// DualSense mic-mute button on the on-screen pad.
    static let micMute = "mic.slash"
    /// A confirmation toast's checkmark.
    static let check = "checkmark.circle.fill"
    /// The skin picker on the on-screen pad.
    static let skin = "gamecontroller.fill"
    /// Playnite app tile glyph.
    static let appPlaynite = "square.grid.3x2.fill"
    /// Unknown-kind app tile glyph.
    static let appGeneric = "app"
    /// Overflow "All apps" tile glyph.
    static let allApps = "circle.grid.3x3.fill"
    /// Stop picture or sound on a Play card.
    static let stop = "stop.fill"
    /// Sound here toggle (off), on, and muted/off-everywhere.
    static let soundIdle = "speaker.fill"
    static let soundActive = "speaker.wave.2.fill"
    static let soundOff = "speaker.slash.fill"
    /// Picture display glyph (Show here, No controls).
    static let picture = "tv"
    /// D-96 Command Overlay Resume button.
    static let resume = "play.fill"
    /// D-96 Command Overlay Leave stream button.
    static let leaveStream = "rectangle.portrait.and.arrow.right"
    /// D-96 Command Overlay Telemetry HUD toggle.
    static let telemetry = "gauge.with.dots.needle.33percent"
    /// D-96 Command Overlay Controls layer picker.
    static let controls = "gamecontroller"
    /// D-96 Command Overlay Close app / Force close action.
    static let closeApp = "xmark.app.fill"
}

/// The images the views draw from the package's asset catalog.
enum DishImage {
    /// The app mark, version B: the dish tilted 28 degrees.
    static let mark = Image("DishMark", bundle: .module)
    /// Apple's Lightning to USB Camera Adapter, drawn as a template in the
    /// accent: the Lightning plug, the body with its USB port and its power
    /// port, and the controller's USB plug coming in.
    static let adapter = Image("LightningAdapter", bundle: .module)
    /// Dish's own template glyph for Steam Big Picture (a gamepad on a screen).
    static let appBigPicture = Image("AppBigPicture", bundle: .module)
}

/// The type scale, every name a Dynamic Type style so the words grow with
/// the person's setting. SF Pro for prose, SF Mono for a PC's name, an
/// address, a rate or a latency, as the boards draw them.
enum DishFont {
    /// A cover's headline and a tab's own large title.
    static let largeTitle = DishTokens.DishFont.display
    /// A notice's top heading on the licenses page, and Support Dish's name
    /// under its heart.
    static let title = DishTokens.DishFont.title
    /// A row's name.
    static let body = DishTokens.DishFont.body
    /// A row's name with weight, a feature's name on the welcome.
    static let headline = DishTokens.DishFont.heading
    /// A card fact value and secondary control label.
    static let subheadline = DishTokens.DishFont.subheadline
    /// A row's second line.
    static let detail = DishTokens.DishFont.detail
    /// An inline fix action button on a card.
    static let fix = Font.footnote.weight(.semibold)
    /// A hint under a list.
    static let caption = DishTokens.DishFont.caption
    /// A PC's name in a row.
    static let mono = DishTokens.DishFont.mono
    /// A PC's address, a latency, a rate, the session line.
    static let monoDetail = DishTokens.DishFont.monoDetail
    /// Tabular numeric counter.
    static let numeric = DishTokens.DishFont.numeric
    /// The glyph in a Local Network primer tile, and a welcome feature's symbol.
    static let feature = Font.title2
    /// A column's title over its rows: Sends to PC, Gets back.
    static let columnTitle = Font.footnote.weight(.semibold)
    /// A section's eyebrow, drawn upper-cased and tracked.
    static let eyebrow = DishTokens.DishFont.eyebrow
    /// A shoulder, a rail or a session pill's name on the play screens.
    static let padLabel = Font.system(.headline, design: .monospaced).weight(.bold)
    /// A face button's letter or glyph.
    static let padFace = Font.title2.bold()
    /// L3, R3 and the small round buttons.
    static let padSmall = Font.system(.subheadline, design: .monospaced).weight(.semibold)
    /// The dim's clock.
    static let dimClock = Font.system(.largeTitle, design: .monospaced).weight(.light)
    /// A typed PIN's digit in its cell.
    static let pinDigit = Font.system(.title, design: .monospaced).weight(.semibold)
    /// This iPhone's code to accept on the PC.
    static let clientPin = Font.system(.largeTitle, design: .monospaced).weight(.bold)
}

/// The measures. Every size a kit component sets is one of these names.
enum DishSize {
    /// The glyph tile at the head of a row.
    static let rowGlyph: CGFloat = DishTokens.DishSize.glyphXl
    /// The tile's corner.
    static let rowGlyphCorner: CGFloat = DishTokens.DishRadius.tile
    /// The glyph inside the tile.
    static let rowGlyphSymbol: CGFloat = DishTokens.DishSize.glyphMd
    /// The session accessory's round Dim button.
    static let sessionButton: CGFloat = DishTokens.DishSize.target
    /// The glyph inside a session accessory button.
    static let sessionButtonSymbol: CGFloat = DishTokens.DishSize.glyphSm
    /// The small coloured status dot.
    static let statusDot: CGFloat = DishTokens.DishSize.statusDot
    /// Stroke width of hollow status rings (`Connected`, `Waiting`, `Not connected`).
    static let ringStroke: CGFloat = 1.5
    /// Warning triangle or error cross status glyph size.
    static let statusMarkGlyph: CGFloat = 12
    /// Monochrome capability SF Symbol size on a controller card.
    static let capabilityGlyph: CGFloat = 15
    /// The brand mark on the welcome.
    static let welcomeMark: CGFloat = 112
    /// A welcome feature's symbol column.
    static let featureSymbol: CGFloat = 32
    /// The check or dash column of a review carry row.
    static let carryMark: CGFloat = 16
    /// The phone and PC tiles over the Local Network primer, and the phone and
    /// controller tiles over the adapter sheet.
    static let primerTile: CGFloat = 64
    /// The adapter drawn between the phone and the controller on the Wired on
    /// this iPhone sheet.
    static let adapterArt: CGFloat = 48
    /// The tracking of a section eyebrow.
    static let eyebrowTracking: CGFloat = DishTokens.DishFont.eyebrowTracking
    /// The corner of a licence text's block on the licenses page.
    static let codeCorner: CGFloat = DishTokens.DishRadius.tile
    /// A stick's base on the on-screen gamepad, and its thumb.
    static let padStick: CGFloat = 128
    static let padStickThumb: CGFloat = 60
    /// L3 and R3: a smaller stick beside each stick that presses the stick's
    /// button as it tilts, seven tenths of the stick as Android's are.
    static let padClickStick: CGFloat = 90
    static let padClickStickThumb: CGFloat = 42
    /// A face button.
    static let padFace: CGFloat = 52
    /// The back button and the centre buttons.
    static let padRound: CGFloat = DishTokens.DishSize.target
    /// The gamepad's touchpad when the emulated pad carries one, two wide by
    /// one high as a DualShock's and a DualSense's are.
    static let padTrackpadWidth: CGFloat = 200
    static let padTrackpadHeight: CGFloat = 100
    /// How far a finger may drift on the gamepad's touchpad and still tap it.
    static let trackpadTapSlop: CGFloat = 12
    /// One arm of the d-pad.
    static let padDpadKey: CGFloat = DishTokens.DishSize.target
    /// The d-pad's and a mouse button's corners.
    static let padCorner: CGFloat = 12
    /// The share of its major axis a finger's minor axis needs before the d-pad
    /// lights a diagonal: the reducer's own `dpadDiagonalThreshold`.
    static let dpadDiagonal: CGFloat = 0.3
    /// A trigger rail's width.
    static let padRail: CGFloat = DishTokens.DishSize.target
    /// A shoulder button.
    static let padShoulderWidth: CGFloat = 112
    static let padShoulderHeight: CGFloat = 36
    /// A control's outline, and a held one's.
    static let padStroke: CGFloat = 1.5
    static let padHeldStroke: CGFloat = 2.5
    /// The glow around a held face button.
    static let padGlow: CGFloat = 12
    /// The DualShock / DualSense lightbar strip above the touchpad.
    static let lightbarWidth: CGFloat = 80
    static let lightbarHeight: CGFloat = 4
    /// The DualSense mic-mute indicator below the touchpad.
    static let micMuteSize: CGFloat = 28
    /// The mouse's Left, Scroll and Right column.
    static let mouseColumn: CGFloat = 180
    /// The mouse pad's and its buttons' corners.
    static let mouseCorner: CGFloat = 28
    /// The ring under the finger on the mouse pad.
    static let pointerRing: CGFloat = 40
    /// The dim's session card's corner and max width (`440 pt`).
    static let dimCardCorner: CGFloat = 20
    static let dimCardMaxWidth: CGFloat = 440
    /// A PIN cell, and its corner.
    static let pinCell: CGFloat = 56
    static let pinCellCorner: CGFloat = 12
    /// The tracking of this iPhone's code on the pair sheet.
    static let clientPinTracking: CGFloat = 4
    /// The corner of a card (`DishTokens.DishRadius.card` = 26 pt on iOS 26).
    static let cardCorner: CGFloat = DishTokens.DishRadius.card
    /// A card's hairline border (`0.5 pt`, lifted to `contrastStroke` under Increase Contrast).
    static let cardHairline: CGFloat = 0.5
    /// 1 pt border for Increase Contrast controls, banners and callouts.
    static let contrastStroke: CGFloat = 1
    /// Minimum height of a card's action bar button (`44 pt` tap target).
    static let cardActionHeight: CGFloat = DishTokens.DishSize.target
    /// Trailing battery column width on a controller card (`68 pt`).
    static let cardBatteryColumn: CGFloat = 68
    /// Adaptive slot meter bar height and corner (`6 pt` height, `2 pt` corner).
    static let slotMeterHeight: CGFloat = 6
    static let slotMeterCorner: CGFloat = DishTokens.DishRadius.bar
    /// Minimum column width for iPad split lists and centered modal overlay cards (`360 pt`).
    static let iPadHomeColumn: CGFloat = 360
    /// Maximum sidebar list column width on iPad `NavigationSplitView` (`440 pt`).
    static let iPadSplitColumnMax: CGFloat = 440
    /// D-80 Law 1: content-space fluid card column floor (`328 pt`).
    static let cardMinWidth: CGFloat = DishTokens.DishLayout.cardMinWidth
    /// D-80 Law 5: single-column reading and form cap (`680 pt`).
    static let contentMaxReading: CGFloat = DishTokens.DishLayout.contentMaxReading
    /// D-80 Law 5: multi-column grid cap (`1440 pt`).
    static let contentMaxGrid: CGFloat = DishTokens.DishLayout.contentMaxGrid
    /// D-80 Law 4: modal sheet and toast width cap (`560 pt`).
    static let sheetMaxWidth: CGFloat = DishTokens.DishLayout.sheetMaxWidth
    /// D-80 Law 2: bounded height cap for expanded multi-PC session lists.
    static let sessionMultiMaxHeightCompact: CGFloat = 110
    static let sessionMultiMaxHeight: CGFloat = 240
    /// Corner radius for banners, callouts and toasts.
    static let bannerCorner: CGFloat = DishTokens.DishRadius.tile
    /// Corner radius for floating bottom chrome (`DishRadius.floating` = 24 pt, D-82).
    static let floatingCorner: CGFloat = DishTokens.DishRadius.floating
    /// Maximum width for centered floating bottom chrome (`DishLayout.floatingBarMaxWidth` = 520 pt, D-82).
    static let floatingBarMaxWidth: CGFloat = DishTokens.DishLayout.floatingBarMaxWidth
    /// Corner radius for full-width clickable selection cards (`12 pt`, D-82).
    static let selectionCorner: CGFloat = 12
    /// Accent border width for a selected destination or emulation row (`1.5 pt`, D-82).
    static let selectionStroke: CGFloat = 1.5
    /// Corner radius for flat capability preview chips (`DishRadius.chip` = 6 pt, D-82).
    static let chipCorner: CGFloat = DishTokens.DishRadius.chip
    /// The gamepad on an iPad on its side: a stick's base and thumb, a face
    /// button, a d-pad arm and a trigger rail.
    static let padStickRegular: CGFloat = 200
    static let padStickThumbRegular: CGFloat = 92
    static let padClickStickRegular: CGFloat = 140
    static let padClickStickThumbRegular: CGFloat = 64
    static let padFaceRegular: CGFloat = 76
    static let padDpadKeyRegular: CGFloat = 64
    static let padRailRegular: CGFloat = 64
    static let padTrackpadWidthRegular: CGFloat = 300
    static let padTrackpadHeightRegular: CGFloat = 150
    /// The band along the bottom the gamepad stands in on an upright iPad.
    static let padUprightHeight: CGFloat = 440
    /// The readable column setup stands in on a regular width.
    static let setupColumn: CGFloat = DishTokens.DishLayout.setupColumn
    /// D-91 app tile height floor on iPhone/iPad (54 pt single-line, grows cleanly to 67+ pt for 2 lines).
    static let appTileHeight: CGFloat = 54
    /// D-91 app tile glyph size on iPhone/iPad (`22 pt`).
    static let appTileGlyph: CGFloat = 22
    /// D-91 selected app tile foot bar (`16 × 3 pt`).
    static let appTileBarWidth: CGFloat = 16
    static let appTileBarHeight: CGFloat = 3
    /// D-91 selected app row leading bar on PC detail (`3 × 16 pt`).
    static let appRowBarWidth: CGFloat = 3
    static let appRowBarHeight: CGFloat = 16
    /// Active `Sound here` toggle border width (`2 pt`, D-91).
    static let soundActiveStroke: CGFloat = 2
    /// D-96 top & bottom command overlay gradient scrim height (`96 pt`).
    static let overlayScrimHeight: CGFloat = 96
    /// D-96 touch-layer top-center summon capsule width (`36 pt`).
    static let summonHandleWidth: CGFloat = 36
    /// D-96 touch-layer top-center summon capsule height (`4 pt`).
    static let summonHandleHeight: CGFloat = 4
    /// D-96 vertical clearance shifting top-left Telemetry HUD below the command overlay top bar.
    static let telemetryHudOverlayOffset: CGFloat = 52
}

/// The spacing scale, backed directly by `DishTokens.DishSpace`.
enum DishSpace {
    static let s1: CGFloat = DishTokens.DishSpace.s1
    static let s2: CGFloat = DishTokens.DishSpace.s2
    static let s3: CGFloat = DishTokens.DishSpace.s3
    static let s4: CGFloat = DishTokens.DishSpace.s4
    static let s5: CGFloat = DishTokens.DishSpace.s5
    static let s6: CGFloat = DishTokens.DishSpace.s6
    static let s8: CGFloat = DishTokens.DishSpace.s8
    static let s12: CGFloat = DishTokens.DishSpace.s12
    /// A page's inset from the screen's edges (`16 pt` compact, `24 pt` medium+).
    static let page: CGFloat = DishTokens.DishSpace.pageInset
    static let pageMedium: CGFloat = DishTokens.DishSpace.pageInsetMedium
    /// A card's inner padding.
    static let cardInset: CGFloat = DishTokens.DishSpace.cardInset
    /// Spacing between stacked cards.
    static let cardGap: CGFloat = DishTokens.DishSpace.cardGap
}

/// A tracked, monospaced, upper-cased section eyebrow in the colour its
/// section asks for: the accent to call a section out, muted otherwise.
struct SectionEyebrow: View {
    let title: String
    let color: Color

    var body: some View {
        Text(title)
            .textCase(.uppercase)
            .font(DishFont.eyebrow)
            .tracking(DishSize.eyebrowTracking)
            .foregroundStyle(color)
    }
}

/// The small coloured status dot beside a row's second line.
struct StatusDot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: DishSize.statusDot, height: DishSize.statusDot)
    }
}

extension View {
    /// D-80 Law 5: caps single-column reading and form screens at
    /// `DishSize.contentMaxReading` (`680 pt`), centered on wider viewports.
    func readingColumn() -> some View {
        frame(maxWidth: DishSize.contentMaxReading)
            .frame(maxWidth: .infinity)
            .background(DishTheme.background)
    }
}
