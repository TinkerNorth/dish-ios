// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Confirmation dialog state when closing a running PC app (D-91).
struct CloseAppConfirmState: Equatable, Identifiable {
    let id: String
    let buttonTitle: String
    let title: String
    let message: String
    let confirm: String
    let cancel: String
}

/// Actions inside `PcDetailPage`'s `Screen and sound` section.
enum PcScreenAction: Equatable {
    case playApp(appId: String, cardStaysInView: Bool)
    case closeApp(appId: String)
    case forceCloseApp(appId: String)
    case setVideoTarget(String)
    case setSoundWithScreen
    case setSoundHere
    case setSoundOff
}

/// One app row in `PcDetailPage`'s `Apps` subsection.
struct PcScreenAppRowState: Equatable, Identifiable {
    let id: String
    let icon: AppTileIcon
    let name: String
    let statusText: String?
    let selected: Bool
    let playTitle: String
    let playEnabled: Bool
    let cardStaysInView: Bool
    let closeConfirm: CloseAppConfirmState?
    let forceCloseConfirm: CloseAppConfirmState?
}

/// One choice in `PcDetailPage`'s `Show on` subsection.
struct PcScreenShowOnOption: Equatable, Identifiable {
    let id: String
    let title: String
    let selected: Bool
    let selectable: Bool
    let target: String?
}

/// One choice in `PcDetailPage`'s `Sound` subsection.
struct PcScreenSoundOption: Equatable, Identifiable {
    let id: String
    let title: String
    let selected: Bool
    let selectable: Bool
    let action: PcScreenAction?
}

/// Read-only D-95 `Host pipeline` row summarizing Satellite's active display,
/// HDR and sound strategy, plus a calm muted helper note on software encoding.
struct PcScreenHostPipelineRowState: Equatable {
    let label: String
    let value: String
    let note: String?
}

/// Live `Picture` figures row (`1920 × 1080 · 60 fps · 14 ms`).
struct PcScreenPictureRowState: Equatable {
    let label: String
    let value: String
}

/// Formats live 2 Hz picture figures for `PcDetailPage`'s isolated leaf observer.
func pcLivePictureStatsText(stats: ScreenStreamStats, fallback: String = "", words: L10n = .app) -> String {
    guard stats.hasPicture, stats.width > 0, stats.height > 0 else { return fallback }
    return words.pictureStats(width: stats.width, height: stats.height, fps: stats.fps, latencyMs: stats.latencyMs)
}

/// Builds a D-96 second-stage `Force close` confirmation dialog state when an
/// app is still running after the 8 s graceful close wait.
func forceCloseAppConfirmState(
    appId: String,
    appName: String,
    words: L10n = .app
) -> CloseAppConfirmState {
    CloseAppConfirmState(
        id: appId,
        buttonTitle: words.forceCloseAction,
        title: words.forceCloseConfirmTitle(appName),
        message: words.unsavedProgressWillBeLost(appName),
        confirm: words.forceCloseAction,
        cancel: words.cancel
    )
}

/// Complete pure UI state for `PcDetailPage`'s D-91/D-95/D-96 `Screen and sound` section.
struct PcScreenSectionState: Equatable {
    let title: String
    let screenLabel: String
    let screenValue: String
    let screenValueColor: Color
    let screenHint: String?
    let liveStatus: PlayCardStatusState?
    let appsTitle: String
    let apps: [PcScreenAppRowState]
    let showOnTitle: String
    let showOnOptions: [PcScreenShowOnOption]
    let targetsScanning: Bool
    let targetsFooter: String?
    let soundTitle: String
    let soundUnsupportedTitle: String?
    let soundUnsupportedHint: String?
    let soundOptions: [PcScreenSoundOption]
    let hostPipelineRow: PcScreenHostPipelineRowState?
    let pictureRow: PcScreenPictureRowState?
}

/// Builds a D-91/D-112 `Close app` confirmation dialog state for `PcDetailPage`,
/// `GameLibraryPage`, `GameDetailSheet`, or `PlayCover`'s command overlay.
func closeAppConfirmState(
    appId: String,
    appName: String,
    pictureFollowsApp: Bool,
    activeViewerCount: Int = 1,
    words: L10n = .app
) -> CloseAppConfirmState {
    let message: String = if activeViewerCount > 1 {
        words.closesAppForAllViewers(appName, activeViewerCount)
    } else if pictureFollowsApp {
        paragraph(words.closeAppConfirmBody, words.closeAppStopsEverywhereNote)
    } else {
        words.closeAppConfirmBody
    }
    return CloseAppConfirmState(
        id: appId,
        buttonTitle: words.closeAction,
        title: words.closeAppConfirmTitle(appName),
        message: message,
        confirm: words.closeAppAction,
        cancel: words.cancel
    )
}

