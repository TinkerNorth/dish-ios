// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// One unused physical display choice inside the Protocol 8 multi-stream Join sheet.
struct MultiStreamPhysicalDisplayChoice: Equatable, Identifiable {
    let id: String
    let title: String
    let subtitle: String
}

/// Pure UI state for the Protocol 8 multi-stream Join choice sheet (`D-106`, `D-112`, `MS-IOS-07`).
struct MultiStreamJoinSheetState: Equatable {
    let title: String
    let watchTogetherTitle: String
    let watchTogetherSubtitle: String
    let watchTogetherDisplayId: String
    let unusedPhysicalDisplays: [MultiStreamPhysicalDisplayChoice]
    let ownVirtualTitle: String
    let ownVirtualSubtitle: String
    let ownVirtualEnabled: Bool
    let ownVirtualIconColor: Color
    let ownVirtualTitleColor: Color
    let ownVirtualLimitNote: String?
    let sharedFocusNote: String
    let takeOverTitle: String?
    let takeOverSubtitle: String?
    let confirmTakeOverTitle: String
    let confirmTakeOverMessage: String
    let confirmTakeOverAction: String
    let joinLiveScreenTitle: String
    let conflictMessage: String?
    let conflictFallbackDisplayId: String?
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
    let leaveStreamTitle: String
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
    let attachDisplayId = facts.preferredAttachDisplayId ?? "primary"
    let canVirtual = facts.canCreateVirtualDisplay
    let limitNote = separateScreenDisabledNote(for: facts, canVirtual: canVirtual, words: words)
    let conflict = resolveJoinConflictCopy(facts.joinConflict, words: words)
    return MultiStreamJoinSheetState(
        title: pcName.isEmpty ? words.multiStreamJoinTitle : "\(words.multiStreamJoinTitle) · \(pcName)",
        watchTogetherTitle: words.joinStreamAction,
        watchTogetherSubtitle: words.watchOrPlayTogetherSubtitle,
        watchTogetherDisplayId: attachDisplayId,
        unusedPhysicalDisplays: makeUnusedPhysicalChoices(facts.unusedPhysicalDisplays, words: words),
        ownVirtualTitle: words.startNewScreenAction,
        ownVirtualSubtitle: words.ownVirtualScreenSubtitle,
        ownVirtualEnabled: canVirtual,
        ownVirtualIconColor: canVirtual ? DishTheme.primary : DishTheme.disabled,
        ownVirtualTitleColor: canVirtual ? DishTheme.onSurface : DishTheme.disabled,
        ownVirtualLimitNote: limitNote,
        sharedFocusNote: words.startNewScreenSharedFocusNote,
        takeOverTitle: facts.isAdmin ? words.takeOverScreenAction : nil,
        takeOverSubtitle: facts.isAdmin ? words.takeOverScreenSubtitle : nil,
        confirmTakeOverTitle: words.confirmTakeOverTitle,
        confirmTakeOverMessage: words.confirmTakeOverMessage,
        confirmTakeOverAction: words.takeOverScreenAction,
        joinLiveScreenTitle: words.joinLiveScreenAction,
        conflictMessage: conflict.message,
        conflictFallbackDisplayId: conflict.fallbackDisplayId,
        cancelTitle: words.cancel
    )
}

private func resolveJoinConflictCopy(
    _ conflict: MultiStreamConflictNotice?,
    words: L10n
) -> (message: String?, fallbackDisplayId: String?) {
    guard let conflict else { return (nil, nil) }
    let text: String = switch conflict.code {
    case ProtocolConstants.v8ErrorVirtualDisplayDriverOutdated:
        words.startNewScreenDriverOutdated
    case ProtocolConstants.v8ErrorVirtualDisplayDriverUnavailable:
        words.startNewScreenDriverMissing
    case ProtocolConstants.v8ErrorVirtualDisplayLimitReached,
         ProtocolConstants.v8ErrorStreamLimitReached,
         ProtocolConstants.v8ErrorCastLimitReached:
        words.virtualDisplayLimitReached
    default:
        conflict.message.isEmpty ? words.couldntShowTheScreen : conflict.message
    }
    return (text, conflict.fallbackAttachDisplayId)
}

/// Resolves the calm, honest disabled reason copy for `Start new screen` (`MS-IOS-07`).
func separateScreenDisabledNote(
    for facts: MultiStreamFacts,
    canVirtual: Bool,
    words: L10n = .app
) -> String? {
    guard !canVirtual else { return nil }
    let reason = (facts.separateScreenReason ?? facts.virtualDisplayUnavailableReason ?? "").lowercased()
    if reason == "driver_outdated" || facts.virtualDisplayDriver?.versionState == .outdated {
        return words.startNewScreenDriverOutdated
    }
    if reason == "driver_unhealthy" || facts.virtualDisplayDriver?.versionState == .unhealthy {
        return words.startNewScreenDriverUnhealthy
    }
    if reason == "os_unsupported" {
        return words.startNewScreenOsUnsupported
    }
    if reason == "driver_not_installed"
        || reason == "driver_missing"
        || facts.virtualDisplayDriver?.versionState == .notInstalled
    {
        return words.startNewScreenDriverMissing
    }
    if reason == "single_display_only" || reason == "single_monitor" {
        return words.startNewScreenSingleMonitor
    }
    if reason == "limit_reached" || facts.maxVirtualDisplays > 0 {
        return words.virtualDisplayLimitReached
    }
    return words.startNewScreenDriverMissing
}

private func makeUnusedPhysicalChoices(
    _ displays: [HostDisplayDto],
    words: L10n
) -> [MultiStreamPhysicalDisplayChoice] {
    displays.map { display in
        let dims = display.width > 0 && display.height > 0
            ? "\(display.width)×\(display.height) · \(display.refreshHz) Hz"
            : "\(display.refreshHz) Hz"
        let name = display.name.isEmpty ? words.physicalMonitor : display.name
        return MultiStreamPhysicalDisplayChoice(
            id: display.id,
            title: name,
            subtitle: words.unusedPhysicalMonitorSubtitle(dims)
        )
    }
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
        leaveStreamTitle: words.leaveStreamAction,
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
