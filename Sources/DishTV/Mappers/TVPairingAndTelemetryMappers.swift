// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Pure `TVPairSheet` state separating Path B countdown from Path A wrong-PIN errors (`D-96`, `D-97`).
package struct TVPairSheetViewState: Equatable {
    package enum Kind: Equatable {
        case satellite(SatelliteState)
        case moonlight(MoonlightState)
        case ended
    }

    package struct SatelliteState: Equatable {
        package let title: String
        package let pcName: String
        package let address: String
        package let pathBTitle: String
        package let pathBCode: String
        package let pathBDescription: String
        package let pathBStatus: String
        package let pathBStatusColor: Color
        package let pathBWaiting: Bool
        package let pathBRetryTitle: String?
        package let pathAPrompt: String
        package let pathAHint: String
        package let pathAError: String?
        package let pathASubmitting: Bool
        package let pathAEnabled: Bool
        package let companionQrPayload: String
        package let deviceName: String
    }

    package struct MoonlightState: Equatable {
        package let title: String
        package let prompt: String
        package let pin: String
        package let waiting: Bool
        package let errorText: String?
        package let webUiUrl: URL?
        package let retryTitle: String?
    }

    package let kind: Kind
}

package func tvPairSheetViewState(
    pairing: OpenPairing?,
    moonlight: OpenMoonlightPairing?,
    serverId: String,
    deviceName: String,
    words: L10n = .app
) -> TVPairSheetViewState {
    if let moonlight, moonlight.host.id == serverId {
        return TVPairSheetViewState(kind: .moonlight(makeMoonlightPairState(moonlight, words: words)))
    }
    guard let pairing, pairing.server.id == serverId else {
        return TVPairSheetViewState(kind: .ended)
    }
    let name = pairing.server.name.isEmpty ? pairing.server.ip : pairing.server.name
    let attempt = pairing.attempt
    let remaining = tvRemainingCountdown(pairing.requestTimeoutMs - attempt.elapsedMs)
    let pathB = tvPathBStatus(attempt.phase, pcName: name, remaining: remaining, words: words)
    let pathAError = attempt.rejection.map { tvPinErrorText($0, pcName: name, rejections: attempt.rejections, words: words) }
    let payload = TVQRCodeGenerator.companionPairingPayload(
        hostName: name,
        address: pairing.server.ip,
        code: attempt.clientPin
    )
    return TVPairSheetViewState(kind: .satellite(TVPairSheetViewState.SatelliteState(
        title: words.pairWith(name),
        pcName: name,
        address: pairing.server.ip,
        pathBTitle: words.acceptOnYourPC,
        pathBCode: attempt.clientPin,
        pathBDescription: words.tvAcceptCodeOnPc(name),
        pathBStatus: pathB.text,
        pathBStatusColor: pathB.color,
        pathBWaiting: pathB.waiting,
        pathBRetryTitle: pathB.canRetry ? words.tryAgain : nil,
        pathAPrompt: words.enterThePinSatelliteShows,
        pathAHint: words.currentPinPath,
        pathAError: pathAError,
        pathASubmitting: attempt.submittingPin,
        pathAEnabled: !attempt.submittingPin && attempt.phase != .approved,
        companionQrPayload: payload,
        deviceName: deviceName.isEmpty ? words.appleTV : deviceName
    )))
}

