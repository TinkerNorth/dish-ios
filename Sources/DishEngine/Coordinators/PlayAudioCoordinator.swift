// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator of a stream's sound on this device:
/// the local mute that leaves the PC's own sound alone (`D-105`) and the
/// route the person picks for it.
@MainActor
final class PlayAudioCoordinator {
    private let mutedByPc = StateSource<[String: Bool]>(initial: [:])

    private let network: NetworkStack
    private let screen: ScreenSessionManager
    private let playOverlay: PlayOverlayController

    init(network: NetworkStack, screen: ScreenSessionManager, playOverlay: PlayOverlayController) {
        self.network = network
        self.screen = screen
        self.playOverlay = playOverlay
    }

    func isMuted(for pcId: String) -> Bool {
        if network.moonlight.activeVideoHostId == pcId {
            return network.moonlight.isLocalAudioMuted || (mutedByPc.state[pcId] ?? false)
        }
        return mutedByPc.state[pcId] ?? false
    }

    func setMuted(_ muted: Bool, for pcId: String) {
        mutedByPc.updateState { current in
            var copy = current
            copy[pcId] = muted
            return copy
        }
        if network.moonlight.activeVideoHostId == pcId {
            network.moonlight.setLocalAudioMuted(muted)
        } else {
            screen.setLocalAudioMuted(muted, for: pcId)
        }
        playOverlay.noteInteraction()
    }

    func setRoute(_ choice: PlayAudioRouteChoice, for pcId: String) {
        playOverlay.noteInteraction()
        guard !ConnectionHub.isMoonlight(pcId) else {
            setMuted(choice == .off, for: pcId)
            return
        }
        let isV8Active = network.wifi.speaksProtocol8(for: pcId) && screen.activeV8StreamId(for: pcId) != nil
        switch choice {
        case .withScreen, .bringHere:
            setMuted(false, for: pcId)
            if isV8Active {
                Task { [weak screen] in _ = await screen?.patchV8AudioRoute(.withStream, on: pcId) }
            } else {
                Task { [weak screen] in await screen?.setSoundWithPicture(on: pcId) }
            }
        case .both:
            setMuted(false, for: pcId)
            if isV8Active {
                Task { [weak screen] in _ = await screen?.patchV8AudioRoute(.both, on: pcId) }
            } else {
                Task { [weak screen] in await screen?.setSoundWithPicture(on: pcId) }
            }
        case .pcOnly, .off:
            let route: StreamAudioRouteV8 = choice == .pcOnly ? .pcOnly : .off
            if isV8Active {
                Task { [weak screen] in _ = await screen?.patchV8AudioRoute(route, on: pcId) }
            } else {
                Task { [weak screen] in await screen?.setSoundOff(on: pcId) }
            }
        }
    }
}
