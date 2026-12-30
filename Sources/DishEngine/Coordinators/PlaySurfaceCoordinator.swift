// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// How long a transient link drop waits before raising the play-screen
/// link-loss guard overlay (5 s disconnect grace).
let playDisconnectGraceSeconds: TimeInterval = 5.0

/// Persisted on-screen gamepad appearance and layout state exposed directly on
/// the On-screen controller's hardware detail page (`ControllerPage`, D-88).
package struct OnScreenPadPreferencesFact: Equatable {
    package let skin: PadSkin
    package let landscapeArrangement: PadSkinArrangement
    package let uprightArrangement: PadSkinArrangement

    package init(
        skin: PadSkin = .xbox,
        landscapeArrangement: PadSkinArrangement = PadSkinArrangement(),
        uprightArrangement: PadSkinArrangement = PadSkinArrangement()
    ) {
        self.skin = skin
        self.landscapeArrangement = landscapeArrangement
        self.uprightArrangement = uprightArrangement
    }
}

/// Decision returned by unified `PlaySessionStore.requestPlay(appId:on:)` (`MS-IOS-05`).
package enum PlayRequestOutcome: Equatable, Sendable {
    case started
    case returnedToStream
    case openJoinChoice(pcId: String, appId: String?)
}

struct PlaySurfaceDependencies {
    let onScreen: OnScreenPad
    let onScreenBattery: DeviceBatteryCadence
    let padArrange: PadArrangeStore
    let pads: ControllerStack
    let network: NetworkStack
    let screen: ScreenSessionManager
    let playOverlay: PlayOverlayController
    let streaming: StreamingPreferenceStore
    let streamSettings: StreamSettingsCoordinator
    let library: GameLibraryCoordinator
    let desktopInput: PlayDesktopInputCoordinator
}

