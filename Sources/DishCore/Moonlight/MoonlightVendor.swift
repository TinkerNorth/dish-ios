// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Host server implementation classified from `/serverinfo` XML, mDNS service
/// type, or probe banners (D-98 universal multi-protocol client).
package enum HostSoftwareKind: String, Codable, Equatable, Sendable, CaseIterable {
    case satellite
    case apollo
    case vibepollo
    case sunshine
    case wolf
    case punktfunk
    case gamestream

    /// Canonical user-facing vendor name shown in pairing guidance and diagnostics.
    package var displayName: String {
        switch self {
        case .satellite: "Satellite"
        case .apollo: "Apollo"
        case .vibepollo: "Vibepollo"
        case .sunshine: "Sunshine"
        case .wolf: "Wolf"
        case .punktfunk: "Punktfunk"
        case .gamestream: "Moonlight host"
        }
    }

    /// True for hosts exposing Sunshine/Apollo/Vibepollo web UI on HTTPS port 47990.
    package var hasSunshineWebUi: Bool {
        switch self {
        case .apollo, .vibepollo, .sunshine: true
        case .satellite, .wolf, .punktfunk, .gamestream: false
        }
    }

    /// True for Apollo / Vibepollo hosts supporting virtual displays, OTP
    /// pairing, clipboard sync, double-refresh, and per-client permissions.
    package var supportsApolloExtensions: Bool {
        self == .apollo || self == .vibepollo
    }
}

/// Transport protocol family available for connecting to a PC (D-98).
package enum HostProtocolKind: String, Codable, Equatable, Sendable, Hashable, CaseIterable {
    case satellite
    case punktfunk
    case moonlight

    /// Default priority order when a single LAN PC advertises multiple protocols
    /// and neither is explicitly chosen or already paired.
    package var defaultPriority: Int {
        switch self {
        case .satellite: 0
        case .punktfunk: 1
        case .moonlight: 2
        }
    }
}

/// Bitmask decoded from `/serverinfo` `<ServerCodecModeSupport>`.
package struct MoonlightCodecSupport: OptionSet, Equatable, Sendable {
    package let rawValue: UInt32

    package init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    package static let h264 = MoonlightCodecSupport(rawValue: 0x0001)
    package static let h264High8Chroma444 = MoonlightCodecSupport(rawValue: 0x0004)
    package static let hevc = MoonlightCodecSupport(rawValue: 0x0100)
    package static let hevcMain10 = MoonlightCodecSupport(rawValue: 0x0200)
    package static let hevcRext8Chroma444 = MoonlightCodecSupport(rawValue: 0x0400)
    package static let hevcRext10Chroma444 = MoonlightCodecSupport(rawValue: 0x0800)
    package static let av1Main8 = MoonlightCodecSupport(rawValue: 0x0001_0000)
    package static let av1Main10 = MoonlightCodecSupport(rawValue: 0x0002_0000)
    package static let av1High8Chroma444 = MoonlightCodecSupport(rawValue: 0x0004_0000)
    package static let av1High10Chroma444 = MoonlightCodecSupport(rawValue: 0x0008_0000)

    package var supportsHevc: Bool {
        contains(.hevc) || contains(.hevcMain10)
    }

    package var supportsHdr10: Bool {
        contains(.hevcMain10) || contains(.av1Main10)
    }

    package var supportsAv1: Bool {
        contains(.av1Main8) || contains(.av1Main10)
    }

    package var supportsChroma444: Bool {
        contains(.h264High8Chroma444) || contains(.hevcRext8Chroma444) || contains(.hevcRext10Chroma444)
            || contains(.av1High8Chroma444) || contains(.av1High10Chroma444)
    }
}

/// Classifies a Moonlight-compatible host from its `/serverinfo` XML metadata.
package enum MoonlightVendorClassifier {
    package static let defaultSunshineWebUiPort: UInt16 = 47990

    package static func classify(
        hostname: String,
        appVersion: String?,
        gfeVersion: String?,
        apolloVersion: String?,
        vibepolloVersion: String?,
        vendorTag: String?,
        permissionMask: UInt32?
    ) -> HostSoftwareKind {
        let joined = [vendorTag, vibepolloVersion, apolloVersion, gfeVersion, appVersion, hostname]
            .compactMap(\.self)
            .joined(separator: " ")
            .lowercased()
        if vibepolloVersion != nil || joined.contains("vibepollo") {
            return .vibepollo
        }
        if apolloVersion != nil || permissionMask != nil || joined.contains("apollo") {
            return .apollo
        }
        if joined.contains("punktfunk") {
            return .punktfunk
        }
        if joined.contains("wolf") {
            return .wolf
        }
        if joined.contains("sunshine") || (appVersion?.hasPrefix("7.1.") == true) {
            return .sunshine
        }
        return .gamestream
    }

    package static func webUiUrl(for address: String, kind: HostSoftwareKind, port: UInt16? = nil) -> URL? {
        guard kind.hasSunshineWebUi, !address.isEmpty else { return nil }
        let host = address.contains(":") && !address.hasPrefix("[") ? "[\(address)]" : address
        let resolvedPort = port ?? defaultSunshineWebUiPort
        return URL(string: "https://\(host):\(resolvedPort)")
    }
}
