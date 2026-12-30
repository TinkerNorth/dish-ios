// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator owning the on-screen controller and
/// the play surface's moves: `aimPlay`/`aimMouse`/`openPlay`/`closePlay`. What
/// it publishes is `facts`'; a dropped link's 5 s grace is `linkGuard`'s.
@MainActor
package final class PlaySurfaceCoordinator {
    struct Dependencies {
        let onScreen: OnScreenPad
        let onScreenBattery: DeviceBatteryCadence
        let padArrange: PadArrangeStore
        let pads: ControllerStack
        let network: NetworkStack
        let screen: ScreenSessionManager
    }

    struct SurfaceRuntime {
        var platformFamily: DishPlatformFamily = {
            #if os(tvOS)
            .tvOS
            #else
            .iPhone
            #endif
        }()
    }

    struct Hooks {
        var readForwardingFlags: (@MainActor (String) -> ForwardingFlags)?
        var onSetControllerFeature: (@MainActor (String, SlotSwitch, Bool) -> Void)?
        var onReconnect: (@MainActor (String) -> Void)?
        var onPushSlotFlags: (@MainActor () -> Void)?
        var onSyncDiscovery: (@MainActor () -> Void)?
        var onClosePicturePlay: (@MainActor () -> Void)?
    }

    let facts: PlaySurfaceFactsProjector

    private let deps: Dependencies
    private let state: PlaySurfaceState
    private let linkGuard: PlayLinkGuard
    private var runtime = SurfaceRuntime()
    private var hooks = Hooks()

    init(dependencies: Dependencies, playGraceTicker: any Ticker) {
        deps = dependencies
        linkGuard = PlayLinkGuard(ticker: playGraceTicker)
        state = PlaySurfaceState(linkLost: linkGuard.lost)
        facts = PlaySurfaceFactsProjector(
            pads: dependencies.pads,
            network: dependencies.network,
            padArrange: dependencies.padArrange,
            onScreen: dependencies.onScreen,
            state: state
        )
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
    }

    var isPlayOpen: Bool {
        state.screen.state != nil
    }

    private var playTarget: String {
        get { state.target.state }
        set { state.target.setState(newValue) }
    }

    private var playPointerConnectionId: String? {
        get { state.pointerConnectionId.state }
        set { state.pointerConnectionId.setState(newValue) }
    }

    var onScreen: OnScreenPad {
        deps.onScreen
    }

    var padArrange: PadArrangeStore {
        deps.padArrange
    }

    var platformFamily: DishPlatformFamily {
        runtime.platformFamily
    }

    func updateClientFormFactor(isTablet: Bool) {
        #if os(tvOS)
        runtime.platformFamily = .tvOS
        deps.network.wifi.setClientFormFactor("tv")
        #else
        runtime.platformFamily = isTablet ? .iPad : .iPhone
        deps.network.wifi.setClientFormFactor(isTablet ? "tablet" : "phone")
        #endif
    }

    func aimPlay(at slotId: String) {
        guard state.screen.state == nil else { return }
        playPointerConnectionId = nil
        playTarget = slotId
    }

    func aimMouse(at connectionId: String) {
        guard state.screen.state == nil else { return }
        aimMouseTarget(at: connectionId)
    }

    func openPlay(_ target: PlayScreen) {
        switch target {
        case .picture: show(.picture)
        case .gamepad: show(.gamepad)
        case .touchpad: show(.touchpad)
        case .mouse: openMouse()
        }
    }

    func openMouse() {
        if playPointerConnectionId == nil, let picturePcId = deps.screen.activePicturePcId {
            aimMouseTarget(at: picturePcId)
        }
        show(.mouse)
    }

    func openMouse(for connectionId: String) {
        aimMouse(at: connectionId)
        openMouse()
    }

    func closePlay() {
        if state.screen.state != nil {
            deps.onScreen.stop()
            deps.onScreen.aimSessionPointer(at: nil)
            if let pointerConnId = playPointerConnectionId {
                deps.network.wifi.get(pointerConnId)?.setSessionPointerActive(false)
            }
            playPointerConnectionId = nil
            state.screen.setState(nil)
            playTarget = onScreenSlotId
            linkGuard.cancel()
            hooks.onPushSlotFlags?()
            syncOnScreenBattery()
            hooks.onSyncDiscovery?()
        }
        if deps.screen.activePicturePcId != nil {
            hooks.onClosePicturePlay?()
        }
    }

    func adoptOnScreen(_ draft: SetupDraft) {
        guard draft.input == .onScreen else { return }
        deps.pads.types.setType(draft.emulateAs, for: onScreenSlotId)
        hooks.onSetControllerFeature?(onScreenSlotId, .motion, draft.motion)
    }

    func syncPlaySessionPointer() {
        guard state.screen.state == .mouse, let connId = playPointerConnectionId else { return }
        let conn = deps.network.wifi.get(connId)
        let speaksV5 = conn.map { ProtocolConstants.settledSpeaksV5($0.settledProtocolVersion) } ?? false
        deps.onScreen.aimSessionPointer(at: speaksV5 ? conn?.client : nil)
    }

    func evaluatePlayLinkGuard() {
        linkGuard.evaluate { [weak self] in self?.playLinkUp }
    }

    /// Whether the PC play is open on is connected; nil when play is open on none.
    private var playLinkUp: Bool? {
        guard isPlayOpen, let connId = facts.activePlayConnectionId else { return nil }
        return deps.network.hub.summary(connId)?.live == .connected
    }

    func syncOnScreenBattery() {
        let boundLive = deps.network.hub.bindings[onScreenSlotId].flatMap { deps.network.hub.summary($0)?.live } == .connected
        if boundLive || state.screen.state != nil {
            deps.onScreenBattery.start(onScreenSlotId)
        } else {
            deps.onScreenBattery.stop(onScreenSlotId)
        }
    }

    func reconnectPlayTarget() {
        guard let connId = facts.activePlayConnectionId else { return }
        hooks.onReconnect?(connId)
    }
}

