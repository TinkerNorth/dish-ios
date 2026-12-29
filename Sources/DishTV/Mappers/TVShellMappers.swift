// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation

/// Pure mappers for `TVShellView` keeping Focus Engine shell-ownership decisions
/// and Screen UI event toast resolution out of SwiftUI views (`V9`, `V11`).
package func tvShellOwnsFocus(isStreaming: Bool, hasActiveModal: Bool) -> Bool {
    !isStreaming || hasActiveModal
}

package func tvMultiStreamErrorMessage(code: String, words: L10n = .app) -> String {
    switch code.uppercased() {
    case ProtocolConstants.v8ErrorVirtualDisplayLimitReached,
         ProtocolConstants.v8ErrorStreamLimitReached,
         ProtocolConstants.v8ErrorCastLimitReached:
        words.virtualDisplayLimitReached
    case ProtocolConstants.v8ErrorVirtualDisplayDriverOutdated:
        words.startNewScreenDriverOutdated
    case ProtocolConstants.v8ErrorVirtualDisplayDriverUnavailable:
        words.startNewScreenDriverMissing
    default:
        words.couldntShowTheScreen
    }
}

package func tvSoundEndedMessage(pcName: String, reason: ScreenEndReason, words: L10n = .app) -> String {
    if reason == .adminStopped {
        return words.stoppedOnPcMessage(pcName)
    }
    return switch ScreenDecisions.soundEnding(for: reason) {
    case .anotherDeviceTookSound: words.anotherDeviceTookTheSound
    case .couldntPlaySound: words.couldntPlayTheSound
    case .soundConnectionLost: words.soundConnectionLost
    case .soundStopped: words.soundStopped
    }
}
