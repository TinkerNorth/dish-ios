// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// One unused physical display choice inside `TVMultiStreamJoinDrawer`.
package struct TVPhysicalDisplayChoice: Equatable, Identifiable {
    package let id: String
    package let title: String
    package let subtitle: String
}

/// Complete pure UI state for `TVMultiStreamJoinDrawer` (`MS-TVOS-01`, `D-112`).
package struct TVMultiStreamJoinState: Equatable {
    package let title: String
    package let joinTitle: String
    package let joinSubtitle: String
    package let joinDisplayId: String
    package let unusedPhysicalDisplays: [TVPhysicalDisplayChoice]
    package let startNewTitle: String
    package let startNewSubtitle: String
    package let startNewEnabled: Bool
    package let startNewDisabledNote: String?
    package let sharedFocusNote: String
    package let takeOverTitle: String?
    package let takeOverSubtitle: String?
    package let confirmTakeOverTitle: String
    package let confirmTakeOverMessage: String
    package let joinLiveScreenTitle: String
    package let conflictMessage: String?
    package let conflictFallbackDisplayId: String?
    package let cancelTitle: String
}

package func tvIsMultiStreamPc(_ screen: PcScreenFact?) -> Bool {
    guard let screen else { return false }
    return screen.speaksProtocol8 || screen.state?.multiStream?.enabled == true
}

