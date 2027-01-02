// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Intermediate status + action-gating resolution for `PlayCardMappers`.
struct ResolvedPlayStatus {
    let status: PlayCardStatusState
    let tilesEnabled: Bool
    let soundOffEverywhere: Bool
    let fixButton: PlayCardBarButtonState?
    let fixMenuItem: RowActionItem<PlayCardAction>?
    let showStreamActions: Bool
    let streamActionsDisabled: Bool
}

func resolvePlayCardStatus(_ pc: PcScreenFact, connection: ConnectionFact?, words: L10n) -> ResolvedPlayStatus {
    if pc.linkState == .unstable {
        let placement = pc.state?.video.placement ?? .none
        let soundOff = pc.soundSupported && placement != .none && pc.state?.audio.parsedRoute == .off
        return ResolvedPlayStatus(
            status: PlayCardStatusState(
                mark: .triangle(DishTheme.warning),
                text: words.stoppedResponding,
                textColor: DishTheme.warning,
                soundOffSuffix: soundOff ? words.soundOff : nil
            ),
            tilesEnabled: false,
            soundOffEverywhere: soundOff,
            fixButton: nil,
            fixMenuItem: nil,
            showStreamActions: pc.state != nil,
            streamActionsDisabled: true
        )
    }
    guard pc.linkState == .connected else { return resolveUnreachableStatus(pc, connection: connection, words: words) }
    return resolveLiveStatus(pc, words: words)
}

private func resolveWakePlayStatus(_ pc: PcScreenFact, phase: PcWakePhase, words: L10n) -> ResolvedPlayStatus? {
    switch phase {
    case .idle:
        return nil
    case let .waking(stillWaiting):
        let text = stillWaiting ? words.stillWaitingForPc : words.wakingStatus
        return fixStatus(
            mark: .busy,
            text: text,
            color: DishTheme.muted,
            fix: makeFix("cancelWake", words.cancel, DishSymbol.close, .tonal, pc.pcName, .cancelWake(pcId: pc.id))
        )
    case .timedOut:
        return fixStatus(
            mark: .cross(DishTheme.error),
            text: words.pcDidNotWake(pc.pcName),
            color: DishTheme.error,
            fix: makeFix("retryWake", words.tryAgain, DishSymbol.wake, .prominent, pc.pcName, .wakePc(pcId: pc.id))
        )
    }
}

private func resolveUnreachableStatus(_ pc: PcScreenFact, connection: ConnectionFact?, words: L10n) -> ResolvedPlayStatus {
    if let wakePhase = connection?.wakePhase, let wake = resolveWakePlayStatus(pc, phase: wakePhase, words: words) {
        return wake
    }
    if let notice = pc.notice {
        return resolveFailureStatus(notice, pcId: pc.id, pcName: pc.pcName, words: words)
    }
    if pc.linkState == .found || connection?.record == .unpaired {
        return fixStatus(
            mark: .ring(DishTheme.muted),
            text: words.notPairedYet,
            color: DishTheme.muted,
            fix: makeFix("pair", words.pair, RowActionSymbol.pair, .prominent, pc.pcName, .pairAgain(pcId: pc.id))
        )
    }
    if pc.linkState == .stale || connection?.record == .refused || connection?.state == .needsPairing {
        return fixStatus(
            mark: .triangle(DishTheme.warning),
            text: words.setupNeedsPairing,
            color: DishTheme.warning,
            fix: makeFix("pair", words.pairAgain, RowActionSymbol.pair, .prominent, pc.pcName, .pairAgain(pcId: pc.id))
        )
    }
    if pc.linkState == .connecting || pc.linkState == .ready {
        return resolveConnectingOrReadyStatus(pc, words: words)
    }
    if connection?.hasLearnedMac == true {
        return fixStatus(
            mark: .ring(DishTheme.muted),
            text: words.offline,
            color: DishTheme.muted,
            fix: makeFix("wake", words.wakePcAction, DishSymbol.wake, .prominent, pc.pcName, .wakePc(pcId: pc.id))
        )
    }
    return blockedLiveStatus(mark: .ring(DishTheme.muted), text: words.offline, color: DishTheme.muted)
}

