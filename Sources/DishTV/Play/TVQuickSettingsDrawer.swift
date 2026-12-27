// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishSharedUI
import SwiftUI

/// Trailing `380 pt` (`DishLayout.tvDrawerWidth`) slide-over Stream Quick Settings
/// drawer over live video (`D-97`, `D-101`): all 6 Auto-default controls
/// (`Resolution`, `Frame rate`, `Bitrate`, `Codec`, `HDR`, `Sound`) plus
/// `Virtual display` and `Reset to Auto` without leaving the stream.
package struct TVQuickSettingsDrawer: View {
    let current: StreamQuickSettings
    let onUpdate: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void
    let onReset: @MainActor () -> Void
    let onDismiss: @MainActor () -> Void

    private let words = L10n.app

    package var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    cycleRow(
                        id: "tv.quickSettings.resolution",
                        label: words.resolutionLabel,
                        value: resolutionLabel(current.resolution),
                        action: cycleResolution
                    )
                    cycleRow(
                        id: "tv.quickSettings.frameRate",
                        label: words.frameRateLabel,
                        value: frameRateLabel(current.frameRate),
                        action: cycleFrameRate
                    )
                    cycleRow(
                        id: "tv.quickSettings.bitrate",
                        label: words.bitrateLabel,
                        value: bitrateLabel(current.bitrate),
                        action: cycleBitrate
                    )
                    cycleRow(
                        id: "tv.quickSettings.codec",
                        label: words.codecLabel,
                        value: codecLabel(current.codec),
                        action: cycleCodec
                    )
                    cycleRow(
                        id: "tv.quickSettings.hdr",
                        label: words.hdrLabel,
                        value: hdrLabel(current.hdr),
                        action: cycleHdr
                    )
                    cycleRow(
                        id: "tv.quickSettings.audio",
                        label: words.soundLabel,
                        value: audioLabel(current.audio),
                        action: cycleAudio
                    )
                    cycleRow(
                        id: "tv.quickSettings.virtualDisplay",
                        label: words.virtualDisplay,
                        value: current.virtualDisplay ? words.capabilityActive : words.off,
                        action: toggleVirtualDisplay
                    )
                    if current != .defaults {
                        Button(words.resetToAuto, action: onReset)
                            .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                            .accessibilityIdentifier("tv.quickSettings.reset")
                    }
                }
            }
            Button(words.done, action: onDismiss)
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .accessibilityIdentifier("tv.quickSettings.done")
        }
        .padding(DishSpace.s8)
        .frame(width: TVMetrics.drawerWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
        )
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.quickSettingsDrawer")
    }

    private var header: some View {
        Text(words.streamQualityTitle)
            .font(DishFont.headline)
            .foregroundStyle(DishTheme.onSurface)
    }

    private func cycleRow(id: String, label: String, value: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DishSpace.s4) {
                Text(label)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                Spacer(minLength: DishSpace.s2)
                Text(value)
                    .font(DishFont.subheadline.weight(.semibold))
                    .foregroundStyle(DishTheme.onSurface)
            }
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityIdentifier(id)
    }

    private func cycleResolution() {
        let all = StreamResolutionPreset.allCases
        let next = nextCase(after: current.resolution, in: all)
        onUpdate { $0.resolution = next }
    }

    private func cycleFrameRate() {
        let next = nextCase(after: current.frameRate, in: StreamFrameRatePreset.allCases)
        onUpdate { $0.frameRate = next }
    }

    private func cycleBitrate() {
        let next = nextCase(after: current.bitrate, in: StreamBitratePreset.allCases)
        onUpdate { $0.bitrate = next }
    }

    private func cycleCodec() {
        let next = nextCase(after: current.codec, in: StreamCodecPreset.allCases)
        onUpdate { $0.codec = next }
    }

    private func cycleHdr() {
        let next = nextCase(after: current.hdr, in: StreamHdrPreset.allCases)
        onUpdate { $0.hdr = next }
    }

    private func cycleAudio() {
        let next = nextCase(after: current.audio, in: StreamAudioPreset.allCases)
        onUpdate { $0.audio = next }
    }

    private func toggleVirtualDisplay() {
        onUpdate { $0.virtualDisplay.toggle() }
    }

    private func nextCase<T: Equatable>(after current: T, in all: [T]) -> T {
        guard let idx = all.firstIndex(of: current), !all.isEmpty else { return current }
        return all[(idx + 1) % all.count]
    }

    private func resolutionLabel(_ preset: StreamResolutionPreset) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .p720: "720p"
        case .p1080: "1080p"
        case .p1440: "1440p"
        case .p4k: "4K"
        }
    }

    private func frameRateLabel(_ preset: StreamFrameRatePreset) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .fps30: words.framesPerSecond(30)
        case .fps60: words.framesPerSecond(60)
        case .fps90: words.framesPerSecond(90)
        case .fps120: words.framesPerSecond(120)
        }
    }

    private func bitrateLabel(_ preset: StreamBitratePreset) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .mbps10: words.telemetryMbps("10")
        case .mbps20: words.telemetryMbps("20")
        case .mbps35: words.telemetryMbps("35")
        case .mbps50: words.telemetryMbps("50")
        case .mbps80: words.telemetryMbps("80")
        case .mbps120: words.telemetryMbps("120")
        }
    }

    private func codecLabel(_ preset: StreamCodecPreset) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .av1: "AV1"
        case .hevc: "HEVC"
        case .h264: "H.264"
        }
    }

    private func hdrLabel(_ preset: StreamHdrPreset) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .on: words.hdrLabel
        case .off: words.off
        }
    }

    private func audioLabel(_ preset: StreamAudioPreset) -> String {
        switch preset {
        case .auto: words.moonlightAuto
        case .stereo: words.audioStereo
        case .surround51: words.audioSurround51
        case .surround71: words.audioSurround71
        case .mute: words.muteAction
        }
    }
}