/// Builds the D-91 `Screen and sound` section for a Satellite PC detail page.
func pcScreenSectionState(
    pc: ConnectionFact,
    screen: PcScreenFact?,
    words: L10n = .app
) -> PcScreenSectionState? {
    guard pc.kind == .satellite else { return nil }
    let fact = screen ?? PcScreenFact(id: pc.id, pcName: connectionTitle(pc))
    let header = resolveScreenHeader(fact, words: words)
    let showControls = fact.linkState == .connected && fact.accessDecision == .allowed
    let targetsFooter: String? = if showControls, fact.targets.targets.isEmpty {
        fact.targets.searching ? words.lookingForTVs : words.noTVsFound
    } else {
        nil
    }
    let sound = showControls ? resolveSoundSection(fact, words: words) : SoundSectionData()
    return PcScreenSectionState(
        title: words.screenAndSoundSection,
        screenLabel: words.screenLabel,
        screenValue: header.value,
        screenValueColor: header.color,
        screenHint: header.hint,
        liveStatus: header.liveStatus,
        appsTitle: words.appsSection,
        apps: resolveDetailApps(fact, words: words),
        showOnTitle: words.showOn,
        showOnOptions: showControls ? resolveShowOnOptions(fact, words: words) : [],
        targetsScanning: showControls && fact.targets.targets.isEmpty && fact.targets.searching,
        targetsFooter: targetsFooter,
        soundTitle: words.soundLabel,
        soundUnsupportedTitle: sound.unsupportedTitle,
        soundUnsupportedHint: sound.unsupportedHint,
        soundOptions: sound.options,
        hostPipelineRow: showControls ? resolveHostPipelineRow(fact, words: words) : nil,
        pictureRow: resolvePictureRow(fact, words: words)
    )
}

/// Cast target name when the picture is currently showing on a Cast TV
/// (used for `Disconnect`'s muted note and `Forget`'s confirmation copy).
func castTargetInfo(for screen: PcScreenFact?) -> (name: String, sentBySelf: Bool)? {
    guard let screen, screen.linkState == .connected || screen.linkState == .unstable else { return nil }
    if case let .cast(_, name, sentBySelf) = screen.state?.video.placement {
        return (name, sentBySelf)
    }
    return nil
}

// MARK: - Helpers

private struct ScreenHeaderData {
    let value: String
    let color: Color
    let hint: String?
    let liveStatus: PlayCardStatusState?
}

private func resolveScreenHeader(_ fact: PcScreenFact, words: L10n) -> ScreenHeaderData {
    if fact.linkState == .unstable {
        return ScreenHeaderData(value: words.stoppedResponding, color: DishTheme.warning, hint: nil, liveStatus: nil)
    }
    guard fact.linkState == .connected else {
        let starting = (fact.linkState == .ready || fact.linkState == .connecting) && fact.pendingAppId != nil
        return ScreenHeaderData(
            value: starting ? words.screenStarting : words.notAvailable,
            color: DishTheme.muted,
            hint: nil,
            liveStatus: nil
        )
    }
    return resolveLiveScreenHeader(fact, words: words)
}

private func resolveLiveScreenHeader(_ fact: PcScreenFact, words: L10n) -> ScreenHeaderData {
    switch fact.accessDecision {
    case .allowed:
        let card = playCardState(fact, connection: nil, words: words)
        let extra = (card.status.text != words.ready || card.status.soundOffSuffix != nil) ? card.status : nil
        return ScreenHeaderData(value: words.localNetworkAllowed, color: DishTheme.success, hint: nil, liveStatus: extra)
    case .disabledByHost:
        return ScreenHeaderData(
            value: words.screenOffOnThePC,
            color: DishTheme.warning,
            hint: words.turnOnAllowScreenHint,
            liveStatus: nil
        )
    case .notSupported:
        return ScreenHeaderData(
            value: words.screenNotSupported,
            color: DishTheme.muted,
            hint: words.openSatelliteSettingsHint,
            liveStatus: nil
        )
    case .notAvailable:
        return ScreenHeaderData(
            value: words.screenNotAvailable,
            color: DishTheme.warning,
            hint: words.openSatelliteSettingsHint,
            liveStatus: nil
        )
    case .olderSatellite:
        return ScreenHeaderData(value: words.needsSatelliteVersionOrLater("2.6"), color: DishTheme.muted, hint: nil, liveStatus: nil)
    }
}

