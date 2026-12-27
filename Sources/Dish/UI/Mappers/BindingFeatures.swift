// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation

struct BindingFeatureRow: Equatable {
    let title: String
    let items: [BindingGlyph]
    let destination: String

    var spoken: String {
        let values = items.isEmpty ? ["–"] : items.map(\.label)
        return ([title, destination] + values).joined(separator: ", ")
    }
}

struct BindingFeatures: Equatable {
    let sent: BindingFeatureRow
    let received: BindingFeatureRow

    init(to destination: String, sent: [BindingGlyph] = [], received: [BindingGlyph] = [], words: L10n) {
        self.sent = BindingFeatureRow(title: words.toPC, items: sent, destination: destination)
        self.received = BindingFeatureRow(title: words.fromPC, items: received, destination: destination)
    }
}

typealias BindingGlyph = ControllerCapabilityGlyph

func bindingFeatures(
    _ controller: ControllerFact,
    pc: ConnectionFact?,
    live: Bool,
    destination: String,
    forwarding: ForwardingFlags,
    words: L10n
) -> BindingFeatures {
    guard live else { return BindingFeatures(to: destination, words: words) }
    let type = resolvedEmulatedPadForCapabilities(
        controller: controller,
        emulateAs: controller.emulateAs,
        selectedPc: pc,
        hostEmulateType: nil
    )
    let inputs = capabilityInputs(controller: controller, emulateAs: type, destination: pc, forwarding: forwarding)
    let enabled = Set(solveCapabilities(inputs).filter { $0.verdict == .available }.map(\.feature))
    var sent = [BindingGlyph(id: "gamepad", symbol: "gamecontroller.fill", label: words.sticksAndButtons)]
    if enabled.contains(.motion), motionIndicator(controller, switchOn: true) == .forwarding, pc?.features?.motion != false {
        sent.append(BindingGlyph(id: "motion", symbol: functionSymbol(.motion), label: words.setupMotion))
    }
    if enabled.contains(.touchpad) {
        sent.append(BindingGlyph(id: "touchpad", symbol: functionSymbol(.touchpad), label: words.carriesTouchpad))
    }
    if enabled.contains(.extendedButtons) {
        sent.append(BindingGlyph(id: "extended", symbol: "plus.rectangle.on.rectangle", label: words.extendedButtons))
    }
    let received = bindingReturns(controller, enabled: enabled, forwarding: forwarding, words: words)
    return BindingFeatures(to: destination, sent: sent, received: received, words: words)
}

private func bindingReturns(
    _ controller: ControllerFact,
    enabled: Set<CapFeature>,
    forwarding: ForwardingFlags,
    words: L10n
) -> [BindingGlyph] {
    let on = Set(controller.features.filter(\.enabled).map(\.feature))
    let candidates: [(CapFeature, SlotSwitch, Bool, String)] = [
        (.rumble, .rumble, forwarding.rumble, "rumble"),
        (.triggerEffects, .triggerEffects, forwarding.triggerEffects, "triggers"),
        (.lightbar, .lightbar, forwarding.lightbar, "lightbar"),
        (.playerLeds, .playerLeds, forwarding.playerLeds, "playerLeds")
    ]
    return candidates.compactMap { feature, control, allowed, key in
        guard allowed, enabled.contains(feature), on.contains(control) else { return nil }
        return BindingGlyph(id: key, symbol: functionSymbol(control), label: functionTitle(control, words: words))
    }
}

struct BindingRateItem: Identifiable {
    let title: String
    let symbol: String?
    let value: String

    var id: String {
        title
    }
}

enum BindingRateKind: Equatable {
    case input
    case physicalMotion
    case onScreen
    case touch
}

func bindingRateKind(_ controller: ControllerFact) -> BindingRateKind {
    let hasMotion = controller.features.contains { $0.feature == .motion }
    if controller.link == .onScreen {
        return hasMotion ? .onScreen : .touch
    }
    return hasMotion ? .physicalMotion : .input
}

func bindingRates(
    _ kind: BindingRateKind,
    _ rates: PadRates?,
    latencyMs: Int?,
    words: L10n = .app
) -> (text: String, spoken: String, items: [BindingRateItem]) {
    var parts: [BindingRateItem] = []
    if let rates {
        if kind == .input || kind == .physicalMotion {
            parts.append(BindingRateItem(title: words.inputRate, symbol: "gamecontroller.fill", value: words.hertz(rates.reportHz)))
        }
        if kind == .onScreen || kind == .physicalMotion {
            parts.append(BindingRateItem(title: words.motionRate, symbol: functionSymbol(.motion), value: words.hertz(rates.motionHz)))
        }
        if kind == .onScreen || kind == .touch {
            parts.append(BindingRateItem(title: words.touch, symbol: functionSymbol(.touchpad), value: words.hertz(rates.touchHz)))
        }
    }
    if let latencyMs {
        parts.append(BindingRateItem(title: words.roundTrip, symbol: nil, value: words.latency(latencyMs)))
    }
    guard !parts.isEmpty else { return ("–", "–", []) }
    let text = parts.map(\.value).joined(separator: lineSeparator)
    let spoken = parts.map { "\($0.title) \($0.value)" }.joined(separator: ", ")
    return (text, spoken, parts)
}
