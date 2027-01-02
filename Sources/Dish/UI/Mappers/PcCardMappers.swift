// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Inline fix link beside a PC card's status line.
struct PcCardFix: Equatable {
    let title: String
    let tint: Color
    let action: ConnectionRowAction
}

/// Button in a PC card's action bar (including D-42 disabled Open mouse with reason hint).
struct PcCardActionButton: Equatable, Identifiable {
    let id: String
    let title: String
    let symbol: String
    let emphasis: CardActionEmphasis
    let action: ConnectionRowAction
    let disabled: Bool
    let accessibilityHint: String?
}

/// Dish 1.0 fluid PC card state (D-62, D-63, D-66, D-75; covers P0–P29 minus P9/P22).
struct PcCardState: Equatable, Identifiable {
    let id: String
    let symbol: String
    let name: String
    let detail: String
    let mark: StatusMark
    let statusText: String
    let statusColor: Color
    /// True when online without a failure notice so leaf views read 1 Hz RTT directly.
    let showsLiveLatency: Bool
    let fix: PcCardFix?
    let slotMeter: SlotMeterState?
    let pointerLabel: String?
    let pointerValue: String?
    let pointerColor: Color
    let actionsBar: [PcCardActionButton]
    let page: Page?
    let menu: RowActionsState<ConnectionRowAction>
    let forget: ForgetPcState?
}

enum EmptyPcPrimaryAction: Equatable {
    case addConnection
    case continuePrimer
    case openSettings
}

/// Empty PC card (P0) and D-83 continuous discovery / primer / denial states.
struct EmptyPcCardState: Equatable {
    let symbol: String
    let title: String
    let body: String
    let scanningText: String?
    let primaryTitle: String
    let primaryAction: EmptyPcPrimaryAction
    let customTitle: String
    let settingsURL: URL?
}

func emptyPcCardState(
    scanning: Bool = false,
    needsLocalNetworkPrimer: Bool = false,
    localNetworkDenied: Bool = false,
    settingsURL: URL? = nil,
    words: L10n = .app
) -> EmptyPcCardState {
    if localNetworkDenied {
        return EmptyPcCardState(
            symbol: "wifi.slash",
            title: words.cantSeeYourNetwork,
            body: words.cantSeeYourNetworkBody,
            scanningText: nil,
            primaryTitle: words.openSettings,
            primaryAction: .openSettings,
            customTitle: words.customConnection,
            settingsURL: settingsURL
        )
    }
    if needsLocalNetworkPrimer {
        return EmptyPcCardState(
            symbol: DishSymbol.wifi,
            title: words.letDishFindYourPC,
            body: words.homePrimerBody,
            scanningText: nil,
            primaryTitle: words.setupContinue,
            primaryAction: .continuePrimer,
            customTitle: words.customConnection,
            settingsURL: nil
        )
    }
    return EmptyPcCardState(
        symbol: satelliteSymbol,
        title: words.noPCsYet,
        body: words.installSatelliteOrMoonlight,
        scanningText: scanning ? words.lookingForPCsOnYourNetwork : nil,
        primaryTitle: words.addAConnection,
        primaryAction: .addConnection,
        customTitle: words.customConnection,
        settingsURL: nil
    )
}

func pcCardState(
    _ connection: ConnectionFact,
    now: Date,
    paired: Bool,
    words: L10n = .app
) -> PcCardState {
    let status = pcCardStatus(connection, now: now, paired: paired, words: words)
    let pointer = pcPointerSummary(connection, words: words)
    return PcCardState(
        id: connection.id,
        symbol: connectionSymbol(connection.kind),
        name: connectionTitle(connection),
        detail: pcCardDetail(connection, words: words),
        mark: status.mark,
        statusText: status.text,
        statusColor: status.color,
        showsLiveLatency: pcShowsLiveLatency(connection),
        fix: status.fix,
        slotMeter: pcSlotMeter(connection, words: words),
        pointerLabel: pointer == nil ? nil : words.pointer,
        pointerValue: pointer?.text,
        pointerColor: pointer?.color ?? DishTheme.muted,
        actionsBar: pcCardActions(connection, paired: paired, words: words),
        page: paired ? .pcDetail(id: connection.id) : nil,
        menu: connectionRowActions(connection, paired: paired, words: words),
        forget: paired ? forgetState(bound: connection.boundControllerIds.count, words: words) : nil
    )
}

