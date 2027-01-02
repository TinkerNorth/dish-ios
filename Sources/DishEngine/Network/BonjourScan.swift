// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Network
import os
import Synchronization

/// A bounded Bonjour browse: browse one service type for a window, resolve
/// every advertised endpoint to an IPv4 address, and hand each resolved
/// service to a factory. Every `NWBrowser` and resolution callback runs on a
/// background queue, so the collector's state sits behind one mutex, and
/// the continuation resumes exactly once: when the window closes and every
/// resolution has settled, or when the browser fails. The browse also says
/// whether iOS held it on the Local Network policy when the window closed.
enum BonjourScan {
    static let defaultTimeoutMs = 4000
    /// A resolution that never reaches ready or failed (the host vanished
    /// mid-browse) is reported unresolved after this, so it cannot hold the
    /// scan open.
    static let resolveTimeoutMs = 3000
    static let continuousPolicyGraceMs = 1500
    static let log = Logger(subsystem: "com.tinkernorth.dish.ios", category: "discovery")

    typealias Factory<Found> = @Sendable (_ name: String, _ host: String, _ txt: [String: String]) -> (id: String, found: Found)

    /// What a browse learned: the services it resolved, and whether the
    /// browser was waiting on the Local Network policy when it ended.
    struct Outcome<Found> {
        let found: [Found]
        let localNetworkDenied: Bool
    }

    /// One update from a live continuous Bonjour browse.
    struct ContinuousUpdate<Found: Sendable> {
        let found: [Found]
        let localNetworkDenied: Bool
    }

    /// Active continuous browse handle; `cancel()` tears down `NWBrowser`
    /// and any in-flight endpoint resolutions immediately.
    struct ContinuousBrowse {
        let cancel: @Sendable () -> Void
    }

    fileprivate struct CancelState: Sendable {
        var cancelled = false
        var finish: (@Sendable () -> Void)?
    }

    /// Starts a live event-driven `NWBrowser` for continuous foreground
    /// discovery (zero polling). Cancelling the returned handle tears down
    /// the browser and pending resolutions immediately.
    static func startContinuous<Found: Sendable>(
        serviceType: String,
        txtKeys: [String],
        policyGraceMs: Int = continuousPolicyGraceMs,
        make: @escaping Factory<Found>,
        onUpdate: @escaping @Sendable (ContinuousUpdate<Found>) -> Void
    ) -> ContinuousBrowse {
        let params = NWParameters()
        params.includePeerToPeer = false
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: serviceType, domain: nil), using: params)
        let collector = ContinuousBonjourCollector(
            browser: browser,
            txtKeys: txtKeys,
            policyGraceMs: policyGraceMs,
            make: make,
            onUpdate: onUpdate
        )
        browser.browseResultsChangedHandler = { results, _ in
            collector.handleResults(results)
        }
        browser.stateUpdateHandler = collector.browserState
        browser.start(queue: .global(qos: .userInitiated))
        return ContinuousBrowse { collector.cancel() }
    }

    /// Never throws; a missing mDNS stack, an empty LAN, or task cancellation yields cleanly.
    static func discover<Found: Sendable>(
        serviceType: String,
        txtKeys: [String],
        timeoutMs: Int = defaultTimeoutMs,
        make: @escaping Factory<Found>
    ) async -> Outcome<Found> {
        let cancelBox = TrackedLock(CancelState(), "discovery.bonjourCancel")
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let params = NWParameters()
                params.includePeerToPeer = false
                let browser = NWBrowser(for: .bonjourWithTXTRecord(type: serviceType, domain: nil), using: params)
                let collector = BonjourCollector(continuation: continuation, browser: browser, txtKeys: txtKeys, make: make)
                collector.start(timeoutMs: timeoutMs, cancelBox: cancelBox)
            }
        } onCancel: {
            let finish = cancelBox.withLock { state -> (@Sendable () -> Void)? in
                state.cancelled = true
                return state.finish
            }
            finish?()
        }
    }

    /// Extracts requested string TXT entries from a Bonjour result's metadata.
    static func txtEntries(_ metadata: NWBrowser.Result.Metadata, txtKeys: [String]) -> [String: String] {
        guard case let .bonjour(record) = metadata else { return [:] }
        var txt: [String: String] = [:]
        for key in txtKeys {
            if case let .string(value) = record.getEntry(for: key) {
                txt[key] = value
            }
        }
        return txt
    }

    /// Creates and starts a throwaway IPv4 UDP resolution connection, calling `completion`
    /// at most once. Handlers are attached before `queue.sync`; inside `queue.sync`, the
    /// connection starts, registers via `register`, and arms its cancellable deadline timer
    /// so nothing settles before registration and cancelled resolves clean up immediately.
    static func resolveServiceEndpoint(
        _ endpoint: NWEndpoint,
        timeoutMs: Int = resolveTimeoutMs,
        register: (NWConnection) -> Bool,
        completion: @escaping @Sendable (_ connection: NWConnection, _ ip: String?) -> Void
    ) {
        let connection = Outbound.hostConnection(to: endpoint, using: resolveParameters())
        let queue = DispatchQueue(label: "dish.discovery.resolve", qos: .userInitiated)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let report = ReportOnce(connection: connection, timer: timer, completion: completion)
        timer.setEventHandler { report.report(nil) }
        connection.stateUpdateHandler = report.connectionState
        // Serial with the handlers: nothing is reported before it is registered, and the deadline starts then.
        queue.sync {
            connection.start(queue: queue)
            if !register(connection) {
                connection.cancel()
            }
            timer.schedule(deadline: .now() + .milliseconds(timeoutMs))
            timer.resume()
        }
    }

    /// The resolving connection's parameters: UDP over IPv4 only. The data
    /// plane dials IPv4 literals, and a dual-stack host would otherwise
    /// resolve to its link-local IPv6 address and be dropped.
    static func resolveParameters() -> NWParameters {
        let params = NWParameters.udp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        return params
    }

    /// A dotted-quad IPv4 string from a resolved endpoint's raw octets; an
    /// IPv6-only result and an unresolved name are dropped with a log line.
    static func ipv4(from endpoint: NWEndpoint?) -> String? {
        guard case let .hostPort(host, _) = endpoint else { return nil }
        switch host {
        case let .ipv4(addr):
            guard addr.rawValue.count == 4 else { return nil }
            return addr.rawValue.map(String.init).joined(separator: ".")
        case let .ipv6(addr):
            log.warning("mDNS result dropped: IPv6-only endpoint \(addr.debugDescription, privacy: .public)")
            return nil
        case let .name(name, _):
            log.warning("mDNS result dropped: unresolved hostname \(name, privacy: .public)")
            return nil
        @unknown default:
            return nil
        }
    }
}

