// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Where the phone's mouse screen sends: the PC's own session pointer when it
// speaks protocol 5, else through one of the pads bound to that PC.

import Foundation

package enum MouseAim: Equatable, Sendable {
    /// Straight to the PC's session pointer.
    case sessionPointer
    /// Through the touchpad surface the phone lends this bound pad.
    case pad(String)
}

/// `boundPads` are the pads bound to the PC, in its order. A pad without a
/// touchpad of its own is preferred, since the phone's surface is the only
/// one it has; a PC with no pad bound is aimed at directly.
package func resolveMouseAim(speaksProtocol5: Bool, boundPads: [(id: String, hasTouchpad: Bool)]) -> MouseAim {
    if speaksProtocol5 {
        return .sessionPointer
    }
    guard let pad = boundPads.first(where: { !$0.hasTouchpad }) ?? boundPads.first else { return .sessionPointer }
    return .pad(pad.id)
}
