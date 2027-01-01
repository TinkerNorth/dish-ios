// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Network
import Observation

/// Current device network transport state for the Connections and Home banners.
package enum NetworkPathStatus: Equatable, Sendable {
    case wifi
    case cellular
    case offline
}

/// Wired vs wireless LAN link hint advertised in `POST /api/screen` (`viewer.link`).
package enum ViewerLinkKind: String, Equatable, Sendable {
    case wifi
    case ethernet

    package var wireName: String {
        rawValue
    }
}

/// Injectable network path monitor seam so unit tests control offline, cellular,
/// and wired Ethernet transitions deterministically without touching `NWPathMonitor`.
@MainActor
package protocol NetworkReachability: AnyObject {
    var status: NetworkPathStatus { get }
    var linkKind: ViewerLinkKind { get }
    func start()
    func stop()
}

package extension NetworkReachability {
    var linkKind: ViewerLinkKind {
        .wifi
    }
}

/// Inert reachability for unit tests and previews; defaults to `.wifi` unless set.
@MainActor
@Observable
package final class InertNetworkReachability: NetworkReachability {
    package var status: NetworkPathStatus
    package var linkKind: ViewerLinkKind

    package init(status: NetworkPathStatus = .wifi, linkKind: ViewerLinkKind = .wifi) {
        self.status = status
        self.linkKind = linkKind
    }

    package func start() {}
    package func stop() {}
}

/// Live `NWPathMonitor` adapter publishing Wi-Fi/wired vs cellular vs offline
/// and `ViewerLinkKind` (`.ethernet` vs `.wifi`) on the main actor. Runs on a
/// low-priority utility queue off all hot paths.
@MainActor
@Observable
package final class LiveNetworkReachability: NetworkReachability {
    package private(set) var status: NetworkPathStatus = .wifi
    package private(set) var linkKind: ViewerLinkKind = .wifi

    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private let queue = DispatchQueue(label: "dish.network.reachability", qos: .utility)

    package init() {}

    isolated deinit {
        stop()
    }

    package func start() {
        guard monitor == nil else { return }
        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let nextStatus = classifyNetworkPath(path)
            let nextLink = classifyViewerLink(path)
            Task { @MainActor [weak self] in
                if self?.status != nextStatus {
                    self?.status = nextStatus
                }
                if self?.linkKind != nextLink {
                    self?.linkKind = nextLink
                }
            }
        }
        monitor = pathMonitor
        pathMonitor.start(queue: queue)
    }

    package func stop() {
        monitor?.cancel()
        monitor = nil
    }
}

private func classifyNetworkPath(_ path: NWPath) -> NetworkPathStatus {
    guard path.status == .satisfied else { return .offline }
    if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) {
        return .wifi
    }
    if path.usesInterfaceType(.cellular) {
        return .cellular
    }
    return .wifi
}

private func classifyViewerLink(_ path: NWPath) -> ViewerLinkKind {
    path.usesInterfaceType(.wiredEthernet) ? .ethernet : .wifi
}