/// Accumulates one browse's resolved services and resumes its continuation
/// exactly once.
private final class BonjourCollector<Found: Sendable>: Sendable {
    private struct State: Sendable {
        var found: [String: Found] = [:]
        var pending = 0
        var windowClosed = false
        var resumed = false
        var policyWaiting = false
        var connections: [NWConnection] = []
        var timeoutTimer: (any DispatchSourceTimer)?
    }

    private let state = Mutex(State())
    private let continuation: CheckedContinuation<BonjourScan.Outcome<Found>, Never>
    private let browser: NWBrowser
    private let txtKeys: [String]
    private let make: BonjourScan.Factory<Found>

    init(
        continuation: CheckedContinuation<BonjourScan.Outcome<Found>, Never>,
        browser: NWBrowser,
        txtKeys: [String],
        make: @escaping BonjourScan.Factory<Found>
    ) {
        self.continuation = continuation
        self.browser = browser
        self.txtKeys = txtKeys
        self.make = make
    }

    deinit {
        state.withLock { $0.timeoutTimer?.cancel() }
    }

    func start(timeoutMs: Int, cancelBox: TrackedLock<BonjourScan.CancelState>) {
        browser.browseResultsChangedHandler = { results, _ in
            results.forEach(self.handle)
        }
        browser.stateUpdateHandler = browserState
        let alreadyCancelled = cancelBox.withLock { cancel -> Bool in
            cancel.finish = { self.cancelNow() }
            return cancel.cancelled
        }
        guard !alreadyCancelled else {
            cancelNow()
            return
        }
        let queue = DispatchQueue.global(qos: .userInitiated)
        let timer = makeOneShotTimer(deadline: .now() + .milliseconds(timeoutMs), on: queue) { [weak self] in
            self?.finish()
        }
        let alreadyResumed = state.withLock { current -> Bool in
            guard !current.resumed else { return true }
            current.timeoutTimer = timer
            return false
        }
        guard !alreadyResumed else {
            timer.cancel()
            return
        }
        browser.start(queue: queue)
    }

    /// A browser held on the policy is noted, not ended: iOS reports the
    /// same wait while its prompt is still up, and the browser goes ready
    /// once the person allows. Only the wait in force when the window
    /// closes reads as a refusal. A failed browser ends the browse.
    func browserState(_ browserState: NWBrowser.State) {
        switch browserState {
        case let .waiting(error):
            BonjourScan.log.warning("mDNS browser waiting: \(String(describing: error), privacy: .public)")
            let denial = LocalNetworkProbe.isLocalNetworkDenial(error)
            state.withLock { $0.policyWaiting = denial }
        case .ready:
            state.withLock { $0.policyWaiting = false }
        case let .failed(error):
            BonjourScan.log.warning("mDNS browser failed: \(String(describing: error), privacy: .public)")
            let denial = LocalNetworkProbe.isLocalNetworkDenial(error)
            state.withLock { $0.policyWaiting = denial }
            finish()
        case .setup, .cancelled:
            break
        @unknown default:
            break
        }
    }

