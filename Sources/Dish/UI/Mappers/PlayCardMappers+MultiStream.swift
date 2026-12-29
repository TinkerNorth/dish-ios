// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Pure multi-stream CTA classification across Home, PC Detail, Game Library,
/// and Game Detail (`MS-IOS-05`, `MS-IOS-06`, `D-112`).
enum PlayCtaKind: Equatable, Sendable {
    case play
    case joinStream
    case returnToStream
    case moveScreenHere
}

func isMultiStreamPc(_ pc: PcScreenFact) -> Bool {
    pc.speaksProtocol8 || pc.state?.multiStream?.enabled == true
}

func multiStreamViewerCount(for pc: PcScreenFact) -> Int {
    guard let state = pc.state else { return 0 }
    let meta = state.multiStream
    let attached = state.displays.reduce(0) { $0 + $1.attachCount }
    let count = max(
        meta?.activeViewerCount ?? 0,
        max(meta?.activeVideoStreams ?? 0, max(attached, state.roster.count))
    )
    if count > 0 {
        return count
    }
    return state.video.placement == .none ? 0 : 1
}

func multiStreamHasOtherViewers(_ pc: PcScreenFact) -> Bool {
    guard let state = pc.state else { return false }
    let placement = state.video.placement
    if placement == .otherDevice {
        return true
    }
    guard let meta = state.multiStream, meta.enabled else { return false }
    if (meta.otherActiveVideoStreams ?? 0) > 0 {
        return true
    }
    if state.roster.contains(where: { !$0.isSelf }) {
        return true
    }
    if placement != .selfDevice, state.displays.contains(where: { $0.attachCount > 0 }) {
        return true
    }
    return meta.sessions.contains { !$0.isOwn && $0.viewerCount > 0 }
}

func multiStreamLiveAppName(for pc: PcScreenFact, words: L10n = .app) -> String {
    if let state = pc.state {
        if let app = state.app,
           let matched = state.apps.first(where: { $0.id == app.id })
        {
            return appDisplayName(kind: matched.kind, rawName: matched.name, words: words).name
        }
        if let sessionApp = state.multiStream?.sessions.first?.appName, !sessionApp.isEmpty {
            return sessionApp
        }
    }
    return words.desktopApp
}

func multiStreamViewerBadgeText(count: Int, words: L10n = .app) -> String {
    let safe = max(1, count)
    return safe == 1 ? words.singleViewerCount : words.activeViewersCount(safe)
}

func multiStreamStatusText(
    placement: ScreenVideoPlacement,
    pc: PcScreenFact,
    words: L10n = .app
) -> String? {
    guard isMultiStreamPc(pc) else { return nil }
    let viewerCount = multiStreamViewerCount(for: pc)
    switch placement {
    case let .cast(_, targetName, _):
        return words.liveOnTargetStatus(targetName)
    case .selfDevice:
        if viewerCount > 1 {
            return words.liveStreamStatus(
                multiStreamLiveAppName(for: pc, words: words),
                multiStreamViewerBadgeText(count: viewerCount, words: words)
            )
        }
        return words.showingHereStatus
    case .otherDevice:
        return words.liveStreamStatus(
            multiStreamLiveAppName(for: pc, words: words),
            multiStreamViewerBadgeText(count: max(1, viewerCount), words: words)
        )
    case .none:
        guard multiStreamHasOtherViewers(pc) else { return nil }
        return words.liveStreamStatus(
            multiStreamLiveAppName(for: pc, words: words),
            multiStreamViewerBadgeText(count: max(1, viewerCount), words: words)
        )
    }
}

/// Pure truth table for dynamic Play CTA copy (`MS-IOS-06`, `D-112`).
func resolvePlayCta(
    pc: PcScreenFact?,
    appId: String?,
    words: L10n = .app
) -> (kind: PlayCtaKind, title: String) {
    guard let pc, pc.linkState == .connected || pc.linkState == .unstable else {
        return (.play, words.playSection)
    }
    let placement = pc.state?.video.placement ?? .none
    if placement == .selfDevice {
        let activeAppId = pc.state?.app?.id
        if appId == nil || activeAppId == nil || activeAppId == appId {
            return (.returnToStream, words.returnToStreamAction)
        }
    }
    if multiStreamHasOtherViewers(pc) {
        if isMultiStreamPc(pc) {
            return (.joinStream, words.joinStreamAction)
        }
        return (.moveScreenHere, words.moveScreenHereAction)
    }
    return (.play, words.playSection)
}

func resolvePlayCardMultiStreamButtons(
    _ pc: PcScreenFact,
    pcName: String,
    disabled: Bool,
    words: L10n
) -> (primary: PlayCardBarButtonState?, secondary: PlayCardBarButtonState?) {
    let placement = pc.state?.video.placement ?? .none
    let isV8 = isMultiStreamPc(pc)
    if placement == .selfDevice {
        return selfDevicePlayButtons(pcId: pc.id, pcName: pcName, isV8: isV8, disabled: disabled, words: words)
    }
    if case .cast = placement {
        return castPlayButtons(pcId: pc.id, pcName: pcName, isV8: isV8, disabled: disabled, words: words)
    }
    if multiStreamHasOtherViewers(pc) {
        return otherViewerPlayButtons(pcId: pc.id, pcName: pcName, isV8: isV8, disabled: disabled, words: words)
    }
    return (nil, nil)
}