private extension PlaySurfaceCoordinator {
    func aimMouseTarget(at connectionId: String) {
        if let conn = deps.network.wifi.get(connectionId),
           ProtocolConstants.settledSpeaksV5(conn.settledProtocolVersion)
        {
            playPointerConnectionId = connectionId
            return
        }
        let boundSlots = deps.network.hub.summary(connectionId)?.boundSlotIds ?? []
        let preferredSlot = boundSlots.first { slotId in
            !(deps.pads.slots.first { $0.id == slotId }?.capabilities.hasTouchpad ?? false)
        } ?? boundSlots.first
        if let boundSlot = preferredSlot {
            playPointerConnectionId = nil
            playTarget = boundSlot
        } else {
            playPointerConnectionId = connectionId
        }
    }

    func show(_ target: PlayScreen) {
        let previous = state.screen.state
        guard previous != target else { return }
        if previous != nil {
            deps.onScreen.stop()
            if let oldPointerConnId = playPointerConnectionId, target != .mouse {
                deps.network.wifi.get(oldPointerConnId)?.setSessionPointerActive(false)
                deps.onScreen.aimSessionPointer(at: nil)
                playPointerConnectionId = nil
            }
        }
        if target == .gamepad || target == .picture || target == .touchpad,
           let oldPointerConnId = playPointerConnectionId
        {
            deps.network.wifi.get(oldPointerConnId)?.setSessionPointerActive(false)
            deps.onScreen.aimSessionPointer(at: nil)
            playPointerConnectionId = nil
        }
        if target == .gamepad {
            playTarget = onScreenSlotId
        }
        if target == .picture {
            state.screen.setState(.picture)
            hooks.onPushSlotFlags?()
            linkGuard.cancel()
            syncOnScreenBattery()
            hooks.onSyncDiscovery?()
            return
        }
        if target == .mouse, let connId = playPointerConnectionId, let conn = deps.network.wifi.get(connId),
           ProtocolConstants.settledSpeaksV5(conn.settledProtocolVersion)
        {
            conn.setSessionPointerActive(true)
            deps.onScreen.aimSessionPointer(at: conn.client)
        } else {
            deps.onScreen.aimTouch(at: deps.pads.source.processor.feed(for: playTarget))
        }
        deps.onScreen.useAnalogTriggers(hasAnalogTriggers(facts.onScreenEmulateAs))
        state.screen.setState(target)
        deps.onScreen.start()
        syncPlayMotion()
        hooks.onPushSlotFlags?()
        evaluatePlayLinkGuard()
        syncOnScreenBattery()
        hooks.onSyncDiscovery?()
    }

    func syncPlayMotion() {
        let onGamepad = state.screen.state == .gamepad
        let switchedOn = (hooks.readForwardingFlags?(onScreenSlotId) ?? deps.pads.features.flags).motion
        deps.onScreen.motion(onGamepad && switchedOn && facts.playMotion == .available)
    }
}
