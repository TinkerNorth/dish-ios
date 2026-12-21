// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// One hardware capability icon in a controller card's `Supports` strip (D-66, D-88).
struct ControllerCapabilityGlyph: Equatable, Identifiable {
    let id: String
    let symbol: String
    let label: String
}

/// Hardware/navigation action button at the foot of a controller card (`Bind` or `Open binding`).
/// Zero play buttons (`Open gamepad` lives strictly on `BindingCardView` and `EditBindingPage`).
struct ControllerCardAction: Equatable {
    let title: String
    let symbol: String
    let emphasis: CardActionEmphasis
    let page: Page
}

/// Two hardware-focused facts on a D-88 controller card (`controller-card.json`):
/// `Supports` (monochrome OS-reachable hardware capability glyphs, max 5 on iOS,
/// fallback `Sticks & buttons`) and `Binding` (V-14 finite-first status & destination).
struct ControllerCardFacts: Equatable {
    let supportsLabel: String
    let capabilities: [ControllerCapabilityGlyph]
    let fallbackSupportsText: String
    let supportsAccessibilityLabel: String
    let bindingLabel: String
    let bindingValue: String
    let bindingColor: Color
    let bindingMark: StatusMark?
}

/// Dish D-88 hardware-focused controller card state (`controller-card.json`):
/// Slot 2 carries hardware readiness ONLY (`Connected`, `Can't be read`, `Not connected`);
/// facts carry `Supports` + `Binding`; action bar offers at most one hardware/navigation
/// action (`Bind` or `Open binding`) and collapses cleanly on `C13` and unbound `C15`.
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
    let facts: ControllerCardFacts
    let action: ControllerCardAction?
    let page: Page?
    let actions: RowActionsState<ControllerAction>
    /// D-71 streaming confirmation vs idle Undo toast state for card-menu Unbind.
    let unbind: UnbindControlState?

    var hasActionBar: Bool {
        action != nil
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
    port: DevicePort = .usbC,
    words: L10n = .app
) -> ControllerCardState {
    let status = controllerHardwareStatus(controller, words: words)
    let facts = controllerHardwareFacts(controller, apply: apply, words: words)
    return ControllerCardState(
        id: controller.id,
        symbol: cardControllerSymbol(controller.link),
        name: controllerCardName(controller, words: words),
        detail: controllerCardConnectionDetail(controller.link, port: port, words: words),
        battery: controller.connected ? controller.batteryPercent.map(words.batteryPercent) : nil,
        batteryColor: cardBatteryColor(controller.batteryPercent),
        mark: status.mark,
        statusText: status.text,
        statusColor: status.color,
        facts: facts,
        action: controllerHardwareAction(controller, words: words),
        page: controller.supported ? .controller(id: controller.id) : nil,
        actions: controllerRowActions(controller, paired: paired, words: words),
        unbind: controller.supported ? controllerUnbindControl(controller, words: words) : nil
    )
}

/// Hardware capabilities in canonical `controller-card.json` order (D-66 honest on iOS:
/// Motion, Touchpad, Rumble, Adaptive triggers, Light bar — NEVER Mic or Speaker).
func controllerSupportCapabilities(_ controller: ControllerFact, words: L10n = .app) -> [ControllerCapabilityGlyph] {
    guard controller.supported else { return [] }
    let switches = Set(controller.features.map(\.feature))
    var items: [ControllerCapabilityGlyph] = []
    if switches.contains(.motion) {
        items.append(ControllerCapabilityGlyph(id: "motion", symbol: functionSymbol(.motion), label: words.setupMotion))
    }
    if switches.contains(.touchpad) || controller.trackpads != nil || controller.link == .onScreen {
        items.append(ControllerCapabilityGlyph(id: "touchpad", symbol: functionSymbol(.touchpad), label: words.carriesTouchpad))
    }
    if switches.contains(.rumble) {
        items.append(ControllerCapabilityGlyph(id: "rumble", symbol: functionSymbol(.rumble), label: words.carriesRumble))
    }
    if switches.contains(.triggerEffects) {
        items.append(ControllerCapabilityGlyph(
            id: "triggers",
            symbol: functionSymbol(.triggerEffects),
            label: words.adaptiveTriggers
        ))
    }
    if switches.contains(.lightbar) {
        items.append(ControllerCapabilityGlyph(id: "lightbar", symbol: functionSymbol(.lightbar), label: words.lightBar))
    }
    return items
}

