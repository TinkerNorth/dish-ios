// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// Shared D-103 display capability summary & knob formatting helpers used across
/// both iOS/iPadOS (`Dish`) and Apple TV (`DishTV`).
package enum StreamSettingsFormatting {

    /// Formats live resolved display capability for `Auto (...)` summaries,
    /// e.g. `"Auto (2796×1290 · 120 Hz · HDR10)"` or `"Auto (1920×1080 · 60 Hz · SDR)"`.
    package static func resolvedAutoSummary(display: ScreenDisplayMetrics, words: L10n = .app) -> String {
        let dims = "\(display.widthPx)×\(display.heightPx)"
        let hz = words.hertz(display.maxFps)
        let dynamicRange = display.supportsHdr10Display ? words.hdr10 : words.sdr
        let inner = [dims, hz, dynamicRange].joined(separator: lineSeparator)
        return words.autoWithResolved(inner)
    }

    package static func resolutionLabel(_ preset: StreamResolutionPreset, words: L10n = .app) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .p720: "720p"
        case .p1080: "1080p"
        case .p1440: "1440p"
        case .p4k: "4K"
        case .native: words.nativeResolution
        }
    }

    package static func frameRateLabel(_ preset: StreamFrameRatePreset, words: L10n = .app) -> String {
        guard let fps = preset.fps else { return words.moonlightAuto }
        return words.hertz(fps)
    }

    package static func hdrLabel(_ preset: StreamHdrPreset, words: L10n = .app) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .on: words.onHdr10
        case .off: words.offSdr
        }
    }

    package static func bitrateLabel(_ preset: StreamBitratePreset, explicitMbps: Int? = nil, words: L10n = .app) -> String {
        if let explicitMbps {
            if StreamBitratePreset.isSavedLegacyMbps(explicitMbps) {
                return words.bitrateSavedLabel(explicitMbps)
            }
            return words.telemetryMbps(String(explicitMbps))
        }
        guard let mbps = preset.mbps else { return words.moonlightAuto }
        return words.telemetryMbps(String(mbps))
    }

    package static func bitrateExplanation(
        preset: StreamBitratePreset,
        explicitMbps: Int? = nil,
        isSatellite: Bool = true,
        autoRange: SatelliteAutoBitrateRange? = nil,
        words: L10n = .app
    ) -> String {
        if let explicitMbps, StreamBitratePreset.isSavedLegacyMbps(explicitMbps) {
            return words.bitrateSavedLabel(explicitMbps)
        }
        switch preset {
        case .auto:
            if isSatellite, let range = autoRange {
                return paragraph(
                    words.bitrateTierAutoExplanation,
                    words.bitrateAutoEstimate(range.startMbps, range.floorMbps, range.ceilingMbps)
                )
            }
            return words.bitrateTierAutoExplanation
        case .mbps5: return words.bitrateTier5Explanation
        case .mbps10: return words.bitrateTier10Explanation
        case .mbps20: return words.bitrateTier20Explanation
        case .mbps35: return words.bitrateTier35Explanation
        case .mbps50: return words.bitrateTier50Explanation
        case .mbps80: return words.bitrateTier80Explanation
        case .mbps100: return words.bitrateTier100Explanation
        case .mbps150: return words.bitrateTier150Explanation
        case .mbps200: return words.bitrateTier200Explanation
        case .mbps250: return words.bitrateTier250Explanation
        }
    }

    package struct BitrateGuideRow: Equatable, Identifiable, Sendable {
        package let preset: StreamBitratePreset
        package let label: String
        package let detail: String

        package var id: StreamBitratePreset {
            preset
        }
    }

    package static func bitrateGuideTiers(words: L10n = .app) -> [BitrateGuideRow] {
        StreamBitratePreset.allCases.map { preset in
            BitrateGuideRow(
                preset: preset,
                label: bitrateLabel(preset, words: words),
                detail: bitrateExplanation(preset: preset, words: words)
            )
        }
    }

    package static func soundStrategyLabel(_ preset: StreamSoundStrategyPreset, words: L10n = .app) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .virtualSink: words.virtualSound
        case .loopbackShared: words.sharedSpeakers
        }
    }

    package static func pacingLabel(_ mode: StreamPacingMode, words: L10n = .app) -> String {
        switch mode {
        case .lowestLatency: words.lowestLatency
        case .balanced: words.balanced
        case .smooth: words.smooth
        }
    }

    package static func codecLabel(_ preset: StreamCodecPreset, words: L10n = .app) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .av1: "AV1"
        case .hevc: "HEVC"
        case .h264: "H.264"
        case .pyrowave: "PyroWave"
        }
    }

    package static func colorLabel(_ preset: StreamColorPreset) -> String {
        switch preset {
        case .yuv420: "4:2:0"
        case .yuv444: "4:4:4"
        }
    }

    package static func audioLabel(_ preset: StreamAudioPreset, words: L10n = .app) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .stereo: words.audioStereo
        case .surround51: words.audioSurround51
        case .surround71: words.audioSurround71
        case .mute: words.muteAction
        }
    }

    package static func displayStrategyLabel(_ preset: StreamDisplayStrategyPreset, words: L10n = .app) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .virtual: words.virtualDisplay
        case .physical: words.physicalMonitor
        }
    }

    package static func sessionModeLabel(_ preset: StreamSessionModePreset, words: L10n = .app) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .game: words.gameOption
        case .desktop: words.desktopApp
        }
    }

    package static func valueLabel(
        for knob: StreamSettingKnob,
        in settings: StreamQuickSettings,
        words: L10n = .app
    ) -> String {
        switch knob {
        case .resolution: resolutionLabel(settings.resolution, words: words)
        case .frameRate: frameRateLabel(settings.frameRate, words: words)
        case .hdr: hdrLabel(settings.hdr, words: words)
        case .bitrate: bitrateLabel(settings.bitrate, explicitMbps: settings.bitrateMbps, words: words)
        case .pacingMode: pacingLabel(settings.pacingMode, words: words)
        case .codec: codecLabel(settings.codec, words: words)
        case .color: colorLabel(settings.color)
        case .audio: audioLabel(settings.audio, words: words)
        case .soundStrategy: soundStrategyLabel(settings.soundStrategy, words: words)
        case .displayStrategy: displayStrategyLabel(settings.displayStrategy, words: words)
        case .sessionMode: sessionModeLabel(settings.sessionMode, words: words)
        }
    }
}

