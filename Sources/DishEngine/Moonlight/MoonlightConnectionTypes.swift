// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// What the Moonlight manager tells the app, as data; the app words each case.
package enum MoonlightConnectionEvent: Equatable {
    case pairingPinReady(host: MoonlightHost, pin: String)
    case paired(MoonlightHost)
    case pairingFailed(host: MoonlightHost, reason: MoonlightPairingFailure)
    case hostReplaced(MoonlightHost)
    case appAlreadyRunning(host: MoonlightHost, resumable: Bool)
    case rejoinRefused(MoonlightHost)
    case launchRefused(host: MoonlightHost, message: String)
    case setupFailed(MoonlightHost)
    case hostFull(MoonlightHost)
    case endedByHost(MoonlightHost)
    case appCloseRequested(MoonlightHost)
    case noHostAnswered(address: String)
    case noAppsAvailable(MoonlightHost)
    case appRemoved(host: MoonlightHost, appName: String)
}

/// Why a pairing did not end in trust: which phase gave up, how, and the
/// host's own words when it had any.
package struct MoonlightPairingFailure: Equatable {
    package enum Kind: Equatable {
        case noIdentity
        case noCertificate
        case noChallengeResponse
        case noPairingSecret
        case hostNotAuthentic
        case notConfirmed
    }

    package var phase: Int
    package var kind: Kind
    package var httpStatus: Int
    package var hostSaid: String

    package init(phase: Int, kind: Kind, httpStatus: Int, hostSaid: String) {
        self.phase = phase
        self.kind = kind
        self.httpStatus = httpStatus
        self.hostSaid = hostSaid
    }
}

/// How far a host is trusted, as of the last time it was asked.
enum MoonlightTrustState: Equatable {
    case checking
    case paired
    case notPaired
    case unreachable
    case remembered
    case trustLost
    case replaced
}

struct MoonlightProbe: Equatable {
    var trust: MoonlightTrustState = .checking
    var apps: [MoonlightApp] = []
    var appsFetched = false
    var appsFailed = false
    var currentGame = 0

    static let forgotten = MoonlightProbe(trust: .notPaired)
}

/// One binding's claim on a host session: which slot, and what pad to announce for it.
struct MoonlightPadRequest: Equatable {
    var slotId: String
    var announced: MoonlightAnnouncedPad
}

typealias MoonlightPairingIdentity = MoonlightClientIdentity & MoonlightSignatureVerifier

/// One attempt at a host's session, from the first probe to the teardown.
@MainActor
final class MoonlightSessionAttempt {
    var probe = MoonlightProbe()
    var appId = ""
    var appName = ""
    var rikey = Data()
    var rikeyId: Int32 = 0
    var streamConfig = MoonlightStreamConfig()
    var virtualDisplay = false
    var doubleRefresh = false
    var wantsVideoMedia = false
    var rtsp: (any MoonlightRtspStepping)?
    var session: (any MoonlightLiveSession)?
    var pinger: MoonlightMediaPinger?
    var launched = false
    var wentLive = false
    var lastPadLeftLive = false
    var hostMessage = ""
}

struct MoonlightDiffKey: Equatable {
    let id: String
    let name: String
    let address: String
    let httpPort: UInt16
    let httpsPort: UInt16
    let uniqueId: String
    let manual: Bool
}

func moonlightDiffKeys(_ hosts: [MoonlightHost]) -> [MoonlightDiffKey] {
    hosts.map {
        MoonlightDiffKey(
            id: $0.id,
            name: $0.name,
            address: $0.address,
            httpPort: $0.httpPort,
            httpsPort: $0.httpsPort,
            uniqueId: $0.uniqueId,
            manual: $0.manual
        )
    }
}
