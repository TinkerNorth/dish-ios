// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// One controller on the dim's session card: its name and its level.
struct DimPadRow: Equatable, Identifiable {
    let id: String
    let name: String
    let battery: String
}

/// The dim's session card (D-73: warm monochrome OLED `dimText`, zero cyan chrome).
struct DimCardState: Equatable {
    let pcName: String
    let line: String
    let dot: Color
    let lineColor: Color
    let pads: [DimPadRow]
}

/// C5, the burn-in-safe OLED low-power dim (D-73, D-80): true `#000000` canvas,
/// warm `#8F8A80` foreground, Halton(2, 3) drift every 2000 ms, 10 s wake hint
/// fade-out, multi-PC session summary, and compact landscape arrangement.
struct DimCoverState: Equatable {
    let eyebrow: String
    let clock: String
    /// Nil while no session is up.
    let card: DimCardState?
    let wake: String
    let footnote: String
    let driftX: CGFloat
    let driftY: CGFloat
    let wakeHintOpacity: Double
    let compactHeight: Bool
}

/// Safe screen-space drift travel in points (Halton(2, 3) normalized ±1 -> ±16 pt).
private let dimDriftAmplitudePt: CGFloat = 16

/// The whole, for a test or a preview that holds one.
func dimCoverState(facts: ShellFacts, compactHeight: Bool = false, words: L10n = .app) -> DimCoverState {
    dimCoverState(
        sessions: facts.sessions,
        controllers: facts.controllers,
        now: facts.now,
        drift: facts.dimDrift,
        compactHeight: compactHeight,
        words: words
    )
}

func dimCoverState(
    session: SessionFact?,
    controllers: [ControllerFact],
    now: Date,
    drift: DimDriftFact = .initial,
    compactHeight: Bool = false,
    words: L10n = .app
) -> DimCoverState {
    dimCoverState(
        sessions: session.map { [$0] } ?? [],
        controllers: controllers,
        now: now,
        drift: drift,
        compactHeight: compactHeight,
        words: words
    )
}

func dimCoverState(
    sessions: [SessionFact],
    controllers: [ControllerFact],
    now: Date,
    drift: DimDriftFact = .initial,
    compactHeight: Bool = false,
    words: L10n = .app
) -> DimCoverState {
    DimCoverState(
        eyebrow: words.lowPower,
        clock: dimClock(now),
        card: dimCard(sessions, controllers: controllers, words: words),
        wake: words.tapToWake,
        footnote: words.dimFootnote,
        driftX: CGFloat(drift.offsetX) * dimDriftAmplitudePt,
        driftY: CGFloat(drift.offsetY) * dimDriftAmplitudePt,
        wakeHintOpacity: drift.wakeHintOpacity,
        compactHeight: compactHeight
    )
}

/// The time as the person's locale writes it, hours and minutes.
func dimClock(_ now: Date) -> String {
    now.formatted(date: .omitted, time: .shortened)
}

/// The card carries the accessory's own line (single or multi-PC) in OLED-safe
/// warm monochrome `dimText` (zero cyan/blue chrome, D-73).
private func dimCard(_ sessions: [SessionFact], controllers: [ControllerFact], words: L10n) -> DimCardState? {
    guard let bar = sessionBarState(sessions: sessions, words: words) else { return nil }
    let pads = controllers.compactMap { dimPadRow($0, words: words) }
    switch bar {
    case let .streaming(pcName, line, _, _, _, _):
        return DimCardState(pcName: pcName, line: line, dot: DishTheme.dimText, lineColor: DishTheme.dimText, pads: pads)
    case let .problem(pcName, line, _, _):
        return DimCardState(pcName: pcName, line: line, dot: DishTheme.error, lineColor: DishTheme.error, pads: pads)
    case let .reconnecting(pcName, line):
        return DimCardState(pcName: pcName, line: line, dot: DishTheme.dimText, lineColor: DishTheme.dimText, pads: pads)
    case let .multi(multi):
        let color = multi.hasProblems ? DishTheme.error : DishTheme.dimText
        return DimCardState(pcName: multi.title, line: multi.line, dot: color, lineColor: color, pads: pads)
    }
}

/// A bound controller with a level; the rest are left off the card.
private func dimPadRow(_ controller: ControllerFact, words: L10n) -> DimPadRow? {
    guard controller.destination != nil, let percent = controller.batteryPercent else { return nil }
    return DimPadRow(id: controller.id, name: controllerName(controller, words: words), battery: words.batteryPercent(percent))
}