/// Finite-first (`V-14`) binding summary shared by `ControllerCardView` and `ControllerPage`.
func controllerBindingReadout(
    _ controller: ControllerFact,
    apply: ApplyFact? = nil,
    words: L10n = .app
) -> (value: String, color: Color, mark: StatusMark?) {
    guard let destination = controller.destination else {
        return (words.notBound, DishTheme.muted, nil)
    }
    let applyRunning = if let apply, apply.slotId == controller.id, case .running = apply.progress {
        true
    } else {
        false
    }
    if applyRunning || destination.updating || destination.health == .connecting {
        return (words.checkingWith(destination.name), DishTheme.muted, .busy)
    }
    if controller.connected, destination.health == .online {
        return (words.streamingTo(destination.name), DishTheme.onSurface, .dot(DishTheme.success))
    }
    return (words.waitingWithTimeLeft(destination.name), DishTheme.muted, .ring(DishTheme.muted))
}

private struct HardwareStatusSummary {
    let mark: StatusMark
    let text: String
    let color: Color
}

private func controllerHardwareStatus(_ controller: ControllerFact, words: L10n) -> HardwareStatusSummary {
    if !controller.supported {
        return HardwareStatusSummary(mark: .cross(DishTheme.error), text: words.cantBeRead, color: DishTheme.error)
    }
    if !controller.connected {
        return HardwareStatusSummary(mark: .ring(DishTheme.muted), text: words.notConnected, color: DishTheme.muted)
    }
    return HardwareStatusSummary(mark: .ring(DishTheme.primary), text: words.setupConnected, color: DishTheme.onSurface)
}

private func controllerHardwareFacts(
    _ controller: ControllerFact,
    apply: ApplyFact?,
    words: L10n
) -> ControllerCardFacts {
    let capabilities = controllerSupportCapabilities(controller, words: words)
    let supportsA11y = capabilities.isEmpty
        ? words.sticksAndButtons
        : capabilities.map(\.label).joined(separator: ", ")
    let binding = controllerBindingReadout(controller, apply: apply, words: words)
    return ControllerCardFacts(
        supportsLabel: words.supports,
        capabilities: capabilities,
        fallbackSupportsText: words.sticksAndButtons,
        supportsAccessibilityLabel: "\(words.supports): \(supportsA11y)",
        bindingLabel: words.binding,
        bindingValue: binding.value,
        bindingColor: binding.color,
        bindingMark: binding.mark
    )
}

private func controllerHardwareAction(_ controller: ControllerFact, words: L10n) -> ControllerCardAction? {
    guard controller.supported else { return nil }
    let editPage = Page.editBinding(controllerId: controller.id, preselectedPcId: nil)
    if controller.destination != nil {
        return ControllerCardAction(
            title: words.openBinding,
            symbol: DishSymbol.arrange,
            emphasis: .tonal,
            page: editPage
        )
    }
    guard controller.connected else { return nil }
    return ControllerCardAction(
        title: words.setupBind,
        symbol: DishSymbol.link,
        emphasis: .prominent,
        page: editPage
    )
}

func controllerCardName(_ controller: ControllerFact, words: L10n = .app) -> String {
    if controller.link == .onScreen {
        return controller.name.isEmpty ? words.onScreenController : controller.name
    }
    return controller.name
}

private func controllerCardConnectionDetail(_ link: ControllerLink, port: DevicePort, words: L10n) -> String {
    switch link {
    case .usbC: wiredLinkWord(port, words: words)
    case .bluetooth: words.linkBluetooth
    case .onScreen: words.thisPhone
    }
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
