// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Destination selector pill shown on Satellite Play cards (`Play on: …` / `Playing on: …`).
struct PlayCardDestinationPillState: Equatable {
    let title: String
    let symbol: String
    let action: PlayCardAction
}

/// Active Chromecast live banner with `Remote` button shown on a casting Play card.
struct PlayCardCastBannerState: Equatable {
    let title: String
    let remoteTitle: String
    let action: PlayCardAction
}

func buildPlayCardDestinationPill(_ pc: PcScreenFact, words: L10n) -> PlayCardDestinationPillState? {
    guard pc.isSatellite, pc.linkState == .connected, pc.accessDecision == .allowed else { return nil }
    let placement = pc.state?.video.placement ?? .none
    switch placement {
    case let .cast(_, name, _):
        return PlayCardDestinationPillState(
            title: words.playingOnPrefix(name),
            symbol: DishSymbol.moveScreen,
            action: .openDestination(pcId: pc.id)
        )
    case .selfDevice:
        return PlayCardDestinationPillState(
            title: words.playingOnPrefix(words.thisPhone),
            symbol: DishSymbol.moveScreen,
            action: .openDestination(pcId: pc.id)
        )
    case .none, .otherDevice:
        let preferredName = pc.preferredDestinationTarget.flatMap { targetId in
            pc.targets.targets.first(where: { $0.id == targetId })?.name
        } ?? words.thisPhone
        return PlayCardDestinationPillState(
            title: words.playOnPrefix(preferredName),
            symbol: DishSymbol.moveScreen,
            action: .openDestination(pcId: pc.id)
        )
    }
}

func buildPlayCardCastBanner(_ pc: PcScreenFact, words: L10n) -> PlayCardCastBannerState? {
    guard pc.isSatellite, pc.linkState == .connected,
          case let .cast(_, name, _) = pc.state?.video.placement else { return nil }
    return PlayCardCastBannerState(
        title: words.audioPlayingOnTarget(name),
        remoteTitle: words.castRemoteAction,
        action: .openCastRemote(pcId: pc.id)
    )
}

/// One destination option inside `PlayDestinationSheet` / `TVPlayDestinationDrawer`.
struct PlayDestinationOption: Equatable, Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let symbol: String
    let target: String
    let selected: Bool
    let isNativeDish: Bool
    let advancedWebCastTarget: String?
    let advancedWebCastTitle: String?
}

/// Complete pure UI state for `PlayDestinationSheet` (`D-107` Chromecast UX Overhaul).
struct PlayDestinationSheetState: Equatable {
    let pcId: String
    let title: String
    let thisDeviceOption: PlayDestinationOption
    let dishTvSectionTitle: String
    let dishTvOptions: [PlayDestinationOption]
    let chromecastSectionTitle: String
    let chromecastOptions: [PlayDestinationOption]
    let searching: Bool
    let emptyFooter: String?
    let firewallWarning: String?
    let pullHereTitle: String?
    let stopTvTitle: String?
    let doneTitle: String
}

/// Complete pure UI state for `CastCompanionRemoteSheet` (`D-107`).
struct CastCompanionRemoteState: Equatable {
    let pcId: String
    let title: String
    let statusLine: String
    let soundSectionTitle: String
    let audioStreamLabel: String
    let audioStreamSummary: String
    let soundChoices: [QuickSettingOption<Bool>]
    let isPrivateListening: Bool
    let soundSupported: Bool
    let overlayLabel: String
    let overlayMode: CastOverlayMode
    let overlayOptions: [QuickSettingOption<CastOverlayMode>]
    let pullHereTitle: String
    let openPadTitle: String
    let openMouseTitle: String
    let showDesktopTitle: String
    let stopTvTitle: String
    let doneTitle: String
}

/// Maps `PcScreenFact` into `PlayDestinationSheetState` with automatic `nativeDish`
/// TV deduplication so TVs running Dish appear under "Dish on TV (Recommended)"
/// while their raw web Cast fallback stays tucked inside an advanced disclosure.
func playDestinationSheetState(
    pcs: [PcScreenFact],
    pcId: String,
    words: L10n = .app
) -> PlayDestinationSheetState {
    playDestinationSheetState(destination: PlayDestinationFacts(pcs.first { $0.id == pcId }), pcId: pcId, words: words)
}

func playDestinationSheetState(
    destination: PlayDestinationFacts,
    pcId: String,
    words: L10n = .app
) -> PlayDestinationSheetState {
    let activeTargetId = resolveActiveDestinationTarget(destination)
    let (dishTv, chromecast) = partitionDestinationTargets(
        destination.targets.targets,
        activeTargetId: activeTargetId,
        words: words
    )
    let isCasting = isCastPlacement(destination.placement)
    let searching = destination.targets.searching
    return PlayDestinationSheetState(
        pcId: pcId,
        title: words.destinationSheetTitle,
        thisDeviceOption: makeThisDeviceDestinationOption(selected: activeTargetId == "self", words: words),
        dishTvSectionTitle: words.dishOnTvSection,
        dishTvOptions: dishTv,
        chromecastSectionTitle: words.chromecastSection,
        chromecastOptions: chromecast,
        searching: searching,
        emptyFooter: destinationEmptyFooter(isEmpty: dishTv.isEmpty && chromecast.isEmpty, searching: searching, words: words),
        firewallWarning: destination.targets.castBlocked ? words.castFirewallBlockedHint : nil,
        pullHereTitle: isCasting ? words.pullHereAction : nil,
        stopTvTitle: isCasting ? words.stopTvStreamAction : nil,
        doneTitle: words.done
    )
}