/// Layer-3 non-`@Observable` coordinator owning the on-screen controller,
/// PadArrange preferences, `aimPlay`/`aimMouse`/`openPlay`/`closePlay`,
/// and `Ticker`-backed 5 s disconnect grace.
@MainActor
package final class PlaySurfaceCoordinator {
    struct SurfaceRuntime {
        var playTarget = onScreenSlotId
        var playPointerConnectionId: String?
        var platformFamily: DishPlatformFamily = {
            #if os(tvOS)
            .tvOS
            #else
            .iPhone
            #endif
        }()
    }

    struct Hooks {
        var readDestination: (@MainActor (String) -> DestinationFact?)?
        var readMotionFact: (@MainActor (String) -> MotionFact)?
        var readForwardingFlags: (@MainActor (String) -> ForwardingFlags)?
        var onSetControllerFeature: (@MainActor (String, SlotSwitch, Bool) -> Void)?
        var onReconnect: (@MainActor (String) -> Void)?
        var onPushSlotFlags: (@MainActor () -> Void)?
        var onSyncDiscovery: (@MainActor () -> Void)?
        var onClosePicturePlay: (@MainActor () -> Void)?
    }

    let playSource = StateSource<PlayScreen?>(initial: nil)
    let playLinkLost = StateSource<Bool>(initial: false)

    private let deps: PlaySurfaceDependencies
    private let playGraceTicker: any Ticker
    private var runtime = SurfaceRuntime()
    private var graceArmed = false
    private var hooks = Hooks()

    init(dependencies: PlaySurfaceDependencies, playGraceTicker: any Ticker = TimerTicker()) {
        deps = dependencies
        self.playGraceTicker = playGraceTicker
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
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

    var onScreenPadPreferences: OnScreenPadPreferencesFact {
        let skin = activePadSkin
        return OnScreenPadPreferencesFact(
            skin: skin,
            landscapeArrangement: deps.padArrange.arrangement(skin: skin, orientation: .landscape),
            uprightArrangement: deps.padArrange.arrangement(skin: skin, orientation: .upright)
        )
    }

    var playFacts: PlayFacts? {
        guard let currentScreen = playSource.state else { return nil }
        let switches = deps.pads.switches.preferences(for: onScreenSlotId)
        let skin = activePadSkin
        let connId = activePlayConnectionId
        let refused = connId.flatMap { deps.network.wifi.get($0)?.pointerRefused } ?? false
        return PlayFacts(
            screen: currentScreen,
            target: playTargetFact,
            destination: activePlayDestination,
            emulateAs: onScreenEmulateAs,
            rumble: switches.rumble,
            motion: switches.motion,
            motionAvailability: playMotion,
            pointerRefused: currentScreen == .mouse && refused,
            linkLost: playLinkLost.state,
            targetConnectionId: connId,
            skin: skin,
            landscapeArrangement: deps.padArrange.arrangement(skin: skin, orientation: .landscape),
            uprightArrangement: deps.padArrange.arrangement(skin: skin, orientation: .upright)
        )
    }

    var onScreenFact: [ControllerFact] {
        let switches = deps.pads.switches.preferences(for: onScreenSlotId)
        let carried: [SlotSwitch] = deps.onScreen.hasMotionSensor ? [.motion, .rumble] : [.rumble]
        return [ControllerFact(
            id: onScreenSlotId,
            name: deps.pads.names.name(for: onScreenSlotId) ?? "",
            link: .onScreen,
            batteryPercent: nil,
            destination: hooks.readDestination?(onScreenSlotId),
            emulateAs: onScreenEmulateAs,
            features: carried.map { ControllerFeatureFact(feature: $0, enabled: switches.isOn($0)) },
            motion: hooks.readMotionFact?(onScreenSlotId) ?? MotionFact(carries: false, status: nil),
            hostEmulation: deps.network.hub.hostEmulation(slotId: onScreenSlotId),
            surfaces: onScreenPhoneSurfaces
        )]
    }

    var onScreenCapabilities: ControllerCapabilities {
        ControllerCapabilities(hasMotion: deps.onScreen.hasMotionSensor, hasTouchpad: true, hasRumble: true, hasBattery: true)
    }

    func phoneSurfaces(slotId: String, capabilities: ControllerCapabilities) -> [PlayScreen] {
        guard let connectionId = deps.network.hub.bindings[slotId],
              let conn = deps.network.wifi.get(connectionId) else { return [] }
        return lentScreens(
            padHasTouchpad: capabilities.hasTouchpad,
            sessionUp: sessionIsUp(deps.network.hub.summary(connectionId)?.live),
            typeOffersDs4: conn.typeOffersDs4(for: slotId),
            hostMouseControl: conn.hostMouseControl
        )
    }

    func phoneSurface(on slotId: String) -> PhoneSurface? {
        guard runtime.playPointerConnectionId == nil, slotId == runtime.playTarget else { return nil }
        switch playSource.state {
        case .touchpad: return .touchpad
        case .mouse: return .mouse
        case .gamepad, .picture, nil: return nil
        }
    }

    func aimPlay(at slotId: String) {
        guard playSource.state == nil else { return }
        runtime.playPointerConnectionId = nil
        runtime.playTarget = slotId
    }

    func aimMouse(at connectionId: String) {
        guard playSource.state == nil else { return }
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
        if runtime.playPointerConnectionId == nil, let picturePcId = deps.screen.activePicturePcId {
            aimMouseTarget(at: picturePcId)
        }
        show(.mouse)
    }

    func openMouse(for connectionId: String) {
        aimMouse(at: connectionId)
        openMouse()
    }

    func closePlay() {
        if playSource.state != nil {
            deps.onScreen.stop()
            deps.onScreen.aimSessionPointer(at: nil)
            if let pointerConnId = runtime.playPointerConnectionId {
                deps.network.wifi.get(pointerConnId)?.setSessionPointerActive(false)
            }
            runtime.playPointerConnectionId = nil
            playSource.setState(nil)
            runtime.playTarget = onScreenSlotId
            cancelPlayGrace()
            hooks.onPushSlotFlags?()
            syncOnScreenBattery()
            hooks.onSyncDiscovery?()
        }
        if deps.screen.activePicturePcId != nil {
            hooks.onClosePicturePlay?()
        }
    }

    func setPlayRumble(_ on: Bool) {
        hooks.onSetControllerFeature?(onScreenSlotId, .rumble, on)
    }

    func setPlayMotion(_ on: Bool) {
        hooks.onSetControllerFeature?(onScreenSlotId, .motion, on)
        syncPlayMotion()
    }

    func setPlayEmulateAs(_ pad: EmulatedPad) {
        deps.pads.types.setType(pad, for: onScreenSlotId)
        deps.onScreen.useAnalogTriggers(hasAnalogTriggers(pad))
        syncPlayMotion()
    }

    func adoptOnScreen(_ draft: SetupDraft) {
        guard draft.input == .onScreen else { return }
        deps.pads.types.setType(draft.emulateAs, for: onScreenSlotId)
        hooks.onSetControllerFeature?(onScreenSlotId, .motion, draft.motion)
    }

    func syncPlaySessionPointer() {
        guard playSource.state == .mouse, let connId = runtime.playPointerConnectionId else { return }
        let conn = deps.network.wifi.get(connId)
        let speaksV5 = conn.map { ProtocolConstants.settledSpeaksV5($0.settledProtocolVersion) } ?? false
        deps.onScreen.aimSessionPointer(at: speaksV5 ? conn?.client : nil)
    }

    func evaluatePlayLinkGuard() {
        guard playSource.state != nil, let connId = activePlayConnectionId else {
            cancelPlayGrace()
            return
        }
        if deps.network.hub.summary(connId)?.live == .connected {
            cancelPlayGrace()
            return
        }
        guard !graceArmed, !playLinkLost.state else { return }
        graceArmed = true
        playGraceTicker.start(every: playDisconnectGraceSeconds) { [weak self] in
            guard let self else { return }
            playGraceTicker.stop()
            graceArmed = false
            if playSource.state != nil,
               let currentId = activePlayConnectionId,
               deps.network.hub.summary(currentId)?.live != .connected
            {
                playLinkLost.setState(true)
            }
        }
    }

    func syncOnScreenBattery() {
        let boundLive = deps.network.hub.bindings[onScreenSlotId].flatMap { deps.network.hub.summary($0)?.live } == .connected
        if boundLive || playSource.state != nil {
            deps.onScreenBattery.start(onScreenSlotId)
        } else {
            deps.onScreenBattery.stop(onScreenSlotId)
        }
    }

    func reconnectPlayTarget() {
        guard let connId = activePlayConnectionId else { return }
        hooks.onReconnect?(connId)
    }
}

private extension PlaySurfaceCoordinator {
    var onScreenPhoneSurfaces: [PlayScreen] {
        guard let connectionId = deps.network.hub.bindings[onScreenSlotId],
              let conn = deps.network.wifi.get(connectionId) else { return [] }
        return onScreenSurfaces(
            sessionUp: sessionIsUp(deps.network.hub.summary(connectionId)?.live),
            hostMouseControl: conn.hostMouseControl
        )
    }

    var activePadSkin: PadSkin {
        deps.padArrange.skinOverride ?? PadSkin(emulatedPad: onScreenEmulateAs)
    }

    var activePlayConnectionId: String? {
        runtime.playPointerConnectionId ?? deps.network.hub.bindings[runtime.playTarget]
    }

    var activePlayDestination: DestinationFact? {
        if let connId = runtime.playPointerConnectionId, let row = deps.network.hub.summary(connId) {
            return DestinationFact(id: row.id, name: row.recordName, health: linkHealth(row.live))
        }
        return hooks.readDestination?(runtime.playTarget)
    }

    var playTargetFact: PlayTarget {
        guard runtime.playTarget != onScreenSlotId else { return .onScreen }
        let name = deps.pads.names.name(for: runtime.playTarget)
            ?? deps.pads.slots.first { $0.id == runtime.playTarget }?.name
            ?? runtime.playTarget
        return .pad(id: runtime.playTarget, name: name)
    }

    var onScreenEmulateAs: EmulatedPad {
        deps.pads.types.typeFor(onScreenSlotId) ?? InputKind.onScreen.defaultEmulation
    }

    var playMotion: PlayMotion {
        guard onScreenEmulateAs.hasMotion else { return .padHasNone }
        guard deps.onScreen.hasMotionSensor else { return .phoneHasNone }
        return .available
    }

    func cancelPlayGrace() {
        playGraceTicker.stop()
        graceArmed = false
        if playLinkLost.state {
            playLinkLost.setState(false)
        }
    }

    func aimMouseTarget(at connectionId: String) {
        if let conn = deps.network.wifi.get(connectionId),
           ProtocolConstants.settledSpeaksV5(conn.settledProtocolVersion)
        {
            runtime.playPointerConnectionId = connectionId
            return
        }
        let boundSlots = deps.network.hub.summary(connectionId)?.boundSlotIds ?? []
        let preferredSlot = boundSlots.first { slotId in
            !(deps.pads.slots.first { $0.id == slotId }?.capabilities.hasTouchpad ?? false)
        } ?? boundSlots.first
        if let boundSlot = preferredSlot {
            runtime.playPointerConnectionId = nil
            runtime.playTarget = boundSlot
        } else {
            runtime.playPointerConnectionId = connectionId
        }
    }

    func show(_ target: PlayScreen) {
        let previous = playSource.state
        guard previous != target else { return }
        if previous != nil {
            deps.onScreen.stop()
            if let oldPointerConnId = runtime.playPointerConnectionId, target != .mouse {
                deps.network.wifi.get(oldPointerConnId)?.setSessionPointerActive(false)
                deps.onScreen.aimSessionPointer(at: nil)
                runtime.playPointerConnectionId = nil
            }
        }
        if target == .gamepad || target == .picture || target == .touchpad,
           let oldPointerConnId = runtime.playPointerConnectionId
        {
            deps.network.wifi.get(oldPointerConnId)?.setSessionPointerActive(false)
            deps.onScreen.aimSessionPointer(at: nil)
            runtime.playPointerConnectionId = nil
        }
        if target == .gamepad {
            runtime.playTarget = onScreenSlotId
        }
        if target == .picture {
            playSource.setState(.picture)
            hooks.onPushSlotFlags?()
            cancelPlayGrace()
            syncOnScreenBattery()
            hooks.onSyncDiscovery?()
            return
        }
        if target == .mouse, let connId = runtime.playPointerConnectionId, let conn = deps.network.wifi.get(connId),
           ProtocolConstants.settledSpeaksV5(conn.settledProtocolVersion)
        {
            conn.setSessionPointerActive(true)
            deps.onScreen.aimSessionPointer(at: conn.client)
        } else {
            deps.onScreen.aimTouch(at: deps.pads.source.processor.feed(for: runtime.playTarget))
        }
        deps.onScreen.useAnalogTriggers(hasAnalogTriggers(onScreenEmulateAs))
        playSource.setState(target)
        deps.onScreen.start()
        syncPlayMotion()
        hooks.onPushSlotFlags?()
        evaluatePlayLinkGuard()
        syncOnScreenBattery()
        hooks.onSyncDiscovery?()
    }

    func syncPlayMotion() {
        let onGamepad = playSource.state == .gamepad
        let switchedOn = (hooks.readForwardingFlags?(onScreenSlotId) ?? deps.pads.features.flags).motion
        deps.onScreen.motion(onGamepad && switchedOn && playMotion == .available)
    }
}
