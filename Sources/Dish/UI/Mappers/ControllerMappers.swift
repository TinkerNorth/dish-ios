// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// The card at the head of a controller or edit-binding page: glyph, name, link/family/battery.
struct ControllerStatusState: Equatable {
    let symbol: String
    let title: String
    let line: String
    let mark: StatusMark
}

/// Interactive destination choice card in `EditBindingPage` (`Sends to`).
struct DraftDestinationOption: Equatable, Identifiable {
    let id: String
    let name: String
    let kindLabel: String
    let statusText: String
    let statusColor: Color
    let showsLiveLatency: Bool
    let mark: StatusMark
    let slotsText: String
    let selected: Bool
    let blocker: String?
    let selectable: Bool
}

/// Interactive Moonlight host controls shown inline when a Moonlight destination is selected.
struct MoonlightDestinationDraftState: Equatable {
    let hostId: String
    let statusLine: String?
    let app: AppPickerState?
    let actions: [MoonlightActionState]
    let pin: MoonlightPinCardState?
}

/// Selectable `Emulate as` card row option (Satellite / dish types) with optional `D-5` badge.
struct DraftEmulateOption: Equatable, Identifiable {
    let pad: EmulatedPad
    let name: String
    let selected: Bool
    let lastUsedBadge: String?

    var id: EmulatedPad {
        pad
    }
}

/// Selectable Moonlight `Emulate as` option row (Auto, Xbox, PlayStation, Nintendo).
struct DraftMoonlightEmulateOption: Equatable, Identifiable {
    let id: Int?
    let label: String
    let selected: Bool
}

/// N-14 dirty leave guard confirmation state.
struct DiscardChangesDialogState: Equatable {
    let title: String
    let message: String
    let keepEditing: String
    let discard: String
}

func discardChangesDialogState(words: L10n = .app) -> DiscardChangesDialogState {
    DiscardChangesDialogState(
        title: words.discardBindingChanges,
        message: words.discardBindingChangesBody,
        keepEditing: words.keepEditing,
        discard: words.discard
    )
}

/// N-14 / D-71 leave guard confirmation state for an in-progress Setup walk past Stage 1.
func leaveSetupDialogState(words: L10n = .app) -> DiscardChangesDialogState {
    DiscardChangesDialogState(
        title: words.leaveSetup,
        message: words.leaveSetupBody,
        keepEditing: words.stay,
        discard: words.leave
    )
}

func leaveGuardDialogState(for host: SheetHost, words: L10n = .app) -> DiscardChangesDialogState {
    switch host {
    case .tabs: discardChangesDialogState(words: words)
    case .setup: leaveSetupDialogState(words: words)
    }
}

func showsControllerBackGuard(
    _ shouldGuardLeave: Bool,
    tab: Tab,
    window: WindowFacts,
    detailPathNotEmpty: Bool = false
) -> Bool {
    shouldGuardLeave && (tabLayout(tab, window: window) == .stack || detailPathNotEmpty)
}

/// One capability badge in the non-interactive `What reaches your game` flow (F1-F3, D-66, D-82).
struct CapabilityMatrixRow: Equatable, Identifiable {
    let feature: CapFeature
    let title: String
    let statusText: String
    let detailText: String?
    let statusColor: Color
    let fillColor: Color

    var id: CapFeature {
        feature
    }
}

/// What a controller offers besides its facts: its state-available actions, and Unbind.
struct ControllerOffers: Equatable {
    let strip: [RowActionItem<ControllerAction>]?
    let unbind: RowActionItem<ControllerAction>?
}

/// The apply status for a bound controller: spinner while running, text once ended,
/// and Try again when it failed.
struct ApplyRowState: Equatable {
    let text: String
    let color: Color
    let spinner: Bool
    let retry: String?
    let connectionId: String
}

/// `Emulate as`: Dish's selectable controller cards, or Moonlight's protocol cards
/// when the drafted destination is a Moonlight host.
struct ControllerEmulateState: Equatable {
    let title: String
    let emulateAs: EmulatedPad
    let options: [EmulateOption]
    let selectableOptions: [DraftEmulateOption]
    let host: MoonlightHostEmulateState?
    let hostSelectableOptions: [DraftMoonlightEmulateOption]?
}