/// Adaptive slot occupancy meter state shared by `PcCardView` and `PcDetailPage` (D-75).
func pcSlotMeter(_ connection: ConnectionFact, words: L10n = .app) -> SlotMeterState? {
    let yours = connection.boundControllerIds.count
    let elsewhere = max(0, connection.otherSlots)
    let totalUsed = yours + elsewhere
    let showsMeter: Bool = switch connection.state {
    case .online, .unsteady: true
    case .connecting, .offline, .needsPairing: totalUsed > 0
    }
    guard showsMeter else { return nil }
    let maxSlots = max(connection.maxControllers, 1)
    let summary = elsewhere > 0
        ? words.slotsBreakdown(totalUsed, maxSlots, yours, elsewhere)
        : words.countOf(totalUsed, maxSlots)
    let spoken = elsewhere > 0
        ? words.slotsAccessibility(totalUsed, maxSlots, yours, elsewhere)
        : words.slotsAccessibilityYoursOnly(totalUsed, maxSlots)
    return SlotMeterState(
        usedByYou: yours,
        usedElsewhere: elsewhere,
        maxSlots: maxSlots,
        summary: summary,
        accessibilityLabel: spoken
    )
}

struct PcStatusSummary {
    let mark: StatusMark
    let text: String
    let color: Color
    let fix: PcCardFix?
}

/// True when a PC is online with no failure notice so tiny leaf views can
/// subscribe to its narrow 1 Hz RTT telemetry without invalidating the card.
func pcShowsLiveLatency(_ connection: ConnectionFact) -> Bool {
    guard connection.notice == nil, !connection.backendUnavailable else { return false }
    if case .online = connection.state {
        return true
    }
    return false
}

/// Formats an online PC's live status line from its narrow RTT readout:
/// `"Online · 4 ms"` once measured, or `"Online"` before the first ack.
func pcOnlineStatusText(latencyMs: Int?, words: L10n = .app) -> String {
    guard let latencyMs else { return words.online }
    return [words.online, words.latency(latencyMs)].joined(separator: lineSeparator)
}

func pcCardStatus(
    _ connection: ConnectionFact,
    now: Date,
    paired: Bool,
    words: L10n = .app
) -> PcStatusSummary {
    if let pin = connection.activePairingPin {
        let line = [words.pairingInProgress, pin].joined(separator: lineSeparator)
        return PcStatusSummary(mark: .busy, text: line, color: DishTheme.primary, fix: nil)
    }
    if let wakeSummary = wakeCardStatus(connection, words: words) {
        return wakeSummary
    }
    if connection.notice != nil || connection.backendUnavailable {
        return PcStatusSummary(
            mark: connectionMark(connection),
            text: connectionLine(connection, now: now, words: words),
            color: connectionLineColor(connection),
            fix: connection.notice.flatMap { pcNoticeFix($0, connectionId: connection.id, words: words) }
        )
    }
    switch connection.state {
    case let .online(latencyMs, _):
        let line = [words.online, words.latency(latencyMs)].joined(separator: lineSeparator)
        return PcStatusSummary(mark: .dot(DishTheme.success), text: line, color: DishTheme.success, fix: nil)
    case .unsteady:
        let fix = paired ? PcCardFix(title: words.reconnect, tint: DishTheme.error, action: .reconnect(id: connection.id)) : nil
        return PcStatusSummary(mark: .dot(DishTheme.error), text: words.stoppedResponding, color: DishTheme.error, fix: fix)
    case .connecting:
        return PcStatusSummary(mark: .busy, text: words.connecting, color: DishTheme.muted, fix: nil)
    case let .offline(lastSeen?):
        return PcStatusSummary(
            mark: .dot(DishTheme.muted),
            text: words.offlineSeen(relativeDay(lastSeen, now: now, words: words)),
            color: DishTheme.muted,
            fix: nil
        )
    case .offline(nil):
        return PcStatusSummary(mark: .dot(DishTheme.muted), text: words.offline, color: DishTheme.muted, fix: nil)
    case .needsPairing:
        return needsPairingCardStatus(connection, paired: paired, words: words)
    }
}

