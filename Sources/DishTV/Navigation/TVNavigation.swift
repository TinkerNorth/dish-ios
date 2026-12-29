// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation
import Observation

/// The 4 canonical `N-2` places on Apple TV (`D-97`).
package enum TVTab: String, CaseIterable, Hashable, Sendable {
    case home
    case controllers
    case connections
    case settings
}

/// Pushed navigation routes inside Apple TV's per-tab `NavigationStack`.
package enum TVRoute: Hashable, Sendable {
    case pcDetail(id: String)
    case allApps(pcId: String)
    case gameDetail(pcId: String, appId: String)
    case controllerDetail(id: String)
    case diagnostics
    case support
    case about
    case licenses
    case help
}

/// Root-owned modal sheets on Apple TV (`D-96` pairing continuity: one root
/// sheet so navigating pages never cancels active pairing).
package enum TVModal: Equatable, Identifiable {
    case pair(serverId: String)
    case addPc
    case linkQR(PageLink)
    case multiStreamJoin(pcId: String, appId: String?)

    package var id: String {
        switch self {
        case let .pair(serverId): "pair:\(serverId)"
        case .addPc: "addPc"
        case let .linkQR(link): "qr:\(link.url?.absoluteString ?? link.title)"
        case let .multiStreamJoin(pcId, appId): "join:\(pcId):\(appId ?? "")"
        }
    }
}

/// Non-blocking 10-foot living-room toast with optional Undo action.
package struct TVToastMessage: Equatable, Identifiable {
    package let id: UUID
    package let message: String
    package let undoTitle: String?
    package let undoSlotIds: [String]

    package init(
        id: UUID = UUID(),
        message: String,
        undoTitle: String? = nil,
        undoSlotIds: [String] = []
    ) {
        self.id = id
        self.message = message
        self.undoTitle = undoTitle
        self.undoSlotIds = undoSlotIds
    }
}

/// Apple TV hardware display metrics read once by `DishTVScene` and passed down
/// to Diagnostics (keeping views pure of `UIScreen` / `UIApplication`).
package struct TVDisplayDiagnostics: Equatable, Sendable {
    package let maxFramesPerSecond: Int
    package let calibratedLatencyMs: Int?
    package let userDefaultsBytes: Int
    package let storageLimitExceeded: Bool

    package static let standard = TVDisplayDiagnostics(
        maxFramesPerSecond: 60,
        calibratedLatencyMs: nil,
        userDefaultsBytes: 0,
        storageLimitExceeded: false
    )

    package init(
        maxFramesPerSecond: Int,
        calibratedLatencyMs: Int?,
        userDefaultsBytes: Int,
        storageLimitExceeded: Bool
    ) {
        self.maxFramesPerSecond = maxFramesPerSecond
        self.calibratedLatencyMs = calibratedLatencyMs
        self.userDefaultsBytes = userDefaultsBytes
        self.storageLimitExceeded = storageLimitExceeded
    }
}

/// Parsed deep link entering Apple TV from Top Shelf or Companion handoff.
package enum TVDeepLinkRoute: Equatable, Sendable {
    case play(pcId: String, appId: String)
    case app(pcId: String, appId: String)
    case pc(pcId: String)
}

/// Parses `dish://play/<pcId>/<appId>`, `dish://app/<pcId>/<appId>`,
/// `dish://play?pc=<pcId>&app=<appId>`, and `dish://pc/<pcId>` deep-link URLs cleanly.
package func parseTVDishURL(_ url: URL) -> TVDeepLinkRoute? {
    guard url.scheme?.lowercased() == "dish",
          let host = url.host?.lowercased() else { return nil }
    let pathParts = url.pathComponents.filter { $0 != "/" }
    let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    switch host {
    case "play":
        if pathParts.count >= 2 {
            let pcId = pathParts[0]
            let appId = pathParts[1]
            if !pcId.isEmpty, !appId.isEmpty {
                return .play(pcId: pcId, appId: appId)
            }
        }
        let pc = queryItems.first(where: { $0.name == "pc" })?.value ?? ""
        let app = queryItems.first(where: { $0.name == "app" })?.value ?? ScreenDecisions.desktopAppId
        return pc.isEmpty ? nil : .play(pcId: pc, appId: app)
    case "app":
        if pathParts.count >= 2 {
            let pcId = pathParts[0]
            let appId = pathParts[1]
            if !pcId.isEmpty, !appId.isEmpty {
                return .app(pcId: pcId, appId: appId)
            }
        }
        let pc = queryItems.first(where: { $0.name == "pc" })?.value ?? ""
        let app = queryItems.first(where: { $0.name == "app" })?.value ?? ""
        return (pc.isEmpty || app.isEmpty) ? nil : .app(pcId: pc, appId: app)
    case "pc":
        if let first = pathParts.first, !first.isEmpty {
            return .pc(pcId: first)
        }
        let pc = queryItems.first(where: { $0.name == "id" })?.value ?? ""
        return pc.isEmpty ? nil : .pc(pcId: pc)
    default:
        return nil
    }
}

/// Root navigation and transient modal state for `TVShellView`.
@MainActor
@Observable
package final class TVShellState {
    package var selectedTab: TVTab = .home
    package var homePath: [TVRoute] = []
    package var controllersPath: [TVRoute] = []
    package var connectionsPath: [TVRoute] = []
    package var settingsPath: [TVRoute] = []
    package var activeModal: TVModal?
    package var toast: TVToastMessage?
    package var displayDiagnostics: TVDisplayDiagnostics = .standard

    package init() {}

    package func openQR(_ link: PageLink) {
        activeModal = .linkQR(link)
    }

    package func openPair(serverId: String) {
        activeModal = .pair(serverId: serverId)
    }

    package func openAddPc() {
        activeModal = .addPc
    }

    package func openMultiStreamJoin(pcId: String, appId: String?) {
        activeModal = .multiStreamJoin(pcId: pcId, appId: appId)
    }

    package func dismissModal() {
        activeModal = nil
    }

    /// Dismisses `activeModal` only if it still matches `expected` (`NAV-TVOS-5`),
    /// preventing an async `TVAddPcSheet` dismissal from clobbering `.pair`.
    package func dismissModal(if expected: TVModal) {
        if activeModal == expected {
            activeModal = nil
        }
    }

    package func showToast(_ message: TVToastMessage) {
        toast = message
    }

    package func dismissToast() {
        toast = nil
    }

    package func openPcDetail(_ pcId: String) {
        selectedTab = .connections
        connectionsPath = [.pcDetail(id: pcId)]
    }

    package func openGameDetail(pcId: String, appId: String) {
        selectedTab = .home
        homePath = [.gameDetail(pcId: pcId, appId: appId)]
    }
}

/// Reusable main-actor debouncer keeping `Task.sleep` out of SwiftUI views (`V3`).
@MainActor
final class TVDebounceController {
    private var task: Task<Void, Never>?

    func schedule(delayNs: UInt64, action: @escaping @MainActor () -> Void) {
        task?.cancel()
        task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
