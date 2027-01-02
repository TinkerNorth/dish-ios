// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// The picture knobs or the sound knobs of a stream's settings: each is
/// reset and saved on its own (D-110).
enum StreamSettingsDomain {
    case video
    case audio

    func has(_ settings: SparseStreamSettings) -> Bool {
        switch self {
        case .video: settings.hasVideoOverrides
        case .audio: settings.hasAudioOverrides
        }
    }

    func only(_ settings: SparseStreamSettings) -> SparseStreamSettings {
        switch self {
        case .video: settings.videoOnly()
        case .audio: settings.audioOnly()
        }
    }

    func clearing(_ settings: SparseStreamSettings) -> SparseStreamSettings {
        switch self {
        case .video: settings.clearingVideo()
        case .audio: settings.clearingAudio()
        }
    }

    /// Takes the knobs `saved` sets out of a game's layer, so the PC's value shows through.
    func clearSaved(_ saved: SparseStreamSettings, from game: inout SparseStreamSettings) {
        switch self {
        case .video:
            for knob in StreamSettingKnob.allCases where !knob.isAudioKnob && saved.isCustomized(knob) {
                game.resetKnob(knob)
            }
            if saved.doubleRefresh != nil {
                game.doubleRefresh = nil
            }
        case .audio:
            if saved.audio != nil {
                game.audio = nil
            }
            if saved.soundStrategy != nil {
                game.soundStrategy = nil
            }
        }
    }
}

/// A stream's settings layer by layer: the app's defaults, a PC's, a game's
/// and, on top, what the live session changed. It resolves a stream's
/// settings through them and moves the live layer down into a stored one.
@MainActor
package final class StreamSettingsLayers {
    let live = StateSource<[String: SparseStreamSettings]>(initial: [:])

    private let stores: StreamSettingsStores

    package init(stores: StreamSettingsStores) {
        self.stores = stores
    }

    // MARK: - The stored layers

    var globalDefaults: StreamQuickSettings {
        stores.global.settings
    }

    func updateGlobal(_ mutate: (inout StreamQuickSettings) -> Void) {
        stores.global.update(mutate)
    }

    func resetGlobal() {
        stores.global.reset()
    }

    func settings(for pcId: String) -> StreamQuickSettings {
        stores.perPc.settings(for: pcId, inheriting: globalDefaults)
    }

    func update(for pcId: String, _ mutate: (inout StreamQuickSettings) -> Void) {
        stores.perPc.update(for: pcId, inheriting: globalDefaults, mutate)
    }

    func reset(for pcId: String) {
        stores.perPc.reset(for: pcId)
    }

    func sparse(for pcId: String) -> SparseStreamSettings {
        stores.perPc.sparseSettings(for: pcId)
    }

    func gameSparse(for pcId: String, appId: String) -> SparseStreamSettings {
        stores.perGame.sparseSettings(for: pcId, appId: appId)
    }

    func customAppIds(for pcId: String) -> Set<String> {
        stores.perGame.customAppIds(for: pcId)
    }

    func updateGame(for pcId: String, appId: String, _ mutate: (inout SparseStreamSettings) -> Void) {
        stores.perGame.updateSparse(for: pcId, appId: appId, mutate)
    }

    func resetGame(for pcId: String, appId: String) {
        stores.perGame.reset(for: pcId, appId: appId)
    }

    /// Forgets a PC in the stored layers.
    func removeStored(for pcId: String) {
        stores.perPc.remove(for: pcId)
        stores.perGame.removeAll(forPcId: pcId)
    }

    /// Re-keys stored per-PC and per-game overrides when a PC's id changes (`X-18`).
    func migratePcId(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        stores.perPc.migratePcId(from: oldId, to: newId)
        stores.perGame.migratePcId(from: oldId, to: newId)
    }

    /// What a PC's or a game's own layer inherits from the ones below it.
    func inherited(for pcId: String, appId: String?) -> StreamQuickSettings {
        guard appId != nil else { return globalDefaults }
        return StreamSettingsCascade.resolve(global: globalDefaults, perPc: sparse(for: pcId))
    }

    func resolved(for pcId: String, appId: String? = nil, includeLive: Bool = true) -> StreamQuickSettings {
        StreamSettingsCascade.resolve(
            global: globalDefaults,
            perPc: sparse(for: pcId),
            perGame: appId.map { gameSparse(for: pcId, appId: $0) } ?? .empty,
            liveSession: includeLive ? (live.state[pcId] ?? .empty) : .empty
        )
    }

    // MARK: - The live layer

    func hasLive(for pcId: String) -> Bool {
        !(live.state[pcId]?.isEmpty ?? true)
    }

    func hasLive(_ domain: StreamSettingsDomain, for pcId: String) -> Bool {
        live.state[pcId].map(domain.has) ?? false
    }

    /// The live layer of a PC from now on; an empty one is none.
    func setLive(_ overrides: SparseStreamSettings, for pcId: String) {
        live.updateState { current in
            var copy = current
            copy[pcId] = overrides.isEmpty ? nil : overrides
            return copy
        }
    }

    func resetLive(_ domain: StreamSettingsDomain, for pcId: String) {
        setLive(domain.clearing(live.state[pcId] ?? .empty), for: pcId)
    }

    /// Moves the live layer's knobs of `domain` into the game's layer.
    func saveLive(_ domain: StreamSettingsDomain, toGame appId: String, on pcId: String) {
        guard !appId.isEmpty, let overrides = live.state[pcId], domain.has(overrides) else { return }
        let target = domain.only(overrides).applying(onto: resolved(for: pcId, appId: appId, includeLive: false))
        let diff = domain.only(SparseStreamSettings.diff(from: inherited(for: pcId, appId: appId), to: target))
        updateGame(for: pcId, appId: appId) { existing in
            existing = domain.clearing(existing).merging(diff)
        }
        setLive(domain.clearing(overrides), for: pcId)
    }

    /// Moves the live layer's knobs of `domain` into the PC's layer, and out
    /// of the layer of the game that is playing.
    func saveLive(_ domain: StreamSettingsDomain, toPc pcId: String, playing appId: String?) {
        guard let overrides = live.state[pcId], domain.has(overrides) else { return }
        let saved = domain.only(overrides)
        let global = globalDefaults
        let promoted = saved.applying(onto: StreamSettingsCascade.resolve(global: global, perPc: sparse(for: pcId)))
        let sparsePerPc = SparseStreamSettings.diff(from: global, to: promoted)
        stores.perPc.updateSparse(for: pcId) { $0 = sparsePerPc }
        if let appId, !appId.isEmpty {
            updateGame(for: pcId, appId: appId) { domain.clearSaved(saved, from: &$0) }
        }
        setLive(domain.clearing(overrides), for: pcId)
    }
}

private extension StreamSettingKnob {
    var isAudioKnob: Bool {
        self == .audio || self == .soundStrategy
    }
}