/// Formats the 10-foot `Off | Compact | Full` Telemetry HUD lines (`D-96`, `D-101`, `D-105` 14-field Full HUD).
package func tvTelemetryLines(
    mode: TelemetryHudMode,
    stats: ScreenStreamStats,
    snapshot: ScreenTelemetrySnapshot? = nil,
    audioHealth: AudioHealthMetrics? = nil,
    audioState: TelemetryAudioState,
    locale: Locale = .current,
    words: L10n = .app
) -> [String] {
    guard mode.isVisible, stats.hasPicture, stats.width > 0, stats.height > 0 else { return [] }
    let summary = tvTelemetryHeadlineParts(stats: stats, snapshot: snapshot, locale: locale, words: words)
    if mode == .compact {
        let line1 = [summary.res, summary.fps, summary.codec, stats.hdr10 ? words.hdr10 : nil]
            .compactMap(\.self)
            .joined(separator: lineSeparator)
        let line2 = [stats.latencyMs.map(words.latency), summary.mbps, summary.loss]
            .compactMap(\.self)
            .joined(separator: lineSeparator)
        return [line1, line2].filter { !$0.isEmpty }
    }
    let header = [summary.res, summary.fps, summary.codec, summary.dr].compactMap(\.self).joined(separator: lineSeparator)
    return [header] + tvFullTelemetryBody(
        stats: stats,
        snapshot: snapshot,
        audioHealth: audioHealth,
        audioState: audioState,
        mbps: summary.mbps,
        loss: summary.loss,
        locale: locale,
        words: words
    )
}

private struct TVTelemetryHeadline {
    let res: String
    let fps: String
    let codec: String?
    let dr: String
    let mbps: String?
    let loss: String
}

private func tvTelemetryHeadlineParts(
    stats: ScreenStreamStats,
    snapshot: ScreenTelemetrySnapshot?,
    locale: Locale,
    words: L10n
) -> TVTelemetryHeadline {
    let mbps = stats.bitsPerSecond > 0
        ? words.telemetryMbps(String(format: "%.1f", locale: locale, Double(stats.bitsPerSecond) / 1_000_000.0))
        : nil
    return TVTelemetryHeadline(
        res: "\(stats.width)×\(stats.height)",
        fps: words.framesPerSecond(stats.fps),
        codec: (stats.codec ?? snapshot?.codec)?.uppercased(),
        dr: (stats.hdr10 || snapshot?.hdrActive == true) ? words.hdr10 : words.sdr,
        mbps: mbps,
        loss: words.telemetryLossPercent(String(format: "%.1f", locale: locale, max(0, stats.lossPercent)))
    )
}

private func tvFullTelemetryBody(
    stats: ScreenStreamStats,
    snapshot: ScreenTelemetrySnapshot?,
    audioHealth: AudioHealthMetrics?,
    audioState: TelemetryAudioState,
    mbps: String?,
    loss: String,
    locale: Locale,
    words: L10n
) -> [String] {
    guard let snap = snapshot else {
        return tvLegacyTelemetryLines(stats: stats, mbps: mbps, loss: loss, audioState: audioState, words: words)
    }
    var lines: [String] = []
    let rate = [mbps, loss, stats.latencyMs.map(words.latency)].compactMap(\.self).joined(separator: lineSeparator)
    if !rate.isEmpty {
        lines.append(rate)
    }
    lines.append(contentsOf: tvFullStageLines(
        stats: stats,
        snap: snap,
        audioHealth: audioHealth,
        audioState: audioState,
        locale: locale,
        words: words
    ))
    return lines
}

private func tvLegacyTelemetryLines(
    stats: ScreenStreamStats,
    mbps: String?,
    loss: String,
    audioState: TelemetryAudioState,
    words: L10n
) -> [String] {
    var out: [String] = []
    let latency = [
        stats.latencyMs.map(words.latency),
        stats.rttMs.map(words.telemetryRtt),
        stats.decodeMs.map(words.telemetryDecode)
    ].compactMap(\.self).joined(separator: lineSeparator)
    if !latency.isEmpty {
        out.append(latency)
    }
    let rateAudio = [mbps, loss, tvAudioLabel(audioState, words: words)]
        .compactMap(\.self)
        .joined(separator: lineSeparator)
    if !rateAudio.isEmpty {
        out.append(rateAudio)
    }
    return out
}