private func needsPairingCardStatus(_ connection: ConnectionFact, paired: Bool, words: L10n) -> PcStatusSummary {
    switch connection.record {
    case .refused:
        PcStatusSummary(
            mark: .dot(DishTheme.warning),
            text: dotted(words.setupNeedsPairing, words.thePcForgotThisDevice),
            color: DishTheme.warning,
            fix: PcCardFix(title: words.pairAgain, tint: DishTheme.warning, action: .pair(serverId: connection.id))
        )
    case .unpaired:
        PcStatusSummary(
            mark: .dot(DishTheme.muted),
            text: dotted(words.foundStatus, words.notPairedYet),
            color: DishTheme.muted,
            fix: PcCardFix(title: words.pair, tint: DishTheme.primary, action: .pair(serverId: connection.id))
        )
    case .paired:
        PcStatusSummary(
            mark: .dot(DishTheme.warning),
            text: paired ? words.setupNeedsPairing : words.foundStatus,
            color: DishTheme.warning,
            fix: PcCardFix(title: words.pair, tint: DishTheme.warning, action: .pair(serverId: connection.id))
        )
    }
}

private func pcNoticeFix(_ failure: ConnectionFailure, connectionId: String, words: L10n) -> PcCardFix? {
    switch failure {
    case .identityChanged:
        PcCardFix(title: words.forget, tint: DishTheme.error, action: .forget(id: connectionId))
    case .repairNeeded, .noSharedKey:
        PcCardFix(title: words.repair, tint: DishTheme.warning, action: .pair(serverId: connectionId))
    case .dishUpdateRequired:
        PcCardFix(title: words.updateDish, tint: DishTheme.primary, action: .updateDish)
    case .unreachable, .dataPathBlocked, .sessionRefused, .badSessionMaterial, .sessionLinkFailed,
         .sessionReplaced, .serverBusy, .satelliteStopped, .disconnectedOnPC:
        PcCardFix(title: words.reconnect, tint: DishTheme.error, action: .reconnect(id: connectionId))
    case .protocolMismatch, .satelliteUpdateRequired, .approvalDeclined, .approvalTimedOut,
         .pairingWindowClosed, .pairingRateLimited, .controllerNotApplied, .noServersFound,
         .localNetworkDenied, .pairingRejected:
        nil
    }
}

private func pcCardDetail(_ connection: ConnectionFact, words: L10n) -> String {
    let kindLabel = connection.kind == .moonlight ? words.moonlightHost : (connection.satelliteVersion.map(words.satelliteVersion) ?? "")
    return [kindLabel, connection.address].filter { !$0.isEmpty }.joined(separator: lineSeparator)
}

private struct PointerSummary {
    let text: String
    let color: Color
}

/// Evaluates pointer/mouse control status for Satellite PCs (P5, P17, P25, P27).
private func pcPointerSummary(_ connection: ConnectionFact, words: L10n) -> PointerSummary? {
    guard connection.kind == .satellite, case .online = connection.state else { return nil }
    if let reason = pcOpenMouseDisabledReason(connection, words: words) {
        return PointerSummary(text: reason, color: DishTheme.muted)
    }
    return PointerSummary(text: words.pointerReady, color: DishTheme.success)
}

/// Reason `Open mouse` is disabled on a Satellite PC, or nil when enabled (P5, P17, P25, P27).
func pcOpenMouseDisabledReason(_ connection: ConnectionFact, words: L10n = .app) -> String? {
    guard connection.kind == .satellite else { return words.mouseControlNotSupported }
    guard case .online = connection.state else { return words.offline }
    if connection.mouseControlDenyReason == ProtocolConstants.hostDenyDisabledByHost {
        return words.mouseControlIsOff
    }
    if connection.mouseControlDenyReason == ProtocolConstants.hostDenyNotSupported {
        return words.mouseControlNotSupported
    }
    if !connection.canOpenMouse {
        let speaksV5 = connection.protocolVersion.map(ProtocolConstants.settledSpeaksV5) ?? false
        if !speaksV5, connection.boundControllerIds.isEmpty {
            return words.needsSatellite25
        }
        return words.mouseControlIsOff
    }
    return nil
}

private enum PcCardActionId: String {
    case update
    case pair
    case reconnect
    case cancel
    case connect
    case wake
    case mouse
    case disconnect
}

private func wakeCardStatus(_ connection: ConnectionFact, words: L10n) -> PcStatusSummary? {
    switch connection.state {
    case .offline:
        break
    case .connecting:
        guard connection.wakePhase.isWaking else { return nil }
    case .online, .unsteady, .needsPairing:
        return nil
    }
    switch connection.wakePhase {
    case .idle:
        return nil
    case let .waking(stillWaiting):
        let text = stillWaiting ? dotted(words.wakingStatus, words.stillWaitingForPc) : words.wakingStatus
        return PcStatusSummary(mark: .busy, text: text, color: DishTheme.muted, fix: nil)
    case .timedOut:
        return PcStatusSummary(
            mark: .dot(DishTheme.error),
            text: words.pcDidNotWake(connectionTitle(connection)),
            color: DishTheme.error,
            fix: nil
        )
    }
}

