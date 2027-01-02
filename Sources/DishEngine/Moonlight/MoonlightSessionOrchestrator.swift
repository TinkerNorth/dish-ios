// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Narrow pool bridge consumed by `MoonlightSessionOrchestrator`.
@MainActor
protocol MoonlightSessionOrchestratorHost: AnyObject {
    var allConnectionIds: [String] { get }
    func connection(for hostId: String) -> MoonlightConnection?
    func findOrCreate(_ host: MoonlightHost) -> MoonlightConnection
    func hostFor(_ hostId: String) -> MoonlightHost?
    func probeHost(_ host: MoonlightHost) async -> MoonlightProbe
    func emit(_ event: MoonlightConnectionEvent)
    func publishSessionHosts(notifyEvenIfUnchanged: Bool)
}

extension MoonlightSessionOrchestratorHost {
    func publishSessionHosts() {
        publishSessionHosts(notifyEvenIfUnchanged: false)
    }
}

/// Owns serialized Moonlight session convergence (`applyDesired`, `retrySessions`,
/// `disconnect`, `quitHostApp`, `startVideoStream`, `reconfigureLiveVideoStream`,
/// `stopVideoStream`), `userDisconnectedHosts`, and `MoonlightSessionEffect` execution.
@MainActor
final class MoonlightSessionOrchestrator {
    static let rikeyLength = 16

    var desired: [String: [MoonlightPadRequest]] = [:]
    var userDisconnectedHosts: Set<String> = []
    var attempts: [String: MoonlightSessionAttempt] = [:]

    private var chain: Task<Void, Never>?
    private let store: MoonlightHostStore
    private let prober: MoonlightHostProber
    private let memory: MoonlightBindingMemory
    private let videoHost: MoonlightVideoStreamHost
    private let edges: any MoonlightSessionEdges
    private let uniqueIdProvider: @MainActor () -> String
    private let random: (Int) -> Data
    private let nonce: () -> String
    weak var host: (any MoonlightSessionOrchestratorHost)?

    init(
        store: MoonlightHostStore,
        prober: MoonlightHostProber,
        memory: MoonlightBindingMemory,
        videoHost: MoonlightVideoStreamHost,
        edges: any MoonlightSessionEdges,
        uniqueId: @escaping @MainActor () -> String,
        random: @escaping (Int) -> Data,
        nonce: @escaping () -> String
    ) {
        self.store = store
        self.prober = prober
        self.memory = memory
        self.videoHost = videoHost
        self.edges = edges
        uniqueIdProvider = uniqueId
        self.random = random
        self.nonce = nonce
    }

    func serialized(_ work: @escaping @MainActor () async -> Void) {
        let previous = chain
        chain = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    func awaitQuiet() async {
        await chain?.value
    }

    func applyDesired(_ desired: [String: [MoonlightPadRequest]]) {
        self.desired = desired
        converge()
    }

    func retrySessions(hostId: String? = nil) {
        if let hostId {
            userDisconnectedHosts.remove(hostId)
        } else {
            userDisconnectedHosts.removeAll()
        }
        converge()
    }

    func resumeInForeground() {
        converge()
    }

    func disconnect(hostId: String, suppressAutoReconnect: Bool = false) {
        if suppressAutoReconnect {
            userDisconnectedHosts.insert(hostId)
        }
        serialized { [weak self] in
            guard let self, let conn = host?.connection(for: hostId) else { return }
            await run(conn.apply(.stopRequested), on: conn)
            host?.publishSessionHosts()
        }
    }

    func stopSessionsForBackground() {
        prober.clearProbeAnswered()
        for hostId in (host?.allConnectionIds ?? []).sorted() {
            disconnect(hostId: hostId, suppressAutoReconnect: false)
        }
    }

    func quitHostApp(_ targetHost: MoonlightHost) {
        serialized { [weak self] in await self?.quitNow(targetHost) }
    }

    func startVideoStream(hostId: String, appId: String) {
        userDisconnectedHosts.remove(hostId)
        serialized { [weak self] in
            await self?.openVideoSession(hostId: hostId, appId: appId, switching: false)
        }
    }

    func reconfigureLiveVideoStream(hostId: String) {
        guard videoHost.activeVideoHostId == hostId, let appId = videoHost.activeVideoAppId else { return }
        videoHost.isSwitchingVideoStream = true
        serialized { [weak self] in
            guard let self else { return }
            await openVideoSession(hostId: hostId, appId: appId, switching: true)
            videoHost.isSwitchingVideoStream = false
        }
    }

    func stopVideoStream(hostId: String) {
        serialized { [weak self] in
            guard let self else { return }
            videoHost.isSwitchingVideoStream = false
            if videoHost.activeVideoHostId == hostId {
                videoHost.detachMediaReceiver(for: hostId, notifyClose: true)
            }
            if let conn = host?.connection(for: hostId), conn.padCount == 0 {
                await run(conn.apply(.stopRequested), on: conn)
                host?.publishSessionHosts()
            }
        }
    }

    func clearHostState(_ id: String) {
        attempts.removeValue(forKey: id)
        userDisconnectedHosts.remove(id)
    }

    func run(_ effects: [MoonlightSessionEffect], on conn: MoonlightConnection) async {
        for effect in effects {
            await perform(effect, on: conn)
        }
    }

    static func rikeyId(from bytes: Data) -> Int32 {
        var value: UInt32 = 0
        for (index, byte) in bytes.prefix(4).enumerated() {
            value |= UInt32(byte) << (8 * UInt32(index))
        }
        return Int32(bitPattern: value)
    }
}

private extension MoonlightSessionOrchestrator {

