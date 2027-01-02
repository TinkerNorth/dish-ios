// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Narrow bridge letting `SatellitePairingCoordinator` hand off paired keys,
/// version-negotiation retries, and connection pool lookups back to `WifiConnectionManager`.
@MainActor
protocol SatellitePairingHost: AnyObject {
    func pooledConnection(for server: DiscoveredServer) -> WifiConnection
    func connection(for id: String) -> WifiConnection?
    func cacheServer(_ server: DiscoveredServer)
    func emit(_ event: ConnectionEvent)
    func notePairingGap(_ gap: PairingGap, for id: String)
    func clearPairingGap(_ id: String)
    func openSession(conn: WifiConnection, server: DiscoveredServer, intent: ConnectIntent) async
    func settleOffer(_ conn: WifiConnection, offered: Int, supported: Int, supportedMin: Int) -> WifiConnectionManager.OfferStep
    func lowerOfferOrFail(_ conn: WifiConnection, intent: ConnectIntent, offered: Int, supported: Int, supportedMin: Int) -> Bool
}

/// Owns Path A (operator PIN) & Path B (client-PIN operator approval) pairing
/// flows, connect-time pairing probes, `pairingInFlight` depth counting, and
/// cancellable per-host connect tasks.
@MainActor
@Observable
final class SatellitePairingCoordinator {
    private static let submitAnsweredPending = true

    private(set) var pairingInFlight: Set<String> = []
    @ObservationIgnored let pairingAttempts = PairingAttempts()
    @ObservationIgnored let approvalPolling: WifiConnectionManager.ApprovalPolling
    @ObservationIgnored private let makeTicker: TickerFactory
    @ObservationIgnored var approvalPolls: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var pinSubmissions: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var connectTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var connectGenerations: [String: Int] = [:]
    @ObservationIgnored private var pairingDepth: [String: Int] = [:]
    @ObservationIgnored private let auth: SatelliteAuthContext
    @ObservationIgnored weak var host: (any SatellitePairingHost)?

    private enum PollStep {
        case keepPolling
        case finished
    }

    init(auth: SatelliteAuthContext, approvalPolling: WifiConnectionManager.ApprovalPolling, makeTicker: @escaping TickerFactory) {
        self.auth = auth
        self.approvalPolling = approvalPolling
        self.makeTicker = makeTicker
    }

    /// One interval of the approval poll; false when the poll was cancelled.
    func waitOneInterval(on ticker: any Ticker) async -> Bool {
        await ticker.wait(seconds: TimeInterval(approvalPolling.intervalMs) / 1000)
    }

    func pollApprovalForTesting(conn: WifiConnection, server: DiscoveredServer) async {
        await pollApproval(conn: conn, server: server)
    }

    func beginPairing(_ id: String) {
        pairingDepth[id, default: 0] += 1
        pairingInFlight.insert(id)
    }

    func endPairing(_ id: String) {
        let depth = (pairingDepth[id] ?? 1) - 1
        if depth > 0 {
            pairingDepth[id] = depth
        } else {
            pairingDepth.removeValue(forKey: id)
            pairingInFlight.remove(id)
        }
    }

    func startConnectTask(for conn: WifiConnection, server: DiscoveredServer, intent: ConnectIntent) {
        let id = conn.id
        cancelConnectTask(id)
        let generation = (connectGenerations[id] ?? 0) &+ 1
        connectGenerations[id] = generation
        connectTasks[id] = Task { [weak self] in
            defer { self?.finishConnectTask(id: id, generation: generation) }
            await self?.pairAndConnect(conn: conn, server: server, intent: intent)
        }
    }

    func cancelConnectTask(_ id: String) {
        connectGenerations[id] = (connectGenerations[id] ?? 0) &+ 1
        connectTasks.removeValue(forKey: id)?.cancel()
    }

    func cancelApproval(_ id: String) {
        guard let attempt = pairingAttempts.state[id], attempt.phase != .approved else { return }
        dropPairing(id)
        if let conn = host?.connection(for: id), !conn.hasLiveSession {
            conn.markDisconnected()
        }
    }

