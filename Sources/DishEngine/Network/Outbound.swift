// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The doors every request of Dish's leaves by; no connection is configured
// anywhere else (`OutboundRulesTests`). A Satellite or a Moonlight host is on
// the person's own network: Dish goes straight to it, past any system or VPN
// proxy, and one budget covers the connect, the handshake and every byte of
// the answer. The internet is asked for published controller data, through
// the system's proxy and with no cookies, cache or locale leak.

import Foundation
import Network

enum Outbound {
    /// How long a request to a host may take in all, unless its caller has less time.
    static let hostBudget: TimeInterval = 5

    /// To a Satellite's HTTPS routes, its certificate judged by `pins`. The resource timeout
    /// is the budget; the request timeout starts again with every byte that arrives.
    static func satelliteSession(budget: TimeInterval, pins: @escaping PinVerifier) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = budget
        configuration.timeoutIntervalForResource = budget
        configuration.waitsForConnectivity = false
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: TofuPinningDelegate(verifier: pins), delegateQueue: nil)
    }

    /// To a host's own socket. A request on it has its budget from `HostExchange`.
    static func hostConnection(to endpoint: NWEndpoint, using parameters: NWParameters) -> NWConnection {
        parameters.setPrivacyContext(straight)
        return NWConnection(to: endpoint, using: parameters)
    }

    /// One shared privacy context for every host socket, as Apple intends contexts to be
    /// reused. It carries a proxy matching only `host.invalid` (RFC 2606), which keeps Apple's
    /// network stack from applying the system's HTTP/SOCKS/PAC proxy to LAN sockets while
    /// matching no real host.
    static let straight: NWParameters.PrivacyContext = {
        var nobodys = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: 1))
        nobodys.matchDomains = ["host.invalid"]
        let context = NWParameters.PrivacyContext(description: "dish.host")
        context.proxyConfigurations = [nobodys]
        return context
    }()

    /// To published internet files: keeps the system proxy, sends no cookies or cache,
    /// and uses one neutral `Accept-Language` for every device. A 15 s idle gap or 60 s
    /// total transfer budget prevents a trickling server from pinning the check open.
    static func internetSession(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["Accept-Language": "*"]
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = false
        if let protocolClasses {
            configuration.protocolClasses = protocolClasses
        }
        return URLSession(configuration: configuration)
    }
}
