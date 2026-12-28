// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The HTTP requests a Moonlight host answers (Wolf rest/servers.cpp routes),
// as path and query only: the engine's own HTTP/1.1 client opens the socket,
// plain on the HTTP port or mutual TLS on the HTTPS port. Ports are never
// assumed here; the caller passes what /serverinfo said. Every request
// carries the client's `uniqueid` and, as real clients do, a `uuid` nonce
// so no cache in between answers twice.

import Foundation

/// One request: where, how, and what.
package struct MoonlightHttpRequest: Equatable {
    package var host: String
    package var port: UInt16
    package var tls: Bool
    package var pathAndQuery: String

    package init(host: String, port: UInt16, tls: Bool, pathAndQuery: String) {
        self.host = host
        self.port = port
        self.tls = tls
        self.pathAndQuery = pathAndQuery
    }
}

/// A host as the requests need it.
package struct MoonlightEndpoint: Equatable {
    package var address: String
    package var httpPort: UInt16
    package var httpsPort: UInt16

    package init(address: String, httpPort: UInt16 = MoonlightProtocol.httpPort, httpsPort: UInt16 = MoonlightProtocol.httpsPort) {
        self.address = address
        self.httpPort = httpPort
        self.httpsPort = httpsPort
    }
}

/// What a /launch or /resume asks for (defaults keep controller-only sessions
/// compatible while full streaming passes viewport/FPS/HDR10/surround/Apollo options).
package struct MoonlightLaunchRequest: Equatable, Sendable {
    package static let mode = "1280x720x30"
    /// Stereo: channel mask 0x3 in the high half, two channels in the low.
    package static let surroundAudioInfo = "196610"

    package var appId: String
    /// The 16-byte key the control stream is sealed with, minted per launch.
    package var rikey: Data
    /// Four random bytes read little-endian as a signed 32-bit number and
    /// sent in decimal, as real clients do; a host keys nothing on its sign.
    package var rikeyId: Int32
    package var mode: String
    package var surroundAudioInfo: String
    package var localAudioPlayMode: Int
    package var hdrMode: Bool
    /// Apollo / Vibepollo per-client virtual display extensions.
    package var virtualDisplay: Bool
    package var scaleFactor: Int?
    package var doubleRefresh: Bool

    package init(
        appId: String,
        rikey: Data,
        rikeyId: Int32,
        mode: String = MoonlightLaunchRequest.mode,
        surroundAudioInfo: String = MoonlightLaunchRequest.surroundAudioInfo,
        localAudioPlayMode: Int = 1,
        hdrMode: Bool = false,
        virtualDisplay: Bool = false,
        scaleFactor: Int? = nil,
        doubleRefresh: Bool = false
    ) {
        self.appId = appId
        self.rikey = rikey
        self.rikeyId = rikeyId
        self.mode = mode
        self.surroundAudioInfo = surroundAudioInfo
        self.localAudioPlayMode = localAudioPlayMode
        self.hdrMode = hdrMode
        self.virtualDisplay = virtualDisplay
        self.scaleFactor = scaleFactor
        self.doubleRefresh = doubleRefresh
    }

    package static func surroundInfo(channels: Int) -> String {
        let mask = UInt32(MoonlightStreamConfig.surroundMask(for: channels))
        let packed = (mask << 16) | UInt32(max(channels, 2) & 0xFFFF)
        return String(packed)
    }
}

