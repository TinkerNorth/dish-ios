// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Strict `D-110` Video vs Audio live-session override isolation (`AppModel`):
/// saving or resetting Video settings NEVER mutates live Audio overrides, and
/// saving or resetting Audio settings NEVER mutates live Video overrides.
package extension AppModel {

    func hasActiveLiveVideoOverrides(for pcId: String) -> Bool {
        liveSessionStreamOverrides.state[pcId]?.hasVideoOverrides ?? false
    }

    func hasActiveLiveAudioOverrides(for pcId: String) -> Bool {
        liveSessionStreamOverrides.state[pcId]?.hasAudioOverrides ?? false
    }

    func setAudioStreamSource(_ source: ScreenAudioSourceV8, for pcId: String) {
        screen.notePictureOverlayInteraction()
        guard !ConnectionHub.isMoonlight(pcId),
              network.wifi.speaksProtocol8(for: pcId),
              screen.activeV8StreamId(for: pcId) != nil else { return }
        Task { [weak self] in
            _ = await self?.screen.patchV8AudioSource(source, on: pcId)
        }
    }

    func resetActiveVideoQuickSettings() {
        guard let pcId = activePictureStreamPcId else { return }
        let appId = activePictureStreamAppId
        let previous = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            let remaining = (copy[pcId] ?? .empty).clearingVideo()
            if remaining.isEmpty {
                copy.removeValue(forKey: pcId)
            } else {
                copy[pcId] = remaining
            }
            return copy
        }
        let next = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        dispatchLiveStreamReconfigure(from: previous, to: next, pcId: pcId)
    }

    func resetActiveAudioQuickSettings() {
        guard let pcId = activePictureStreamPcId else { return }
        let appId = activePictureStreamAppId
        let previous = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            let remaining = (copy[pcId] ?? .empty).clearingAudio()
            if remaining.isEmpty {
                copy.removeValue(forKey: pcId)
            } else {
                copy[pcId] = remaining
            }
            return copy
        }
        let next = resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: true)
        dispatchLiveStreamReconfigure(from: previous, to: next, pcId: pcId)
    }

    func saveActiveVideoSettingsForCurrentGame() {
        guard let pcId = activePictureStreamPcId,
              let appId = activePictureStreamAppId,
              !appId.isEmpty,
              let live = liveSessionStreamOverrides.state[pcId],
              live.hasVideoOverrides else { return }
        let inherited = inheritedStreamSettings(for: pcId, appId: appId)
        let videoTarget = live.videoOnly().applying(onto: resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false))
        let videoDiff = SparseStreamSettings.diff(from: inherited, to: videoTarget).videoOnly()
        perGameStreamSettings.updateSparse(for: pcId, appId: appId) { existing in
            existing = existing.clearingVideo().merging(videoDiff)
        }
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            let remaining = live.clearingVideo()
            if remaining.isEmpty {
                copy.removeValue(forKey: pcId)
            } else {
                copy[pcId] = remaining
            }
            return copy
        }
    }

    func saveActiveVideoSettingsForCurrentPc() {
        guard let pcId = activePictureStreamPcId,
              let live = liveSessionStreamOverrides.state[pcId],
              live.hasVideoOverrides else { return }
        let videoLive = live.videoOnly()
        let global = globalStreamSettings.settings
        let currentPerPc = StreamSettingsCascade.resolve(global: global, perPc: quickSettings.sparseSettings(for: pcId))
        let promoted = videoLive.applying(onto: currentPerPc)
        let sparsePerPc = SparseStreamSettings.diff(from: global, to: promoted)
        quickSettings.updateSparse(for: pcId) { $0 = sparsePerPc }
        if let appId = activePictureStreamAppId, !appId.isEmpty {
            perGameStreamSettings.updateSparse(for: pcId, appId: appId) { gameSparse in
                for knob in StreamSettingKnob.allCases where !knob.isAudioKnob && videoLive.isCustomized(knob) {
                    gameSparse.resetKnob(knob)
                }
                if videoLive.doubleRefresh != nil {
                    gameSparse.doubleRefresh = nil
                }
            }
        }
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            let remaining = live.clearingVideo()
            if remaining.isEmpty {
                copy.removeValue(forKey: pcId)
            } else {
                copy[pcId] = remaining
            }
            return copy
        }
    }

    func saveActiveAudioSettingsForCurrentGame() {
        guard let pcId = activePictureStreamPcId,
              let appId = activePictureStreamAppId,
              !appId.isEmpty,
              let live = liveSessionStreamOverrides.state[pcId],
              live.hasAudioOverrides else { return }
        let inherited = inheritedStreamSettings(for: pcId, appId: appId)
        let audioTarget = live.audioOnly().applying(onto: resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: false))
        let audioDiff = SparseStreamSettings.diff(from: inherited, to: audioTarget).audioOnly()
        perGameStreamSettings.updateSparse(for: pcId, appId: appId) { existing in
            existing = existing.clearingAudio().merging(audioDiff)
        }
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            let remaining = live.clearingAudio()
            if remaining.isEmpty {
                copy.removeValue(forKey: pcId)
            } else {
                copy[pcId] = remaining
            }
            return copy
        }
    }

    func saveActiveAudioSettingsForCurrentPc() {
        guard let pcId = activePictureStreamPcId,
              let live = liveSessionStreamOverrides.state[pcId],
              live.hasAudioOverrides else { return }
        let audioLive = live.audioOnly()
        let global = globalStreamSettings.settings
        let currentPerPc = StreamSettingsCascade.resolve(global: global, perPc: quickSettings.sparseSettings(for: pcId))
        let promoted = audioLive.applying(onto: currentPerPc)
        let sparsePerPc = SparseStreamSettings.diff(from: global, to: promoted)
        quickSettings.updateSparse(for: pcId) { $0 = sparsePerPc }
        if let appId = activePictureStreamAppId, !appId.isEmpty {
            perGameStreamSettings.updateSparse(for: pcId, appId: appId) { gameSparse in
                if audioLive.audio != nil {
                    gameSparse.audio = nil
                }
                if audioLive.soundStrategy != nil {
                    gameSparse.soundStrategy = nil
                }
            }
        }
        liveSessionStreamOverrides.updateState { current in
            var copy = current
            let remaining = live.clearingAudio()
            if remaining.isEmpty {
                copy.removeValue(forKey: pcId)
            } else {
                copy[pcId] = remaining
            }
            return copy
        }
    }
}

private extension StreamSettingKnob {
    var isAudioKnob: Bool {
        self == .audio || self == .soundStrategy
    }
}
