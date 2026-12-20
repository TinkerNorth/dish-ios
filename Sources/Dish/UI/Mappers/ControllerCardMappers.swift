// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Inline fix link beside a controller card's status line.
struct ControllerCardFix: Equatable {
    let title: String
    let tint: Color
    let action: ControllerAction
}

/// Action taken when tapping a controller card's primary button.
enum ControllerCardButtonAction: Equatable {
    case perform(ControllerAction)
    case open(Page)
}

/// Primary button in a controller card's action bar.
struct ControllerCardButton: Equatable {
    let title: String
    let symbol: String
    let emphasis: CardActionEmphasis
    let action: ControllerCardButtonAction
}

/// Secondary Configure binding control on a controller card.
struct ControllerCardConfigure: Equatable {
    let title: String
    let page: Page
}

/// Fact strip of a controller card: destination, emulation type, and optional rates.
struct ControllerCardFacts: Equatable {
    let destinationLabel: String
    let destinationValue: String
    let destinationMono: Bool
    let destinationMark: StatusMark
    let emulateLabel: String
    let emulateValue: String
    let ratesLabel: String?
    let ratesValue: String?
}

/// Dish 1.0 fluid controller card state (D-62, D-63; covers C0–C32 minus iOS-impossible states).
struct ControllerCardState: Equatable, Identifiable {
    let id: String
    let symbol: String
    let name: String
    let detail: String
    let battery: String?
    let batteryColor: Color
    let mark: StatusMark
    let statusText: String
    let statusColor: Color
    let fix: ControllerCardFix?
    let facts: ControllerCardFacts?
    let primaryAction: ControllerCardButton?
    let configure: ControllerCardConfigure?
    let page: Page?
    let actions: RowActionsState<ControllerAction>
    /// D-71 streaming confirmation vs idle Undo toast state for card-menu Unbind.
    let unbind: UnbindControlState?

    /// True when the action bar renders at least one control (collapses on C15).
    var hasActionBar: Bool {
        primaryAction != nil || configure != nil
    }
}

/// Empty controller card (C0).
struct EmptyControllerCardState: Equatable {
    let symbol: String
    let title: String
    let body: String
    let addTitle: String
}

func emptyControllerCardState(words: L10n = .app) -> EmptyControllerCardState {
    EmptyControllerCardState(
        symbol: "gamecontroller.fill",
        title: words.noControllersConnected,
        body: words.noControllersConnectedBody,
        addTitle: words.addAController
    )
}

func controllerCardState(
    _ controller: ControllerFact,
    apply: ApplyFact? = nil,
    paired: [ConnectionFact] = [],
    pads: [PadDiagnostics] = [],
    port: DevicePort = .usbC,
    words: L10n = .app
) -> ControllerCardState {
    let status = controllerCardStatus(controller, apply: apply, words: words)
    let actions = controllerRowActions(controller, paired: paired, words: words)
    return ControllerCardState(
        id: controller.id,
        symbol: cardControllerSymbol(controller.link),
        name: controllerName(controller, words: words),
        detail: linkWord(controller.link, port: port, words: words),
        battery: controller.batteryPercent.map(words.batteryPercent),
        batteryColor: cardBatteryColor(controller.batteryPercent),
        mark: status.mark,
        statusText: status.text,
        statusColor: status.color,
        fix: status.fix,
        facts: controller.supported ? controllerCardFacts(controller, pads: pads, words: words) : nil,
        primaryAction: controllerPrimaryAction(controller, paired: paired, words: words),
        configure: controllerConfigureButton(controller, paired: paired, words: words),
        page: controller.supported ? .controller(id: controller.id) : nil,
        actions: actions,
        unbind: controller.supported ? controllerUnbindControl(controller, words: words) : nil
    )
}

private struct CardStatusSummary {
    let mark: StatusMark
    let text: String
    let color: Color
    let fix: ControllerCardFix?
}