package enum MoonlightUrls {
    package static func serverInfo(_ endpoint: MoonlightEndpoint, tls: Bool, uniqueId: String, nonce: String) -> MoonlightHttpRequest {
        request(endpoint, tls: tls, path: "/serverinfo", params: [], uniqueId: uniqueId, nonce: nonce)
    }

    package static func pair(_ endpoint: MoonlightEndpoint, tls: Bool, params: [(String, String)], nonce: String) -> MoonlightHttpRequest {
        MoonlightHttpRequest(
            host: endpoint.address,
            port: tls ? endpoint.httpsPort : endpoint.httpPort,
            tls: tls,
            pathAndQuery: "/pair?" + query(params + [("uuid", nonce)])
        )
    }

    package static func appList(_ endpoint: MoonlightEndpoint, uniqueId: String, nonce: String) -> MoonlightHttpRequest {
        request(endpoint, tls: true, path: "/applist", params: [], uniqueId: uniqueId, nonce: nonce)
    }

    package static func launch(
        _ endpoint: MoonlightEndpoint,
        uniqueId: String,
        launch: MoonlightLaunchRequest,
        nonce: String
    ) -> MoonlightHttpRequest {
        var params = [
            ("appid", launch.appId),
            ("mode", launch.mode),
            ("additionalStates", "1"),
            ("sops", "0"),
            ("rikey", hexEncodeLower(launch.rikey)),
            ("rikeyid", String(launch.rikeyId)),
            ("localAudioPlayMode", String(launch.localAudioPlayMode)),
            ("surroundAudioInfo", launch.surroundAudioInfo)
        ]
        if launch.hdrMode {
            params.append(("hdrMode", "1"))
        }
        if launch.virtualDisplay {
            params.append(("virtualDisplay", "1"))
        }
        if let scaleFactor = launch.scaleFactor, scaleFactor > 0 {
            params.append(("scaleFactor", String(scaleFactor)))
        }
        if launch.doubleRefresh {
            params.append(("double_refresh", "1"))
        }
        return request(endpoint, tls: true, path: "/launch", params: params, uniqueId: uniqueId, nonce: nonce)
    }

    /// Joining the session the host already runs for this client: carries the
    /// key, surround ask, explicit `mode` (including `1920x1080x60`), explicit
    /// `hdrMode` (`0` or `1`) so HDR10 -> SDR transitions take effect, and
    /// optional virtual display / double refresh params (`D-103`).
    package static func resume(
        _ endpoint: MoonlightEndpoint,
        uniqueId: String,
        launch: MoonlightLaunchRequest,
        nonce: String
    ) -> MoonlightHttpRequest {
        var params = [
            ("rikey", hexEncodeLower(launch.rikey)),
            ("rikeyid", String(launch.rikeyId)),
            ("surroundAudioInfo", launch.surroundAudioInfo),
            ("mode", launch.mode),
            ("hdrMode", launch.hdrMode ? "1" : "0")
        ]
        if launch.virtualDisplay {
            params.append(("virtualDisplay", "1"))
        }
        if launch.doubleRefresh {
            params.append(("double_refresh", "1"))
        }
        return request(endpoint, tls: true, path: "/resume", params: params, uniqueId: uniqueId, nonce: nonce)
    }

    /// Fetches app box-art PNG/JPEG from Sunshine/Apollo/Vibepollo (`/appasset`).
    package static func appAsset(
        _ endpoint: MoonlightEndpoint,
        appId: String,
        uniqueId: String,
        nonce: String
    ) -> MoonlightHttpRequest {
        request(
            endpoint,
            tls: true,
            path: "/appasset",
            params: [("appid", appId), ("AssetType", "2"), ("AssetIdx", "0")],
            uniqueId: uniqueId,
            nonce: nonce
        )
    }

    /// Apollo / Vibepollo one-time-passphrase pairing request (`/pair?phrase=otp&...`).
    package static func apolloOtpPair(
        _ endpoint: MoonlightEndpoint,
        uniqueId: String,
        otpPassphrase: String,
        deviceName: String,
        nonce: String
    ) -> MoonlightHttpRequest {
        pair(
            endpoint,
            tls: true,
            params: [
                ("uniqueid", uniqueId),
                ("devicename", deviceName),
                ("phrase", "otp"),
                ("otp", otpPassphrase)
            ],
            nonce: nonce
        )
    }

    package static func cancel(_ endpoint: MoonlightEndpoint, uniqueId: String, nonce: String) -> MoonlightHttpRequest {
        request(endpoint, tls: true, path: "/cancel", params: [], uniqueId: uniqueId, nonce: nonce)
    }

    /// `application/x-www-form-urlencoded`: letters, digits and `.-*_` as
    /// they are, a space as `+`, everything else as percent-encoded UTF-8.
    package static func formEncode(_ value: String) -> String {
        var out = ""
        for byte in value.utf8 {
            switch byte {
            case 0x30 ... 0x39, 0x41 ... 0x5A, 0x61 ... 0x7A, 0x2E, 0x2D, 0x2A, 0x5F:
                out.append(Character(UnicodeScalar(byte)))
            case 0x20:
                out.append("+")
            default:
                out.append(String(format: "%%%02X", locale: ProtocolConstants.posixLocale, byte))
            }
        }
        return out
    }

    static func query(_ params: [(String, String)]) -> String {
        params.map { "\($0.0)=\(formEncode($0.1))" }.joined(separator: "&")
    }

    private static func request(
        _ endpoint: MoonlightEndpoint, tls: Bool, path: String, params: [(String, String)], uniqueId: String, nonce: String
    ) -> MoonlightHttpRequest {
        let all = [("uniqueid", uniqueId)] + params + [("uuid", nonce)]
        return MoonlightHttpRequest(
            host: endpoint.address,
            port: tls ? endpoint.httpsPort : endpoint.httpPort,
            tls: tls,
            pathAndQuery: path + "?" + query(all)
        )
    }
}
