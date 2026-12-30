// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The kind of host a stream's sound route is carried out on.
package enum PlayAudioHost: Equatable, Sendable, CaseIterable {
    /// A Moonlight host: its sound is here or nowhere.
    case moonlight
    /// A satellite with a protocol 8 stream of this device's own.
    case satelliteStream
    case satellite
}

/// What the PC is asked once a route is picked.
package enum PlayAudioCommand: Equatable, Sendable {
    case none
    case patchStreamRoute(StreamAudioRouteV8)
    case soundWithPicture
    case soundOff
}

/// A picked route, carried out: the local mute it sets (nil leaves the mute
/// as it is) and what the PC is asked.
package struct PlayAudioRoutePlan: Equatable, Sendable {
    package let mutedHere: Bool?
    package let command: PlayAudioCommand

    package init(mutedHere: Bool?, command: PlayAudioCommand) {
        self.mutedHere = mutedHere
        self.command = command
    }
}

package func planPlayAudioRoute(_ choice: PlayAudioRouteChoice, on host: PlayAudioHost) -> PlayAudioRoutePlan {
    if host == .moonlight {
        return PlayAudioRoutePlan(mutedHere: choice == .off, command: .none)
    }
    let ownStream = host == .satelliteStream
    switch choice {
    case .withScreen, .bringHere:
        return PlayAudioRoutePlan(mutedHere: false, command: ownStream ? .patchStreamRoute(.withStream) : .soundWithPicture)
    case .both:
        return PlayAudioRoutePlan(mutedHere: false, command: ownStream ? .patchStreamRoute(.both) : .soundWithPicture)
    case .pcOnly:
        return PlayAudioRoutePlan(mutedHere: nil, command: ownStream ? .patchStreamRoute(.pcOnly) : .soundOff)
    case .off:
        return PlayAudioRoutePlan(mutedHere: nil, command: ownStream ? .patchStreamRoute(.off) : .soundOff)
    }
}
