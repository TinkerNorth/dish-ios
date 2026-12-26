// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Protocol 6 screen streaming knobs and helpers on `FakeSatellite`.
extension FakeSatellite {

    var screenSupported: Bool {
        get { store.with { $0.screenSupported } }
        set { store.with { $0.screenSupported = newValue } }
    }

    var soundSupported: Bool {
        get { store.with { $0.soundSupported } }
        set { store.with { $0.soundSupported = newValue } }
    }

    var allowScreen: Bool {
        get { store.with { $0.allowScreen } }
        set { store.with { $0.allowScreen = newValue } }
    }

    var screenDenyReason: String {
        get { store.with { $0.screenDenyReason } }
        set { store.with { $0.screenDenyReason = newValue } }
    }

    var screenStateJSON: String? {
        get { store.with { $0.screenStateJSON } }
        set { store.with { $0.screenStateJSON = newValue } }
    }

    var screenTargetsJSON: String {
        get { store.with { $0.screenTargetsJSON } }
        set { store.with { $0.screenTargetsJSON = newValue } }
    }

    var screenPostHandler: (@Sendable ([String: Any]) -> (status: Int, body: String))? {
        get { store.with { $0.screenPostHandler } }
        set { store.with { $0.screenPostHandler = newValue } }
    }

    var screenDeleteAppHandler: (@Sendable (String) -> (status: Int, body: String))? {
        get { store.with { $0.screenDeleteAppHandler } }
        set { store.with { $0.screenDeleteAppHandler = newValue } }
    }

    var screenDeleteAppForceHandler: (@Sendable (String, Bool) -> (status: Int, body: String))? {
        get { store.with { $0.screenDeleteAppForceHandler } }
        set { store.with { $0.screenDeleteAppForceHandler = newValue } }
    }

    var screenPosts: [[String: Any]] {
        store.with { $0.screenPosts }
    }

    var screenDeletes: [String] {
        store.with { $0.screenDeletes }
    }

    var screenForceDeletes: [String] {
        store.with { $0.screenForceDeletes }
    }

    var screenTargetGets: Int {
        store.with { $0.screenTargetGets }
    }

    var screenRequestLog: [String] {
        store.with { $0.screenRequestLog }
    }

    var lastScreenAcceptLanguage: String? {
        store.with { $0.lastScreenAcceptLanguage }
    }

    var activeScreenStreamId: UInt32? {
        get { store.with { $0.activeScreenStreamId } }
        set { store.with { $0.activeScreenStreamId = newValue } }
    }

    var lastScreenRequested: Bool {
        store.with { $0.lastScreenRequested }
    }

    var screenEpoch: UInt32 {
        get { store.with { $0.screenEpoch } }
        set { store.with { $0.screenEpoch = newValue } }
    }

    /// Flip `allowScreen` and bump the session epoch so the next heartbeat ack triggers reconcile.
    func toggleAllowScreen(_ allow: Bool, denyReason: String = "disabledByHost") {
        store.with { state in
            state.allowScreen = allow
            state.screenDenyReason = denyReason
            state.epoch &+= 1
        }
    }

    /// Push a protocol 6 `0x0018 SCREEN_STATE` datagram on UDP 9876.
    @discardableResult
    func sendScreenStateNotice(epoch: UInt32) -> Bool {
        store.with { $0.screenEpoch = epoch }
        return udp.sendToActive(opcode: FakeSatelliteOpcode.screenState, payload: FakeSatelliteCrypto.be32(epoch))
    }
}