/// Shared D-104 library metadata formatting, deterministic sorting, filtering,
/// aspect-ratio separation, and fallback monogram helpers.
package enum GameLibraryFormatting {

    /// True when `app` belongs in the pinned `16:9` widescreen top row
    /// (`Desktop`, `Steam Big Picture`, `Playnite`, or other full-screen launchers).
    package static func isWidescreenLauncher(_ app: ScreenAppDto) -> Bool {
        app.id == ScreenDecisions.desktopAppId
            || app.kind == "desktop"
            || app.kind == "steamBigPicture"
            || app.kind == "playnite"
            || app.kind == "launcher"
    }

    /// Human-readable store / launcher source label.
    package static func sourceDisplayName(_ rawSource: String?, words: L10n = .app) -> String? {
        guard let raw = rawSource?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        switch raw.lowercased() {
        case "system": return nil
        case "steam", "steam_store", "steam_shortcuts": return "Steam"
        case "playnite": return "Playnite"
        case "heroic": return "Heroic"
        case "lutris": return "Lutris"
        case "epic", "epic_native": return "Epic"
        case "gog", "gog_galaxy": return "GOG"
        case "xbox", "xbox_gdk": return "Xbox"
        case "moonlight": return words.moonlight
        case "custom": return words.customBadge
        default: return raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    /// Collects distinct non-system launcher source identifiers present on a PC.
    package static func distinctSources(in apps: [ScreenAppDto]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for app in apps where !app.hidden {
            guard let source = app.source?.lowercased(), !source.isEmpty, source != "system" else { continue }
            if seen.insert(source).inserted {
                out.append(source)
            }
        }
        return out.sorted()
    }

    /// Filters and sorts library apps deterministically (`D-104`:
    /// default = `Running -> Recently played -> Most played -> Name (A to Z)`).
    package static func filterAndSort(
        _ apps: [ScreenAppDto],
        searchQuery: String,
        filter: LibraryFilterKind,
        sort: LibrarySortOrder,
        customAppIds: Set<String>
    ) -> [ScreenAppDto] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = apps.filter { app in
            guard !app.hidden else { return false }
            if !query.isEmpty {
                let matchesName = app.name.lowercased().contains(query)
                let matchesGenre = app.genres.contains { $0.lowercased().contains(query) }
                let matchesSource = (app.source ?? "").lowercased().contains(query)
                if !matchesName, !matchesGenre, !matchesSource {
                    return false
                }
            }
            return matchesFilter(app, filter: filter, customAppIds: customAppIds)
        }
        return filtered.sorted { compareApps($0, $1, order: sort) }
    }

    private static func matchesFilter(
        _ app: ScreenAppDto,
        filter: LibraryFilterKind,
        customAppIds: Set<String>
    ) -> Bool {
        switch filter {
        case .all:
            true
        case .installed:
            app.installed
        case .running:
            app.running && app.id != ScreenDecisions.desktopAppId
        case .customSettings:
            customAppIds.contains(app.id)
        case let .source(wanted):
            (app.source ?? "").caseInsensitiveCompare(wanted) == .orderedSame
        }
    }

    private static func compareApps(_ lhs: ScreenAppDto, _ rhs: ScreenAppDto, order: LibrarySortOrder) -> Bool {
        switch order {
        case .recommended:
            let lRunning = lhs.running && lhs.id != ScreenDecisions.desktopAppId
            let rRunning = rhs.running && rhs.id != ScreenDecisions.desktopAppId
            if lRunning != rRunning {
                return lRunning
            }
            let lPlayed = lhs.lastPlayed ?? 0
            let rPlayed = rhs.lastPlayed ?? 0
            if lPlayed != rPlayed {
                return lPlayed > rPlayed
            }
            let lMinutes = lhs.playtimeMinutes ?? 0
            let rMinutes = rhs.playtimeMinutes ?? 0
            if lMinutes != rMinutes {
                return lMinutes > rMinutes
            }
            return compareByName(lhs, rhs)
        case .recentlyPlayed:
            let lPlayed = lhs.lastPlayed ?? 0
            let rPlayed = rhs.lastPlayed ?? 0
            if lPlayed != rPlayed {
                return lPlayed > rPlayed
            }
            return compareByName(lhs, rhs)
        case .mostPlayed:
            let lMinutes = lhs.playtimeMinutes ?? 0
            let rMinutes = rhs.playtimeMinutes ?? 0
            if lMinutes != rMinutes {
                return lMinutes > rMinutes
            }
            return compareByName(lhs, rhs)
        case .nameAscending:
            return compareByName(lhs, rhs)
        }
    }

    private static func compareByName(_ lhs: ScreenAppDto, _ rhs: ScreenAppDto) -> Bool {
        let lKey = (lhs.sortTitle ?? lhs.name).lowercased()
        let rKey = (rhs.sortTitle ?? rhs.name).lowercased()
        if lKey != rKey {
            return lKey < rKey
        }
        return lhs.id < rhs.id
    }

    /// Formats playtime minutes into calm localized hours/minutes copy.
    package static func formattedPlaytime(minutes: Int?, words: L10n = .app) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        if minutes >= 60 {
            let hours = minutes / 60
            return words.hoursCount(hours)
        }
        return words.minutes(minutes)
    }

    /// Formats install size in bytes using `ByteCountFormatter`.
    package static func formattedDiskSize(bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: bytes)
    }

    /// Formats last-played Unix timestamp cleanly via `RelativeDateTimeFormatter`.
    package static func formattedLastPlayed(epochSeconds: Double?, now: Date = Date()) -> String? {
        guard let epochSeconds, epochSeconds > 0 else { return nil }
        let date = Date(timeIntervalSince1970: epochSeconds)
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

/// Deterministic 1-2 character uppercase monogram for fallback box-art tiles (`D-104`).
package func artworkMonogram(for title: String) -> String {
    DishFallbackArtHash.monogram(for: title)
}
