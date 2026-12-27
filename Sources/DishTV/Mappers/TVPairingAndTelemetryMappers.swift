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
    return TVPairSheetViewState(kind: .satellite(.init(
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

/// Formats the 10-foot `Off | Compact | Full` Telemetry HUD lines (`D-96`, `D-101`).
package func tvTelemetryLines(
    mode: TelemetryHudMode,
    stats: ScreenStreamStats,
    audioState: TelemetryAudioState,
    locale: Locale = .current,
    words: L10n = .app
) -> [String] {
    guard mode.isVisible, stats.hasPicture, stats.width > 0, stats.height > 0 else { return [] }
    let res = "\(stats.width)×\(stats.height)"
    let fps = words.framesPerSecond(stats.fps)
    let codec = stats.codec?.uppercased()
    let hdr = stats.hdr10 ? words.hdr10 : nil
    let mbps = stats.bitsPerSecond > 0
        ? words.telemetryMbps(String(format: "%.1f", locale: locale, Double(stats.bitsPerSecond) / 1_000_000.0))
        : nil
    let loss = words.telemetryLossPercent(String(format: "%.1f", locale: locale, max(0, stats.lossPercent)))

    if mode == .compact {
        let line1 = [res, fps, codec, hdr].compactMap(\.self).joined(separator: lineSeparator)
        let line2 = [stats.latencyMs.map(words.latency), mbps, loss].compactMap(\.self).joined(separator: lineSeparator)
        return [line1, line2].filter { !$0.isEmpty }
    }
    var lines: [String] = [[res, fps, codec, hdr].compactMap(\.self).joined(separator: lineSeparator)]
    let latency = [
        stats.latencyMs.map(words.latency),
        stats.rttMs.map(words.telemetryRtt),
        stats.decodeMs.map(words.telemetryDecode)
    ].compactMap(\.self).joined(separator: lineSeparator)
    if !latency.isEmpty {
        lines.append(latency)
    }
    let audioText: String = switch audioState {
    case .soundOn: words.soundOn
    case .soundOff: words.soundOff
    case .soundElsewhere: words.soundElsewhere
    case .noSound: words.noSound
    }
    lines.append([mbps, loss, audioText].compactMap(\.self).joined(separator: lineSeparator))
    return lines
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
    case .identityChanged:
        (words.identityChanged, DishTheme.error, false, false)
    case .versionMismatch:
        (words.differentSatelliteVersion(pcName), DishTheme.error, false, false)
    }
}

private func tvPinErrorText(_ rejection: PinRejection, pcName: String, rejections: Int, words: L10n) -> String {
    let base: String = switch rejection {
    case .wrongPin: words.pinNotAccepted(pcName)
    case .pending: words.notApprovedYet(pcName)
    case .versionMismatch: words.differentSatelliteVersion(pcName)
    case .unreachable: words.couldNotReach(pcName)
    case .identityChanged: words.identityChanged
    }
    return rejections >= 3 ? paragraph(base, words.codeChangesOnRefresh) : base
}
