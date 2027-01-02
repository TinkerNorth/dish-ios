// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// A PC added by its address: which of the two ways of adding it is taken,
// from the protocol the person named or the one the probe found answering.

import Foundation

package enum CustomConnectRoute: Equatable, Sendable {
    /// Added as a satellite.
    case satellite
    /// Added as a Moonlight-family host, reported as the protocol it speaks.
    case moonlight(HostProtocolKind)
}

/// The route for a protocol the person named; nil when none was named and
/// the probe decides.
package func customConnectRoute(forced: HostProtocolKind?) -> CustomConnectRoute? {
    switch forced {
    case .satellite: .satellite
    case .moonlight: .moonlight(.moonlight)
    case .punktfunk: .moonlight(.punktfunk)
    case nil: nil
    }
}

/// The route for what the probe found answering first; a host nothing
/// answered on is tried as a satellite.
package func customConnectRoute(probed winner: HostProtocolKind?) -> CustomConnectRoute {
    customConnectRoute(forced: winner) ?? .satellite
}
