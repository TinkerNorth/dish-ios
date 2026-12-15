// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import Foundation

/// Prefill fields for `dish://custom-connection` (`N-12`): strictly prefill-only,
/// never auto-submitted or auto-connected.
struct CustomConnectionPrefill: Hashable, Sendable {
    let transport: CustomConnectionTransport
    let address: String
    let udpPort: String

    init(transport: CustomConnectionTransport = .satellite, address: String = "", udpPort: String = "") {
        self.transport = transport
        self.address = address
        self.udpPort = udpPort
    }
}

/// Every `dish://` deep link Dish accepts (`N-12`). Pure navigation and prefill
/// only: no URL ever mutates bindings, forgets a PC, submits a PIN, auto-connects
/// a custom address, or bypasses the Local Network primer (`D-67`, `D-83.1`).
enum DishURLRoute: Equatable, Sendable {
    case home
    case controllers
    case controller(id: String)
    case connections
    case pc(id: String)
    case settings
    case diagnostics
    case setup
    case scan
    case customConnection(CustomConnectionPrefill?)
    case play(PlayScreen)
    case dim
}

/// Pure navigation plan produced by routing a `DishURLRoute`.
struct DishURLPlan: Equatable {
    let events: [NavigationEvent]
    let startScan: Bool
}

private let maxURLValueLength = 255
private let validPortRange = 1 ... 65535

/// Parses a `dish://` URL into a safe, non-mutating route; rejects unknown
/// schemes, unknown routes, extra mutating path segments, and control characters.
func parseDishURL(_ url: URL) -> DishURLRoute? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == "dish",
          let host = components.host?.lowercased(), !host.isEmpty else
    {
        return nil
    }
    let segments = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    return routeFor(host: host, segments: segments, queryItems: components.queryItems ?? [])
}

private func routeFor(host: String, segments: [String], queryItems: [URLQueryItem]) -> DishURLRoute? {
    switch host {
    case "home": segments.isEmpty ? .home : nil
    case "controllers": segments.isEmpty ? .controllers : nil
    case "controller": singleIdentifier(segments).map(DishURLRoute.controller)
    case "connections": segments.isEmpty ? .connections : nil
    case "pc": singleIdentifier(segments).map(DishURLRoute.pc)
    case "settings": segments.isEmpty ? .settings : nil
    case "diagnostics": segments.isEmpty ? .diagnostics : nil
    case "setup": segments.isEmpty ? .setup : nil
    case "scan": segments.isEmpty ? .scan : nil
    case "custom-connection": segments.isEmpty ? customConnectionRoute(queryItems) : nil
    case "play": playRoute(segments)
    case "dim": segments.isEmpty ? .dim : nil
    default: nil
    }
}

private func playRoute(_ segments: [String]) -> DishURLRoute? {
    guard segments.count == 1 else { return nil }
    switch segments[0].lowercased() {
    case "gamepad": return .play(.gamepad)
    case "touchpad": return .play(.touchpad)
    case "mouse": return .play(.mouse)
    default: return nil
    }
}

private func singleIdentifier(_ segments: [String]) -> String? {
    guard segments.count == 1, let id = sanitizedValue(segments[0]), !id.isEmpty else { return nil }
    return id
}

private func customConnectionRoute(_ queryItems: [URLQueryItem]) -> DishURLRoute? {
    guard !queryItems.isEmpty else { return .customConnection(nil) }
    var values: [String: String] = [:]
    for item in queryItems {
        let key = item.name.lowercased()
        if let raw = item.value, let clean = sanitizedValue(raw), !clean.isEmpty {
            values[key] = clean
        }
    }
    guard let transport = parseTransport(values["transport"]) else { return nil }
    let address = combinedAddress(hostOrAddress: values["address"] ?? values["host"] ?? "", port: values["port"])
    let udpPort = transport == .satellite ? sanitizedPort(values["udp"] ?? values["udpport"]) : ""
    if address.isEmpty, udpPort.isEmpty, values["transport"] == nil {
        return .customConnection(nil)
    }
    return .customConnection(CustomConnectionPrefill(transport: transport, address: address, udpPort: udpPort))
}

private func parseTransport(_ raw: String?) -> CustomConnectionTransport? {
    guard let raw else { return .satellite }
    switch raw.lowercased() {
    case "satellite": return .satellite
    case "moonlight": return .moonlight
    default: return nil
    }
}

private func combinedAddress(hostOrAddress: String, port: String?) -> String {
    guard !hostOrAddress.isEmpty else { return "" }
    let cleanPort = sanitizedPort(port)
    guard !cleanPort.isEmpty else { return hostOrAddress }
    if hostOrAddress.contains("]:") {
        return hostOrAddress
    }
    if hostOrAddress.contains(":"), !hostOrAddress.hasPrefix("[") {
        let colonCount = hostOrAddress.count(where: { $0 == ":" })
        if colonCount == 1 {
            return hostOrAddress
        }
        return "[\(hostOrAddress)]:\(cleanPort)"
    }
    return "\(hostOrAddress):\(cleanPort)"
}

private func sanitizedPort(_ raw: String?) -> String {
    guard let raw, let number = Int(raw), validPortRange.contains(number) else { return "" }
    return String(number)
}

private func sanitizedValue(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count <= maxURLValueLength,
          !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
    return trimmed
}

/// Translates a parsed `DishURLRoute` into navigation events and whether a
/// primer-safe Local Network scan may begin (`canScan` MUST be false unless
/// `localNetworkPrimed && localNetwork != .denied`).
func dishURLPlan(_ route: DishURLRoute, canScan: Bool) -> DishURLPlan {
    switch route {
    case .home:
        return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.home)], startScan: false)
    case .controllers:
        return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.controllers)], startScan: false)
    case let .controller(id):
        return DishURLPlan(
            events: [.wake, .closePlay, .closeSheet, .select(.controllers), .show(.controller(id: id), in: .controllers)],
            startScan: false
        )
    case .connections:
        return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.connections)], startScan: false)
    case let .pc(id):
        return DishURLPlan(
            events: [.wake, .closePlay, .closeSheet, .select(.connections), .show(.pcDetail(id: id), in: .connections)],
            startScan: false
        )
    case .settings:
        return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.settings)], startScan: false)
    case .diagnostics:
        return DishURLPlan(
            events: [.wake, .closePlay, .closeSheet, .select(.settings), .show(.diagnostics, in: .settings)],
            startScan: false
        )
    case .setup:
        return DishURLPlan(events: [.wake, .openSetup(.guide)], startScan: false)
    case .scan:
        return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.connections)], startScan: canScan)
    case let .customConnection(prefill):
        let sheet: Sheet = prefill.map(Sheet.addByAddressPrefilled) ?? .addByAddress
        return DishURLPlan(events: [.wake, .closePlay, .select(.connections), .openSheet(sheet)], startScan: false)
    case let .play(screen):
        return DishURLPlan(events: [.wake, .openPlay(screen)], startScan: false)
    case .dim:
        return DishURLPlan(events: [.dim], startScan: false)
    }
}