private func resolveDetailApps(_ fact: PcScreenFact, words: L10n) -> [PcScreenAppRowState] {
    if fact.linkState == .connected, fact.accessDecision == .allowed, let liveApps = fact.state?.apps {
        let visible = liveApps.filter { !$0.hidden }
        if !visible.isEmpty {
            let placement = fact.state?.video.placement ?? .none
            let currentAppId = placement != .none ? fact.state?.app?.id : nil
            let staysInView = switch placement {
            case .otherDevice, .cast: true
            case .none, .selfDevice: false
            }
            let viewerCount = multiStreamViewerCount(for: fact)
            return visible.map {
                liveDetailAppRow(
                    $0,
                    fact: fact,
                    viewerCount: viewerCount,
                    currentAppId: currentAppId,
                    staysInView: staysInView,
                    words: words
                )
            }
        }
    }
    guard fact.linkState == .ready || fact.linkState == .connecting else { return [] }
    return fact.rememberedApps.map { rememberedDetailAppRow($0, words: words) }
}

private func liveDetailAppRow(
    _ app: ScreenAppDto,
    fact: PcScreenFact,
    viewerCount: Int,
    currentAppId: String?,
    staysInView: Bool,
    words: L10n
) -> PcScreenAppRowState {
    let display = appDisplayName(kind: app.kind, rawName: app.name, words: words)
    let isDesktop = app.kind == "desktop"
    let stillRunning = !isDesktop && (app.isStillRunning || fact.stillRunningAppId == app.id)
    let closing = !isDesktop && !stillRunning && (app.closing || fact.closingAppIds.contains(app.id))
    let running = !isDesktop && app.running
    let selected = currentAppId == app.id
    let statusText = stillRunning ? words.appStillRunning : (closing ? words.appClosing : (running ? words.appRunning : nil))
    let closeConfirm = (running && !closing && !stillRunning)
        ? closeAppConfirmState(
            appId: app.id,
            appName: display.name,
            pictureFollowsApp: selected,
            activeViewerCount: viewerCount,
            words: words
        )
        : nil
    let forceCloseConfirm = stillRunning
        ? forceCloseAppConfirmState(appId: app.id, appName: display.name, words: words)
        : nil
    let cta = resolvePlayCta(pc: fact, appId: app.id, words: words)
    return PcScreenAppRowState(
        id: app.id,
        icon: appIcon(for: app.kind),
        name: display.name,
        statusText: statusText,
        selected: selected,
        playTitle: cta.title,
        playEnabled: true,
        cardStaysInView: staysInView,
        closeConfirm: closeConfirm,
        forceCloseConfirm: forceCloseConfirm
    )
}

private func rememberedDetailAppRow(_ app: RememberedScreenApp, words: L10n) -> PcScreenAppRowState {
    let display = appDisplayName(kind: app.kind, rawName: app.name, words: words)
    return PcScreenAppRowState(
        id: app.id,
        icon: appIcon(for: app.kind),
        name: display.name,
        statusText: nil,
        selected: false,
        playTitle: words.playSection,
        playEnabled: true,
        cardStaysInView: false,
        closeConfirm: nil,
        forceCloseConfirm: nil
    )
}

private func resolveShowOnOptions(_ fact: PcScreenFact, words: L10n) -> [PcScreenShowOnOption] {
    let placement = fact.state?.video.placement ?? .none
    var options = [
        PcScreenShowOnOption(id: "none", title: words.capabilityOff, selected: placement == .none, selectable: true, target: "none"),
        PcScreenShowOnOption(id: "self", title: words.thisPhone, selected: placement == .selfDevice, selectable: true, target: "self")
    ]
    for target in fact.targets.targets {
        let isSelected: Bool = if case let .cast(id, _, _) = placement {
            id == target.id
        } else {
            false
        }
        options.append(PcScreenShowOnOption(
            id: "cast.\(target.id)",
            title: target.name,
            selected: isSelected,
            selectable: true,
            target: target.id
        ))
    }
    if case let .cast(id, name, _) = placement, !fact.targets.targets.contains(where: { $0.id == id }) {
        options.append(PcScreenShowOnOption(id: "cast.\(id)", title: name, selected: true, selectable: true, target: id))
    }
    if placement == .otherDevice {
        options.append(PcScreenShowOnOption(id: "other", title: words.onAnotherDevice, selected: true, selectable: false, target: nil))
    }
    return options
}