private func resolveConnectingOrReadyStatus(_ pc: PcScreenFact, words: L10n) -> ResolvedPlayStatus {
    let status = if pc.pendingAppId != nil {
        PlayCardStatusState(mark: .busy, text: words.screenStarting, textColor: DishTheme.muted, soundOffSuffix: nil)
    } else if pc.linkState == .connecting {
        PlayCardStatusState(mark: .busy, text: words.connecting, textColor: DishTheme.muted, soundOffSuffix: nil)
    } else {
        PlayCardStatusState(mark: .ring(DishTheme.muted), text: words.notConnected, textColor: DishTheme.muted, soundOffSuffix: nil)
    }
    return ResolvedPlayStatus(
        status: status,
        tilesEnabled: true,
        soundOffEverywhere: false,
        fixButton: nil,
        fixMenuItem: nil,
        showStreamActions: false,
        streamActionsDisabled: true
    )
}

private func resolveFailureStatus(_ failure: ConnectionFailure, pcId: String, pcName: String, words: L10n) -> ResolvedPlayStatus {
    switch failure {
    case .identityChanged:
        fixStatus(
            mark: .cross(DishTheme.error),
            text: words.identityChanged,
            color: DishTheme.error,
            fix: makeFix("pair", words.pairAgain, RowActionSymbol.pair, .tonal, pcName, .pairAgain(pcId: pcId))
        )
    case .repairNeeded, .noSharedKey:
        fixStatus(
            mark: .triangle(DishTheme.warning),
            text: words.setupNeedsPairing,
            color: DishTheme.warning,
            fix: makeFix("pair", words.pairAgain, RowActionSymbol.pair, .prominent, pcName, .pairAgain(pcId: pcId))
        )
    case .dishUpdateRequired:
        fixStatus(
            mark: .triangle(DishTheme.warning),
            text: words.updateDish,
            color: DishTheme.warning,
            fix: makeFix("update", words.updateDish, DishSymbol.external, .prominent, pcName, .updateDish)
        )
    case .satelliteUpdateRequired, .protocolMismatch:
        blockedLiveStatus(mark: .ring(DishTheme.muted), text: words.needsSatelliteVersionOrLater("2.6"), color: DishTheme.muted)
    case .serverBusy:
        fixStatus(
            mark: .cross(DishTheme.error),
            text: words.pcIsBusy,
            color: DishTheme.error,
            fix: makeFix("retry", words.tryAgain, DishSymbol.rescan, .prominent, pcName, .reconnect(pcId: pcId))
        )
    default:
        fixStatus(
            mark: .cross(DishTheme.error),
            text: words.connectionLost,
            color: DishTheme.error,
            fix: makeFix("reconnect", words.reconnect, DishSymbol.rescan, .prominent, pcName, .reconnect(pcId: pcId))
        )
    }
}

private func resolveLiveStatus(_ pc: PcScreenFact, words: L10n) -> ResolvedPlayStatus {
    switch pc.accessDecision {
    case .olderSatellite:
        return blockedLiveStatus(mark: .ring(DishTheme.muted), text: words.needsSatelliteVersionOrLater("2.6"), color: DishTheme.muted)
    case .notSupported:
        return blockedLiveStatus(mark: .ring(DishTheme.muted), text: words.screenNotSupported, color: DishTheme.muted)
    case .disabledByHost:
        return blockedLiveStatus(mark: .triangle(DishTheme.warning), text: words.screenOffOnThePC, color: DishTheme.warning)
    case .notAvailable:
        return blockedLiveStatus(mark: .triangle(DishTheme.warning), text: words.screenNotAvailable, color: DishTheme.warning)
    case .allowed:
        break
    }

    let state = pc.state
    let placement = state?.video.placement ?? .none
    let soundOff = pc.soundSupported && placement != .none && state?.audio.parsedRoute == .off
    let suffix = soundOff ? words.soundOff : nil
    let status: PlayCardStatusState = if pc.pendingAppId != nil || state?.app?.isStarting == true {
        PlayCardStatusState(mark: .busy, text: words.screenStarting, textColor: DishTheme.muted, soundOffSuffix: suffix)
    } else {
        resolvePlacementStatus(placement, pc: pc, suffix: suffix, words: words)
    }
    return ResolvedPlayStatus(
        status: status,
        tilesEnabled: true,
        soundOffEverywhere: soundOff,
        fixButton: nil,
        fixMenuItem: nil,
        showStreamActions: true,
        streamActionsDisabled: false
    )
}