private func controllerCardStatus(
    _ controller: ControllerFact,
    apply: ApplyFact?,
    words: L10n
) -> CardStatusSummary {
    if let apply, apply.slotId == controller.id {
        switch apply.progress {
        case .running:
            return CardStatusSummary(mark: .busy, text: words.applyingBinding, color: DishTheme.muted, fix: nil)
        case let .failed(failure):
            let fix = ControllerCardFix(
                title: words.tryAgain,
                tint: DishTheme.error,
                action: .bind(slotId: controller.id, connectionId: apply.connectionId)
            )
            return CardStatusSummary(
                mark: .dot(DishTheme.error),
                text: applyFailureText(failure, words: words),
                color: DishTheme.error,
                fix: fix
            )
        case .idle, .done:
            break
        }
    }
    guard controller.supported else {
        return CardStatusSummary(mark: .dot(DishTheme.warning), text: words.cantBeReadOnIPhone, color: DishTheme.warning, fix: nil)
    }
    guard let destination = controller.destination else {
        return CardStatusSummary(mark: .dot(DishTheme.muted), text: words.notBound, color: DishTheme.muted, fix: nil)
    }
    switch destination.health {
    case .online:
        return CardStatusSummary(mark: .dot(DishTheme.success), text: words.streaming, color: DishTheme.success, fix: nil)
    case .connecting:
        return CardStatusSummary(mark: .busy, text: words.connecting, color: DishTheme.muted, fix: nil)
    case .lost:
        let fix = destination.id.isEmpty
            ? nil
            : ControllerCardFix(title: words.reconnect, tint: DishTheme.error, action: .reconnect(connectionId: destination.id))
        return CardStatusSummary(mark: .dot(DishTheme.error), text: words.connectionLost, color: DishTheme.error, fix: fix)
    }
}

private func controllerCardFacts(
    _ controller: ControllerFact,
    pads: [PadDiagnostics],
    words: L10n
) -> ControllerCardFacts {
    let reading = pads.first { $0.controller.id == controller.id && $0.reports > 0 }
    let ratesValue = reading.map { words.hertz($0.rates.reportHz) }
    return ControllerCardFacts(
        destinationLabel: words.sendsTo,
        destinationValue: controller.destination?.name ?? words.notBound,
        destinationMono: controller.destination != nil,
        destinationMark: destinationMark(controller.destination?.health),
        emulateLabel: words.setupEmulateAs,
        emulateValue: emulatedPadName(controller.emulateAs, words: words),
        ratesLabel: ratesValue == nil ? nil : words.rates,
        ratesValue: ratesValue
    )
}

private func controllerConfigureButton(
    _ controller: ControllerFact,
    paired: [ConnectionFact],
    words: L10n
) -> ControllerCardConfigure? {
    guard controller.supported else { return nil }
    // When unbound with paired PCs, primary action is already "Bind" -> unified page.
    if controller.destination == nil, !paired.isEmpty {
        return nil
    }
    return ControllerCardConfigure(title: words.configureBinding, page: .controller(id: controller.id))
}

private func controllerPrimaryAction(
    _ controller: ControllerFact,
    paired: [ConnectionFact],
    words: L10n
) -> ControllerCardButton? {
    guard controller.supported else { return nil }
    if opensGamepad(controller) {
        return ControllerCardButton(
            title: words.openGamepad,
            symbol: "gamecontroller.fill",
            emphasis: .tonal,
            action: .perform(.openGamepad)
        )
    }
    if let surface = controller.surfaces.first {
        return ControllerCardButton(
            title: openSurfaceTitle(surface, words: words),
            symbol: playScreenSymbol(surface),
            emphasis: .tonal,
            action: .perform(.openSurface(slotId: controller.id, screen: surface))
        )
    }
    if let destination = controller.destination {
        if destination.health == .lost, !destination.id.isEmpty {
            return ControllerCardButton(
                title: words.reconnect,
                symbol: DishSymbol.rescan,
                emphasis: .prominent,
                action: .perform(.reconnect(connectionId: destination.id))
            )
        }
        return nil
    }
    if !paired.isEmpty {
        return ControllerCardButton(
            title: words.setupBind,
            symbol: RowActionSymbol.bind,
            emphasis: .prominent,
            action: .open(.controller(id: controller.id))
        )
    }
    return ControllerCardButton(
        title: words.addAConnection,
        symbol: RowActionSymbol.pair,
        emphasis: .tonal,
        action: .perform(.findPC)
    )
}

private func cardControllerSymbol(_ link: ControllerLink) -> String {
    switch link {
    case .usbC, .bluetooth: "gamecontroller.fill"
    case .onScreen: "iphone"
    }
}

private func cardBatteryColor(_ percent: Int?) -> Color {
    guard let percent else { return DishTheme.muted }
    return percent <= 15 ? DishTheme.error : DishTheme.muted
}