    func dropPairing(_ id: String) {
        cancelApprovalPoll(id)
        cancelPinSubmission(id)
        pairingAttempts.end(id)
    }

    func cancelApprovalPoll(_ id: String) {
        approvalPolls.removeValue(forKey: id)?.cancel()
    }

    func cancelPinSubmission(_ id: String) {
        pinSubmissions.removeValue(forKey: id)?.cancel()
    }

    func pairAndConnect(conn: WifiConnection, server: DiscoveredServer, intent: ConnectIntent) async {
        let id = WifiConnection.idFor(server)
        if auth.store.sharedKey(for: id)?.count == 64 {
            await host?.openSession(conn: conn, server: server, intent: intent)
            return
        }
        if intent != .userInitiated {
            conn.markDisconnected()
            host?.notePairingGap(.noKey(answered: false), for: id)
            return
        }
        await probeAndOpen(conn: conn, server: server)
    }

    func pairWithPin(_ server: DiscoveredServer, pin: String) {
        guard let conn = host?.pooledConnection(for: server) else { return }
        conn.markConnecting()
        cancelPinSubmission(conn.id)
        pairingAttempts.startSubmission(conn.id)
        pinSubmissions[conn.id] = Task { [weak self] in
            await self?.submitPin(conn: conn, server: server, pin: pin)
        }
    }

    func pairWithClientPin(_ server: DiscoveredServer, clientPin: String) {
        host?.cacheServer(server)
        guard let conn = host?.pooledConnection(for: server) else { return }
        conn.updateServer(server)
        conn.markConnecting()
        cancelApprovalPoll(conn.id)
        pairingAttempts.awaitApproval(conn.id, clientPin: clientPin)
        approvalPolls[conn.id] = Task { [weak self] in
            await self?.runApprovalFlow(conn: conn, server: server, clientPin: clientPin)
        }
    }

    private func finishConnectTask(id: String, generation: Int) {
        guard connectGenerations[id] == generation else { return }
        connectTasks.removeValue(forKey: id)
    }

    private func adoptPairedKey(_ sharedKey: String, conn: WifiConnection, server: DiscoveredServer) async {
        auth.store.setSharedKey(sharedKey, for: conn.id)
        host?.clearPairingGap(conn.id)
        await host?.openSession(conn: conn, server: server, intent: .userInitiated)
    }

    private func reportPairingFailure(_ conn: WifiConnection, _ failure: ConnectionFailure) {
        if approvalPolls[conn.id] == nil, pinSubmissions[conn.id] == nil {
            conn.markDisconnected()
        }
        host?.emit(.pairingFailed(serverId: conn.id, failure: failure))
    }
}

private extension SatellitePairingCoordinator {

    func probeAndOpen(conn: WifiConnection, server: DiscoveredServer) async {
        beginPairing(conn.id)
        defer { endPairing(conn.id) }
        let offered = conn.offeredProtocolVersion
        let pair = await auth.pairing.pair(
            ip: server.ip,
            port: server.pairPort,
            deviceId: auth.deviceId,
            deviceName: auth.deviceName(),
            pin: "",
            protocolVersion: offered
        )
        guard !Task.isCancelled else { return }
        switch PairingClient.classify(pair) {
        case let .success(sharedKey):
            await adoptPairedKey(sharedKey, conn: conn, server: server)
        case .authRequired, .pendingApproval, .pairingWindowClosed, .rateLimited, .pinBurned:
            host?.notePairingGap(.noKey(answered: true), for: conn.id)
            conn.markDisconnected()
            host?.emit(.pairingRequired(server))
        case let .versionMismatch(supported, supportedMin):
            if host?.lowerOfferOrFail(conn, intent: .userInitiated, offered: offered, supported: supported, supportedMin: supportedMin)
                == true
            {
                await probeAndOpen(conn: conn, server: server)
            }
        case let .unreachable(detail):
            host?.notePairingGap(.noKey(answered: false), for: conn.id)
            conn.markDisconnected()
            host?.emit(.failure(serverId: conn.id, auth.unreachableFailure(server, detail: detail), attempt: .own))
        }
    }