private struct SoundSectionData {
    var unsupportedTitle: String?
    var unsupportedHint: String?
    var options: [PcScreenSoundOption] = []
}

private func resolveSoundSection(_ fact: PcScreenFact, words: L10n) -> SoundSectionData {
    guard fact.soundSupported else {
        return SoundSectionData(unsupportedTitle: words.soundNotSupported, unsupportedHint: words.openSatelliteSettingsHint)
    }
    let placement = fact.state?.video.placement ?? .none
    let audio = fact.state?.audio ?? ScreenAudioLocationDto()
    let route = audio.parsedRoute
    var options = [
        PcScreenSoundOption(
            id: "picture",
            title: words.withTheScreen,
            selected: route == .picture,
            selectable: true,
            action: .setSoundWithScreen
        )
    ]
    if placement != .selfDevice {
        options.append(PcScreenSoundOption(
            id: "self",
            title: words.thisPhone,
            selected: route == .device && audio.location == .selfDevice,
            selectable: true,
            action: .setSoundHere
        ))
    }
    if placement != .none {
        options.append(PcScreenSoundOption(
            id: "off",
            title: words.capabilityOff,
            selected: route == .off,
            selectable: true,
            action: .setSoundOff
        ))
    }
    if audio.location == .otherDevice {
        options.append(PcScreenSoundOption(id: "other", title: words.onAnotherDevice, selected: true, selectable: false, action: nil))
    }
    return SoundSectionData(options: options)
}

private func resolveHostPipelineRow(_ fact: PcScreenFact, words: L10n) -> PcScreenHostPipelineRowState? {
    let stream = fact.state?.stream
    let telemetry = stream?.telemetry
    let screenCaps = fact.hostScreenCapabilities
    let soundCaps = fact.hostSoundCapabilities

    let displayRaw = telemetry?.strategyActive ?? stream?.video?.displayMode
        ?? screenCaps.strategyActive ?? screenCaps.strategyConfigured
    let displayWord = hostDisplayPipelineWord(displayRaw, words: words)
    let hdrWord = hostHdrPipelineWord(stream: stream, caps: screenCaps, words: words)
    let soundRaw = telemetry?.soundStrategyActive ?? stream?.audio?.soundStrategy
        ?? soundCaps.strategyActive ?? soundCaps.strategyConfigured
    let soundWord = hostSoundPipelineWord(soundRaw, words: words)
    let isSoftwareEncoder = telemetry?.softwareEncoder ?? screenCaps.softwareEncoder

    let parts = [displayWord, hdrWord, soundWord].compactMap(\.self)
    guard !parts.isEmpty || isSoftwareEncoder else { return nil }
    let summary = parts.isEmpty ? words.softwareEncoding : parts.joined(separator: words.pictureStatsSeparator)
    return PcScreenHostPipelineRowState(
        label: words.hostPipeline,
        value: summary,
        note: isSoftwareEncoder ? words.usingSoftwareEncodingOnThePC : nil
    )
}

private func hostDisplayPipelineWord(_ raw: String?, words: L10n) -> String? {
    switch raw {
    case "virtual_driver_encode", "virtual_capture": words.virtualDisplay
    case "physical_mirror": words.physicalMonitor
    default: nil
    }
}

private func hostHdrPipelineWord(
    stream: ScreenStreamDto?,
    caps: ServerHostScreenCapabilities,
    words: L10n
) -> String? {
    if stream?.telemetry?.hdr == "hdr10" || stream?.video?.isHdr10 == true {
        return words.hdr10
    }
    if stream?.telemetry?.hdr == "sdr" || stream?.video?.hdr == "sdr" {
        return words.sdr
    }
    guard let hdrMode = caps.hdrMode else { return nil }
    if hdrMode == "hdr10" || (hdrMode == "auto" && caps.hdr10Supported) {
        return words.hdr10
    }
    return words.sdr
}

private func hostSoundPipelineWord(_ raw: String?, words: L10n) -> String? {
    switch raw {
    case "virtual_sink": words.virtualSound
    case "loopback_shared": words.sharedSpeakers
    default: nil
    }
}

private func resolvePictureRow(_ fact: PcScreenFact, words: L10n) -> PcScreenPictureRowState? {
    guard fact.state?.video.placement == .selfDevice, fact.stats.hasPicture else { return nil }
    let value = fact.stats.width > 0 && fact.stats.height > 0
        ? words.pictureStats(width: fact.stats.width, height: fact.stats.height, fps: fact.stats.fps, latencyMs: fact.stats.latencyMs)
        : ""
    return PcScreenPictureRowState(label: words.pictureLabel, value: value)
}
