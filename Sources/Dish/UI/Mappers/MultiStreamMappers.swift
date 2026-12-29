// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Pure UI state for the Protocol 8 multi-stream Join choice sheet (`D-106`).
struct MultiStreamJoinSheetState: Equatable {
    let title: String
    let watchTogetherTitle: String
    let watchTogetherSubtitle: String
    let watchTogetherDisplayId: String
    let ownVirtualTitle: String
    let ownVirtualSubtitle: String
    let ownVirtualEnabled: Bool
    let ownVirtualIconColor: Color
    let ownVirtualTitleColor: Color
    let ownVirtualLimitNote: String?
    let takeOverTitle: String?
    let takeOverSubtitle: String?
    let cancelTitle: String
}

/// One viewer row inside the Protocol 8 Admin Roster sheet / drawer.
struct StreamRosterRowState: Equatable, Identifiable {
    let id: String
    let deviceName: String
    let displayLabel: String
    let policy: StreamInputPolicyDto
    let policyLabel: String
    let policyBadgeTone: ChipTone
    let pendingApproval: Bool
    let isSelf: Bool
    let canEdit: Bool
    let kickTitle: String
}

/// One host display option inside the Protocol 8 Roster / Display switcher.
struct HostDisplayRowState: Equatable, Identifiable {
    let id: String
    let title: String
    let detail: String
    let selected: Bool
}

/// Complete pure UI state for the Protocol 8 Admin Roster & Display Switcher.
struct StreamRosterSheetState: Equatable {
    let title: String
    let displaysTitle: String
    let displays: [HostDisplayRowState]
    let rows: [StreamRosterRowState]
    let isAdmin: Bool
    let panicMuted: Bool
    let panicActionTitle: String
    let policyOptions: [QuickSettingOption<StreamInputPolicyDto>]
    let doneTitle: String
}

/// Canonical localized Input Policy label (`Interactive` / `Gamepad only` / `View only`).
func inputPolicyLabel(
    _ policy: StreamInputPolicyDto,
    pendingApproval: Bool = false,
    words: L10n = .app
) -> String {
    if pendingApproval {
        return words.inputPolicyPendingApproval
    }
    switch policy {
    case .interactive: return words.inputPolicyInteractive
    case .gamepadOnly: return words.inputPolicyGamepadOnly
    case .viewOnly: return words.inputPolicyViewOnly
    }
}

func inputPolicyChipTone(_ policy: StreamInputPolicyDto, pendingApproval: Bool = false) -> ChipTone {
    if pendingApproval {
        return .warning
    }
    switch policy {
    case .interactive: return .primary
    case .gamepadOnly: return .success
    case .viewOnly: return .neutral
    }
}

func multiStreamJoinSheetState(
    pcs: [PcScreenFact],
    pcId: String,
    facts: MultiStreamFacts,
    words: L10n = .app
) -> MultiStreamJoinSheetState {
    let pcName = pcs.first { $0.id == pcId }?.pcName ?? ""
    return multiStreamJoinSheetState(pcName: pcName, facts: facts, words: words)
}

func multiStreamJoinSheetState(
    pcName: String,
    facts: MultiStreamFacts,
    words: L10n = .app
) -> MultiStreamJoinSheetState {
    let primaryDisplayId = facts.displays.first(where: \.primary)?.id
        ?? facts.displays.first?.id
        ?? "primary"
    let canVirtual = facts.canCreateVirtualDisplay
    let limitNote: String? = (!canVirtual && facts.maxVirtualDisplays > 0)
        ? words.virtualDisplayLimitReached
        : nil
    return MultiStreamJoinSheetState(
        title: pcName.isEmpty ? words.multiStreamJoinTitle : "\(words.multiStreamJoinTitle) · \(pcName)",
        watchTogetherTitle: words.watchOrPlayTogetherAction,
        watchTogetherSubtitle: words.watchOrPlayTogetherSubtitle,
        watchTogetherDisplayId: primaryDisplayId,
        ownVirtualTitle: words.ownVirtualScreenAction,
        ownVirtualSubtitle: words.ownVirtualScreenSubtitle,
        ownVirtualEnabled: canVirtual,
        ownVirtualIconColor: canVirtual ? DishTheme.primary : DishTheme.disabled,
        ownVirtualTitleColor: canVirtual ? DishTheme.onSurface : DishTheme.disabled,
        ownVirtualLimitNote: limitNote,
        takeOverTitle: facts.isAdmin ? words.takeOverScreenAction : nil,
        takeOverSubtitle: facts.isAdmin ? words.takeOverScreenSubtitle : nil,
        cancelTitle: words.cancel
    )
}

func streamRosterSheetState(
    facts: MultiStreamFacts,
    words: L10n = .app
) -> StreamRosterSheetState {
    let myDisplayId = facts.roster.first(where: \.isSelf)?.displayId
    let displayNames = Dictionary(uniqueKeysWithValues: facts.displays.map { ($0.id, $0.name) })
    let options = [
        QuickSettingOption(value: StreamInputPolicyDto.interactive, title: words.inputPolicyInteractive),
        QuickSettingOption(value: StreamInputPolicyDto.gamepadOnly, title: words.inputPolicyGamepadOnly),
        QuickSettingOption(value: StreamInputPolicyDto.viewOnly, title: words.inputPolicyViewOnly)
    ]
    return StreamRosterSheetState(
        title: words.streamRosterTitle,
        displaysTitle: words.displaysSectionTitle,
        displays: makeHostDisplayRows(facts.displays, selectedId: myDisplayId, words: words),
        rows: makeStreamRosterRows(facts: facts, displayNames: displayNames, words: words),
        isAdmin: facts.isAdmin,
        panicMuted: facts.panicMuted,
        panicActionTitle: facts.panicMuted ? words.unmuteGuestsAction : words.panicMuteGuestsAction,
        policyOptions: options,
        doneTitle: words.done
    )
}

private func makeHostDisplayRows(
    _ displays: [HostDisplayDto],
    selectedId: String?,
    words: L10n
) -> [HostDisplayRowState] {
    displays.map { display in
        let kindWord = display.isVirtual ? words.virtualDisplay : words.physicalMonitor
        let dims = display.width > 0 && display.height > 0
            ? "\(display.width)×\(display.height) · \(display.refreshHz) Hz"
            : "\(display.refreshHz) Hz"
        return HostDisplayRowState(
            id: display.id,
            title: display.name.isEmpty ? kindWord : display.name,
            detail: "\(kindWord) · \(dims)",
            selected: display.id == selectedId
        )
    }
}

private func makeStreamRosterRows(
    facts: MultiStreamFacts,
    displayNames: [String: String],
    words: L10n
) -> [StreamRosterRowState] {
    facts.roster.map { entry in
        let displayLabel = displayNames[entry.displayId] ?? entry.displayId
        return StreamRosterRowState(
            id: entry.streamId,
            deviceName: entry.deviceName.isEmpty ? entry.deviceId : entry.deviceName,
            displayLabel: displayLabel,
            policy: entry.inputPolicy,
            policyLabel: inputPolicyLabel(entry.inputPolicy, pendingApproval: entry.pendingApproval, words: words),
            policyBadgeTone: inputPolicyChipTone(entry.inputPolicy, pendingApproval: entry.pendingApproval),
            pendingApproval: entry.pendingApproval,
            isSelf: entry.isSelf,
            canEdit: facts.isAdmin && !entry.isSelf,
            kickTitle: words.kickViewerAction
        )
    }
}