private func resolveActiveDestinationTarget(_ destination: PlayDestinationFacts) -> String {
    switch destination.placement {
    case .selfDevice: "self"
    case let .cast(id, _, _): id
    case .none, .otherDevice: destination.preferredTarget ?? "self"
    }
}

private func isCastPlacement(_ placement: ScreenVideoPlacement) -> Bool {
    if case .cast = placement {
        return true
    }
    return false
}

private func makeThisDeviceDestinationOption(selected: Bool, words: L10n) -> PlayDestinationOption {
    PlayDestinationOption(
        id: "self",
        title: words.thisPhone,
        subtitle: nil,
        symbol: DishSymbol.picture,
        target: "self",
        selected: selected,
        isNativeDish: false,
        advancedWebCastTarget: nil,
        advancedWebCastTitle: nil
    )
}

private func destinationEmptyFooter(isEmpty: Bool, searching: Bool, words: L10n) -> String? {
    guard isEmpty else { return nil }
    return searching ? words.lookingForTVs : words.noTVsFound
}

private func partitionDestinationTargets(
    _ targets: [CastTargetDto],
    activeTargetId: String,
    words: L10n
) -> (dishTv: [PlayDestinationOption], chromecast: [PlayDestinationOption]) {
    var dishTv: [PlayDestinationOption] = []
    var chromecast: [PlayDestinationOption] = []
    for target in targets {
        if let native = target.nativeDish {
            let displayName = native.name.isEmpty ? target.name : native.name
            dishTv.append(PlayDestinationOption(
                id: "dish.\(target.id)",
                title: displayName,
                subtitle: native.platform,
                symbol: DishSymbol.pc,
                target: target.id,
                selected: activeTargetId == target.id,
                isNativeDish: true,
                advancedWebCastTarget: target.id,
                advancedWebCastTitle: words.showWebCastAdvanced(displayName)
            ))
        } else {
            chromecast.append(PlayDestinationOption(
                id: "cast.\(target.id)",
                title: target.name,
                subtitle: target.model,
                symbol: DishSymbol.moveScreen,
                target: target.id,
                selected: activeTargetId == target.id,
                isNativeDish: false,
                advancedWebCastTarget: nil,
                advancedWebCastTitle: nil
            ))
        }
    }
    return (dishTv, chromecast)
}

func castCompanionRemoteState(
    pcs: [PcScreenFact],
    pcId: String,
    words: L10n = .app
) -> CastCompanionRemoteState {
    let fact = pcs.first { $0.id == pcId }
    let tvName = castTargetDisplayName(fact: fact, words: words)
    let appName = fact?.state?.app.flatMap { current in fact?.state?.apps.first { $0.id == current.id }?.name }
    let statusLine = appName.map { "\($0) · \(words.audioPlayingOnTarget(tvName))" } ?? words.audioPlayingOnTarget(tvName)
    let isPrivate = fact?.state?.audio.location == .selfDevice
    let audioSummary = [
        isPrivate ? words.castPrivateListening : words.castTvSpeakers,
        audioChannelLayoutText(fact?.state?.stream?.audio?.channels ?? 2)
    ].joined(separator: lineSeparator)
    return CastCompanionRemoteState(
        pcId: pcId,
        title: words.castCompanionRemoteTitle,
        statusLine: statusLine,
        soundSectionTitle: words.soundLabel,
        audioStreamLabel: words.audioStreamTitle,
        audioStreamSummary: audioSummary,
        soundChoices: [
            QuickSettingOption(value: false, title: words.castTvSpeakers),
            QuickSettingOption(value: true, title: words.castPrivateListening)
        ],
        isPrivateListening: isPrivate,
        soundSupported: fact?.soundSupported ?? false,
        overlayLabel: words.castOverlayHudLabel,
        overlayMode: fact?.castOverlayMode ?? .intro,
        overlayOptions: [
            QuickSettingOption(value: CastOverlayMode.off, title: words.castOverlayOff),
            QuickSettingOption(value: CastOverlayMode.intro, title: words.castOverlayIntro),
            QuickSettingOption(value: CastOverlayMode.pinned, title: words.castOverlayAlways)
        ],
        pullHereTitle: words.pullHereAction,
        openPadTitle: words.openGamepad,
        openMouseTitle: words.openMouse,
        showDesktopTitle: words.showDesktopOnTvAction,
        stopTvTitle: words.stopTvStreamAction,
        doneTitle: words.done
    )
}

private func castTargetDisplayName(fact: PcScreenFact?, words: L10n) -> String {
    if case let .cast(_, name, _) = fact?.state?.video.placement {
        return name
    }
    return words.tvGeneric
}