private func tvFullStageLines(
    stats: ScreenStreamStats,
    snap: ScreenTelemetrySnapshot,
    audioHealth: AudioHealthMetrics?,
    audioState: TelemetryAudioState,
    locale: Locale,
    words: L10n
) -> [String] {
    let hostLine = tvHostStageLine(snap, locale: locale, words: words)
    let netLine = tvNetClientStageLine(stats: stats, snap: snap, locale: locale, words: words)
    let tailLine = tvStrategyAudioStageLine(snap: snap, audioHealth: audioHealth, audioState: audioState, words: words)
    return [hostLine, netLine, tailLine].filter { !$0.isEmpty }
}

private func tvHostStageLine(_ snap: ScreenTelemetrySnapshot, locale: Locale, words: L10n) -> String {
    var parts: [String] = []
    if snap.captureUs > 0 {
        parts.append(words.telemetryCaptureMs(String(format: "%.1f", locale: locale, Double(snap.captureUs) / 1000.0)))
    }
    if snap.encodeUs > 0 {
        let enc = words.telemetryEncodeMs(String(format: "%.1f", locale: locale, Double(snap.encodeUs) / 1000.0))
        parts.append(snap.encoderName.map { "\(enc) (\($0))" } ?? (snap.softwareEncoder ? "\(enc) (SW)" : enc))
    }
    if snap.hostQueueUs > 0 {
        parts.append(words.telemetryQueueMs(String(format: "%.1f", locale: locale, Double(snap.hostQueueUs) / 1000.0)))
    }
    return parts.joined(separator: lineSeparator)
}

private func tvNetClientStageLine(
    stats: ScreenStreamStats,
    snap: ScreenTelemetrySnapshot,
    locale: Locale,
    words: L10n
) -> String {
    var parts: [String] = []
    if let rtt = stats.rttMs {
        parts.append(words.telemetryRtt(rtt))
    }
    if snap.jitterUs > 0 {
        parts.append(words.telemetryJitterMs(String(format: "%.1f", locale: locale, snap.jitterMs)))
    }
    if let dec = stats.decodeMs {
        parts.append(words.telemetryDecode(dec))
    }
    if snap.clientPresentUs > 0 {
        parts.append(words.telemetryPresentMs(String(format: "%.1f", locale: locale, Double(snap.clientPresentUs) / 1000.0)))
    }
    if snap.framesDropped > 0 {
        parts.append(words.telemetryDroppedCount(snap.framesDropped))
    }
    return parts.joined(separator: lineSeparator)
}

private func tvStrategyAudioStageLine(
    snap: ScreenTelemetrySnapshot,
    audioHealth: AudioHealthMetrics?,
    audioState: TelemetryAudioState,
    words: L10n
) -> String {
    var tail: [String] = []
    if snap.strategyActive == "virtual_driver_encode" || snap.strategyActive == "virtual_capture" {
        tail.append(snap.virtualRefreshHz > 0 ? "\(words.virtualDisplay) \(words.hertz(snap.virtualRefreshHz))" : words.virtualDisplay)
    } else if snap.strategyActive == "physical_mirror" {
        tail.append(words.physicalMonitor)
    }
    if snap.soundStrategyActive == "virtual_sink" {
        tail.append(words.virtualSound)
    } else if snap.soundStrategyActive == "loopback_shared" {
        tail.append(words.sharedSpeakers)
    }
    let ch = audioHealth?.channels ?? 2
    let layout = ch == 8 ? "7.1" : (ch == 6 ? "5.1" : "2.0")
    tail.append("\(tvAudioLabel(audioState, words: words)) · \(layout)")
    return tail.joined(separator: lineSeparator)
}

private func tvAudioLabel(_ state: TelemetryAudioState, words: L10n) -> String {
    switch state {
    case .soundOn: words.soundOn
    case .soundOff: words.soundOff
    case .soundElsewhere: words.soundElsewhere
    case .noSound: words.noSound
    }
}