    func converge() {
        let snapshot = desired
        serialized { [weak self] in await self?.convergeAll(snapshot) }
    }

    func convergeAll(_ desired: [String: [MoonlightPadRequest]]) async {
        for (hostId, pads) in desired.sorted(by: { $0.key < $1.key })
            where !pads.isEmpty && !userDisconnectedHosts.contains(hostId)
        {
            await convergeHost(hostId, pads)
        }
        let wanted = Set(desired.filter { !$0.value.isEmpty }.keys)
        for hostId in (host?.allConnectionIds ?? []).sorted() where !wanted.contains(hostId) {
            await releaseHost(hostId)
        }
        host?.publishSessionHosts()
    }

    func convergeHost(_ hostId: String, _ pads: [MoonlightPadRequest]) async {
        guard let targetHost = host?.hostFor(hostId), let conn = host?.findOrCreate(targetHost) else { return }
        conn.updateHost(targetHost)
        let wanted = Set(pads.map(\.slotId))
        for pad in conn.pads where !wanted.contains(pad.slotId) {
            _ = conn.releasePad(pad.slotId)
        }
        switch moonlightConverge(phase: conn.phase, wantedPads: wanted.count) {
        case .wait:
            break
        case .open:
            placePads(conn, targetHost, pads)
            attempts[targetHost.id] = MoonlightSessionAttempt()
            await run(conn.apply(.startRequested), on: conn)
        case .announce:
            placePads(conn, targetHost, pads)
        case .release, .cancel:
            await releaseHost(hostId)
        }
    }

    func placePads(_ conn: MoonlightConnection, _ targetHost: MoonlightHost, _ pads: [MoonlightPadRequest]) {
        for pad in pads {
            switch MoonlightPadRules.placement(held: conn.pad(for: pad.slotId)?.announced, wanted: pad.announced) {
            case .acquire:
                if conn.acquirePad(pad.slotId, as: pad.announced) == nil {
                    host?.emit(.hostFull(targetHost))
                }
            case .reannounce:
                _ = conn.reannouncePad(pad.slotId, as: pad.announced)
            case .keep:
                break
            }
        }
    }

    func releaseHost(_ hostId: String) async {
        guard let conn = host?.connection(for: hostId) else { return }
        attempts[hostId]?.lastPadLeftLive = conn.isStreaming
        for pad in conn.pads {
            _ = conn.releasePad(pad.slotId)
        }
        await run(conn.apply(.stopRequested), on: conn)
    }

    func quitNow(_ targetHost: MoonlightHost) async {
        if let conn = host?.connection(for: targetHost.id) {
            attempts[targetHost.id]?.launched = false
            for pad in conn.pads {
                _ = conn.releasePad(pad.slotId)
            }
            await run(conn.apply(.stopRequested), on: conn)
        }
        _ = await prober.cancelHostApp(targetHost)
        host?.publishSessionHosts()
        host?.emit(.appCloseRequested(targetHost))
    }

