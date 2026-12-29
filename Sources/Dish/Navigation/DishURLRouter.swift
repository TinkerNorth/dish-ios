// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation

/// Prefill fields for `dish://custom-connection` (`N-12`, `D-86.1`) and
/// `PcDetailPage`'s `Edit address` sheet: prefill-only, never auto-submitted.
struct CustomConnectionPrefill: Hashable, Sendable {
    let transport: CustomConnectionTransport
    let address: String
    let udpPort: String
    let editingConnectionId: String?
    let pin: String

    init(
        transport: CustomConnectionTransport = .auto,
        address: String = "",
        udpPort: String = "",
        editingConnectionId: String? = nil,
        pin: String = ""
    ) {
        self.transport = transport
        self.address = address
        self.udpPort = udpPort
        self.editingConnectionId = editingConnectionId
        self.pin = pin
    }
}

/// Validated non-mutating payload parsed from `dish://pair-relay?v=1&...`
/// scanned from an Apple TV / Android TV pairing QR code (`D-97`, `D-109`).
struct PairRelayPayload: Hashable, Sendable {
    let version: Int
    let hostAddress: String
    let pcName: String
    let pin: String
    let transport: CustomConnectionTransport

    init(
        version: Int = 1,
        hostAddress: String,
        pcName: String,
        pin: String,
        transport: CustomConnectionTransport = .satellite
    ) {
        self.version = version
        self.hostAddress = hostAddress
        self.pcName = pcName
        self.pin = pin
        self.transport = transport
    }
}

/// Every `dish://` deep link Dish accepts (`N-12`, `D-86.1`). Pure navigation
/// and prefill only: no URL ever mutates bindings, forgets a PC, submits a PIN,
/// auto-connects a custom address, or bypasses the Local Network primer (`D-67`, `D-83.1`).
enum DishURLRoute: Equatable, Sendable {
    case home
    case binding(id: String)
    case controllers
    case controller(id: String)
    case connections
    case pc(id: String)
    case settings
    case diagnostics
    case setup
    case scan
    case customConnection(CustomConnectionPrefill?)
    case pairRelay(PairRelayPayload)
    case play(PlayScreen, targetId: String? = nil)
    case dim
}

/// Optional engine aiming performed right before presenting a Play cover.
enum PlayAimTarget: Equatable, Sendable {
    case mouse(connectionId: String)
    case slot(slotId: String)
}

/// Pure execution plan produced by resolving a `DishURLRoute` or `QuickAction`
/// against live controller and connection facts (`D-86` Rules 4 & 5).
struct DishURLPlan: Equatable {
    let events: [NavigationEvent]
    let startScan: Bool
    let aim: PlayAimTarget?
    let toastMessage: String?

    init(
        events: [NavigationEvent],
        startScan: Bool = false,
        aim: PlayAimTarget? = nil,
        toastMessage: String? = nil
    ) {
        self.events = events
        self.startScan = startScan
        self.aim = aim
        self.toastMessage = toastMessage
    }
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
    case "bindings": segments.isEmpty ? .home : singleIdentifier(segments).map(DishURLRoute.binding)
    case "binding": singleIdentifier(segments).map(DishURLRoute.binding)
    case "controllers": segments.isEmpty ? .controllers : singleIdentifier(segments).map(DishURLRoute.controller)
    case "controller": singleIdentifier(segments).map(DishURLRoute.controller)
    case "connections": segments.isEmpty ? .connections : singleIdentifier(segments).map(DishURLRoute.pc)
    case "pc": singleIdentifier(segments).map(DishURLRoute.pc)
    case "play": playRoute(segments, queryItems: queryItems)
    default: utilityRoute(host: host, segments: segments, queryItems: queryItems)
    }
}

private func utilityRoute(host: String, segments: [String], queryItems: [URLQueryItem]) -> DishURLRoute? {
    guard segments.isEmpty else { return nil }
    switch host {
    case "settings": return .settings
    case "diagnostics": return .diagnostics
    case "setup": return .setup
    case "scan": return .scan
    case "custom-connection": return customConnectionRoute(queryItems)
    case "pair-relay": return pairRelayRoute(queryItems)
    case "dim": return .dim
    default: return nil
    }
}

private func playRoute(_ segments: [String], queryItems: [URLQueryItem]) -> DishURLRoute? {
    guard segments.count == 1, let values = sanitizedQueryValues(queryItems) else { return nil }
    let targetId = values["id"]
    switch segments[0].lowercased() {
    case "gamepad": return .play(.gamepad, targetId: nil)
    case "touchpad": return .play(.touchpad, targetId: targetId)
    case "mouse": return .play(.mouse, targetId: targetId)
    default: return nil
    }
}

private func singleIdentifier(_ segments: [String]) -> String? {
    guard segments.count == 1, let id = sanitizedValue(segments[0]), !id.isEmpty else { return nil }
    return id
}

