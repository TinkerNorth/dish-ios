// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Pure helpers for `TVControllersView` and `TVControllerDetailView`.
package struct TVControllerRowState: Identifiable {
    package let id: String
    package let name: String
    package let summary: String
    package let iconColor: Color
    package let detailColor: Color
    package let batteryText: String?
}

package func tvControllerRows(
    controllers: [ControllerFact],
    words: L10n = .app
) -> [TVControllerRowState] {
    controllers.filter { $0.id != onScreenSlotId }.map { pad in
        var parts: [String] = []
        if !pad.connected {
            parts.append(words.notConnected)
        } else if !pad.supported {
            parts.append(words.notSupported)
        } else if let dest = pad.destination {
            parts.append(words.streamingTo(dest.name))
        } else {
            parts.append(words.notBound)
        }
        parts.append(tvEmulatedPadLabel(pad.emulateAs, words: words))
        return TVControllerRowState(
            id: pad.id,
            name: pad.name,
            summary: parts.joined(separator: lineSeparator),
            iconColor: pad.connected ? DishTheme.primary : DishTheme.muted,
            detailColor: pad.connected ? DishTheme.muted : DishTheme.disabled,
            batteryText: pad.batteryPercent.map(words.batteryPercent)
        )
    }
}

package struct TVControllerDetailState {
    package let controller: ControllerFact?
    package let title: String
    package let zones: DeadzoneSetting
    package let stickButtonLabel: String
    package let triggerButtonLabel: String
}

package func tvControllerDetailState(
    slotId: String,
    facts: ControllersFacts,
    words: L10n = .app
) -> TVControllerDetailState {
    let pad = facts.controllers.first { $0.id == slotId }
    let zones = facts.deadzones[slotId] ?? .defaults
    return TVControllerDetailState(
        controller: pad,
        title: pad?.name ?? words.controller,
        zones: zones,
        stickButtonLabel: [words.stickDeadZone, words.percent(zones.stickPercent)].joined(separator: lineSeparator),
        triggerButtonLabel: [words.triggerDeadZone, words.percent(zones.triggerPercent)].joined(separator: lineSeparator)
    )
}

package func tvNextDeadzone(after current: Int) -> Int {
    let steps = [0, 5, 10, 15, 20, 25]
    guard let idx = steps.firstIndex(where: { $0 >= current }) else { return 0 }
    return steps[(idx + 1) % steps.count]
}

package func tvEmulatedPadLabel(_ pad: EmulatedPad, words: L10n = .app) -> String {
    switch pad {
    case .xboxWireless: words.skinXbox
    case .dualShock4: words.skinPlayStation
    case .dualSense, .dualSenseEdge: words.skinDualSense
    case .switchPro: words.skinSwitch
    }
}

package func tvSwitchLabel(_ feature: SlotSwitch, words: L10n = .app) -> String {
    switch feature {
    case .motion: words.motionSectionTitle
    case .rumble: words.rumbleSectionTitle
    case .triggerEffects: words.adaptiveTriggers
    case .touchpad: words.clusterTouchpad
    case .lightbar: words.lightBarSectionTitle
    case .playerLeds: words.playerLeds
    }
}

package func tvToggleStatusColor(_ isOn: Bool) -> Color {
    isOn ? DishTheme.primary : DishTheme.muted
}

package func tvDisplayedAppleTVName(_ name: String, words: L10n = .app) -> String {
    name.isEmpty ? words.appleTV : name
}

/// Pure helpers for `TVDiagnosticsView`, `TVLicensesView`, and `TVMultiStreamJoinDrawer`.
package func tvCalibratedLatencyText(_ ms: Int?, words: L10n = .app) -> String {
    ms.map(words.latency) ?? words.notAvailable
}

package func tvLocalNetworkStatusText(_ status: LocalNetworkStatus, words: L10n = .app) -> String {
    switch status {
    case .allowed: words.localNetworkAllowed
    case .denied: words.localNetworkDenied
    case .unknown: words.localNetworkNotAsked
    }
}

package func tvDiagnosticsEventSummary(_ event: DiagnosticsEvent, words: L10n = .app) -> String {
    let subjectText: String = switch event.subject {
    case let .named(name): name
    case .onScreenGamepad: words.onScreenController
    }
    switch event.kind {
    case .linkAppeared: return words.eventLinkAppeared(subjectText, String(describing: event.to))
    case .linkChanged: return words.eventLinkChanged(subjectText, String(describing: event.from), String(describing: event.to))
    case .linkRemoved: return words.eventLinkRemoved(subjectText)
    case .padAttached: return words.eventPadAttached(subjectText)
    case .padDetached: return words.eventPadDetached(subjectText)
    case .padBound: return words.eventPadBound(subjectText, event.host)
    case .padUnbound: return words.eventPadUnbound(subjectText, event.host)
    }
}

package func tvLicenseNoticeText(_ noticeText: String?, words: L10n = .app) -> String {
    noticeText ?? words.licenseManifestUnreadable
}

package func tvTelemetryLineColor(index: Int) -> Color {
    index == 0 ? DishTheme.telemetryHudText : DishTheme.telemetryHudMuted
}

package func tvMultiStreamPcName(pcs: [PcScreenFact], pcId: String) -> String {
    pcs.first { $0.id == pcId }?.pcName ?? ""
}

package func tvMultiStreamEnabledTint(_ enabled: Bool) -> Color {
    enabled ? DishTheme.primary : DishTheme.disabled
}

package func tvMultiStreamEnabledTextColor(_ enabled: Bool) -> Color {
    enabled ? DishTheme.onSurface : DishTheme.disabled
}

package func tvMultiStreamTakeOverActionTitle(_ title: String?, words: L10n = .app) -> String {
    title ?? words.takeOverScreenAction
}