private func pcCardActions(_ connection: ConnectionFact, paired: Bool, words: L10n) -> [PcCardActionButton] {
    if connection.activePairingPin != nil {
        return [makePcAction(.pair, words.showCode, RowActionSymbol.pair, .prominent, .pair(serverId: connection.id))]
    }
    if connection.notice == .dishUpdateRequired {
        return [makePcAction(.update, words.updateDish, DishSymbol.external, .prominent, .updateDish)]
    }
    if !paired {
        if case .offline = connection.state {
            return []
        }
        let emphasis: CardActionEmphasis = connection.notice == .identityChanged ? .tonal : .prominent
        return [makePcAction(.pair, words.pair, RowActionSymbol.pair, emphasis, .pair(serverId: connection.id))]
    }
    if connection.state == .needsPairing {
        let emphasis: CardActionEmphasis = connection.notice == .identityChanged ? .tonal : .prominent
        return [makePcAction(.pair, words.repair, RowActionSymbol.pair, emphasis, .pair(serverId: connection.id))]
    }
    switch connection.state {
    case .online: return onlinePcActions(connection, words: words)
    case .unsteady: return [makePcAction(.reconnect, words.reconnect, DishSymbol.rescan, .prominent, .reconnect(id: connection.id))]
    case .connecting:
        let cancelAction: ConnectionRowAction = connection.wakePhase.isWaking
            ? .cancelWake(id: connection.id)
            : .cancel(id: connection.id)
        return [makePcAction(.cancel, words.cancel, DishSymbol.close, .tonal, cancelAction)]
    case .offline: return offlinePcActions(connection, words: words)
    case .needsPairing: return []
    }
}

private func offlinePcActions(_ connection: ConnectionFact, words: L10n) -> [PcCardActionButton] {
    switch connection.wakePhase {
    case .waking:
        return [makePcAction(.cancel, words.cancel, DishSymbol.close, .tonal, .cancelWake(id: connection.id))]
    case .timedOut:
        return [makePcAction(.wake, words.tryAgain, DishSymbol.wake, .prominent, .wake(id: connection.id))]
    case .idle:
        if connection.hasLearnedMac {
            return [
                makePcAction(.wake, words.wakePcAction, DishSymbol.wake, .prominent, .wake(id: connection.id)),
                makePcAction(.connect, words.connect, RowActionSymbol.connect, .tonal, .connect(id: connection.id))
            ]
        }
        return [makePcAction(.connect, words.connect, RowActionSymbol.connect, .prominent, .connect(id: connection.id))]
    }
}

private func makePcAction(
    _ id: PcCardActionId,
    _ title: String,
    _ symbol: String,
    _ emphasis: CardActionEmphasis,
    _ action: ConnectionRowAction
) -> PcCardActionButton {
    PcCardActionButton(
        id: id.rawValue,
        title: title,
        symbol: symbol,
        emphasis: emphasis,
        action: action,
        disabled: false,
        accessibilityHint: nil
    )
}

private func onlinePcActions(_ connection: ConnectionFact, words: L10n) -> [PcCardActionButton] {
    var buttons: [PcCardActionButton] = []
    if connection.kind == .satellite {
        let disabledReason = pcOpenMouseDisabledReason(connection, words: words)
        let hint = disabledReason.map { words.disabledReasonHint(connectionTitle(connection), $0) }
        buttons.append(PcCardActionButton(
            id: PcCardActionId.mouse.rawValue,
            title: words.openMouse,
            symbol: DishSymbol.mouse,
            emphasis: .tonal,
            action: .openMouse(id: connection.id),
            disabled: disabledReason != nil,
            accessibilityHint: hint
        ))
    }
    buttons.append(PcCardActionButton(
        id: PcCardActionId.disconnect.rawValue,
        title: words.disconnect,
        symbol: RowActionSymbol.disconnect,
        emphasis: .tonal,
        action: .disconnect(id: connection.id),
        disabled: false,
        accessibilityHint: nil
    ))
    return buttons
}
