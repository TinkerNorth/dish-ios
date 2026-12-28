// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import Foundation

/// D-96 / D-105 opt-in Live Telemetry HUD (2 Hz tabular mono, top-left, non-interactive).
struct TelemetryHudState: Equatable {
    let lines: [String]

    var primaryLine: String {
        lines.first ?? ""
    }

    var secondaryLines: [String] {
        Array(lines.dropFirst())
    }
}

/// Formats the D-105 Live Telemetry HUD (2 lines in Compact; full 14-field
/// breakdown in Full across iPhone, iPad, and landscape) from 2 Hz stream telemetry.
func telemetryHudState(
    stats: ScreenStreamStats,
    snapshot: ScreenTelemetrySnapshot? = nil,
    audioHealth: AudioHealthMetrics? = nil,
    audioFacts: AudioStreamFacts? = nil,
    audioState: TelemetryAudioState,
    condensed: Bool = false,
    locale: Locale = .current,
    words: L10n = .app
) -> TelemetryHudState? {
    guard stats.hasPicture, stats.width > 0, stats.height > 0 else { return nil }
    let resFps = ["\(stats.width)×\(stats.height)", words.framesPerSecond(stats.fps)].joined(separator: lineSeparator)
    let codec = telemetryCodecText(stats.codec ?? snapshot?.codec.uppercased())
    let dr = (stats.hdr10 || snapshot?.hdrActive == true) ? words.hdr10 : words.sdr
    let bitrateText = stats.bitsPerSecond > 0
        ? words.telemetryMbps(telemetryDecimal(Double(stats.bitsPerSecond) / 1_000_000.0, locale: locale))
        : nil
    let lossText = words.telemetryLossPercent(telemetryDecimal(stats.lossPercent, locale: locale))

    if condensed {
        let line1 = [resFps, codec, stats.hdr10 ? words.hdr10 : nil].compactMap(\.self).joined(separator: lineSeparator)
        let line2 = [stats.latencyMs.map(words.latency), bitrateText, lossText].compactMap(\.self).joined(separator: lineSeparator)
        return TelemetryHudState(lines: [line1, line2])
    }

    if let snap = snapshot {
        var lines = [[resFps, codec, dr].compactMap(\.self).joined(separator: lineSeparator)]
        let rateLine = [bitrateText, lossText, stats.latencyMs.map(words.latency)].compactMap(\.self).joined(separator: lineSeparator)
        if !rateLine.isEmpty {
            lines.append(rateLine)
        }
        lines.append(contentsOf: telemetryFullStageLines(
            stats: stats,
            snap: snap,
            audioHealth: audioHealth,
            audioFacts: audioFacts,
            audioState: audioState,
            locale: locale,
            words: words
        ))
        return TelemetryHudState(lines: lines)
    }

    return TelemetryHudState(lines: telemetryLegacyFullLines(
        resFps: resFps,
        codec: codec,
        bitrateText: bitrateText,
        lossText: lossText,
        stats: stats,
        audioState: audioState,
        words: words
    ))
}

private func telemetryLegacyFullLines(
    resFps: String,
    codec: String?,
    bitrateText: String?,
    lossText: String,
    stats: ScreenStreamStats,
    audioState: TelemetryAudioState,
    words: L10n
) -> [String] {
    var lines = [resFps]
    let codecLine = [codec, telemetryRawOrMappedStrategy(stats.captureStrategy, words: words)]
        .compactMap(\.self)
        .joined(separator: lineSeparator)
    if !codecLine.isEmpty {
        lines.append(codecLine)
    }
    let latency = telemetryLatencyParts(stats, words: words)
    if !latency.isEmpty {
        lines.append(latency.joined(separator: lineSeparator))
    }
    let rateAudio = [bitrateText, lossText, telemetryAudioText(audioState, words: words)]
        .compactMap(\.self)
        .joined(separator: lineSeparator)
    if !rateAudio.isEmpty {
        lines.append(rateAudio)
    }
    return lines
}

private func telemetryRawOrMappedStrategy(_ strategy: String?, words: L10n) -> String? {
    guard let strategy, !strategy.isEmpty else { return nil }
    switch strategy.lowercased() {
    case "virtual_driver_encode", "virtual_capture": return words.virtualDisplay
    case "physical_mirror": return words.physicalMonitor
    default: return strategy
    }
}

private func telemetryFullStageLines(
    stats: ScreenStreamStats,
    snap: ScreenTelemetrySnapshot,
    audioHealth: AudioHealthMetrics?,
    audioFacts: AudioStreamFacts?,
    audioState: TelemetryAudioState,
    locale: Locale,
    words: L10n
) -> [String] {
    var out: [String] = []
    let hostLine = telemetryHostStageLine(snap, locale: locale, words: words)
    if !hostLine.isEmpty {
        out.append(hostLine)
    }
    let netLine = telemetryNetClientLine(stats: stats, snapshot: snap, locale: locale, words: words)
    if !netLine.isEmpty {
        out.append(netLine)
    }
    let strategyLine = telemetryStrategyAndAudioLine(
        snapshot: snap,
        stats: stats,
        audioHealth: audioHealth,
        audioFacts: audioFacts,
        audioState: audioState,
        words: words
    )
    if !strategyLine.isEmpty {
        out.append(strategyLine)
    }
    return out
}

