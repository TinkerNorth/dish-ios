// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation
import SwiftUI

/// Optional power & per-PC stream preferences passed into `pcDetailState`.
struct PcDetailOptions: Equatable {
    let hasLearnedMac: Bool
    let waking: Bool
    let hasDualProtocolPeer: Bool
    let quickSettings: StreamQuickSettings
    let sparseQuickSettings: SparseStreamSettings
    let inheritedQuickSettings: StreamQuickSettings
    let displayMetrics: ScreenDisplayMetrics
    let capabilityGate: StreamCapabilityGate?

    init(
        hasLearnedMac: Bool = false,
        waking: Bool = false,
        hasDualProtocolPeer: Bool = false,
        quickSettings: StreamQuickSettings = .defaults,
        sparseQuickSettings: SparseStreamSettings = .empty,
        inheritedQuickSettings: StreamQuickSettings = .defaults,
        displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
        capabilityGate: StreamCapabilityGate? = nil
    ) {
        self.hasLearnedMac = hasLearnedMac
        self.waking = waking
        self.hasDualProtocolPeer = hasDualProtocolPeer
        self.quickSettings = quickSettings
        self.sparseQuickSettings = sparseQuickSettings
        self.inheritedQuickSettings = inheritedQuickSettings
        self.displayMetrics = displayMetrics
        self.capabilityGate = capabilityGate
    }
}

/// Collapsed `Advanced` controls on `PcDetailPage`: quiet per-PC protocol picker
/// (`D-98`, hidden when only 1 protocol is paired), `Library` entry (`D-104`), and Stream Settings (`D-103`).
struct PcAdvancedState: Equatable {
    let title: String
    let libraryTitle: String
    let libraryPage: Page
    let showProtocolPicker: Bool
    let quickSettings: StreamQuickSettingsState
}

/// Optional Wake-on-LAN / Sleep controls on `PcDetailPage` (`D-101`, `D-116`).
struct PcPowerState: Equatable {
    let wakeTitle: String?
    let wakeStatusText: String?
    let wakeStatusColor: Color
    let wakeCancelTitle: String?
    let waking: Bool
    let sleepTitle: String?
}

func pcPowerState(
    pc: ConnectionFact,
    hasLearnedMac: Bool,
    waking: Bool,
    words: L10n
) -> PcPowerState? {
    let isOffline = if case .offline = pc.state {
        true
    } else {
        false
    }
    let isConnecting = if case .connecting = pc.state {
        true
    } else {
        false
    }
    let isOnline = if case .online = pc.state {
        true
    } else {
        false
    }
    let phase: PcWakePhase = pc.wakePhase != .idle ? pc.wakePhase : (waking ? .waking(stillWaiting: false) : .idle)
    let showWake = (isOffline && (hasLearnedMac || pc.hasLearnedMac || phase != .idle))
        || (isConnecting && phase.isWaking)
    let showSleep = pc.kind == .satellite && isOnline
    guard showWake || showSleep else { return nil }
    let wake = showWake ? resolvePcWakePresentation(phase: phase, pcTitle: connectionTitle(pc), words: words) : nil
    return PcPowerState(
        wakeTitle: wake?.title,
        wakeStatusText: wake?.statusText,
        wakeStatusColor: wake?.statusColor ?? DishTheme.muted,
        wakeCancelTitle: wake?.cancelTitle,
        waking: showWake && phase.isWaking,
        sleepTitle: showSleep ? words.sleepPcAction : nil
    )
}

private struct PcWakePresentation {
    let title: String?
    let statusText: String?
    let statusColor: Color
    let cancelTitle: String?
}

private func resolvePcWakePresentation(phase: PcWakePhase, pcTitle: String, words: L10n) -> PcWakePresentation {
    switch phase {
    case .idle:
        PcWakePresentation(title: words.wakePcAction, statusText: nil, statusColor: DishTheme.muted, cancelTitle: nil)
    case let .waking(stillWaiting):
        PcWakePresentation(
            title: nil,
            statusText: stillWaiting ? words.stillWaitingForPc : words.wakingStatus,
            statusColor: DishTheme.muted,
            cancelTitle: words.cancel
        )
    case .timedOut:
        PcWakePresentation(
            title: words.tryAgain,
            statusText: words.pcDidNotWake(pcTitle),
            statusColor: DishTheme.error,
            cancelTitle: nil
        )
    }
}

/// Shared wake status text for `PcDetailMappers` while a PC is `.offline` or `.connecting`.
func pcWakeStatusLine(_ pc: ConnectionFact, words: L10n) -> String? {
    switch pc.state {
    case .offline, .connecting:
        if case let .waking(stillWaiting) = pc.wakePhase {
            return stillWaiting ? dotted(words.wakingStatus, words.stillWaitingForPc) : words.wakingStatus
        }
        return nil
    case .online, .unsteady, .needsPairing:
        return nil
    }
}

/// Edit address, Copy address, and Re-pair for paired PCs (Satellite and Moonlight); Disconnect/Reconnect/Cancel/Connect according to
/// state.
func pcActions(_ pc: ConnectionFact, words: L10n) -> [PcActionState] {
    let base = [
        PcActionState(action: .editAddress, title: words.editAddress),
        PcActionState(action: .copyAddress, title: words.copyAddress),
        PcActionState(action: .repair, title: words.repair)
    ]
    switch pc.state {
    case .online: return base + [PcActionState(action: .disconnect, title: words.disconnect)]
    case .unsteady: return base + [PcActionState(action: .reconnect, title: words.reconnect)]
    case .connecting: return pc.wakePhase.isWaking ? base : base + [PcActionState(action: .cancel, title: words.cancel)]
    case .offline: return base + [PcActionState(action: .connect, title: words.connect)]
    case .needsPairing: return base
    }
}

/// Forget asks first and names what stops: the controllers the PC carries,
/// plus any Cast TV screen started by this device (D-91).
func forgetState(bound: Int, castTargetSentBySelf: String? = nil, words: L10n = .app) -> ForgetPcState {
    let stops = bound > 0 ? words.controllersStopStreaming(bound) : words.youNeedThePinAgain
    let message = if let target = castTargetSentBySelf {
        paragraph(words.pairingKeyIsDeleted, stops, words.alsoStopsTheScreenOn(target))
    } else {
        paragraph(words.pairingKeyIsDeleted, stops)
    }
    return ForgetPcState(
        button: words.forgetThisPC,
        title: words.forgetThisPC,
        message: message,
        confirm: words.forget,
        cancel: words.cancel
    )
}
