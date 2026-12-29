// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Reasons a screen or sound viewing ended (`satellite/docs/contract.md`, "Ending").
/// Unknown bytes or wire strings read as `.stopped`.
package enum ScreenEndReason: UInt8, Equatable, Sendable, CaseIterable {
    case appExited = 1
    case launchFailed = 2
    case closed = 3
    case stopped = 4
    case takenOver = 5
    case disabledByHost = 6
    case captureFailed = 7
    case encoderFailed = 8
    case viewerLost = 9
    case sessionClosed = 10
    case shutdown = 11
    case restarted = 12
    case viewerFailed = 13
    case adminStopped = 14

    package var wireName: String {
        switch self {
        case .appExited: "appExited"
        case .launchFailed: "launchFailed"
        case .closed: "closed"
        case .stopped: "stopped"
        case .takenOver: "takenOver"
        case .disabledByHost: "disabledByHost"
        case .captureFailed: "captureFailed"
        case .encoderFailed: "encoderFailed"
        case .viewerLost: "viewerLost"
        case .sessionClosed: "sessionClosed"
        case .shutdown: "shutdown"
        case .restarted: "restarted"
        case .viewerFailed: "viewerFailed"
        case .adminStopped: "adminStopped"
        }
    }

    package init(wireByte: UInt8) {
        self = ScreenEndReason(rawValue: wireByte) ?? .stopped
    }

    package init(wireName: String) {
        switch wireName {
        case "appExited": self = .appExited
        case "launchFailed": self = .launchFailed
        case "closed": self = .closed
        case "stopped": self = .stopped
        case "takenOver": self = .takenOver
        case "disabledByHost": self = .disabledByHost
        case "captureFailed": self = .captureFailed
        case "encoderFailed": self = .encoderFailed
        case "viewerLost": self = .viewerLost
        case "sessionClosed": self = .sessionClosed
        case "shutdown": self = .shutdown
        case "restarted": self = .restarted
        case "viewerFailed": self = .viewerFailed
        case "adminStopped": self = .adminStopped
        default: self = .stopped
        }
    }
}

/// In-band UDP 9880 `AudioHeader` channel-layout flags (`ERR-WIRE-20`).
package extension MediaFlags {
    static let audioChannelShift: UInt8 = 2
    static let audioChannelMask: UInt8 = 0x0C
    static let audioChannelUnspecified: UInt8 = 0x00
    static let audioChannelStereo: UInt8 = 0x04
    static let audioChannelSurround51: UInt8 = 0x08
    static let audioChannelSurround71: UInt8 = 0x0C
}

package extension ScreenWire {
    /// Decodes in-band audio channel count from `AudioHeader.flags` bits `2..3`.
    /// Returns `nil` for `0x00` (legacy/unspecified — retain negotiated count).
    @inlinable
    static func audioChannels(fromFlags flags: UInt8) -> Int? {
        switch flags & MediaFlags.audioChannelMask {
        case MediaFlags.audioChannelStereo: 2
        case MediaFlags.audioChannelSurround51: 6
        case MediaFlags.audioChannelSurround71: 8
        default: nil
        }
    }

    /// Encodes `2`, `6`, or `8` channels into `AudioHeader.flags` bits `2..3`.
    @inlinable
    static func audioChannelFlags(for channels: Int) -> UInt8 {
        switch channels {
        case 2: MediaFlags.audioChannelStereo
        case 6: MediaFlags.audioChannelSurround51
        case 8: MediaFlags.audioChannelSurround71
        default: MediaFlags.audioChannelUnspecified
        }
    }
}
