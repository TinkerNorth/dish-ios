// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Owns per-connection exponential backoff retry state, foreground/background
/// sweeps, ordered background screen-stop teardown, and dead/close-notify routing.
@MainActor
final class SatelliteReconnectScheduler {
    var retry: [String: WifiConnectionManager.RetryState] = [:]
    var pendingBackgroundStops: [String: Task<Void, Never>] = [:]
    var autoReconnectEnabled = true

    private let now: @MainActor () -> Date
    private let store: ConnectionStore
    private let makeTicker: TickerFactory
    private var retryTickers: [String: any Ticker] = [:]

    init(store: ConnectionStore, now: @escaping @MainActor () -> Date, makeTicker: @escaping TickerFactory) {
        self.store = store
        self.now = now
        self.makeTicker = makeTicker
    }

    var armedRetryIdsForTesting: Set<String> {
        Set(retryTickers.keys)
    }

    func nowMs() -> Int64 {
        Int64(now().timeIntervalSince1970 * 1000)
    }

    func scheduleRetry(_ id: String, onFire: @escaping @MainActor (String) -> Void) {
        var state = retry[id] ?? WifiConnectionManager.RetryState()
        if state.suppressed {
            return
        }
        state.attempt += 1
        let delayMs = backoffDelayMs(attempt: state.attempt)
        state.nextRetryAtMs = nowMs() + Int64(delayMs)
        retry[id] = state
        disarmRetry(id)
        let ticker = makeTicker()
        retryTickers[id] = ticker
        ticker.start(every: TimeInterval(delayMs) / 1000) { [weak self] in
            guard let self else { return }
            disarmRetry(id)
            guard retry[id]?.suppressed != true else { return }
            onFire(id)
        }
    }

    private func disarmRetry(_ id: String) {
        retryTickers.removeValue(forKey: id)?.stop()
    }

    func suppressRetry(_ id: String) {
        disarmRetry(id)
        retry[id] = WifiConnectionManager.RetryState(attempt: 0, nextRetryAtMs: 0, suppressed: true)
    }

    func clearRetry(_ id: String) {
        disarmRetry(id)
        retry[id] = nil
    }

    func retryRemainingSeconds(for id: String) -> Int? {
        guard let state = retry[id], !state.suppressed, state.nextRetryAtMs > 0 else { return nil }
        let deltaMs = state.nextRetryAtMs - nowMs()
        guard deltaMs > 0 else { return nil }
        return Int((deltaMs + 999) / 1000)
    }

    func autoReconnectAll(
        remembered: [RememberedWifi],
        connectionFor: (String) -> WifiConnection?,
        skip: (String) -> Bool = { _ in false },
        connect: (DiscoveredServer) -> Void
    ) {
        guard autoReconnectEnabled else { return }
        let currentMs = nowMs()
        for entry in remembered {
            guard !skip(entry.id) else { continue }
            let existing = connectionFor(entry.id)
            let resting = existing == nil || existing?.state == .idle || existing?.state == .stale
            guard resting else { continue }
            if let throttle = retry[entry.id], throttle.suppressed || currentMs < throttle.nextRetryAtMs {
                continue
            }
            connect(entry.toDiscovered())
        }
    }

    func resumeInForeground(
        remembered: [RememberedWifi],
        connectionFor: (String) -> WifiConnection?,
        skip: (String) -> Bool = { _ in false },
        connect: (DiscoveredServer) -> Void
    ) {
        for (id, state) in retry where !state.suppressed {
            clearRetry(id)
        }
        autoReconnectAll(remembered: remembered, connectionFor: connectionFor, skip: skip, connect: connect)
    }

    func handleDead(
        id: String,
        conn: WifiConnection,
        onDropped: (String) -> Void,
        onEvent: (ConnectionEvent) -> Void,
        onRetry: @escaping @MainActor (String) -> Void
    ) {
        let neverAnswered = conn.latencySamples == 0
        store.markSeen(id, at: now())
        conn.parkStaleAwaitingRetry()
        onDropped(id)
        if neverAnswered {
            onEvent(.failure(serverId: id, .dataPathBlocked, attempt: .silent))
        }
        scheduleRetry(id, onFire: onRetry)
    }

    func handleClose(
        id: String,
        reasonByte: UInt8,
        conn: WifiConnection,
        onTerminalAuth: (String, Bool) -> Void,
        onDropped: (String) -> Void,
        onEvent: (ConnectionEvent) -> Void,
        onRetry: @escaping @MainActor (String) -> Void
    ) {
        switch closeAction(forReasonByte: reasonByte) {
        case .dropKeyAndStale:
            onTerminalAuth(id, true)
        case .stayDown:
            conn.markDisconnected()
            onDropped(id)
            suppressRetry(id)
            let isKicked = CloseReason(rawValue: reasonByte) == .kicked
            onEvent(.failure(
                serverId: id,
                isKicked ? .disconnectedOnPC : .sessionReplaced,
                attempt: isKicked ? .own : .silent
            ))
        case .backoffRetry:
            conn.parkStaleAwaitingRetry()
            onDropped(id)
            onEvent(.failure(serverId: id, .satelliteStopped, attempt: .silent))
            scheduleRetry(id, onFire: onRetry)
        }
    }

    func closeSessionsForBackground(
        openIds: [String],
        excluding keptIds: Set<String>,
        disconnect: (String) -> Task<Void, Never>?,
        onComplete: (@MainActor () -> Void)?
    ) {
        var tasks: [Task<Void, Never>] = []
        for id in openIds.sorted() {
            if let task = disconnect(id) {
                tasks.append(task)
            }
        }
        for id in Array(pendingBackgroundStops.keys) where !keptIds.contains(id) {
            if let task = pendingBackgroundStops.removeValue(forKey: id) {
                tasks.append(task)
            }
        }
        guard let onComplete else { return }
        if tasks.isEmpty {
            onComplete()
            return
        }
        let pending = tasks
        Task { @MainActor in
            for task in pending {
                await task.value
            }
            onComplete()
        }
    }

    func tearDownForAddressEdit(
        id: String,
        oldIp: String,
        newIp: String,
        existing: WifiConnection?,
        disconnect: (String) -> Void,
        cancelAndDropPairing: (String) -> Void
    ) {
        let wasUp = existing?.hasSession ?? false
        if wasUp, oldIp == newIp {
            disconnect(id)
            return
        }
        cancelAndDropPairing(id)
        if wasUp, let existing {
            if existing.hasLiveSession {
                store.markSeen(id, at: now())
            }
            existing.markDisconnected()
        }
        clearRetry(id)
    }

    func rememberedEndpoint(
        id: String,
        pooled: WifiConnection?,
        cached: RememberedWifi?
    ) -> (ip: String, httpPort: Int)? {
        if let pooled {
            return (pooled.server.ip, pooled.server.httpPort)
        }
        if let cached {
            return (cached.ip, cached.httpPort)
        }
        return store.remembered().first { $0.id == id }.map { ($0.ip, $0.httpPort) }
    }
}