private func selfDevicePlayButtons(
    pcId: String,
    pcName: String,
    isV8: Bool,
    disabled: Bool,
    words: L10n
) -> (primary: PlayCardBarButtonState?, secondary: PlayCardBarButtonState?) {
    guard isV8 else {
        return (
            nil,
            makePlayBarItem("stop", words.stopAction, DishSymbol.stop, .tonal, disabled, pcName, .stop(pcId: pcId))
        )
    }
    return (
        makePlayBarItem("return", words.returnToStreamAction, DishSymbol.resume, .prominent, disabled, pcName, .showHere(pcId: pcId)),
        makePlayBarItem("leave", words.leaveStreamAction, DishSymbol.leaveStream, .tonal, disabled, pcName, .stop(pcId: pcId))
    )
}

private func castPlayButtons(
    pcId: String,
    pcName: String,
    isV8: Bool,
    disabled: Bool,
    words: L10n
) -> (primary: PlayCardBarButtonState?, secondary: PlayCardBarButtonState?) {
    guard isV8 else {
        return (
            nil,
            makePlayBarItem("stop", words.stopAction, DishSymbol.stop, .tonal, disabled, pcName, .stop(pcId: pcId))
        )
    }
    return (
        makePlayBarItem("remote", words.openRemoteAction, DishSymbol.moveScreen, .tonal, disabled, pcName, .openCastRemote(pcId: pcId)),
        makePlayBarItem("stopCast", words.stopCastingAction, DishSymbol.stop, .tonal, disabled, pcName, .stop(pcId: pcId))
    )
}

private func otherViewerPlayButtons(
    pcId: String,
    pcName: String,
    isV8: Bool,
    disabled: Bool,
    words: L10n
) -> (primary: PlayCardBarButtonState?, secondary: PlayCardBarButtonState?) {
    if isV8 {
        return (
            makePlayBarItem("join", words.joinStreamAction, DishSymbol.viewers, .prominent, disabled, pcName, .joinStream(pcId: pcId)),
            nil
        )
    }
    return (
        nil,
        makePlayBarItem("moveHere", words.moveScreenHereAction, DishSymbol.picture, .tonal, disabled, pcName, .showHere(pcId: pcId))
    )
}

private func makePlayBarItem(
    _ id: String,
    _ title: String,
    _ symbol: String,
    _ emphasis: CardActionEmphasis,
    _ disabled: Bool,
    _ hint: String,
    _ action: PlayCardAction
) -> PlayCardBarButtonState {
    PlayCardBarButtonState(
        id: id,
        title: title,
        symbol: symbol,
        emphasis: emphasis,
        disabled: disabled,
        accessibilityHint: hint,
        action: action
    )
}

func livePlayCardMenuActions(
    _ pc: PcScreenFact,
    soundOffEverywhere: Bool,
    words: L10n
) -> [RowActionItem<PlayCardAction>] {
    let placement = pc.state?.video.placement ?? .none
    let audioHere = pc.state?.audio.location == .selfDevice
    let isV8 = isMultiStreamPc(pc)
    let otherActive = multiStreamHasOtherViewers(pc)
    var actions: [RowActionItem<PlayCardAction>] = []
    if let primary = liveMenuPrimaryAction(pcId: pc.id, placement: placement, isV8: isV8, otherActive: otherActive, words: words) {
        actions.append(primary)
    }
    if pc.soundSupported, !audioHere, placement != .selfDevice {
        actions.append(RowActionItem(
            action: .soundHere(pcId: pc.id, enabled: true),
            title: words.soundHere,
            symbol: DishSymbol.soundIdle,
            destructive: false
        ))
    }
    if pc.soundSupported, placement != .none, audioHere || soundOffEverywhere {
        actions.append(RowActionItem(
            action: .soundWithScreen(pcId: pc.id),
            title: words.soundWithTheScreen,
            symbol: DishSymbol.soundActive,
            destructive: false
        ))
    }
    if let stop = liveMenuStopAction(
        pcId: pc.id,
        placement: placement,
        audioHere: audioHere,
        isV8: isV8,
        otherActive: otherActive,
        words: words
    ) {
        actions.append(stop)
    }
    return actions
}

private func liveMenuPrimaryAction(
    pcId: String,
    placement: ScreenVideoPlacement,
    isV8: Bool,
    otherActive: Bool,
    words: L10n
) -> RowActionItem<PlayCardAction>? {
    guard placement != .selfDevice else { return nil }
    if otherActive, isV8 {
        return RowActionItem(
            action: .joinStream(pcId: pcId),
            title: words.joinStreamAction,
            symbol: DishSymbol.viewers,
            destructive: false
        )
    }
    return RowActionItem(
        action: .showHere(pcId: pcId),
        title: otherActive ? words.moveScreenHereAction : words.showHere,
        symbol: DishSymbol.picture,
        destructive: false
    )
}

private func liveMenuStopAction(
    pcId: String,
    placement: ScreenVideoPlacement,
    audioHere: Bool,
    isV8: Bool,
    otherActive: Bool,
    words: L10n
) -> RowActionItem<PlayCardAction>? {
    if placement == .selfDevice {
        return RowActionItem(
            action: .stop(pcId: pcId),
            title: isV8 ? words.leaveStreamAction : words.stopAction,
            symbol: isV8 ? DishSymbol.leaveStream : DishSymbol.stop,
            destructive: false
        )
    }
    if case .cast = placement {
        return RowActionItem(
            action: .stop(pcId: pcId),
            title: isV8 ? words.stopCastingAction : words.stopAction,
            symbol: DishSymbol.stop,
            destructive: false
        )
    }
    if audioHere, !otherActive {
        return RowActionItem(action: .stop(pcId: pcId), title: words.stopAction, symbol: DishSymbol.stop, destructive: false)
    }
    return nil
}