package func tvMultiStreamViewerCount(for screen: PcScreenFact?) -> Int {
    guard let state = screen?.state else { return 0 }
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

package func tvMultiStreamHasOtherViewers(_ screen: PcScreenFact?) -> Bool {
    guard let state = screen?.state else { return false }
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

package func tvMultiStreamLiveAppName(for screen: PcScreenFact?, words: L10n = .app) -> String {
    if let state = screen?.state {
        if let current = state.app,
           let matched = state.apps.first(where: { $0.id == current.id })
        {
            switch matched.kind {
            case "desktop": return words.desktopApp
            case "steamBigPicture": return "Steam Big Picture"
            case "playnite": return "Playnite"
            default: return matched.name.isEmpty ? matched.id : matched.name
            }
        }
        if let sessionApp = state.multiStream?.sessions.first?.appName, !sessionApp.isEmpty {
            return sessionApp
        }
    }
    return words.desktopApp
}

package func tvLaneLiveStatus(
    screen: PcScreenFact?,
    words: L10n = .app
) -> (text: String, color: Color)? {
    guard let screen, tvIsMultiStreamPc(screen), screen.linkState == .connected else { return nil }
    let placement = screen.state?.video.placement ?? .none
    let count = tvMultiStreamViewerCount(for: screen)
    let viewersLabel = max(1, count) == 1 ? words.singleViewerCount : words.activeViewersCount(max(1, count))
    switch placement {
    case let .cast(_, targetName, _):
        return (words.liveOnTargetStatus(targetName), DishTheme.success)
    case .selfDevice:
        if count > 1 {
            return (words.liveStreamStatus(tvMultiStreamLiveAppName(for: screen, words: words), viewersLabel), DishTheme.success)
        }
        return (words.showingHereStatus, DishTheme.success)
    case .otherDevice:
        return (words.liveStreamStatus(tvMultiStreamLiveAppName(for: screen, words: words), viewersLabel), DishTheme.success)
    case .none:
        guard tvMultiStreamHasOtherViewers(screen) else { return nil }
        return (words.liveStreamStatus(tvMultiStreamLiveAppName(for: screen, words: words), viewersLabel), DishTheme.success)
    }
}

package func tvResolvePlayCta(
    screen: PcScreenFact?,
    appId: String?,
    words: L10n = .app
) -> String {
    guard let screen, screen.linkState == .connected || screen.linkState == .unstable else {
        return words.playSection
    }
    if screen.state?.video.placement == .selfDevice {
        let activeAppId = screen.state?.app?.id
        if appId == nil || activeAppId == nil || activeAppId == appId {
            return words.returnToStreamAction
        }
    }
    if tvMultiStreamHasOtherViewers(screen) {
        return tvIsMultiStreamPc(screen) ? words.joinStreamAction : words.moveScreenHereAction
    }
    return words.playSection
}

package func tvCloseAppConfirmMessage(
    appName: String,
    screen: PcScreenFact?,
    words: L10n = .app
) -> String {
    let count = tvMultiStreamViewerCount(for: screen)
    if count > 1 {
        return words.closesAppForAllViewers(appName, count)
    }
    return words.closeAppConfirmBody
}

package func tvEffectiveWakePhase(pc: ConnectionFact, wakingPcIds: Set<String>) -> PcWakePhase {
    if pc.wakePhase != .idle {
        return pc.wakePhase
    }
    return wakingPcIds.contains(pc.id) ? .waking(stillWaiting: false) : .idle
}

package func tvResolvedLaneStatus(
    wakePhase: PcWakePhase,
    pcName: String,
    screen: PcScreenFact?,
    base: (text: String, color: Color, online: Bool),
    words: L10n
) -> (text: String, color: Color) {
    if !base.online {
        switch wakePhase {
        case let .waking(stillWaiting):
            return (stillWaiting ? words.stillWaitingForPc : words.wakingStatus, DishTheme.muted)
        case .timedOut:
            return (words.pcDidNotWake(pcName), DishTheme.error)
        case .idle:
            break
        }
    }
    let live = tvLaneLiveStatus(screen: screen, words: words)
    return (live?.text ?? base.text, live?.color ?? base.color)
}

package func tvResolveLaneHeaderAction(
    pc: ConnectionFact,
    screen: PcScreenFact?,
    moonlightRunning: Bool,
    hasMac: Bool,
    waking: Bool
) -> TVLaneHeaderAction? {
    let phase: PcWakePhase = pc.wakePhase != .idle ? pc.wakePhase : (waking ? .waking(stillWaiting: false) : .idle)
    return tvResolveLaneHeaderAction(
        pc: pc,
        screen: screen,
        moonlightRunning: moonlightRunning,
        hasMac: hasMac,
        wakePhase: phase
    )
}

package func tvResolveLaneHeaderAction(
    pc: ConnectionFact,
    screen: PcScreenFact?,
    moonlightRunning: Bool,
    hasMac: Bool,
    wakePhase: PcWakePhase
) -> TVLaneHeaderAction? {
    if case .needsPairing = pc.state {
        return .pair(pcId: pc.id)
    }
    if pc.record != .paired {
        return .pair(pcId: pc.id)
    }
    if case .offline = pc.state {
        switch wakePhase {
        case .waking: return .cancelWake(pcId: pc.id)
        case .timedOut: return .retryWake(pcId: pc.id)
        case .idle: return hasMac ? .wake(pcId: pc.id, waking: false) : .reconnect(pcId: pc.id)
        }
    }
    if case .connecting = pc.state, case .waking = wakePhase {
        return .cancelWake(pcId: pc.id)
    }
    let placement = screen?.state?.video.placement ?? .none
    let isV8 = tvIsMultiStreamPc(screen)
    if placement == .selfDevice {
        return isV8 ? .returnToStream(pcId: pc.id) : .stop(pcId: pc.id)
    }
    if case .cast = placement {
        return isV8 ? .stopCasting(pcId: pc.id) : .stop(pcId: pc.id)
    }
    if tvMultiStreamHasOtherViewers(screen) {
        return isV8 ? .joinStream(pcId: pc.id) : nil
    }
    if moonlightRunning {
        return .stop(pcId: pc.id)
    }
    return nil
}

package func tvMultiStreamJoinState(
    pcName: String,
    facts: MultiStreamFacts,
    words: L10n = .app
) -> TVMultiStreamJoinState {
    let attachId = facts.preferredAttachDisplayId ?? "primary"
    let canVirtual = facts.canCreateVirtualDisplay
    let conflict = tvResolveJoinConflict(facts.joinConflict, words: words)
    let physicalChoices = facts.unusedPhysicalDisplays.map { display in
        let dims = display.width > 0 && display.height > 0
            ? "\(display.width)×\(display.height) · \(display.refreshHz) Hz"
            : "\(display.refreshHz) Hz"
        return TVPhysicalDisplayChoice(
            id: display.id,
            title: display.name.isEmpty ? words.physicalMonitor : display.name,
            subtitle: words.unusedPhysicalMonitorSubtitle(dims)
        )
    }
    return TVMultiStreamJoinState(
        title: pcName.isEmpty ? words.multiStreamJoinTitle : "\(words.multiStreamJoinTitle) · \(pcName)",
        joinTitle: words.joinStreamAction,
        joinSubtitle: words.watchOrPlayTogetherSubtitle,
        joinDisplayId: attachId,
        unusedPhysicalDisplays: physicalChoices,
        startNewTitle: words.startNewScreenAction,
        startNewSubtitle: words.ownVirtualScreenSubtitle,
        startNewEnabled: canVirtual,
        startNewDisabledNote: tvSeparateScreenDisabledNote(facts: facts, canVirtual: canVirtual, words: words),
        sharedFocusNote: words.startNewScreenSharedFocusNote,
        takeOverTitle: facts.isAdmin ? words.takeOverScreenAction : nil,
        takeOverSubtitle: facts.isAdmin ? words.takeOverScreenSubtitle : nil,
        confirmTakeOverTitle: words.confirmTakeOverTitle,
        confirmTakeOverMessage: words.confirmTakeOverMessage,
        joinLiveScreenTitle: words.joinLiveScreenAction,
        conflictMessage: conflict.message,
        conflictFallbackDisplayId: conflict.fallbackDisplayId,
        cancelTitle: words.cancel
    )
}

private func tvResolveJoinConflict(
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

private func tvSeparateScreenDisabledNote(
    facts: MultiStreamFacts,
    canVirtual: Bool,
    words: L10n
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

/// What the join drawer can focus.
package enum TVMultiStreamJoinFocus: Hashable {
    case fallbackJoin
    case join
    case physical(String)
    case startNew
    case takeOver
    case cancel
}

/// Where focus lands when the join drawer opens: on the screen a refused
/// join can fall back to, else on Join stream.
package func tvMultiStreamJoinInitialFocus(facts: MultiStreamFacts) -> TVMultiStreamJoinFocus {
    facts.joinConflict?.fallbackAttachDisplayId != nil ? .fallbackJoin : .join
}

/// Locale-aware one-decimal millisecond formatter keeping `String(format:)` out of tvOS views (`V5`).
package func tvFormatTenths(_ value: Double, locale: Locale = .current) -> String {
    String(format: "%.1f", locale: locale, value)
}
