# dish-ios: Design tokens

Every design value lives in [Sources/Dish/UI/Theme.swift](Sources/Dish/UI/Theme.swift):
the palette as `DishTheme`, the type scale as `DishFont`, the kit's measures
as `DishSize`, the spacing scale as `DishSpace`, the SF Symbols the setup
chrome draws as `DishSymbol` and the package's images as `DishImage`. A view
outside that file writes no raw colour, derives no colour from a token, and
sets no raw font size; a kit component (`Sources/Dish/UI/Kit`) sets no raw
size either. `Tests/ArchitectureTests/ThemeTokenTests.swift` fails the build on
any of them, fails it when a token below is missing from this page, and fails
it again when a token outside the shared palette is declared and never drawn.

The design handoff, with the boards these values were read from, is
[docs/design/README.md](docs/design/README.md) ("Visual tokens"); this page
restates only what the code declares. Palette names follow the cross-repo
schema (the TinkerNorth `BRAND.md`). When a shared value changes, change the
matching token in dish-android, dish-mac, dish-linux, dish-windows and the
Satellite web UI in the same breath.

iOS 26 draws the tab bar, the toolbars, the lists' corners and the glass. None
of that is a token here, and nothing restyles it.

## Palette (`DishTheme`)

Cyan on deep space in the dark, the light palette of the design's D5 board in
the light. Every colour token is one `Color(dark:light:alpha:)`, resolved
through `UIColor`'s dynamic provider at draw time, so a view never asks which
appearance is on: the Appearance setting (System, Light, Dark) sets the
scene's colour scheme with `preferredColorScheme`, and the tokens follow it.
The setting defaults to System, so the dark palette is what a dark iPhone
shows, not an unconditional default (the design README calls dark "the
default"; `Tests/PARITY.md` lists the difference).

| Token | Dark | Light | Role |
|---|---|---|---|
| `DishTheme.background` | `0x060818` | `0xF2F4F8` | A page's ground (`--tn-ink`) |
| `DishTheme.surface` | `0x0C1027` | `0xFFFFFF` | Cards, list rows and grouped sections (`--tn-night`) |
| `DishTheme.surfaceDim` | `0x131A3A` | `0xE7ECF6` | The glyph tile behind a row's symbol and PIN wells (`--tn-deep`) |
| `DishTheme.surfaceFloating` | `0x131A3A` | `0xFFFFFF` | Elevated floating chrome, toasts and pinned draft bars (`D-82`) |
| `DishTheme.floatingShadow` | `0x000000` @ 32 % | `0x0C1430` @ 16 % | Floating shadow (`x: 0, y: 6, blur: 16`, `DishShadow.floating`, `D-82`) |
| `DishTheme.primary` | `0x4FE3FF` | `0x0D748E` | The accent (`--tn-signal`) |
| `DishTheme.primaryDark` | `0x2C93AD` | `0x0A5E73` | Pressed and strong accent (`--tn-signal-dim`) |
| `DishTheme.pressWash` | ink @ 12 % | ink @ 12 % | The wash over a control's own surface while the finger is down |
| `DishTheme.onPrimary` | `0x060818` | `0xFFFFFF` | Text and glyphs on the accent |
| `DishTheme.onSurface` | `0xE6ECFF` | `0x0C1430` | Body text (`--body-color`) |
| `DishTheme.muted` | `0x93A0C8` (HC `0xA4AFD3`) | `0x5A6680` (HC `0x3B4560`) | Secondary text and resting dots (`--muted`, Increase Contrast D-60) |
| `DishTheme.mutedStrong` | `0xA4AFD3` (HC `0xE6ECFF`) | `0x4B566E` (HC `0x0C1430`) | High-emphasis muted fills such as the `elsewhere` segment of a slot meter |
| `DishTheme.disabled` | `0x6C7799` | `0x8A93A6` | Disabled text, glyphs and Increase Contrast borders |
| `DishTheme.disabledFill` | ink @ 12 % | ink @ 12 % | Disabled surface fill |
| `DishTheme.outline` | accent @ 18 % | accent @ 20 % | Dividers and outlined chips |
| `DishTheme.outlineStrong` | `0x6C7799` | `0x7E889D` | >= 3:1 control borders (PIN wells, Increase Contrast buttons) |
| `DishTheme.success` | `0x22C55E` | `0x197B39` | Online, on, a carried capability |
| `DishTheme.error` | `0xFF6B5C` | `0xC0392B` | Errors, a lost link, a low battery, the stopped session's glyph |
| `DishTheme.warning` | `0xF59E0B` | `0x916019` | Unsteady, needs pairing, a PC still to be paired |
| `DishTheme.cardStroke` | accent @ 12 % (HC `0x6C7799`) | accent @ 12 % (HC `0x7E889D`) | Card hairline borders (`outlineSubtle`, Increase Contrast D-60) |

`outline` and `cardStroke` belong to the shared palette and are declared even
where a surface draws no divider; `ThemeTokenTests` keeps the shared names whole.

Fills derived from the palette, named so no view multiplies an alpha itself
("accent" and "error" mean that appearance's own value):

| Token | Dark | Light | Role |
|---|---|---|---|
| `DishTheme.errorDim` | error @ 16 % | error @ 16 % | The tile behind a warning glyph and persistent error banners |
| `DishTheme.successFill` | success @ 16 % | success @ 16 % | A BEST or FASTEST chip's ground under its `success` word |
| `DishTheme.primaryFill` | accent @ 14 % | accent @ 14 % | Tonal action fills, FAST chips and selected rows |
| `DishTheme.onPrimaryFill` | `0x4FE3FF` | `0x0A5E73` | Ink on `primaryFill` holding 4.5:1 across dark and light |
| `DishTheme.warningFill` | warning @ 16 % | warning @ 16 % | Warning banners, callouts, Lightning note tile and ADAPTER chips |
| `DishTheme.scrim` | `0x060818` @ 80 % | `0x060818` @ 56 % | Modal scrim behind `ApplyOverlay` and play link-loss guard |
| `DishTheme.overlayScrim` | `0x000000` @ 68 % | `0x000000` @ 68 % | Top & bottom command overlay edge gradient scrim over live PC video (`D-96`) |
| `DishTheme.telemetryHudScrim` | `0x060818` @ 92 % | `0x060818` @ 92 % | Opt-in Live Telemetry HUD badge background (`D-105`) |
| `DishTheme.telemetryHudBorder` | `0x6C7799` | `0x6C7799` | Opt-in Live Telemetry HUD badge border (`D-105`) |
| `DishTheme.telemetryHudText` | `0xE6ECFF` | `0xE6ECFF` | Opt-in Live Telemetry HUD primary text invariant over video (`D-105`) |
| `DishTheme.telemetryHudMuted` | `0x93A0C8` | `0x93A0C8` | Opt-in Live Telemetry HUD muted label text invariant over video (`D-105`) |
| `DishTheme.summonHandle` | `0xFFFFFF` @ 28 % (HC 60 %) | `0xFFFFFF` @ 28 % (HC 60 %) | Subtle top-center summon capsule over active touch layers (`D-96`) |
| `DishTheme.artScrim` | `0x060818` @ 80 % | `0x060818` @ 80 % | Artwork legibility scrim over box art and hero banners (`D-104`) |
| `DishTheme.artTopScrim` | `0x060818` @ 65 % | `0x060818` @ 65 % | Top artwork gradient scrim behind poster status pills (`D-108`) |
| `DishTheme.artOnScrim` | `0xE6ECFF` | `0xE6ECFF` | Invariant light ink drawn over `artScrim` holding >= 4.5:1 contrast (`D-104`) |
| `DishTheme.padArrangeScrim` | `0x000000` @ 18 % | `0x000000` @ 18 % | Translucent arrange-controls scrim over live PC video (`D-107`) |
| `DishTheme.touchCursorReticle` | `0x4FE3FF` | `0x4FE3FF` | Direct-touch / virtual trackpad cursor reticle accent over video (`D-107`) |
| `DishTheme.padOverlayFill` | `0x060818` @ 32 % | `0x060818` @ 32 % | Translucent glass fill for superimposed virtual controls (`D-107`) |
| `DishTheme.padOverlayStroke` | `0xE6ECFF` @ 78 % | `0xE6ECFF` @ 78 % | Translucent glass outline for superimposed virtual controls (`D-107`) |
| `DishTheme.padOverlayHalo` | `0x000000` @ 50 % | `0x000000` @ 50 % | Outer dark contrast halo behind superimposed controls over bright frames (`D-107`) |
| `DishTheme.padOverlayActiveFill` | `0x4FE3FF` @ 40 % | `0x4FE3FF` @ 40 % | Pressed fill tint for superimposed virtual controls (`D-107`) |
| `DishTheme.qrQuietZone` | `0xFFFFFF` | `0xFFFFFF` | Theme-invariant pure white QR code quiet-zone backing across dark and light modes (`DRIFT-016`) |
| `DishTheme.playPillSurface` | `0x0C1027` @ 92 % (HC 98 %) | `0x0C1027` @ 92 % (HC 98 %) | Dark-cinema invariant Play Pill and live overlay chrome surface (`D-110`) |
| `DishTheme.playPillText` | `0xE6ECFF` | `0xE6ECFF` | Dark-cinema invariant primary ink on Play Pill and live overlays (`D-110`) |
| `DishTheme.playPillMuted` | `0x93A0C8` (HC `0xE6ECFF`) | `0x93A0C8` (HC `0xE6ECFF`) | Dark-cinema invariant secondary ink on Play Pill and live overlays (`D-110`) |
| `DishTheme.playPillSuccess` | `0x4ADE80` | `0x4ADE80` | Dark-cinema invariant live/active status accent on Play overlays (`D-110`) |
| `DishTheme.playPillDisabled` | `0x6C7799` (HC `0x93A0C8`) | `0x6C7799` (HC `0x93A0C8`) | Dark-cinema invariant disabled ink on Play chrome (`D-110`) |
| `DishTheme.playPillKeySurface` | `0x242B3D` | `0x242B3D` | Dark-cinema invariant keycap fill on virtual keyboard accessory bars (`D-110`) |
| `DishTheme.playPillBorder` | `0x6C7799` (HC `0xE6ECFF`) | `0x6C7799` (HC `0xE6ECFF`) | Dark-cinema invariant hairline border on Play Pill and overlays (`D-110`) |

The brand glyphs use the brand book's colour, not the accent:

| Token | Dark | Light | Role |
|---|---|---|---|
| `DishTheme.brandGlyph` | `0x8FCFE3` | `0x2F7E96` | A row glyph's symbol on its tile |

The low-power dim, which must not light the panel (D-73):

| Token | Dark | Light | Role |
|---|---|---|---|
| `DishTheme.dimBackground` | `0x000000` | `0x000000` | True black in either appearance, so an OLED panel is off |
| `DishTheme.dimText` | `0x8F8A80` | `0x8F8A80` | Warm OLED foreground (`B <= R && B <= G`, 6.12:1 on black, zero cyan chrome) |
| `DishTheme.dimCard` | `0x0A0E1C` | `0x0A0E1C` | The dim's session card, a shade off black |
| `DishTheme.pictureGround` | `0x000000` | `0x000000` | Pure black ground behind a PC's fitted picture in every theme (`D-91`) |
| `DishTheme.padGreen` | `0x7DB82A` | `0x7DB82A` | Xbox's A and PlayStation's triangle on the on-screen gamepad (the play screens are always dark) |
| `DishTheme.padRed` | `0xE8492F` | `0xE8492F` | Xbox's B and PlayStation's circle |
| `DishTheme.padBlue` | `0x1E9BEA` | `0x1E9BEA` | Xbox's X and PlayStation's cross |
| `DishTheme.padYellow` | `0xF5A623` | `0xF5A623` | Xbox's Y |
| `DishTheme.padPink` | `0xE86AA8` | `0xE86AA8` | PlayStation's square |
| `DishTheme.padThumb` | `0x283160` | `0x283160` | A stick's thumb over its base |
| `DishTheme.padGlow` | accent @ 28 % | accent @ 28 % | The glow around a held control and the ring under a finger on the mouse pad |

The tips heart, `#FF6FB5` in dark and `#B83B77` in light (D-2):

| Token | Dark | Light | Role |
|---|---|---|---|
| `DishTheme.pulse` | `0xFF6FB5` | `0xB83B77` | Settings › About and Support Dish and the Support Dish page |

## Type scale (`DishFont`)

Every name is a Dynamic Type style, so the words grow with the person's text
size setting; none is a point size. SF Pro for prose, SF Mono for a PC's name,
an address, a rate or a latency, as the boards draw them. The sizes in the
last column are the styles' defaults at the standard setting.

| Token | Style | Default size | Role |
|---|---|---|---|
| `DishFont.largeTitle` | `.largeTitle`, bold | 34 | A cover's headline and a tab's own large title |
| `DishFont.title` | `.title2`, bold | 22 | A notice's top heading on the licenses page, and Support Dish's name under its heart |
| `DishFont.body` | `.body` | 17 | A row's name |
| `DishFont.headline` | `.headline` | 17 semibold | A card or row's name with weight, a feature's name on the welcome |
| `DishFont.subheadline` | `.subheadline` | 15 | A card fact value and secondary control label |
| `DishFont.detail` | `.footnote` | 13 | A row's second line |
| `DishFont.fix` | `.footnote`, semibold | 13 | An inline fix action button on a card |
| `DishFont.caption` | `.caption` | 12 | A hint under a list or a card fact label |
| `DishFont.mono` | `.body`, monospaced | 17 | A PC's name in a row or card |
| `DishFont.monoDetail` | `.footnote`, monospaced | 13 | A PC's address, a latency, a rate, the session line |
| `DishFont.numeric` | `.title2`, monospaced, semibold, tabular | 22 | Numeric counters and tabular readouts |
| `DishFont.feature` | `.title2` | 22 | The glyph in a Local Network primer tile, and a welcome feature's symbol |
| `DishFont.columnTitle` | `.footnote`, semibold | 13 | A column's title over its rows: Sends to PC, Gets back |
| `DishFont.eyebrow` | `.caption`, monospaced, semibold | 12 | A section's eyebrow, drawn upper-cased and tracked |
| `DishFont.padLabel` | `.headline`, monospaced, bold | 17 | A shoulder's, a rail's or the play pill's name |
| `DishFont.padFace` | `.title2`, bold | 22 | A face button's letter or glyph |
| `DishFont.padSmall` | `.subheadline`, monospaced, semibold | 15 | L3, R3 and the small round buttons |
| `DishFont.dimClock` | `.largeTitle`, monospaced, light | 34 | The dim's clock |
| `DishFont.pinDigit` | `.title`, monospaced, semibold | 28 | A typed PIN's digit in its cell on the pair sheet |
| `DishFont.clientPin` | `.largeTitle`, monospaced, bold | 34 | This iPhone's code to accept on the PC |

## Measures (`DishSize`)

Points. Every size a kit component sets is one of these names.

| Token | Value | Role |
|---|---|---|
| `DishSize.rowGlyph` | 40 | The glyph tile at the head of a row |
| `DishSize.rowGlyphCorner` | 10 | The tile's corner |
| `DishSize.rowGlyphSymbol` | 20 | The glyph inside the tile |
| `DishSize.sessionButton` | 44 | Round session actions and compact disclosure (D-89) |
| `DishSize.sessionButtonSymbol` | 16 | The glyph inside a session accessory button |
| `DishSize.statusDot` | 8 | The small coloured status dot |
| `DishSize.ringStroke` | 1.5 | Stroke width of a hollow status ring (`Connected`, `Waiting`, `Not connected`) |
| `DishSize.statusMarkGlyph` | 12 | Warning triangle or error cross glyph inside a card status line |
| `DishSize.capabilityGlyph` | 15 | Monochrome capability SF Symbol size in a controller card's Supports strip |
| `DishSize.welcomeMark` | 112 | The brand mark on the welcome |
| `DishSize.featureSymbol` | 32 | A welcome feature's symbol column |
| `DishSize.carryMark` | 16 | The check or dash column of a review carry row |
| `DishSize.primerTile` | 64 | The phone and PC tiles over the Local Network primer, and the phone and controller tiles over the Wired on this iPhone sheet |
| `DishSize.adapterArt` | 48 | The adapter drawn between the phone and the controller on the Wired on this iPhone sheet |
| `DishSize.eyebrowTracking` | 1.4 | The tracking of a section eyebrow |
| `DishSize.codeCorner` | 10 | The corner of a licence text's block on the licenses page |
| `DishSize.padStick` | 128 | A stick's base on the on-screen gamepad, on a phone and an upright iPad |
| `DishSize.padStickThumb` | 60 | A stick's thumb, on a phone and an upright iPad |
| `DishSize.padClickStick` | 90 | L3 or R3: the smaller stick beside each stick that presses the stick's button as it tilts, seven tenths of the stick as Android's |
| `DishSize.padClickStickThumb` | 42 | The click stick's thumb, with its name on it |
| `DishSize.padFace` | 52 | A face button, on a phone and an upright iPad |
| `DishSize.padRound` | 44 | The back button, the centre buttons and the play pill's height |
| `DishSize.padDpadKey` | 44 | One arm of the d-pad, on a phone and an upright iPad |
| `DishSize.padTrackpadWidth` | 200 | The gamepad's touchpad when the emulated pad carries one, on a phone and an upright iPad |
| `DishSize.padTrackpadHeight` | 100 | Its height, half its width as a DualShock's and a DualSense's are |
| `DishSize.trackpadTapSlop` | 12 | How far a finger may drift on the gamepad's touchpad and still tap it |
| `DishSize.padCorner` | 12 | A d-pad arm's corner |
| `DishSize.dpadDiagonal` | 0.3 | The minor axis's share of the major one before the d-pad lights a diagonal, the reducer's `dpadDiagonalThreshold` |
| `DishSize.padRail` | 44 | A trigger rail's width, on a phone and an upright iPad |
| `DishSize.padShoulderWidth` | 112 | A shoulder button's width |
| `DishSize.padShoulderHeight` | 36 | A shoulder button's height |
| `DishSize.padStroke` | 1.5 | A control's outline, and a PIN cell's |
| `DishSize.padHeldStroke` | 2.5 | A held control's outline, a face button's ring, and the PIN cell the caret sits in |
| `DishSize.padOverlayHaloStroke` | 3 | Outer contrast halo stroke width behind translucent superimposed controls (`D-107`) |
| `DishSize.padGlow` | 12 | The glow around a held control |
| `DishSize.lightbarWidth` | 80 | PlayStation and DualSense lightbar strip width |
| `DishSize.lightbarHeight` | 4 | PlayStation and DualSense lightbar strip height |
| `DishSize.micMuteSize` | 28 | DualSense mic-mute indicator diameter |
| `DishSize.mouseColumn` | 180 | The mouse's Left, Scroll and Right column |
| `DishSize.mouseCorner` | 28 | The mouse pad's, its buttons' and the touchpad's corners |
| `DishSize.pointerRing` | 40 | The ring under the finger on the mouse pad |
| `DishSize.dimCardCorner` | 20 | The dim's session card's corner |
| `DishSize.dimCardMaxWidth` | 440 | Maximum width of the dim's session card in portrait and landscape |
| `DishSize.pinCell` | 56 | A PIN cell on the pair sheet |
| `DishSize.pinCellCorner` | 12 | A PIN cell's corner |
| `DishSize.clientPinTracking` | 4 | The tracking of this iPhone's code on the pair sheet |
| `DishSize.cardCorner` | 26 | The corner of a card (`DishRadius.card`, iOS 26 concentric radius) |
| `DishSize.tileCorner` | 10 | Compact poster card & tile corner radius (`DishRadius.tile`, `D-108`) |
| `DishSize.cardHairline` | 0.5 | A card's hairline border |
| `DishSize.contrastStroke` | 1 | 1 pt border for Increase Contrast controls, banners and callouts |
| `DishSize.cardActionHeight` | 44 | Minimum height of a card's action button (`DishSize.target`) |
| `DishSize.cardBatteryColumn` | 68 | Trailing battery column width on a controller card |
| `DishSize.slotMeterHeight` | 6 | Adaptive slot meter bar height |
| `DishSize.slotMeterCorner` | 2 | Adaptive slot meter corner radius (`DishRadius.bar`) |
| `DishSize.iPadHomeColumn` | 360 | Minimum column width for iPad split lists and centered modal overlay cards |
| `DishSize.iPadSplitColumnMax` | 440 | Maximum sidebar list column width on iPad `NavigationSplitView` |
| `DishSize.cardMinWidth` | 328 | Content-space fluid grid column floor (`DishLayout.cardMinWidth`, D-80) |
| `DishSize.contentMaxReading` | 680 | Single-column reading and form column cap (`DishLayout.contentMaxReading`, D-80) |
| `DishSize.contentMaxGrid` | 1440 | Multi-column grid canvas cap (`DishLayout.contentMaxGrid`, D-80) |
| `DishSize.sheetMaxWidth` | 560 | Modal sheet and floating toast width cap (`DishLayout.sheetMaxWidth`, D-80) |
| `DishSize.sessionMultiMaxHeightCompact` | 110 | Max scroll height for expanded multi-PC session list in `CompactHeight` |
| `DishSize.sessionMultiMaxHeight` | 240 | Max scroll height for expanded multi-PC session list in standard height |
| `DishSize.bannerCorner` | 10 | Corner radius for banners, callouts and toasts (`DishRadius.tile`) |
| `DishSize.floatingCorner` | 24 | Corner radius for floating bottom chrome (`DishRadius.floating`, D-82) |
| `DishSize.floatingBarMaxWidth` | 520 | Maximum width for centered floating bottom chrome (`DishLayout.floatingBarMaxWidth`, D-82) |
| `DishSize.selectionCorner` | 12 | Corner radius for full-width clickable selection cards (D-82) |
| `DishSize.selectionStroke` | 1.5 | Accent border width for a selected destination or emulation row (D-82) |
| `DishSize.chipCorner` | 6 | Corner radius for flat capability preview chips (`DishRadius.chip`, D-82) |
| `DishSize.padStickRegular` | 200 | A stick's base on an iPad on its side |
| `DishSize.padStickThumbRegular` | 92 | A stick's thumb on an iPad on its side |
| `DishSize.padClickStickRegular` | 140 | The click stick on an iPad on its side |
| `DishSize.padClickStickThumbRegular` | 64 | Its thumb there |
| `DishSize.padFaceRegular` | 76 | A face button on an iPad on its side |
| `DishSize.padDpadKeyRegular` | 64 | One arm of the d-pad on an iPad on its side |
| `DishSize.padRailRegular` | 64 | A trigger rail's width on an iPad on its side |
| `DishSize.padTrackpadWidthRegular` | 300 | The gamepad's touchpad on an iPad on its side |
| `DishSize.padTrackpadHeightRegular` | 150 | Its height there |
| `DishSize.padUprightHeight` | 440 | The band along the bottom the gamepad stands in on tall upright tablets (`>= 600 × >= 900`) |
| `DishSize.setupColumn` | 600 | The readable column the setup cover stands in on a regular width (an iPad) |
| `DishSize.appTileHeight` | 54 | D-91 app tile height floor on iPhone and iPad (grows cleanly to 67+ pt for two-line names) |
| `DishSize.appTileGlyph` | 22 | D-91 app tile glyph size on iPhone and iPad |
| `DishSize.appTileBarWidth` | 16 | D-91 selected app tile foot bar width |
| `DishSize.appTileBarHeight` | 3 | D-91 selected app tile foot bar height |
| `DishSize.appRowBarWidth` | 3 | D-91 selected app row leading bar width on PC detail and stacked tiles |
| `DishSize.appRowBarHeight` | 16 | D-91 selected app row leading bar height on PC detail and stacked tiles |
| `DishSize.soundActiveStroke` | 2 | Active `Sound here` toggle border width (`DishTheme.primary`, D-91) |
| `DishSize.overlayScrimHeight` | 96 | Top & bottom command overlay edge gradient scrim height (`D-96`) |
| `DishSize.summonHandleWidth` | 36 | Touch-layer top-center summon capsule width (`D-96`) |
| `DishSize.summonHandleHeight` | 4 | Touch-layer top-center summon capsule height (`D-96`) |
| `DishSize.telemetryHudOverlayOffset` | 52 | Vertical clearance shifting top-left Telemetry HUD below command overlay top bar (`D-96`) |
| `DishSize.posterCardMinWidth` | 156 | Minimum `2:3` poster card column width in the Game Library grid (`DishLayout.posterCardMinWidth`, `D-104`) |
| `DishSize.quickPillHeight` | 36 | Translucent floating Quick-Access Pill height over live video (`D-107`) |
| `DishSize.mouseDockWidth` | 52 | Compact translucent Mouse Action Dock width in Trackpad mode (`D-107`) |

The gamepad's measures scale dynamically from `PadLayoutMath` (in `DishCore`)
against the measured inner play bounds (`PlayCover`'s `onGeometryChange`),
starting from the phone's (`PadMetrics.compact`) or iPad landscape's
(`PadMetrics.regular`) base preset and activating the dedicated stacked
**upright** layout whenever `width < height || width < 560` (D-80). On tall
upright tablets (`width >= 600 && height >= 900`), the gamepad stands in a
bottom band `padUprightHeight` tall where hands hold the tablet. Every kit
play control (`PadStickControl`, `FaceButton`, `DirectionPad`, `TriggerRail`,
`RoundPadButton`, `ShoulderButton`, `PlayPill`) takes its scaled measures as
values.

## Spacing (`DishSpace`)

| Token | Value |
|---|---|
| `DishSpace.s1` | 2 |
| `DishSpace.s2` | 4 |
| `DishSpace.s3` | 6 |
| `DishSpace.s4` | 8 |
| `DishSpace.s5` | 10 |
| `DishSpace.s6` | 12 |
| `DishSpace.s8` | 16 |
| `DishSpace.s12` | 24 |
| `DishSpace.page` | 16, a page's inset from the screen's edges on compact widths |
| `DishSpace.pageMedium` | 24, a page's inset on medium+ / iPad widths (`DishSpace.pageInsetMedium`, D-80) |
| `DishSpace.cardInset` | 16, a card's inner padding |
| `DishSpace.cardGap` | 12, vertical spacing between cards |

## Interaction states (`DishMotion`, `DishOpacity`)

Every control answers the finger, as Android's do through Material's state
layers (`selectableItemBackground`'s ripple on a row, a button's
`rippleColor`, the `FocusRings` theme, the disabled alpha). A control here
has these states:

| State | What shows | Where it comes from |
|---|---|---|
| Rest | The control as its component draws it | |
| Pressed | `DishTheme.pressWash` over the control's own surface, in `DishMotion.pressIn`; a control that stands on its own also shrinks to `DishMotion.pressScale`; a row's whole cell washes and keeps its place | the kit: `PressStyle` as `.tile`, `.capsule` and `.round`; `RowButton` for a row |
| Released | The wash and the shrink go in `DishMotion.pressOut`, slow enough for a tap to show | the same |
| Hovered, by an iPad's pointer | The system highlight | `hoverEffect(.highlight)` in both |
| Focused, from a keyboard | The system focus ring | iOS, around any focusable control |
| Disabled | The control's content at `DishOpacity.disabled` | both read `isEnabled` |
| Selected, beside a split's detail | `DishTheme.primaryFill` as the row's own background, under any wash | `selectedRow(_:)` on a split list's rows, from `rowOpening`'s `select(_:selected:)` |

A system style (`.bordered`, `.borderedProminent`, `.glassProminent`, a
toolbar's, a tab's, a menu's, a swipe's, a dialog's, a disclosure's, a
toggle's, a picker's) draws its own states and is left alone. iOS draws no
highlight of its own over a list row that carries the surface colour, so a
row that opens a page or a link is never a `NavigationLink`, a `Link` or a
bare `Button`: it is a `RowButton`. `.plain` and `.borderless`, which show nothing
over content that carries its own colour, are used nowhere under
`Sources/Dish` (`InteractionFeedbackTests`). The play screens' held controls
(a face button, a stick, a rail) answer with their own held state,
`DishSize.padHeldStroke` and `DishTheme.padGlow`.

| Token | Value | Role |
|---|---|---|
| `DishMotion.pressIn` | ease out, 0.1 s | The wash and the shrink come in this time |
| `DishMotion.pressOut` | ease out, 0.25 s | They go in this time once the finger lifts, long enough for a tap to show |
| `DishMotion.pressScale` | 0.97 | How much a control that stands on its own shrinks while pressed |
| `DishMotion.trackpadTapWindow` | 0.2 s | A finger that lifts off the gamepad's touchpad within this, having stayed put, tapped it: a click |
| `DishOpacity.disabled` | 0.38 | A disabled control's content, Material's 38% |
| `DishOpacity.touchOverlayDefault` | 0.40 | Default resting opacity of superimposed virtual controls (`D-107`) |
| `DishOpacity.touchOverlayActive` | 0.75 | Active pressed opacity of superimposed virtual controls (`D-107`) |
| `DishOpacity.touchPillIdle` | 0.24 | Resting auto-faded opacity of the floating Quick-Access Pill (`D-107`) |

| Control | Style |
|---|---|
| Fluid controller and PC cards | `.card`, `DishCardActionStyle` (`.prominent`, `.tonal`, `.circle`), `DishFixButtonStyle` |
| Add a controller | `.capsule` |
| The session accessory's Dim, Open mouse, disclosure and compact recovery | `.round` |
| A row that opens a page or a link: a controller's (its strip under it), a PC's (Pair or Connect beside it), Moonlight hosts, the Lightning note, Settings' links and its Website, Source code and Privacy policy, Help's links, setup's ways in, PCs, Add my PC by address and Get Satellite, Dead zones | `RowButton` |
| A text row that acts: Find a PC, Unbind, Re-pair, Connect, Disconnect, Reconnect, Cancel and Forget This PC on a PC's page, Walk me through setup, Restore purchases and a tip, Reset to defaults, Add a Moonlight host, Connect on the address sheet | `RowButton`, its words in `DishTheme.primary`, or `DishTheme.error` for one that destroys |
| Connect, Pair, Reconnect, Try again, New code, Cancel on a card; a Moonlight host's actions | `.bordered` |
| Expanded Reconnect on the accessory, Use on setup's pad rows, Done on the pair sheet, Open Settings | `.borderedProminent` |
| Setup's Continue and Bind | `.glassProminent` |

## Symbols (`DishSymbol`)

SF Symbol names the setup chrome draws itself; a row's glyph comes from its
mapper, and the tab bar's from `tabSymbol` in `ShellMappers.swift`.

| Token | Symbol | Role |
|---|---|---|
| `DishSymbol.disclosure` | `chevron.forward` | The trailing chevron of a row that moves on |
| `DishSymbol.back` | `chevron.backward` | The toolbar's Back |
| `DishSymbol.wifi` | `wifi` | Between the phone and the PC over the Local Network primer |
| `DishSymbol.external` | `arrow.up.right` | A link that leaves Dish |
| `DishSymbol.phone` | `iphone` | The phone over the Local Network primer |
| `DishSymbol.pc` | `desktopcomputer` | The PC over the Local Network primer |
| `DishSymbol.linkArrow` | `arrow.down` | From the pad down to the PC on the review card |
| `DishSymbol.routeArrow` | `arrow.right` | Route arrow between controller and destination on a binding card |
| `DishSymbol.link` | `link` | Binding glyph for the empty binding card and bind actions |
| `DishSymbol.statusCross` | `xmark.circle.fill` | Error cross status mark on binding and controller cards |
| `DishSymbol.diagnostics` | `waveform.path.ecg` | The glyph of Settings › Setup & help › Diagnostics |
| `DishSymbol.add` | `plus` | Add a PC by address, on the Connections toolbar and Pick your PC |
| `DishSymbol.rescan` | `arrow.clockwise` | Scan beside the Connections list on an iPad |
| `DishSymbol.close` | `xmark` | The X that closes the pair sheet |
| `DishSymbol.warning` | `exclamationmark.triangle.fill` | A warning glyph on banners and callouts |
| `DishSymbol.error` | `exclamationmark.circle.fill` | A critical error glyph on banners and blockers |
| `DishSymbol.info` | `info.circle` | An informational glyph on inline callouts |
| `DishSymbol.edit` | `pencil` | Rename a controller or device |
| `DishSymbol.arrange` | `slider.horizontal.3` | Arrange the on-screen gamepad's controls |
| `DishSymbol.mouse` | `computermouse.fill` | Open mouse control |
| `DishSymbol.micMute` | `mic.slash` | DualSense mic-mute indicator on the on-screen pad |
| `DishSymbol.check` | `checkmark.circle.fill` | A confirmation toast's checkmark |
| `DishSymbol.skin` | `gamecontroller.fill` | The skin picker on the on-screen pad |
| `DishSymbol.appPlaynite` | `square.grid.3x2.fill` | Playnite app tile and detail row glyph |
| `DishSymbol.appGeneric` | `app` | Unknown-kind app tile and detail row glyph |
| `DishSymbol.allApps` | `circle.grid.3x3.fill` | Overflow `All apps` tile glyph |
| `DishSymbol.stop` | `stop.fill` | Stop picture or sound button on a Play card |
| `DishSymbol.soundIdle` | `speaker.fill` | `Sound here` toggle when sound is not here |
| `DishSymbol.soundActive` | `speaker.wave.2.fill` | `Sound here` toggle when sound plays on this device |
| `DishSymbol.soundOff` | `speaker.slash.fill` | `Sound here` toggle while sound is off everywhere or unsupported |
| `DishSymbol.picture` | `tv` | `Show here` and `No controls` play layer glyph |
| `DishSymbol.resume` | `play.fill` | Command overlay `Resume` action (`D-96`) |
| `DishSymbol.leaveStream` | `rectangle.portrait.and.arrow.right` | Command overlay `Leave stream` action (`D-96`) |
| `DishSymbol.telemetry` | `gauge.with.dots.needle.33percent` | Command overlay `Telemetry` HUD toggle (`D-96`) |
| `DishSymbol.controls` | `gamecontroller` | Command overlay `Controls` layer picker (`D-96`) |
| `DishSymbol.closeApp` | `xmark.app.fill` | Command overlay `Close app` and `Force close` actions (`D-96`) |
| `DishSymbol.desktopMode` | `cursorarrow.click.2` | Desktop mode toggle in command overlay (`D-99`) |
| `DishSymbol.keyboard` | `keyboard` | Desktop mode on-screen keyboard bar toggle (`D-99`) |
| `DishSymbol.quality` | `slider.horizontal.below.rectangle` | Stream Quick Settings control (`D-101`) |
| `DishSymbol.switchApp` | `rectangle.stack` | In-stream `Switch app` strip (`D-99`) |
| `DishSymbol.wake` | `power` | Wake-on-LAN `Wake PC` action (`D-101`) |
| `DishSymbol.sleep` | `moon.fill` | `Put PC to sleep` action (`D-101`) |
| `DishSymbol.library` | `square.grid.2x2` | Game Library grid entry (`D-104`) |
| `DishSymbol.sort` | `arrow.up.arrow.down` | Game Library sort order picker (`D-104`) |
| `DishSymbol.audioStream` | `waveform` | Live `Audio stream` sheet & tvOS drawer entry (`D-105`) |
| `DishSymbol.moveScreen` | `airplayvideo` | Chromecast / `Move screen` destination picker entry (`D-106`) |
| `DishSymbol.viewers` | `person.2.fill` | Protocol 8 multi-stream viewer roster pill (`D-109`) |
| `DishSymbol.directTouch` | `hand.point.up.left.fill` | Direct touch control mode selector (`D-107`) |
| `DishSymbol.hybridControls` | `rectangle.split.2x1.fill` | Hybrid gamepad + mouse control mode selector (`D-107`) |
| `DishSymbol.heart` | `heart.fill` | Support Dish row & drawer icon (`D-66`) |

SF Symbols has no satellite. The antenna, `antenna.radiowaves.left.and.right`
(`satelliteSymbol` in `ShellMappers.swift`), stands in for it on the
Connections tab, the session accessory and a Satellite PC's row, until the
custom glyph is drawn (`Tests/PARITY.md`).

## Images (`DishImage`)

| Token | Asset | Role |
|---|---|---|
| `DishImage.mark` | `DishMark` in `Sources/Dish/Resources/Media.xcassets` | The app mark, version B: the dish tilted 28 degrees, shown on the welcome. Rendered by `scripts/render-icon.sh` from `Resources/Dish.svg`, the fleet's SVG byte for byte, as 1x, 2x and 3x PNGs, since the asset catalog drops the SVG mask that cuts the gear ring. |
| `DishImage.adapter` | `LightningAdapter` in `Sources/Dish/Resources/Media.xcassets` | Apple's Lightning to USB Camera Adapter as a template SVG, tinted in the accent on the Wired on this iPhone sheet: the Lightning plug on its cable, the body with its USB port and its power port, and the controller's USB plug coming in. |
| `DishImage.appBigPicture` | `AppBigPicture` in `Sources/Dish/Resources/Media.xcassets` | Dish's own template SVG glyph for Steam Big Picture (a gamepad on a screen), drawn in Play card app tiles and PC detail app rows (D-91). |

## Components

Also in `Theme.swift`:

- `SectionEyebrow(title:color:)`, the tracked, upper-cased monospace eyebrow,
  in the accent to call a section out and muted otherwise.
- `StatusDot(color:)`, the 8 pt dot beside a row's second line.

The kit lives in `Sources/Dish/UI/Kit` and follows the kit rules in
[docs/UI_CONTRACT.md](docs/UI_CONTRACT.md): `Chip` (BEST, FASTEST, FAST,
ADAPTER), `RowGlyph` (the rounded tile at the head of a row),
`AdapterNoteRow` (the Lightning note: the bolt on its warning tile, the port
named, why a plain cable will not do, and the way to its sheet),
`IllustrationTile` (a symbol on its tile with an eyebrow under it, over the
Local Network primer and the adapter sheet), `SessionBar` (the
session accessory), `PinCells` (a PIN's digits in a row of cells, the
caret's cell outlined in the focus colour), `RowActions` (a card's 3-group D-49 long-press context menu with 26 pt continuous preview corners), `StatusMarkView` (a `StatusMark` beside a line: the dot of a state, or the
smallest spinner of something under way), `ControllerCardView` and `PcCardView`
(the fluid Dish 1.0 cards with `SlotMeterView`), `Messages` (`BlockerCard`,
`ErrorBanner`, `Callout`, `NotificationToastHost`, `ApplyOverlay`),
`ForgetDialog` (Forget This PC's question), `HintTip` (a hint as TipKit's own
popover, which iOS draws), and `ButtonStyles` (`PressStyle` as `.card`,
`.capsule` and `.round`, `DishCardActionStyle`, `DishFixButtonStyle`,
`RowButton`, and `selectedRow(_:)`).

Words are not design values but follow the same rule: a view reads them from
`L10n` ([Sources/Dish/L10n](Sources/Dish/L10n)), never from a literal, and the
derivations between model and view (a row's text, a dot's colour, an enabled
flag) are pure functions under
[Sources/Dish/UI/Mappers](Sources/Dish/UI/Mappers), tested in
`Tests/DishTests/Mappers`.

## How to use

```swift
import SwiftUI

struct MyRow: View {
    let state: ConnectionRowState

    var body: some View {
        HStack(spacing: DishSpace.s6) {
            RowGlyph(symbol: state.symbol)
            Text(state.name)
                .font(DishFont.mono)
                .foregroundStyle(DishTheme.onSurface)
        }
    }
}
```