    func submitPin(conn: WifiConnection, server: DiscoveredServer, pin: String) async {
        beginPairing(conn.id)
        defer { endPairing(conn.id) }
        let offered = conn.offeredProtocolVersion
        let pair = await auth.pairing.pair(
            ip: server.ip,
            port: server.pairPort,
            deviceId: auth.deviceId,
            deviceName: auth.deviceName(),
            pin: pin,
            protocolVersion: offered
        )
        guard !Task.isCancelled else { return }
        switch PairingClient.classify(pair) {
        case let .success(sharedKey):
            pinSubmissions.removeValue(forKey: conn.id)
            cancelApprovalPoll(conn.id)
            pairingAttempts.end(conn.id)
            await adoptPairedKey(sharedKey, conn: conn, server: server)
        case .authRequired:
            rejectPin(conn, .wrongPin, failure: .pairingRejected(detail: pair.error))
        case .pairingWindowClosed:
            rejectPin(conn, .wrongPin, failure: .pairingWindowClosed)
        case let .rateLimited(retryAfterSec):
            let sec = max(0, retryAfterSec ?? 0)
            rejectPin(conn, .pinBurned(retryAfterSec: retryAfterSec), failure: .pairingRateLimited(retryAfterSec: sec))
        case let .pinBurned(retryAfterSec):
            rejectPin(conn, .pinBurned(retryAfterSec: retryAfterSec), failure: .pairingRejected(detail: pair.error))
        case .pendingApproval:
            rejectPin(conn, .pending, failure: .pairingRejected(detail: pair.error))
        case let .versionMismatch(supported, supportedMin):
            guard let step = host?.settleOffer(conn, offered: offered, supported: supported, supportedMin: supportedMin) else { return }
            switch step {
            case .retryLower: await submitPin(conn: conn, server: server, pin: pin)
            case let .failed(failure): rejectPin(conn, .versionMismatch, failure: failure)
            }
        case let .unreachable(detail):
            let failure = auth.unreachableFailure(server, detail: detail)
            rejectPin(conn, failure == .identityChanged ? .identityChanged : .unreachable, failure: failure)
        }
    }

    func rejectPin(_ conn: WifiConnection, _ rejection: PinRejection, failure: ConnectionFailure) {
        pinSubmissions.removeValue(forKey: conn.id)
        pairingAttempts.reject(conn.id, rejection)
        reportPairingFailure(conn, failure)
    }

    func runApprovalFlow(conn: WifiConnection, server: DiscoveredServer, clientPin: String) async {
        beginPairing(conn.id)
        defer { endPairing(conn.id) }
        let offered = conn.offeredProtocolVersion
        let submitted = await auth.pairing.pair(
            ip: server.ip,
            port: server.pairPort,
            deviceId: auth.deviceId,
            deviceName: auth.deviceName(),
            pin: "",
            clientPin: clientPin,
            protocolVersion: offered
        )
        guard !Task.isCancelled,
              await submissionNeedsPolling(submitted, conn: conn, server: server, clientPin: clientPin, offered: offered) else
        {
            return
        }
        await pollApproval(conn: conn, server: server)
    }

    func submissionNeedsPolling(
        _ submitted: PairResponse,
        conn: WifiConnection,
        server: DiscoveredServer,
        clientPin: String,
        offered: Int
    ) async -> Bool {
        switch PairingClient.classify(submitted) {
        case .pendingApproval:
            return true
        case let .success(sharedKey):
            await adoptApproval(sharedKey, conn: conn, server: server)
        case let .versionMismatch(supported, supportedMin):
            guard let step = host?.settleOffer(conn, offered: offered, supported: supported, supportedMin: supportedMin) else {
                return false
            }
            switch step {
            case .retryLower: await runApprovalFlow(conn: conn, server: server, clientPin: clientPin)
            case let .failed(failure): endApproval(conn, phase: .versionMismatch, failure: failure)
            }
        case .pairingWindowClosed:
            endApproval(conn, phase: .pairingWindowClosed, failure: .pairingWindowClosed)
        case let .rateLimited(retryAfterSec), let .pinBurned(retryAfterSec):
            let sec = max(0, retryAfterSec ?? 0)
            endApproval(conn, phase: .rateLimited(retryAfterSec: sec), failure: .pairingRateLimited(retryAfterSec: sec))
        case .authRequired:
            endApproval(conn, phase: .timedOut, failure: .pairingRejected(detail: submitted.error))
        case let .unreachable(detail):
            let failure = auth.unreachableFailure(server, detail: detail)
            endApproval(conn, phase: failure == .identityChanged ? .identityChanged : .timedOut, failure: failure)
        }
        return false
    }