/// Emulate as for a pad on a Moonlight host: Auto and the protocol's three
/// types, the one picked (nil for Auto) and the line under the picker.
struct MoonlightHostEmulateState: Equatable {
    let options: [MoonlightEmulateOption]
    let selection: Int?
    let detail: String
}

/// Controller rename dialog state (hidden for on-screen pad).
struct ControllerRenameState: Equatable {
    let title: String
    let currentName: String
    let placeholder: String
    let saveTitle: String
    let resetTitle: String
    let cancelTitle: String
}

/// D-71 streaming vs idle Unbind control state.
struct UnbindControlState: Hashable, Sendable {
    let title: String
    let isStreaming: Bool
    let confirmTitle: String
    let confirmMessage: String
    let confirmButton: String
    let cancelButton: String
    let toastMessage: String
    let undoTitle: String
    let previousConnectionId: String?
}

/// Draft input bundle passed to shared `EditBindingPage` helpers.
struct UnifiedDraftInputs {
    let destinationId: String?
    let emulateAs: EmulatedPad
    let hostEmulateType: Int?
    let userEditedDraft: Bool
    let rememberedEmulations: [String: EmulatedPad]
    let now: Date
}

/// Top Binding summary card/row on `ControllerPage` linking cleanly into `EditBindingPage`.
struct ControllerBindingSummaryState: Equatable {
    let sectionTitle: String
    let statusText: String
    let statusColor: Color
    let mark: StatusMark?
    let actionTitle: String?
    let actionProminent: Bool
    let editPage: Page
}

/// On-screen controller ONLY layout section (`ControllerPage`, D-88):
/// 5 canonical skins + `Arrange controls` launcher for `PadArrangeView`.
struct ControllerOnScreenLayoutState: Equatable {
    let sectionTitle: String
    let skinTitle: String
    let selectedSkin: PadSkin
    let skinOptions: [PadSkinOption]
    let arrangeTitle: String
}

/// Hardware capabilities readout on `ControllerPage`.
struct ControllerHardwareCapabilitiesState: Equatable {
    let sectionTitle: String
    let items: [ControllerCapabilityGlyph]
    let fallbackText: String
    let unsupportedNote: String?
}

/// Destructive `Forget controller` section for remembered offline physical pads.
struct ControllerForgetState: Equatable {
    let buttonTitle: String
    let confirmTitle: String
    let confirmMessage: String
    let confirmButton: String
    let cancelButton: String
}

/// 100% Immediate-Apply Hardware Detail page state (`ControllerPage`, D-88):
/// zero draft state, zero Save/Apply button, zero `N-14` leave guard.
struct ControllerPadState: Equatable {
    let id: String
    let status: ControllerStatusState
    let rename: ControllerRenameState?
    let binding: ControllerBindingSummaryState
    let onScreenLayout: ControllerOnScreenLayoutState?
    let thisControllerTitle: String
    let functions: ControllerFunctionsState?
    let footnote: String
    let hardwareCapabilities: ControllerHardwareCapabilitiesState
    let deadZones: String?
    let benchTitle: String?
    let telemetry: ControllerTelemetryState?
    let record: ControllerRecordState?
    let forget: ControllerForgetState?
}

enum ControllerContent: Equatable {
    case pad(ControllerPadState)
    case gone(message: String)
}

/// Hardware-only controller page state (D-88, 100% immediate apply).
struct ControllerPageState: Equatable {
    let title: String
    let subtitle: String
    let content: ControllerContent
}

func controllerPageState(
    controllers: [ControllerFact],
    apply: ApplyFact? = nil,
    pads: [PadDiagnostics] = [],
    port: DevicePort = .usbC,
    forwarding: ForwardingFlags = ForwardingFlags(),
    strings: ControllerStrings = ControllerStrings(tables: [:]),
    onScreenPreferences: OnScreenPadPreferencesFact = OnScreenPadPreferencesFact(),
    id: String,
    words: L10n = .app
) -> ControllerPageState {
    DishSignpost.interval("Mapper.controllerPageState") {
        guard let controller = controllers.first(where: { $0.id == id }) else {
            return ControllerPageState(
                title: pageTitle(.controller(id: id), words: words),
                subtitle: "",
                content: .gone(message: words.controllerGone)
            )
        }
        let pad = buildHardwareControllerPadState(
            controller: controller,
            apply: apply,
            pads: pads,
            port: port,
            forwarding: forwarding,
            strings: strings,
            onScreenPreferences: onScreenPreferences,
            words: words
        )
        return ControllerPageState(
            title: controllerCardName(controller, words: words),
            subtitle: controllerSubtitle(controller, port: port, words: words),
            content: .pad(pad)
        )
    }
}

