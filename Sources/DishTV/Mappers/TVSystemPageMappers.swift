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
    /// A PC the controller can be bound to, and whether it is.
    package struct Destination: Identifiable {
        package let id: String
        package let name: String
        package let isBound: Bool
    }

    package struct Emulation: Identifiable {
        package let pad: EmulatedPad
        package let label: String
        package let selected: Bool
        package var id: EmulatedPad {
            pad
        }
    }

    package struct Feature: Identifiable {
        package let feature: SlotSwitch
        package let label: String
        package let enabled: Bool
        package let statusText: String
        package let statusColor: Color
        package var id: SlotSwitch {
            feature
        }
    }

    package let controller: ControllerFact?
    package let title: String
    package let zones: DeadzoneSetting
    package let stickButtonLabel: String
    package let triggerButtonLabel: String
    package let destinations: [Destination]
    /// What the destination section says instead of rows.
    package let noDestinationsText: String?
    package let canUnbind: Bool
    package let emulations: [Emulation]
    package let features: [Feature]
    /// The on-screen gamepad is never forgotten.
    package let canForget: Bool
}

package func tvControllerDetailState(
    slotId: String,
    facts: ControllersFacts,
    pcs: [ConnectionFact],
    words: L10n = .app
) -> TVControllerDetailState {
    let pad = facts.controllers.first { $0.id == slotId }
    let zones = facts.deadzones[slotId] ?? .defaults
    let features = (pad?.features ?? []).map { item in
        TVControllerDetailState.Feature(
            feature: item.feature,
            label: tvSwitchLabel(item.feature, words: words),
            enabled: item.enabled,
            statusText: item.enabled ? words.capabilityActive : words.off,
            statusColor: tvToggleStatusColor(item.enabled)
        )
    }
    return TVControllerDetailState(
        controller: pad,
        title: pad?.name ?? words.controller,
        zones: zones,
        stickButtonLabel: [words.stickDeadZone, words.percent(zones.stickPercent)].joined(separator: lineSeparator),
        triggerButtonLabel: [words.triggerDeadZone, words.percent(zones.triggerPercent)].joined(separator: lineSeparator),
        destinations: pcs.map { pc in
            TVControllerDetailState.Destination(id: pc.id, name: tvConnectionRowName(pc), isBound: pad?.destination?.id == pc.id)
        },
        noDestinationsText: pcs.isEmpty ? words.pairAPCToBind : nil,
        canUnbind: !pcs.isEmpty && pad?.destination != nil,
        emulations: EmulatedPad.allCases.map { choice in
            TVControllerDetailState.Emulation(
                pad: choice,
                label: tvEmulatedPadLabel(choice, words: words),
                selected: pad?.emulateAs == choice
            )
        },
        features: features,
        canForget: pad?.id != onScreenSlotId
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

/// What Select on the Light bar row of Settings switches it to.
package func tvToggledLightbarMode(_ forwarding: ForwardingFlags) -> LightbarMode {
    forwarding.lightbar ? .off : .followGame
}

/// Whether the Settings Steam Controllers over Bluetooth row shows as active.
package func tvSteamBluetoothEnabled(_ status: SteamBluetoothStatus) -> Bool {
    status != .off
}

/// One telemetry HUD default button on `TVSettingsView`.
package struct TVTelemetryModeOption: Equatable, Identifiable {
    package let mode: TelemetryHudMode
    package let title: String
    package let selected: Bool

    package var id: TelemetryHudMode {
        mode
    }
}

package func tvTelemetryModeOptions(current: TelemetryHudMode, words: L10n = .app) -> [TVTelemetryModeOption] {
    [
        TVTelemetryModeOption(mode: .off, title: words.off, selected: current == .off),
        TVTelemetryModeOption(mode: .compact, title: words.telemetryCompact, selected: current == .compact),
        TVTelemetryModeOption(mode: .full, title: words.telemetryFull, selected: current == .full)
    ]
}

package func tvDisplayedAppleTVName(_ name: String, words: L10n = .app) -> String {
    name.isEmpty ? words.appleTV : name
}

/// Pure derived view state for the PCs section of `TVDiagnosticsView`.
package struct TVDiagnosticsPcsState {
    package struct Row: Identifiable {
        package let screen: PcScreenFact
        package let name: String
        package let pipeline: String
        package var id: String {
            screen.id
        }
    }

    package let rows: [Row]
    /// What the section says instead of rows.
    package let emptyText: String?
}

package func tvDiagnosticsPcsState(pcs: [PcScreenFact], words: L10n = .app) -> TVDiagnosticsPcsState {
    TVDiagnosticsPcsState(
        rows: pcs.map { pc in
            TVDiagnosticsPcsState.Row(screen: pc, name: pc.pcName, pipeline: tvHostPipelineSummary(screen: pc, words: words))
        },
        emptyText: pcs.isEmpty ? words.noPCsForDiagnostics : nil
    )
}

/// Pure derived view state for `TVSupportView`.
package struct TVSupportPageState {
    package struct Tip: Identifiable {
        package let tier: TipTier
        package let title: String
        /// StoreKit's own localized price, unchanged.
        package let price: String
        package var id: TipTier {
            tier
        }
    }

    package enum Shelf {
        case loading
        case unavailable(message: String, retry: String)
        case tips([Tip])
    }

    /// The word under the tips after a tip or a Restore.
    package struct Notice {
        package let text: String
        package let font: Font
        package let color: Color
    }

    package let shelf: Shelf
    package let notice: Notice?
    /// A tip or a Restore is waiting on the App Store.
    package let busy: Bool
}

package func tvSupportPageState(support: SupportFacts, words: L10n = .app) -> TVSupportPageState {
    let shelf: TVSupportPageState.Shelf = switch support.shelf {
    case .loading:
        .loading
    case .unavailable:
        .unavailable(message: words.tipsUnavailable, retry: words.tryAgain)
    case let .ready(products):
        .tips(products.map { TVSupportPageState.Tip(tier: $0.tier, title: tvTipTitle($0.tier, words: words), price: $0.displayPrice) })
    }
    return TVSupportPageState(shelf: shelf, notice: tvSupportNotice(support.moment, words: words), busy: support.busy)
}

private func tvTipTitle(_ tier: TipTier, words: L10n) -> String {
    switch tier {
    case .small: words.smallTip
    case .medium: words.mediumTip
    case .large: words.largeTip
    }
}

private func tvSupportNotice(_ moment: TipMoment, words: L10n) -> TVSupportPageState.Notice? {
    switch moment {
    case .idle, .buying, .restoring:
        nil
    case .thanked:
        TVSupportPageState.Notice(text: paragraph(words.thankYou, words.thankYouBody), font: DishFont.headline, color: DishTheme.success)
    case .pending:
        TVSupportPageState.Notice(text: words.tipPending, font: DishFont.detail, color: DishTheme.muted)
    case .failed:
        TVSupportPageState.Notice(text: words.tipFailed, font: DishFont.detail, color: DishTheme.error)
    case .nothingToRestore:
        TVSupportPageState.Notice(text: words.nothingToRestore, font: DishFont.detail, color: DishTheme.muted)
    }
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
