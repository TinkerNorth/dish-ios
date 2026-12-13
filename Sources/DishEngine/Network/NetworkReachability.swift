// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Network
import Observation

/// Current device network transport state for the Connections and Home banners.
package enum NetworkPathStatus: Equatable {
    case wifi
    case cellular
    case offline
}

/// Injectable network path monitor seam so unit tests control offline and
/// cellular transitions deterministically without touching `NWPathMonitor`.
@MainActor
package protocol NetworkReachability: AnyObject {
    var status: NetworkPathStatus { get }
    func start()
    func stop()
}

/// Inert reachability for unit tests and previews; defaults to `.wifi` unless set.
@MainActor
@Observable
package final class InertNetworkReachability: NetworkReachability {
    package var status: NetworkPathStatus

    package init(status: NetworkPathStatus = .wifi) {
        self.status = status
    }

    package func start() {}
    package func stop() {}
}

/// Live `NWPathMonitor` adapter publishing Wi-Fi/wired vs cellular vs offline
/// on the main actor. Runs on a low-priority utility queue off all hot paths.
@MainActor
@Observable
package final class LiveNetworkReachability: NetworkReachability {
    package private(set) var status: NetworkPathStatus = .wifi

    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private let queue = DispatchQueue(label: "dish.network.reachability", qos: .utility)

    package init() {}

    package func start() {
        guard monitor == nil else { return }
        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let next = classifyNetworkPath(path)
            Task { @MainActor [weak self] in
                if self?.status != next {
                    self?.status = next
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