private func buildHardwareControllerPadState(
    controller: ControllerFact,
    apply: ApplyFact?,
    pads: [PadDiagnostics],
    port: DevicePort,
    forwarding: ForwardingFlags,
    strings: ControllerStrings,
    onScreenPreferences: OnScreenPadPreferencesFact,
    words: L10n
) -> ControllerPadState {
    ControllerPadState(
        id: controller.id,
        status: ControllerStatusState(
            symbol: controllerSymbol(controller.link),
            title: controllerCardName(controller, words: words),
            line: hardwareStatusLine(controller, port: port, words: words),
            mark: hardwareStatusMark(controller)
        ),
        rename: controllerRenameState(controller, words: words),
        binding: controllerBindingSummary(controller, apply: apply, words: words),
        onScreenLayout: onScreenLayoutState(controller, preferences: onScreenPreferences, words: words),
        thisControllerTitle: words.thisController,
        functions: controllerFunctionsSection(controller, forwarding: forwarding, words: words),
        footnote: words.noPadAudio,
        hardwareCapabilities: ControllerHardwareCapabilitiesState(
            sectionTitle: words.capabilities,
            items: controllerSupportCapabilities(controller, words: words),
            fallbackText: words.sticksAndButtons,
            unsupportedNote: controller.supported ? nil : words.cantBeReadOnIPhone
        ),
        deadZones: hasDeadZones(controller.link) ? words.deadZones : nil,
        benchTitle: hasBenchTests(controller) ? words.testThisController : nil,
        telemetry: telemetryState(controller, readings: pads, words: words),
        record: controllerRecordState(controller, strings: strings, words: words),
        forget: controllerForgetState(controller, words: words)
    )
}

private func hardwareStatusMark(_ controller: ControllerFact) -> StatusMark {
    if !controller.supported {
        return .cross(DishTheme.error)
    }
    return controller.connected ? .ring(DishTheme.primary) : .ring(DishTheme.muted)
}

private func onScreenLayoutState(
    _ controller: ControllerFact,
    preferences: OnScreenPadPreferencesFact,
    words: L10n
) -> ControllerOnScreenLayoutState? {
    guard controller.link == .onScreen else { return nil }
    return ControllerOnScreenLayoutState(
        sectionTitle: words.onScreenLayout,
        skinTitle: words.padSkinTitle,
        selectedSkin: preferences.skin,
        skinOptions: PadSkin.allCases.map { PadSkinOption(skin: $0, title: padSkinTitle($0, words: words)) },
        arrangeTitle: words.arrangeControlsTitle
    )
}

private func controllerForgetState(_ controller: ControllerFact, words: L10n) -> ControllerForgetState? {
    guard !controller.connected, controller.link != .onScreen else { return nil }
    return ControllerForgetState(
        buttonTitle: words.forgetController,
        confirmTitle: words.forgetControllerTitle,
        confirmMessage: words.forgetControllerMessage,
        confirmButton: words.forget,
        cancelButton: words.cancel
    )
}

private func controllerBindingSummary(
    _ controller: ControllerFact,
    apply: ApplyFact?,
    words: L10n
) -> ControllerBindingSummaryState {
    let readout = controllerBindingReadout(controller, apply: apply, words: words)
    let editPage = Page.editBinding(controllerId: controller.id, preselectedPcId: nil)
    let isBound = controller.destination != nil
    let actionTitle: String? = if !controller.supported {
        nil
    } else if isBound {
        words.openBinding
    } else if controller.connected {
        words.setupBind
    } else {
        nil
    }
    return ControllerBindingSummaryState(
        sectionTitle: words.binding,
        statusText: readout.value,
        statusColor: readout.color,
        mark: readout.mark,
        actionTitle: actionTitle,
        actionProminent: !isBound && controller.connected,
        editPage: editPage
    )
}

private func hardwareStatusLine(_ controller: ControllerFact, port: DevicePort, words: L10n) -> String {
    if !controller.supported {
        return words.cantBeReadOnIPhone
    }
    if !controller.connected {
        return [words.notConnected, linkWord(controller.link, port: port, words: words)].joined(separator: lineSeparator)
    }
    return statusLine(controller, port: port, words: words)
}