private func pairRelayRoute(_ queryItems: [URLQueryItem]) -> DishURLRoute? {
    guard let values = sanitizedQueryValues(queryItems) else { return nil }
    let version = values["v"].flatMap(Int.init) ?? 1
    guard version == 1 else { return nil }
    let pin = values["pin"] ?? values["code"] ?? ""
    guard (4 ... 8).contains(pin.count), pin.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    let pcName = values["name"] ?? values["pc"] ?? ""
    let hostAddress = values["host"] ?? values["address"] ?? ""
    guard !pcName.isEmpty || !hostAddress.isEmpty,
          let transport = parseTransport(values["protocol"] ?? values["transport"]) else { return nil }
    return .pairRelay(PairRelayPayload(
        version: version,
        hostAddress: hostAddress,
        pcName: pcName.isEmpty ? hostAddress : pcName,
        pin: pin,
        transport: transport
    ))
}

private func customConnectionRoute(_ queryItems: [URLQueryItem]) -> DishURLRoute? {
    guard !queryItems.isEmpty else { return .customConnection(nil) }
    guard let values = sanitizedQueryValues(queryItems) else { return nil }
    let rawTransport = values["protocol"] ?? values["transport"]
    guard let transport = parseTransport(rawTransport) else { return nil }
    let address = combinedAddress(hostOrAddress: values["address"] ?? values["host"] ?? "", port: values["port"])
    let udpPort = transport == .satellite ? sanitizedPort(values["udp"] ?? values["udpport"]) : ""
    if address.isEmpty, udpPort.isEmpty, rawTransport == nil {
        return .customConnection(nil)
    }
    return .customConnection(CustomConnectionPrefill(transport: transport, address: address, udpPort: udpPort))
}

private func sanitizedQueryValues(_ queryItems: [URLQueryItem]) -> [String: String]? {
    var values: [String: String] = [:]
    for item in queryItems {
        guard let raw = item.value else { continue }
        guard let clean = sanitizedValue(raw) else { return nil }
        if !clean.isEmpty {
            values[item.name.lowercased()] = clean
        }
    }
    return values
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

/// Resolves the PC connection ID to aim the Mouse screen at: when `targetId` is
/// specified, requires that exact PC to permit mouse control; otherwise picks an
/// eligible online Satellite PC (preferring Protocol v5).
func eligibleMouseConnectionId(targetId: String?, paired: [ConnectionFact]) -> String? {
    if let targetId {
        return paired.first(where: { $0.id == targetId && $0.canOpenMouse })?.id
    }
    let eligible = paired.filter(\.canOpenMouse).sorted { lhs, rhs in
        let leftV5 = lhs.protocolVersion.map(ProtocolConstants.settledSpeaksV5) ?? false
        let rightV5 = rhs.protocolVersion.map(ProtocolConstants.settledSpeaksV5) ?? false
        if leftV5 != rightV5 {
            return leftV5
        }
        return connectionTitle(lhs).localizedCaseInsensitiveCompare(connectionTitle(rhs)) == .orderedAscending
    }
    return eligible.first?.id
}

/// Resolves the bound controller slot ID to aim the Touchpad screen at: prefers
/// a pad advertising the lent `.touchpad` surface, else a bound online pad whose
/// emulation carries a touchpad.
func eligibleTouchpadSlotId(targetId: String?, controllers: [ControllerFact]) -> String? {
    if let targetId {
        return controllers.first(where: { $0.id == targetId && isTouchpadEligible($0) })?.id
    }
    if let lent = controllers.first(where: { $0.surfaces.contains(.touchpad) }) {
        return lent.id
    }
    return controllers.first(where: isTouchpadEligible)?.id
}

private func isTouchpadEligible(_ controller: ControllerFact) -> Bool {
    if controller.surfaces.contains(.touchpad) {
        return true
    }
    return controller.destination?.health == .online && controller.emulateAs.hasTouchpad
}

/// Translates a parsed `DishURLRoute` into navigation events, optional play aiming,
/// primer-safe scan gating (`canScan` MUST be false unless `localNetworkPrimed && localNetwork != .denied`),
/// and calm unknown-ID / precondition fallback notices (`D-86` Rule 5).
func dishURLPlan(
    _ route: DishURLRoute,
    canScan: Bool,
    controllers: [ControllerFact] = [],
    paired: [ConnectionFact] = [],
    words: L10n = .app
) -> DishURLPlan {
    switch route {
    case .home:
        return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.home)])
    case let .binding(id):
        return bindingRoutePlan(id: id, controllers: controllers, words: words)
    case .controllers:
        return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.controllers)])
    case let .controller(id):
        return controllerRoutePlan(id: id, controllers: controllers, words: words)
    case .connections:
        return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.connections)])
    case let .pc(id):
        return pcRoutePlan(id: id, paired: paired, words: words)
    case .settings:
        return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.settings)])
    case .diagnostics:
        return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.settings), .show(.diagnostics, in: .settings)])
    case .setup:
        return DishURLPlan(events: [.wake, .openSetup(.guide)])
    case .scan:
        return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.connections)], startScan: canScan)
    case let .customConnection(prefill):
        let sheet: Sheet = prefill.map(Sheet.addByAddressPrefilled) ?? .addByAddress
        return DishURLPlan(events: [.wake, .closePlay, .select(.connections), .openSheet(sheet)])
    case let .pairRelay(payload):
        return DishURLPlan(events: [.wake, .closePlay, .select(.connections), .openSheet(.pairRelay(payload))])
    case let .play(screen, targetId):
        return playRoutePlan(screen, targetId: targetId, controllers: controllers, paired: paired, words: words)
    case .dim:
        return DishURLPlan(events: [.dim])
    }
}