/// Formats a `StreamDiagnosticFix` into human-readable message + single-click fix title.
package func tvDiagnosticFixCopy(
    _ fix: StreamDiagnosticFix,
    locale: Locale = .current,
    words: L10n = .app
) -> (message: String, actionTitle: String) {
    switch fix {
    case let .udpPortBlocked(port):
        (words.diagnosticUdpBlocked(port), words.tryAgain)
    case .headlessDisplayOff:
        (words.diagnosticDisplayOff, words.enableVirtualDisplayAction)
    case let .sustainedPacketLoss(loss):
        (words.diagnosticHighLoss(String(format: "%.1f", locale: locale, loss)), words.lowerBitrateAction)
    case let .decoderFallbackToH264(codec):
        (words.diagnosticDecoderFailed(codec), words.switchToH264Action)
    }
}

/// Formats `remainingMs` into `m:ss` (rounded up, matching `D-96`).
package func tvRemainingCountdown(_ milliseconds: Int) -> String {
    let seconds = (max(milliseconds, 0) + 999) / 1000
    let secs = String(format: "%02d", locale: ProtocolConstants.posixLocale, seconds % 60)
    return "\(seconds / 60):\(secs)"
}

private func makeMoonlightPairState(_ pairing: OpenMoonlightPairing, words: L10n) -> TVPairSheetViewState.MoonlightState {
    let name = pairing.host.name.isEmpty ? pairing.host.address : pairing.host.name
    let vendor = pairing.host.vendorKind
    let pin = pairing.pin ?? ""
    let prompt: String = if !pin.isEmpty {
        if vendor == .gamestream {
            words.typePinInto(pin, name)
        } else {
            words.typePinInVendor(pin, vendor.displayName)
        }
    } else {
        words.connecting
    }
    let errorText: String? = pairing.failure.map { _ in words.couldNotReach(name) }
    return TVPairSheetViewState.MoonlightState(
        title: words.pairWithHost(name),
        prompt: prompt,
        pin: pin,
        waiting: pairing.inFlight && errorText == nil,
        errorText: errorText,
        webUiUrl: MoonlightVendorClassifier.webUiUrl(for: pairing.host.address, kind: vendor),
        retryTitle: errorText != nil ? words.tryAgain : (pin.isEmpty ? nil : words.moonlightNewCode)
    )
}

private func tvPathBStatus(
    _ phase: ReversePairingPhase,
    pcName: String,
    remaining: String,
    words: L10n
) -> (text: String, color: Color, waiting: Bool, canRetry: Bool) {
    switch phase {
    case .idle, .awaiting:
        (words.waitingWithTimeLeft(remaining), DishTheme.muted, true, false)
    case .approved:
        (words.approvedConnecting, DishTheme.success, true, false)
    case .declined:
        (words.operatorDeclined, DishTheme.error, false, true)
    case .timedOut:
        (words.codeExpired, DishTheme.muted, false, true)
    case .pairingWindowClosed:
        (words.pairingWindowClosed(pcName), DishTheme.error, false, true)
    case let .rateLimited(seconds):
        (
            seconds > 0 ? words.pairingRateLimitedWait(pcName, seconds) : words.pairingRateLimitedMoment(pcName),
            DishTheme.error,
            false,
            true
        )
    case .identityChanged:
        (words.identityChanged, DishTheme.error, false, false)
    case .versionMismatch:
        (words.differentSatelliteVersion(pcName), DishTheme.error, false, false)
    }
}

private func tvPinErrorText(_ rejection: PinRejection, pcName: String, rejections: Int, words: L10n) -> String {
    let base: String = switch rejection {
    case .wrongPin: words.pinNotAccepted(pcName)
    case let .pinBurned(retryAfterSec):
        retryAfterSec.map { words.pinBurnedRetryWait($0) } ?? words.codeChangesOnRefresh
    case .pending: words.notApprovedYet(pcName)
    case .versionMismatch: words.differentSatelliteVersion(pcName)
    case .unreachable: words.couldNotReach(pcName)
    case .identityChanged: words.identityChanged
    }
    return rejections >= 3 ? paragraph(base, words.codeChangesOnRefresh) : base
}