private func resolvePlacementStatus(
    _ placement: ScreenVideoPlacement,
    pc: PcScreenFact,
    suffix: String?,
    words: L10n
) -> PlayCardStatusState {
    if let liveText = multiStreamStatusText(placement: placement, pc: pc, words: words) {
        return PlayCardStatusState(
            mark: .dot(DishTheme.success),
            text: liveText,
            textColor: DishTheme.onSurface,
            soundOffSuffix: suffix
        )
    }
    switch placement {
    case let .cast(_, targetName, _):
        return PlayCardStatusState(
            mark: .dot(DishTheme.success),
            text: words.onTarget(targetName),
            textColor: DishTheme.onSurface,
            soundOffSuffix: suffix
        )
    case .otherDevice:
        return PlayCardStatusState(
            mark: .dot(DishTheme.success),
            text: words.onAnotherDevice,
            textColor: DishTheme.onSurface,
            soundOffSuffix: suffix
        )
    case .selfDevice:
        return PlayCardStatusState(
            mark: .dot(DishTheme.success),
            text: words.onTarget(words.thisPhone),
            textColor: DishTheme.onSurface,
            soundOffSuffix: suffix
        )
    case .none:
        return resolvePictureEndingStatus(pc, words: words)
    }
}

private func resolvePictureEndingStatus(_ pc: PcScreenFact, words: L10n) -> PlayCardStatusState {
    if pc.pictureFailedNotice {
        return PlayCardStatusState(
            mark: .cross(DishTheme.error),
            text: words.couldntShowTheScreen,
            textColor: DishTheme.error,
            soundOffSuffix: nil
        )
    }
    guard let ended = pc.state?.ended,
          ended.parsedWhat == .picture,
          let ending = ScreenDecisions.pictureEnding(for: ended.parsedReason) else
    {
        return PlayCardStatusState(mark: .ring(DishTheme.primary), text: words.ready, textColor: DishTheme.muted, soundOffSuffix: nil)
    }
    switch ending {
    case .couldntStart:
        return PlayCardStatusState(mark: .cross(DishTheme.error), text: words.couldntStart, textColor: DishTheme.error, soundOffSuffix: nil)
    case .couldntShowScreen:
        return PlayCardStatusState(
            mark: .cross(DishTheme.error),
            text: words.couldntShowTheScreen,
            textColor: DishTheme.error,
            soundOffSuffix: nil
        )
    case .connectionLost:
        return PlayCardStatusState(
            mark: .cross(DishTheme.error),
            text: words.connectionLost,
            textColor: DishTheme.error,
            soundOffSuffix: nil
        )
    case .stopped:
        return PlayCardStatusState(mark: .ring(DishTheme.muted), text: words.screenStopped, textColor: DishTheme.muted, soundOffSuffix: nil)
    case .appClosed:
        return PlayCardStatusState(mark: .ring(DishTheme.muted), text: words.appClosed, textColor: DishTheme.muted, soundOffSuffix: nil)
    }
}

private func blockedLiveStatus(mark: StatusMark, text: String, color: Color) -> ResolvedPlayStatus {
    ResolvedPlayStatus(
        status: PlayCardStatusState(mark: mark, text: text, textColor: color, soundOffSuffix: nil),
        tilesEnabled: false,
        soundOffEverywhere: false,
        fixButton: nil,
        fixMenuItem: nil,
        showStreamActions: false,
        streamActionsDisabled: true
    )
}

private func makeFix(
    _ id: String,
    _ title: String,
    _ symbol: String,
    _ emphasis: CardActionEmphasis,
    _ pcName: String,
    _ action: PlayCardAction
) -> (button: PlayCardBarButtonState, menu: RowActionItem<PlayCardAction>) {
    (
        PlayCardBarButtonState(
            id: id,
            title: title,
            symbol: symbol,
            emphasis: emphasis,
            disabled: false,
            accessibilityHint: pcName,
            action: action
        ),
        RowActionItem(action: action, title: title, symbol: symbol, destructive: false)
    )
}

private func fixStatus(
    mark: StatusMark,
    text: String,
    color: Color,
    fix: (button: PlayCardBarButtonState, menu: RowActionItem<PlayCardAction>)
) -> ResolvedPlayStatus {
    ResolvedPlayStatus(
        status: PlayCardStatusState(mark: mark, text: text, textColor: color, soundOffSuffix: nil),
        tilesEnabled: false,
        soundOffEverywhere: false,
        fixButton: fix.button,
        fixMenuItem: fix.menu,
        showStreamActions: false,
        streamActionsDisabled: true
    )
}
