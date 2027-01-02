// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator of the touch controls a play
/// session shows: what the person picked in this session, what they picked
/// for the game before, or what this device and its pads suggest.
@MainActor
final class PlayControlModeCoordinator {
    var readPlatformFamily: (@MainActor () -> DishPlatformFamily)?
    var onBind: (@MainActor (String, String) -> Void)?

    private let sessionModes = StateSource<[String: PlayControlMode]>(initial: [:])
    private let pads: ControllerStack
    private let hub: ConnectionHub
    private let padArrange: PadArrangeStore

    init(pads: ControllerStack, hub: ConnectionHub, padArrange: PadArrangeStore) {
        self.pads = pads
        self.hub = hub
        self.padArrange = padArrange
    }

    func resolved(for pcId: String, appId: String?, isDesktop: Bool) -> PlayControlMode {
        let appKey = Self.appKey(pcId, appId)
        if let override = sessionModes.state[appKey] {
            return override
        }
        let plan = resolveInputOwnership(InputOwnershipFacts(
            platform: readPlatformFamily?() ?? .iPhone,
            isPlaySurfaceActive: true,
            isSceneActive: true,
            sessionMode: isDesktop ? .desktop : .game,
            hasPhysicalController: pads.slots.contains(where: \.readable),
            hasOnScreenPadBound: hub.bindings[onScreenSlotId] == pcId,
            rememberedTouchMode: padArrange.rememberedControlMode(forAppKey: appKey)
        ))
        return plan.resolvedTouchControlMode
    }

    func active(for picture: ActivePictureFacts) -> PlayControlMode? {
        guard let pcId = picture.pcId else { return nil }
        return resolved(for: pcId, appId: picture.appId, isDesktop: picture.appIsDesktop)
    }

    func remember(_ mode: PlayControlMode, for picture: ActivePictureFacts) {
        guard let pcId = picture.pcId else { return }
        let appKey = Self.appKey(pcId, picture.appId)
        setSessionMode(mode, forAppKey: appKey)
        padArrange.setRememberedControlMode(mode, forAppKey: appKey)
        if mode.showsGamepad, hub.bindings[onScreenSlotId] == nil {
            onBind?(onScreenSlotId, pcId)
        }
    }

    /// Takes the on-screen pad away for this session when a physical pad
    /// arrives; true when there was one to take.
    @discardableResult
    func hideGamepadForPhysicalController(for picture: ActivePictureFacts) -> Bool {
        guard let pcId = picture.pcId, active(for: picture)?.showsGamepad == true else { return false }
        setSessionMode(.none, forAppKey: Self.appKey(pcId, picture.appId))
        return true
    }

    func endSession(on pcId: String) {
        let prefix = "\(pcId)::"
        sessionModes.setState(sessionModes.state.filter { !$0.key.hasPrefix(prefix) })
    }

    /// Removes all persisted per-app control modes and per-PC controller emulation
    /// picks for a forgotten PC (`X-18`).
    func forgetPc(_ pcId: String) {
        endSession(on: pcId)
        padArrange.forgetPc(pcId)
        pads.perPcEmulation.forgetConnection(pcId)
    }

    /// Re-keys persisted per-app control modes and in-memory session modes when a
    /// PC's id changes on address edit (`X-18`).
    func migratePcId(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        padArrange.migratePcId(from: oldId, to: newId)
        let oldPrefix = "\(oldId)::"
        let matching = sessionModes.state.filter { $0.key.hasPrefix(oldPrefix) }
        guard !matching.isEmpty else { return }
        var next = sessionModes.state
        for (key, mode) in matching {
            let suffix = String(key.dropFirst(oldPrefix.count))
            let newKey = "\(newId)::\(suffix)"
            next.removeValue(forKey: key)
            if next[newKey] == nil {
                next[newKey] = mode
            }
        }
        sessionModes.setState(next)
    }

    private func setSessionMode(_ mode: PlayControlMode, forAppKey appKey: String) {
        var next = sessionModes.state
        next[appKey] = mode
        sessionModes.setState(next)
    }

    private static func appKey(_ pcId: String, _ appId: String?) -> String {
        "\(pcId)::\(appId ?? "default")"
    }
}
