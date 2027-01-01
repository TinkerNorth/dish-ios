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

/// What the shell draws: its tabs, or the stream in front of them. Under a
/// stream the tabs stay where they were, unseen and out of reach, and a toast
/// waits.
package struct TVShellLayers {
    package let tabsOpacity: Double
    package let tabsEnabled: Bool
    package let showsPlayCover: Bool
    package let toast: TVToastMessage?
}

package func tvShellLayers(isStreaming: Bool, toast: TVToastMessage?) -> TVShellLayers {
    TVShellLayers(
        tabsOpacity: isStreaming ? 0 : 1,
        tabsEnabled: !isStreaming,
        showsPlayCover: isStreaming,
        toast: isStreaming ? nil : toast
    )
}

/// The toast for controllers a PC bound on its own: one is named, several are counted.
package func tvControllersAutoBoundMessage(names: [String], pcName: String, words: L10n = .app) -> String {
    if names.count == 1, let name = names.first {
        return words.controllerBoundToPC(name, pcName)
    }
    return words.controllersBoundToPC(names.count, pcName)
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