    func openVideoSession(hostId: String, appId: String, switching: Bool) async {
        guard let targetHost = host?.hostFor(hostId), let conn = host?.findOrCreate(targetHost) else { return }
        let title = prober.hostApps[hostId]?.first(where: { $0.id == appId })?.title ?? appId
        memory.rememberApp(hostId: hostId, appId: appId, appName: title) { targetHost }
        conn.updateHost(targetHost)
        if let otherHostId = videoHost.activeVideoHostId, otherHostId != hostId {
            videoHost.detachMediaReceiver(for: otherHostId, notifyClose: false)
        }
        let prevAppId = conn.sessionAppId ?? attempts[targetHost.id]?.appId
        let changingApp = !switching && prevAppId != nil && prevAppId != appId
        let wasActiveVideo = videoHost.activeVideoHostId == hostId
        if switching || wasActiveVideo {
            videoHost.isSwitchingVideoStream = true
        }
        defer { finishVideoOpenDefer(hostId: hostId, switching: switching, wasActiveVideo: wasActiveVideo) }
        if conn.hasSession {
            await stopExistingVideoSession(conn: conn, targetHost: targetHost, cancelApp: changingApp)
        }
        let attempt = MoonlightSessionAttempt()
        attempt.appId = appId
        attempt.appName = title
        attempt.rikey = random(Self.rikeyLength)
        attempt.rikeyId = Self.rikeyId(from: random(4))
        attempt.wantsVideoMedia = true
        attempts[targetHost.id] = attempt
        await run(conn.apply(switching ? .resumeRequested : .startRequested), on: conn)
    }

    func finishVideoOpenDefer(hostId: String, switching: Bool, wasActiveVideo: Bool) {
        guard !switching else { return }
        videoHost.isSwitchingVideoStream = false
        if wasActiveVideo, videoHost.activeVideoHostId == nil {
            videoHost.onVideoSurfaceEvent?(false, hostId)
        }
    }

    func stopExistingVideoSession(conn: MoonlightConnection, targetHost: MoonlightHost, cancelApp: Bool) async {
        videoHost.detachMediaReceiver(for: targetHost.id, notifyClose: false)
        attempts[targetHost.id]?.lastPadLeftLive = false
        await run(conn.apply(.stopRequested), on: conn)
        if cancelApp {
            _ = await prober.cancelHostApp(targetHost)
        }
    }

    func perform(_ effect: MoonlightSessionEffect, on conn: MoonlightConnection) async {
        switch effect {
        case .fetchServerInfo:
            let event = await serverInfoEvent(conn)
            await run(conn.apply(event), on: conn)
        case .sendLaunch:
            let event = await launchEvent(conn)
            await run(conn.apply(event), on: conn)
        case .openRtsp:
            await run(conn.apply(.rtspReady), on: conn)
        case let .sendRtsp(step):
            let cfg = attempts[conn.id]?.streamConfig ?? MoonlightStreamConfig()
            let ok = await attempts[conn.id]?.rtsp?.perform(step, config: cfg) ?? false
            await run(conn.apply(ok ? .rtspStepOk : .rtspFailed), on: conn)
        case .connectControl:
            let event = await connectControl(conn)
            await run(conn.apply(event), on: conn)
        case .startStreaming:
            startStreaming(conn)
        case .sendTermination:
            conn.sendTermination()
        case .teardown:
            await teardown(conn)
        case .notifyFailure:
            notifyFailure(conn)
        }
    }

    func serverInfoEvent(_ conn: MoonlightConnection) async -> MoonlightSessionEvent {
        let targetHost = conn.host
        let probe = await host?.probeHost(targetHost) ?? MoonlightProbe(trust: .unreachable)
        attempts[targetHost.id]?.probe = probe
        let remembered = store.host(id: targetHost.id).map { $0.paired || $0.refused } ?? false
        switch probe.trust {
        case .paired: return .serverInfoOk(paired: true, remembered: remembered, identityChanged: false)
        case .replaced: return .serverInfoOk(paired: true, remembered: true, identityChanged: true)
        case .trustLost: return .serverInfoOk(paired: false, remembered: true, identityChanged: false)
        case .notPaired: return .serverInfoOk(paired: false, remembered: false, identityChanged: false)
        case .unreachable, .remembered, .checking: return .serverInfoFailed
        }
    }

    func launchEvent(_ conn: MoonlightConnection) async -> MoonlightSessionEvent {
        let targetHost = conn.host
        guard let attempt = attempts[targetHost.id] else { return .launchFailed }
        if attempt.appId.isEmpty, let refusal = settleApp(attempt, host: targetHost) {
            return refusal
        }
        let launch = videoHost.makeLaunchRequest(for: attempt, host: targetHost)
        let request = conn.machine.resuming
            ? MoonlightUrls.resume(targetHost.endpoint, uniqueId: uniqueIdProvider(), launch: launch, nonce: nonce())
            : MoonlightUrls.launch(targetHost.endpoint, uniqueId: uniqueIdProvider(), launch: launch, nonce: nonce())
        let reply = await prober.gateway.getSecure(request, hostId: targetHost.id)
        let status = MoonlightXml.status(reply.body)
        attempt.hostMessage = status?.message ?? ""
        let launched = MoonlightXml.launchReply(reply.body)
        if reply.ok, let status, status.ok, let launched, launched.sessionUrl != nil || launched.launched {
            attempt.rtsp = edges.rtspClient(address: targetHost.address, port: launched.rtspPort)
            attempt.launched = true
            return .launchOk
        }
        if let status, status.appAlreadyRunning {
            return .launchBusy(resumable: status.resume)
        }
        return .launchFailed
    }