private func bindingRoutePlan(id: String, controllers: [ControllerFact], words: L10n) -> DishURLPlan {
    guard controllers.contains(where: { $0.id == id && $0.supported }) else {
        return DishURLPlan(
            events: [.wake, .closePlay, .closeSheet, .select(.home)],
            toastMessage: words.bindingNotFound
        )
    }
    return DishURLPlan(
        events: [.wake, .closePlay, .closeSheet, .select(.home), .show(.editBinding(controllerId: id, preselectedPcId: nil), in: .home)]
    )
}

private func controllerRoutePlan(id: String, controllers: [ControllerFact], words: L10n) -> DishURLPlan {
    guard controllers.contains(where: { $0.id == id }) else {
        return DishURLPlan(
            events: [.wake, .closePlay, .closeSheet, .select(.controllers)],
            toastMessage: words.controllerNotFound
        )
    }
    return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.controllers), .show(.controller(id: id), in: .controllers)])
}

private func pcRoutePlan(id: String, paired: [ConnectionFact], words: L10n) -> DishURLPlan {
    guard paired.contains(where: { $0.id == id }) else {
        return DishURLPlan(
            events: [.wake, .closePlay, .closeSheet, .select(.connections)],
            toastMessage: words.pcNotFound
        )
    }
    return DishURLPlan(events: [.wake, .closePlay, .closeSheet, .select(.connections), .show(.pcDetail(id: id), in: .connections)])
}

private func playRoutePlan(
    _ screen: PlayScreen,
    targetId: String?,
    controllers: [ControllerFact],
    paired: [ConnectionFact],
    words: L10n
) -> DishURLPlan {
    switch screen {
    case .picture:
        return DishURLPlan(events: [.wake, .openPlay(.picture)])
    case .gamepad:
        return DishURLPlan(events: [.wake, .openPlay(.gamepad)])
    case .mouse:
        return mousePlayPlan(targetId: targetId, paired: paired, words: words)
    case .touchpad:
        guard let slotId = eligibleTouchpadSlotId(targetId: targetId, controllers: controllers) else {
            return DishURLPlan(
                events: [.wake, .closePlay, .closeSheet, .select(.controllers)],
                toastMessage: words.touchpadUnavailable
            )
        }
        return DishURLPlan(events: [.wake, .openPlay(.touchpad)], aim: .slot(slotId: slotId))
    }
}

/// Shared Mouse play-screen eligibility and aiming plan used by `dish://play/mouse`
/// and the static `Open mouse` Home Screen Quick Action.
func mousePlayPlan(targetId: String?, paired: [ConnectionFact], words: L10n = .app) -> DishURLPlan {
    guard let connectionId = eligibleMouseConnectionId(targetId: targetId, paired: paired) else {
        return DishURLPlan(
            events: [.wake, .closePlay, .closeSheet, .select(.connections)],
            toastMessage: words.mouseControlUnavailable
        )
    }
    return DishURLPlan(events: [.wake, .openPlay(.mouse)], aim: .mouse(connectionId: connectionId))
}

/// Avoids sending a redundant `.select(tab)` + `.show(page, in: tab)` when the
/// requested detail page is already the sole page on the active tab (so opening
/// a deep link to a dirty `EditBindingPage` already on screen does not spuriously
/// trigger `N-14`).
func adjustedDeepLinkEvents(_ events: [NavigationEvent], state: NavigationState) -> [NavigationEvent] {
    guard events.count >= 2,
          case let .select(tab) = events[events.count - 2],
          case let .show(page, showTab) = events[events.count - 1],
          tab == showTab,
          state.tab == tab,
          let current = state.path(of: tab).first,
          state.path(of: tab).count == 1,
          sameDeepLinkDestination(current, page) else
    {
        return events
    }
    return Array(events.dropLast(2))
}

private func sameDeepLinkDestination(_ lhs: Page, _ rhs: Page) -> Bool {
    if case let .editBinding(leftId, _) = lhs, case let .editBinding(rightId, _) = rhs {
        return leftId == rightId
    }
    return lhs == rhs
}