    func pollApproval(conn: WifiConnection, server: DiscoveredServer) async {
        let startingRevision = conn.sessionRevision
        let started = approvalPolling.uptimeSeconds()
        let ticker = makeTicker()
        while await waitOneInterval(on: ticker) {
            let beforeStatusMs = max(0, Int((approvalPolling.uptimeSeconds() - started) * 1000))
            pairingAttempts.advance(conn.id, elapsedMs: beforeStatusMs)
            let status = await auth.pairing.pairStatus(ip: server.ip, port: server.httpPort, deviceId: auth.deviceId)
            let superseded = Task.isCancelled || (conn.state == .live && conn.sessionRevision != startingRevision)
            if superseded {
                return
            }
            let elapsedMs = max(0, Int((approvalPolling.uptimeSeconds() - started) * 1000))
            pairingAttempts.advance(conn.id, elapsedMs: elapsedMs)
            if await applyApprovalReply(status, elapsedMs: elapsedMs, conn: conn, server: server) == .finished {
                return
            }
        }
    }

    private func applyApprovalReply(
        _ status: PairStatusResponse,
        elapsedMs: Int,
        conn: WifiConnection,
        server: DiscoveredServer
    ) async -> PollStep {
        if !status.reachable, auth.pinMismatches.consume(server.ip) {
            endApproval(conn, phase: .identityChanged, failure: .identityChanged)
            return .finished
        }
        if status.httpStatus == 403 || status.error == ProtocolConstants.pairErrorPairingWindowClosed {
            endApproval(conn, phase: .pairingWindowClosed, failure: .pairingWindowClosed)
            return .finished
        }
        if status.httpStatus == 429 || status.error == ProtocolConstants.pairErrorRateLimited {
            let sec = max(0, status.retryAfterSec ?? 0)
            endApproval(conn, phase: .rateLimited(retryAfterSec: sec), failure: .pairingRateLimited(retryAfterSec: sec))
            return .finished
        }
        let verdict = classifyApproval(PairingClient.approvalReply(status), sawPending: Self.submitAnsweredPending)
        let action = nextReversePairingAction(verdict: verdict, elapsedMs: elapsedMs, deadlineMs: approvalPolling.timeoutMs)
        switch action {
        case let .approve(sharedKeyHex):
            await adoptApproval(sharedKeyHex, conn: conn, server: server)
            return .finished
        case .decline:
            endApproval(conn, phase: .declined, failure: .approvalDeclined)
            return .finished
        case .timeOut:
            endApproval(conn, phase: .timedOut, failure: .approvalTimedOut)
            return .finished
        case .keepPolling:
            return .keepPolling
        }
    }

    func adoptApproval(_ sharedKey: String, conn: WifiConnection, server: DiscoveredServer) async {
        approvalPolls.removeValue(forKey: conn.id)
        cancelPinSubmission(conn.id)
        pairingAttempts.finish(conn.id, phase: .approved)
        await adoptPairedKey(sharedKey, conn: conn, server: server)
        pairingAttempts.end(conn.id)
    }

    func endApproval(_ conn: WifiConnection, phase: ReversePairingPhase, failure: ConnectionFailure) {
        approvalPolls.removeValue(forKey: conn.id)
        pairingAttempts.finish(conn.id, phase: phase)
        reportPairingFailure(conn, failure)
    }
}