    /// One browse result: the TXT keys asked for, then the endpoint resolved
    /// to a host.
    func handle(_ result: NWBrowser.Result) {
        guard case let .service(name, _, _, _) = result.endpoint else { return }
        let txt = BonjourScan.txtEntries(result.metadata, txtKeys: txtKeys)
        let accepted = state.withLock { current -> Bool in
            guard !current.windowClosed, !current.resumed else { return false }
            current.pending += 1
            current.policyWaiting = false
            return true
        }
        guard accepted else { return }
        BonjourScan.resolveServiceEndpoint(
            result.endpoint,
            register: { conn in
                state.withLock { current -> Bool in
                    guard !current.windowClosed else { return false }
                    current.connections.append(conn)
                    return true
                }
            },
            completion: { [weak self] _, host in
                self?.settle(name: name, host: host, txt: txt)
            }
        )
    }

    private func settle(name: String, host: String?, txt: [String: String]) {
        let made = host.map { make(name, $0, txt) }
        let done = state.withLock { current -> Bool in
            if let made {
                current.found[made.id] = made.found
            }
            current.pending -= 1
            return current.windowClosed && current.pending == 0
        }
        if done {
            finish()
        }
    }

    func cancelNow() {
        let step = state.withLock { current -> FinishStep in
            current.windowClosed = true
            let timer = current.timeoutTimer
            current.timeoutTimer = nil
            guard !current.resumed else { return .already }
            current.resumed = true
            let connections = current.connections
            current.connections = []
            let outcome = BonjourScan.Outcome(found: Array(current.found.values), localNetworkDenied: current.policyWaiting)
            return .resume(outcome, connections, timer)
        }
        if case let .resume(outcome, connections, timer) = step {
            timer?.cancel()
            browser.cancel()
            connections.forEach { $0.cancel() }
            BonjourScan.log.info("mDNS browse cancelled")
            continuation.resume(returning: outcome)
        }
    }

    /// When the window closes and every resolution has settled, or on
    /// failure. The first close cancels the browser and every pending
    /// connection, so a wedged one fails fast instead of holding the scan.
    func finish() {
        let step = state.withLock { current -> FinishStep in
            let firstClose = !current.windowClosed
            current.windowClosed = true
            if current.resumed {
                return .already
            }
            if current.pending > 0 {
                return .waitForResolutions(firstClose: firstClose, current.connections)
            }
            current.resumed = true
            let timer = current.timeoutTimer
            current.timeoutTimer = nil
            let outcome = BonjourScan.Outcome(found: Array(current.found.values), localNetworkDenied: current.policyWaiting)
            return .resume(outcome, current.connections, timer)
        }
        switch step {
        case .already:
            return
        case let .waitForResolutions(firstClose, connections):
            guard firstClose else { return }
            browser.cancel()
            connections.forEach { $0.cancel() }
        case let .resume(outcome, connections, timer):
            timer?.cancel()
            browser.cancel()
            connections.forEach { $0.cancel() }
            BonjourScan.log.info("mDNS browse: \(outcome.found.count) found, denied \(outcome.localNetworkDenied)")
            continuation.resume(returning: outcome)
        }
    }

    private enum FinishStep {
        case already
        case waitForResolutions(firstClose: Bool, [NWConnection])
        case resume(BonjourScan.Outcome<Found>, [NWConnection], (any DispatchSourceTimer)?)
    }
}

/// One resolution's report, made once whichever end comes first.
private final class ReportOnce: Sendable {
    private let reported = Atomic<Bool>(false)
    private let connection: NWConnection
    private let timer: any DispatchSourceTimer
    private let completion: @Sendable (NWConnection, String?) -> Void

    init(
        connection: NWConnection,
        timer: any DispatchSourceTimer,
        completion: @escaping @Sendable (NWConnection, String?) -> Void
    ) {
        self.connection = connection
        self.timer = timer
        self.completion = completion
    }

    func connectionState(_ state: NWConnection.State) {
        switch state {
        case .ready:
            report(BonjourScan.ipv4(from: connection.currentPath?.remoteEndpoint))
        case let .failed(error):
            BonjourScan.log.warning("mDNS resolve failed: \(String(describing: error), privacy: .public)")
            report(nil)
        case .cancelled:
            report(nil)
        case let .waiting(error):
            BonjourScan.log.warning("mDNS resolve waiting: \(String(describing: error), privacy: .public)")
        case .setup, .preparing:
            break
        @unknown default:
            break
        }
    }

    func report(_ ip: String?) {
        guard !reported.exchange(true, ordering: .acquiringAndReleasing) else { return }
        timer.setEventHandler(handler: nil)
        timer.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        completion(connection, ip)
    }
}

extension BonjourScan.Outcome: Sendable where Found: Sendable {}
