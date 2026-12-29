// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// How long a transient link drop waits before raising the play-screen
/// link-loss guard overlay (5 s disconnect grace).
let playDisconnectGraceNs: UInt64 = 5_000_000_000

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

/// The play screens' facts and intents: a screen opens on the on-screen
/// controller, lends the phone's touchpad to a bound pad, or opens the
/// session-scoped Protocol 5 mouse directly on a PC (working with 0 bound
/// controllers on v5 while preserving v1–v4 slot fallback).
package extension AppModel {

    /// Current skin and PadArrange layouts for the on-screen controller, readable
    /// even while no full-screen play cover is open.
    var onScreenPadPreferences: OnScreenPadPreferencesFact {
        let skin = activePadSkin
        return OnScreenPadPreferencesFact(
            skin: skin,
            landscapeArrangement: padArrange.arrangement(skin: skin, orientation: .landscape),
            uprightArrangement: padArrange.arrangement(skin: skin, orientation: .upright)
        )
    }

    /// The screen on display, the slot or PC it serves, UIPI refusal, link
    /// guard, 5 canonical skins, PadArrange layouts, and switches; nil while closed.
    var playFacts: PlayFacts? {
        guard let screen = playSource.state else { return nil }
        let switches = pads.switches.preferences(for: onScreenSlotId)
        let skin = activePadSkin
        let dest = activePlayDestination
        let connId = activePlayConnectionId
        let refused = connId.flatMap { network.wifi.get($0)?.pointerRefused } ?? false
        return PlayFacts(
            screen: screen,
            target: playTargetFact,
            destination: dest,
            emulateAs: onScreenEmulateAs,
            rumble: switches.rumble,
            motion: switches.motion,
            motionAvailability: playMotion,
            pointerRefused: screen == .mouse && refused,
            linkLost: playLinkLost.state,
            targetConnectionId: connId,
            skin: skin,
            landscapeArrangement: padArrange.arrangement(skin: skin, orientation: .landscape),
            uprightArrangement: padArrange.arrangement(skin: skin, orientation: .upright)
        )
    }

    /// The on-screen controller as the Controllers tab lists it, screen or
    /// no screen; its name is the app's to word unless renamed.
    internal var onScreenFact: [ControllerFact] {
        let switches = pads.switches.preferences(for: onScreenSlotId)
        let carried: [SlotSwitch] = onScreen.hasMotionSensor ? [.motion, .rumble] : [.rumble]
        return [ControllerFact(
            id: onScreenSlotId,
            name: pads.names.name(for: onScreenSlotId) ?? "",
            link: .onScreen,
            batteryPercent: nil,
            destination: destination(slotId: onScreenSlotId),
            emulateAs: onScreenEmulateAs,
            features: carried.map { ControllerFeatureFact(feature: $0, enabled: switches.isOn($0)) },
            motion: motionFact(slotId: onScreenSlotId),
            hostEmulation: network.hub.hostEmulation(slotId: onScreenSlotId),
            surfaces: onScreenPhoneSurfaces
        )]
    }

    /// The mouse, once the on-screen controller's satellite grants it on a
    /// session that is up.
    private var onScreenPhoneSurfaces: [PlayScreen] {
        guard let connectionId = network.hub.bindings[onScreenSlotId], let conn = network.wifi.get(connectionId) else { return [] }
        return onScreenSurfaces(
            sessionUp: sessionIsUp(network.hub.summary(connectionId)?.live),
            hostMouseControl: conn.hostMouseControl
        )
    }

    /// What the on-screen gamepad claims on a satellite: the phone's motion
    /// when it has the sensors, the touchpad screen, the Taptic Engine as
    /// its rumble, and the phone's battery.
    internal var onScreenCapabilities: ControllerCapabilities {
        ControllerCapabilities(hasMotion: onScreen.hasMotionSensor, hasTouchpad: true, hasRumble: true, hasBattery: true)
    }

    /// The screens the phone can lend a pad bound to a satellite.
    internal func phoneSurfaces(slotId: String, capabilities: ControllerCapabilities) -> [PlayScreen] {
        guard let connectionId = network.hub.bindings[slotId], let conn = network.wifi.get(connectionId) else { return [] }
        return lentScreens(
            padHasTouchpad: capabilities.hasTouchpad,
            sessionUp: sessionIsUp(network.hub.summary(connectionId)?.live),
            typeOffersDs4: conn.typeOffersDs4(for: slotId),
            hostMouseControl: conn.hostMouseControl
        )
    }

    /// The screen the phone lends the slot right now, for its descriptor.
    internal func phoneSurface(on slotId: String) -> PhoneSurface? {
        guard playPointerConnectionId == nil, slotId == playTarget else { return nil }
        switch playSource.state {
        case .touchpad: return .touchpad
        case .mouse: return .mouse
        case .gamepad, .picture, nil: return nil
        }
    }

    /// Aim the phone's touchpad or mouse at a pad before its screen opens.
    func aimPlay(at slotId: String) {
        guard playSource.state == nil else { return }
        playPointerConnectionId = nil
        playTarget = slotId
    }

    /// Aim the phone's mouse directly at a PC (Protocol 5 session-scoped
    /// `MSG_POINTER 0x0016` works with 0 bound controllers; falls back to a
    /// bound slot on Satellite v1–v4).
    func aimMouse(at connectionId: String) {
        guard playSource.state == nil else { return }
        aimMouseTarget(at: connectionId)
    }

    private func aimMouseTarget(at connectionId: String) {
        if let conn = network.wifi.get(connectionId),
           ProtocolConstants.settledSpeaksV5(conn.settledProtocolVersion)
        {
            playPointerConnectionId = connectionId
            return
        }
        let boundSlots = network.hub.summary(connectionId)?.boundSlotIds ?? []
        let preferredSlot = boundSlots.first { slotId in
            !(pads.slots.first { $0.id == slotId }?.capabilities.hasTouchpad ?? false)
        } ?? boundSlots.first
        if let boundSlot = preferredSlot {
            playPointerConnectionId = nil
            playTarget = boundSlot
        } else {
            playPointerConnectionId = connectionId
        }
    }

    func openPlay(_ screen: PlayScreen) {
        switch screen {
        case .picture: openPicture()
        case .gamepad: openGamepad()
        case .touchpad: openTouchpad()
        case .mouse: openMouse()
        }
    }

    func openPicture() {
        show(.picture)
    }

    func openGamepad() {
        show(.gamepad)
    }

    func openTouchpad() {
        show(.touchpad)
    }

    func openMouse() {
        if playPointerConnectionId == nil, let picturePcId = screen.activePicturePcId {
            aimMouseTarget(at: picturePcId)
        }
        show(.mouse)
    }

    /// Open Mouse directly for a specific PC connection id (P5 zero-pad on v5).
    func openMouse(for connectionId: String) {
        aimMouse(at: connectionId)
        openMouse()
    }

    /// The screen closed: what it held is released, any active live picture
    /// stream stops, and the aim returns to the on-screen controller.
    func closePlay() {
        if playSource.state != nil {
            onScreen.stop()
            onScreen.aimSessionPointer(at: nil)
            if let pointerConnId = playPointerConnectionId {
                network.wifi.get(pointerConnId)?.setSessionPointerActive(false)
            }
            playPointerConnectionId = nil
            playSource.setState(nil)
            playTarget = onScreenSlotId
            cancelPlayGrace()
            pushSlotFlags()
            syncOnScreenBattery()
            syncContinuousDiscovery()
        }
        if screen.activePicturePcId != nil {
            closePicturePlay()
        }
    }

    func setPlayRumble(_ on: Bool) {
        setControllerFeature(slotId: onScreenSlotId, .rumble, enabled: on)
    }

    func setPlayMotion(_ on: Bool) {
        setControllerFeature(slotId: onScreenSlotId, .motion, enabled: on)
        syncPlayMotion()
    }

    func setPlayEmulateAs(_ pad: EmulatedPad) {
        pads.types.setType(pad, for: onScreenSlotId)
        onScreen.useAnalogTriggers(hasAnalogTriggers(pad))
        syncPlayMotion()
    }

    // MARK: - 5 Canonical Skins & PadArrange (D-73)

    func setPadSkin(_ skin: PadSkin) {
        padArrange.setSkin(skin)
    }

    func updatePadCluster(
        skin: PadSkin,
        orientation: PadArrangeOrientation,
        cluster: PadCluster,
        offsetX: Double,
        offsetY: Double,
        scale: Double,
        visible: Bool
    ) {
        padArrange.update(skin: skin, orientation: orientation, cluster: cluster) { layout in
            layout.offsetX = offsetX
            layout.offsetY = offsetY
            layout.scale = scale
            layout.visible = visible
        }
    }

    func resetPadArrange(skin: PadSkin, orientation: PadArrangeOrientation) {
        padArrange.reset(skin: skin, orientation: orientation)
    }

    /// Reconnects the PC served by the active play screen after a link drop.
    func reconnectPlayTarget() {
        guard let connId = activePlayConnectionId else { return }
        reconnect(connId)
    }

    /// Stop gamepad: the screen closes and the binding stays.
    func stopOnScreenGamepad() {
        closePlay()
    }

    func onScreenPad(_ event: OnScreenPadEvent) {
        onScreen.apply(event)
    }

    /// A tap on the gamepad's touchpad: a click, let go by the loop.
    func tapOnScreenTouchpad() {
        onScreen.tapTouchpad()
    }

    func onScreenTouch(_ event: TouchSurfaceEvent) {
        onScreen.touch(event)
    }

    /// Setup bound the on-screen controller: it takes the emulation and the
    /// Motion switch the walk picked.
    internal func adoptOnScreen(_ draft: SetupDraft) {
        guard draft.input == .onScreen else { return }
        pads.types.setType(draft.emulateAs, for: onScreenSlotId)
        setControllerFeature(slotId: onScreenSlotId, .motion, enabled: draft.motion)
    }

    /// Re-syncs the Protocol 5 session-scoped pointer client when a session
    /// reconnects or rotates while the Mouse screen is open.
    internal func syncPlaySessionPointer() {
        guard playSource.state == .mouse, let connId = playPointerConnectionId else { return }
        let conn = network.wifi.get(connId)
        let speaksV5 = conn.map { ProtocolConstants.settledSpeaksV5($0.settledProtocolVersion) } ?? false
        onScreen.aimSessionPointer(at: speaksV5 ? conn?.client : nil)
    }

    /// Evaluates the 5-second disconnect grace for an active play surface:
    /// if the served connection drops, arms a 5 s timer before raising the
    /// link-loss guard overlay; if the connection returns, cancels immediately.
    internal func evaluatePlayLinkGuard() {
        guard playSource.state != nil, let connId = activePlayConnectionId else {
            cancelPlayGrace()
            return
        }
        let isLive = network.hub.summary(connId)?.live == .connected
        if isLive {
            cancelPlayGrace()
            return
        }
        guard playGraceTask == nil, !playLinkLost.state else { return }
        playGraceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: playDisconnectGraceNs)
            guard !Task.isCancelled, let self else { return }
            playGraceTask = nil
            if playSource.state != nil,
               let currentId = activePlayConnectionId,
               network.hub.summary(currentId)?.live != .connected
            {
                playLinkLost.setState(true)
            }
        }
    }

    private func cancelPlayGrace() {
        playGraceTask?.cancel()
        playGraceTask = nil
        if playLinkLost.state {
            playLinkLost.setState(false)
        }
    }

    private var activePadSkin: PadSkin {
        padArrange.skinOverride ?? PadSkin(emulatedPad: onScreenEmulateAs)
    }

    private var activePlayConnectionId: String? {
        if let connId = playPointerConnectionId {
            return connId
        }
        return network.hub.bindings[playTarget]
    }

    private var activePlayDestination: DestinationFact? {
        if let connId = playPointerConnectionId, let row = network.hub.summary(connId) {
            return DestinationFact(id: row.id, name: row.recordName, health: linkHealth(row.live))
        }
        return destination(slotId: playTarget)
    }

    /// The slot the phone's touches serve, as the play screens word it.
    private var playTargetFact: PlayTarget {
        guard playTarget != onScreenSlotId else { return .onScreen }
        let name = pads.names.name(for: playTarget) ?? pads.slots.first { $0.id == playTarget }?.name ?? playTarget
        return .pad(id: playTarget, name: name)
    }

    private var onScreenEmulateAs: EmulatedPad {
        pads.types.typeFor(onScreenSlotId) ?? InputKind.onScreen.defaultEmulation
    }

    private var playMotion: PlayMotion {
        guard onScreenEmulateAs.hasMotion else { return .padHasNone }
        guard onScreen.hasMotionSensor else { return .phoneHasNone }
        return .available
    }

    /// A screen opens on the on-screen controller, on a bound pad, or directly
    /// on a Protocol 5 PC's session pointer (`MSG_POINTER 0x0016`).
    private func show(_ screen: PlayScreen) {
        let previous = playSource.state
        guard previous != screen else { return }
        if previous != nil {
            onScreen.stop()
            if let oldPointerConnId = playPointerConnectionId, screen != .mouse {
                network.wifi.get(oldPointerConnId)?.setSessionPointerActive(false)
                onScreen.aimSessionPointer(at: nil)
                playPointerConnectionId = nil
            }
        }
        if screen == .gamepad || screen == .picture || screen == .touchpad,
           let oldPointerConnId = playPointerConnectionId
        {
            network.wifi.get(oldPointerConnId)?.setSessionPointerActive(false)
            onScreen.aimSessionPointer(at: nil)
            playPointerConnectionId = nil
        }
        if screen == .gamepad {
            playTarget = onScreenSlotId
        }
        if screen == .picture {
            playSource.setState(.picture)
            pushSlotFlags()
            cancelPlayGrace()
            syncOnScreenBattery()
            syncContinuousDiscovery()
            return
        }
        if screen == .mouse, let connId = playPointerConnectionId, let conn = network.wifi.get(connId),
           ProtocolConstants.settledSpeaksV5(conn.settledProtocolVersion)
        {
            conn.setSessionPointerActive(true)
            onScreen.aimSessionPointer(at: conn.client)
        } else {
            onScreen.aimTouch(at: pads.source.processor.feed(for: playTarget))
        }
        onScreen.useAnalogTriggers(hasAnalogTriggers(onScreenEmulateAs))
        playSource.setState(screen)
        onScreen.start()
        syncPlayMotion()
        pushSlotFlags()
        evaluatePlayLinkGuard()
        syncOnScreenBattery()
        syncContinuousDiscovery()
    }

    /// Gates the 1 Hz on-screen `DeviceBatteryCadence` timer to active play
    /// screens or a live bound PC so an idle app triggers zero 1 Hz wakeups.
    internal func syncOnScreenBattery() {
        let boundLive = network.hub.bindings[onScreenSlotId].flatMap { network.hub.summary($0)?.live } == .connected
        let playing = playSource.state != nil
        if boundLive || playing {
            onScreenBattery.start(onScreenSlotId)
        } else {
            onScreenBattery.stop(onScreenSlotId)
        }
    }

    /// The phone's motion runs while the gamepad is on screen, its Motion
    /// switch is on, and the emulated pad and the phone both carry motion.
    private func syncPlayMotion() {
        let onGamepad = playSource.state == .gamepad
        let switchedOn = forwardingFlags(slotId: onScreenSlotId).motion
        let available = playMotion == .available
        onScreen.motion(onGamepad && switchedOn && available)
    }

    func closePlayOverlaySubmenu(_ submenu: PlayOverlaySubmenu) {
        screen.closePlayOverlaySubmenu(submenu)
    }

    func dismissPlayOverlayConfirmation() {
        screen.dismissPlayOverlayConfirmation()
    }

    func activePlayControlMode(for screenPlay: ScreenPlayFacts) -> PlayControlMode? {
        guard let pcId = screenPlay.activePicturePcId else { return nil }
        return resolvedPlayControlMode(for: pcId, appId: screenPlay.pictureAppId, isDesktop: screenPlay.pictureAppIsDesktop)
    }

    @discardableResult
    func hideGamepadOverlayForPhysicalController(for pcId: String, appId: String?, isDesktop: Bool) -> Bool {
        guard resolvedPlayControlMode(for: pcId, appId: appId, isDesktop: isDesktop).showsGamepad else {
            return false
        }
        let appKey = "\(pcId)::\(appId ?? "default")"
        var next = sessionControlModes.state
        next[appKey] = PlayControlMode.none
        sessionControlModes.set(next)
        return true
    }

    func clearSessionControlModes(for pcId: String) {
        let prefix = "\(pcId)::"
        let filtered = sessionControlModes.state.filter { !$0.key.hasPrefix(prefix) }
        if filtered.count != sessionControlModes.state.count {
            sessionControlModes.set(filtered)
        }
    }
}