private func telemetryHostStageLine(_ snap: ScreenTelemetrySnapshot, locale: Locale, words: L10n) -> String {
    var parts: [String] = []
    if snap.captureUs > 0 {
        parts.append(words.telemetryCaptureMs(telemetryDecimal(Double(snap.captureUs) / 1000.0, locale: locale)))
    }
    if snap.encodeUs > 0 {
        let encVal = words.telemetryEncodeMs(telemetryDecimal(Double(snap.encodeUs) / 1000.0, locale: locale))
        if let name = snap.encoderName, !name.isEmpty {
            parts.append("\(encVal) (\(name))")
        } else if snap.softwareEncoder {
            parts.append("\(encVal) (SW)")
        } else {
            parts.append(encVal)
        }
    }
    if snap.hostQueueUs > 0 {
        parts.append(words.telemetryQueueMs(telemetryDecimal(Double(snap.hostQueueUs) / 1000.0, locale: locale)))
    }
    return parts.joined(separator: lineSeparator)
}

private func telemetryNetClientLine(
    stats: ScreenStreamStats,
    snapshot: ScreenTelemetrySnapshot,
    locale: Locale,
    words: L10n
) -> String {
    var parts: [String] = []
    if let rtt = stats.rttMs {
        parts.append(words.telemetryRtt(rtt))
    } else if snapshot.networkRttUs > 0 {
        parts.append(words.telemetryRtt(Int(snapshot.rttMs.rounded())))
    }
    if snapshot.jitterUs > 0 {
        parts.append(words.telemetryJitterMs(telemetryDecimal(snapshot.jitterMs, locale: locale)))
    }
    if let dec = stats.decodeMs {
        parts.append(words.telemetryDecode(dec))
    } else if snapshot.clientDecodeUs > 0 {
        parts.append(words.telemetryDecode(Int((Double(snapshot.clientDecodeUs) / 1000.0).rounded())))
    }
    if snapshot.clientPresentUs > 0 {
        parts.append(words.telemetryPresentMs(telemetryDecimal(Double(snapshot.clientPresentUs) / 1000.0, locale: locale)))
    }
    if snapshot.framesDropped > 0 {
        parts.append(words.telemetryDroppedCount(snapshot.framesDropped))
    }
    return parts.joined(separator: lineSeparator)
}

private func telemetryStrategyAndAudioLine(
    snapshot: ScreenTelemetrySnapshot,
    stats: ScreenStreamStats,
    audioHealth: AudioHealthMetrics?,
    audioFacts: AudioStreamFacts?,
    audioState: TelemetryAudioState,
    words: L10n
) -> String {
    var parts: [String] = []
    let dispRaw = snapshot.strategyActive.isEmpty ? (stats.captureStrategy ?? "") : snapshot.strategyActive
    if let disp = telemetryStrategyText(dispRaw, words: words) {
        parts.append(snapshot.virtualRefreshHz > 0 ? "\(disp) \(words.hertz(snapshot.virtualRefreshHz))" : disp)
    }
    if snapshot.soundStrategyActive == "virtual_sink" {
        parts.append(words.virtualSound)
    } else if snapshot.soundStrategyActive == "loopback_shared" {
        parts.append(words.sharedSpeakers)
    }
    let ch = max(audioFacts?.channels ?? 2, audioHealth?.channels ?? 2)
    let layout = audioChannelLayoutText(ch)
    if let kbps = audioFacts?.bitrateKbps, kbps > 0 {
        parts.append("\(words.telemetryOpusKbps(kbps)) \(layout)")
    } else {
        parts.append(telemetryAudioText(audioState, words: words))
    }
    return parts.joined(separator: lineSeparator)
}

private func telemetryCodecText(_ codec: String?) -> String? {
    guard let codec, !codec.isEmpty else { return nil }
    return codec
}

private func telemetryStrategyText(_ strategy: String?, words: L10n) -> String? {
    switch strategy?.lowercased() {
    case "virtual", "virtual_driver_encode", "virtual_capture": words.virtualDisplay
    case "mirror", "physical_mirror": words.physicalMonitor
    default: nil
    }
}

private func telemetryLatencyParts(_ stats: ScreenStreamStats, words: L10n) -> [String] {
    var parts: [String] = []
    if let e2e = stats.latencyMs {
        parts.append(words.latency(e2e))
    }
    if let rtt = stats.rttMs {
        parts.append(words.telemetryRtt(rtt))
    }
    if let dec = stats.decodeMs {
        parts.append(words.telemetryDecode(dec))
    }
    return parts
}

private func telemetryAudioText(_ state: TelemetryAudioState, words: L10n) -> String {
    switch state {
    case .soundOn: words.soundOn
    case .soundOff: words.soundOff
    case .soundElsewhere: words.soundElsewhere
    case .noSound: words.noSound
    }
}

private func telemetryDecimal(_ value: Double, locale: Locale) -> String {
    String(format: "%.1f", locale: locale, max(0, value))
}
