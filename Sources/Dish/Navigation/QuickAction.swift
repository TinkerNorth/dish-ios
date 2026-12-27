// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import Foundation

/// Identifiers for Home Screen Quick Actions (`App/Info.plist` static items
/// plus dynamic top paired PC item).
enum QuickActionType {
    static let openGamepad = "com.tinkernorth.dish.ios.shortcut.gamepad"
    static let openMouse = "com.tinkernorth.dish.ios.shortcut.mouse"
    static let addController = "com.tinkernorth.dish.ios.shortcut.addController"
    static let connectPC = "com.tinkernorth.dish.ios.shortcut.connectPC"
    static let pcIdKey = "pcId"
}

/// A parsed Home Screen Quick Action routed to `NavigationStore`.
enum QuickAction: Equatable, Sendable {
    case openGamepad
    case openMouse
    case addController
    case connectToPC(id: String)

    static let userInfoKey = "dish.quickAction"
}

extension Notification.Name {
    static let dishQuickAction = Notification.Name("com.tinkernorth.dish.ios.quickAction")
}

/// Pure descriptor for a dynamic `UIApplicationShortcutItem` published from `DishScene`.
struct QuickActionDescriptor: Equatable, Sendable {
    let type: String
    let title: String
    let subtitle: String?
    let symbol: String
    let pcId: String?
}

/// Maximum number of dynamic Home Screen Quick Actions published alongside the
/// 3 static `Info.plist` items so iOS stays within the 4-item total ceiling.
let maxDynamicQuickActions = 1

/// Parses a `UIApplicationShortcutItem`'s type and optional `pcId` into a `QuickAction`.
func quickAction(type: String, pcId: String?) -> QuickAction? {
    switch type {
    case QuickActionType.openGamepad:
        return .openGamepad
    case QuickActionType.openMouse:
        return .openMouse
    case QuickActionType.addController:
        return .addController
    case QuickActionType.connectPC:
        guard let id = pcId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        return .connectToPC(id: id)
    default:
        return nil
    }
}

/// Execution plan for a Home Screen Quick Action, sharing `mousePlayPlan` aiming
/// and calm unknown-PC fallback with `DishURLRouter`.
func quickActionPlan(for action: QuickAction, paired: [ConnectionFact], words: L10n = .app) -> DishURLPlan {
    switch action {
    case .openGamepad:
        return DishURLPlan(events: [.wake, .openPlay(.gamepad)])
    case .openMouse:
        return mousePlayPlan(targetId: nil, paired: paired, words: words)
    case .addController:
        return DishURLPlan(events: [.wake, .openSetup(.addController)])
    case let .connectToPC(id):
        guard paired.contains(where: { $0.id == id }) else {
            return DishURLPlan(
                events: [.wake, .closePlay, .closeSheet, .select(.connections)],
                toastMessage: words.pcNotFound
            )
        }
        return DishURLPlan(events: [.connectTo(id: id)])
    }
}

/// Picks the top paired PC(s) for dynamic Home Screen Quick Actions (`<= 1` item,
/// keeping total static 3 + dynamic <= 4). Prefers online PCs, then unsteady,
/// connecting, and offline; skips PCs whose key was revoked (`.needsPairing`).
func dynamicQuickActions(paired: [ConnectionFact], words: L10n = .app) -> [QuickActionDescriptor] {
    let candidates = paired.filter { $0.state != .needsPairing }.sorted(by: quickActionRankOrder)
    return candidates.prefix(maxDynamicQuickActions).map { pc in
        QuickActionDescriptor(
            type: QuickActionType.connectPC,
            title: words.connectToPCShort(connectionTitle(pc)),
            subtitle: pc.address.isEmpty ? nil : pc.address,
            symbol: connectionSymbol(pc.kind),
            pcId: pc.id
        )
    }
}

private func quickActionRankOrder(_ lhs: ConnectionFact, _ rhs: ConnectionFact) -> Bool {
    let leftRank = quickActionStateRank(lhs.state)
    let rightRank = quickActionStateRank(rhs.state)
    if leftRank != rightRank {
        return leftRank < rightRank
    }
    return connectionTitle(lhs).localizedCaseInsensitiveCompare(connectionTitle(rhs)) == .orderedAscending
}

/// Coarse connection-state priority omitting latency/RTT so scene exports refresh
/// on online/offline transitions without subscribing to 1 Hz RTT ticks (`D-82`).
func quickActionStateRank(_ state: ConnectionState) -> Int {
    switch state {
    case .online: 0
    case .unsteady: 1
    case .connecting: 2
    case .offline: 3
    case .needsPairing: 4
    }
}