    func settleApp(_ attempt: MoonlightSessionAttempt, host targetHost: MoonlightHost) -> MoonlightSessionEvent? {
        let remembered = store.host(id: targetHost.id)
        let pick = remembered?.lastAppId ?? ""
        let pickedName = (remembered?.lastAppName).flatMap { $0.isEmpty ? nil : $0 }
        let apps = attempt.probe.apps
        if !pick.isEmpty, attempt.probe.appsFetched, !apps.contains(where: { $0.id == pick }) {
            attempt.appName = pickedName ?? pick
            return .pickedAppRemoved
        }
        guard let appId = pick.isEmpty ? apps.first?.id : pick else { return .noAppsAvailable }
        attempt.appId = appId
        attempt.appName = pickedName ?? apps.first { $0.id == appId }?.title ?? ""
        attempt.rikey = random(Self.rikeyLength)
        attempt.rikeyId = Self.rikeyId(from: random(4))
        return nil
    }

    func connectControl(_ conn: MoonlightConnection) async -> MoonlightSessionEvent {
        let targetHost = conn.host
        guard let attempt = attempts[targetHost.id], let ports = attempt.rtsp?.negotiated else { return .controlLost }
        let pinger = edges.mediaPinger(address: targetHost.address, ports: ports)
        pinger.start()
        attempt.pinger = pinger
        let session = await edges.connectControl(
            address: targetHost.address,
            ports: ports,
            rikey: attempt.rikey,
            onEvent: { event in conn.receive(event) },
            onClosed: { conn.linkClosed() }
        )
        guard let session else {
            pinger.stop()
            attempt.pinger = nil
            return .controlLost
        }
        attempt.session = session
        return .controlConnected
    }

    func startStreaming(_ conn: MoonlightConnection) {
        let targetHost = conn.host
        guard let attempt = attempts[targetHost.id], let session = attempt.session else { return }
        conn.adopt(session: session, pinger: attempt.pinger, appId: attempt.appId, appName: attempt.appName)
        attempt.wentLive = true
        memory.rememberPaired(targetHost, appId: attempt.appId, appName: attempt.appName, paired: true)
        if attempt.wantsVideoMedia, let ports = attempt.rtsp?.negotiated {
            videoHost.attachMediaReceiver(for: conn, attempt: attempt, ports: ports)
        }
        host?.publishSessionHosts(notifyEvenIfUnchanged: true)
    }

    func teardown(_ conn: MoonlightConnection) async {
        let targetHost = conn.host
        if videoHost.activeVideoHostId == targetHost.id {
            videoHost.detachMediaReceiver(for: targetHost.id, notifyClose: !videoHost.isSwitchingVideoStream)
        }
        conn.setHdrModeHandler(nil)
        conn.teardown()
        if case let .failed(reason) = conn.phase,
           reason == .dropped || reason == .unreachable || reason == .controlLost
        {
            prober.clearProbeAnswered(hostId: targetHost.id)
        }
        host?.publishSessionHosts(notifyEvenIfUnchanged: true)
        guard let attempt = attempts[targetHost.id] else { return }
        attempt.session = nil
        attempt.pinger = nil
        attempt.rtsp = nil
        let handBack = shouldHandBackApp(
            launched: attempt.launched,
            wentLive: attempt.wentLive,
            lastControllerLeft: attempt.lastPadLeftLive
        )
        guard handBack else { return }
        attempt.launched = false
        _ = await prober.cancelHostApp(targetHost)
    }

    func notifyFailure(_ conn: MoonlightConnection) {
        let targetHost = conn.host
        guard case let .failed(reason) = conn.phase else { return }
        let attempt = attempts[targetHost.id]
        switch reason {
        case .hostReplaced: host?.emit(.hostReplaced(targetHost))
        case .appAlreadyRunning: host?.emit(.appAlreadyRunning(host: targetHost, resumable: false))
        case .resumeFailed: host?.emit(.rejoinRefused(targetHost))
        case .launchRejected: host?.emit(.launchRefused(host: targetHost, message: attempt?.hostMessage ?? ""))
        case .rtspRejected, .controlLost: host?.emit(.setupFailed(targetHost))
        case .noApps: host?.emit(.noAppsAvailable(targetHost))
        case .appRemoved: host?.emit(.appRemoved(host: targetHost, appName: attempt?.appName ?? ""))
        case .hostEnded: host?.emit(.endedByHost(targetHost))
        case .unreachable, .notPaired, .trustLost, .dropped: break
        }
    }
}
