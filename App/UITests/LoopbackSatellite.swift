// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Foundation
import Network

/// Standalone loopback Satellite server running inside `DishUITests` on
/// `127.0.0.1`, speaking real TLS 1.3 REST, ChaCha20-Poly1305 UDP 9876
/// heartbeats, and ChaCha20-Poly1305 UDP 9880 H.264 media frames so UI tests
/// drive the real `DishApp` end-to-end with zero mocked UI layers.
final class LoopbackSatellite: @unchecked Sendable {

    struct Ports {
        let rest: UInt16
        let udp: UInt16
        let media: UInt16
    }

    struct State {
        var pairingKeyHex: String?
        var pendingClientPin: String?
        var approvalStatus = "none"
        var stagedKeyHex: String?
        var activeToken: UInt32 = 0x1020_3040
        var sessionKey: SymmetricKey?
        var controlEpoch: UInt16 = 1
        var slotTypes: [Int: Int] = [:]
        var mouseControlGranted = false
        var screenEpoch: UInt32 = 1
        var appRunning = false
        var appClosing = false
        var activeAppId: String?
        var videoOn = "none"
        var audioOn = "none"
        var audioRoute = "picture"
        var streamId: UInt32 = 42
        var hostSalt = Data((0 ..< 16).map { UInt8($0 + 0x21) })
        var viewerSalt: Data?
        var keepStillRunningOnGracefulClose = false
        var screenPosts: [[String: Any]] = []
        var screenDeletes: [String] = []
        var screenForceDeletes: [String] = []
        var pairPinsSubmitted: [String] = []
    }

    let name: String
    let machineId: String
    let operatorPin = "7391"
    var serverId: String {
        "mid:\(machineId)"
    }

    let lock = NSLock()
    var state = State()
    let queue = DispatchQueue(label: "dish.uitest.loopback-satellite")
    var restListener: NWListener?
    var restConnections: [NWConnection] = []
    var udpFd: Int32 = -1
    var udpSource: (any DispatchSourceRead)?
    var mediaFd: Int32 = -1
    var mediaSource: (any DispatchSourceRead)?
    var mediaTimer: (any DispatchSourceTimer)?
    var mediaPeer: sockaddr_in?
    var mediaDownSeq: UInt64 = 1
    var mediaFrameSeq: UInt32 = 1
    var h264Keyframe = Data()
    private(set) var ports = Ports(rest: 0, udp: 0, media: 0)

    init(name: String = "Living Room PC", machineId: String = "ui-sat-1", prePairedKeyHex: String? = nil) {
        self.name = name
        self.machineId = machineId
        state.pairingKeyHex = prePairedKeyHex
    }

    deinit {
        stop()
    }

    // MARK: - Test Knobs & Assertions

    var lastClientPin: String? {
        withState { $0.pendingClientPin }
    }

    var screenPosts: [[String: Any]] {
        withState { $0.screenPosts }
    }

    var screenDeletes: [String] {
        withState { $0.screenDeletes }
    }

    var screenForceDeletes: [String] {
        withState { $0.screenForceDeletes }
    }

    var isAppRunning: Bool {
        withState { $0.appRunning }
    }

    var keepStillRunningOnGracefulClose: Bool {
        get { withState { $0.keepStillRunningOnGracefulClose } }
        set { withState { $0.keepStillRunningOnGracefulClose = newValue } }
    }

    func approveClientPin() {
        withState { state in
            let key = state.pairingKeyHex ?? String(repeating: "ab", count: 32)
            state.pairingKeyHex = key
            state.stagedKeyHex = key
            state.approvalStatus = "approved"
        }
    }

    func declineClientPin() {
        withState { state in
            state.approvalStatus = "denied"
        }
    }

    func discoveredServerJSON() -> String {
        """
        [{"name":"\(name)","ip":"127.0.0.1","udpPort":\(ports.udp),"pairPort":\(ports.rest),\
        "httpPort":\(ports.rest),"machineId":"\(machineId)"}]
        """
    }

    func rememberedListJSON() -> String {
        """
        [{"id":"\(serverId)","name":"\(name)","ip":"127.0.0.1","udpPort":\(ports.udp),\
        "pairPort":\(ports.rest),"httpPort":\(ports.rest),"machineId":"\(machineId)"}]
        """
    }

    func pairingKeysJSON() -> String {
        guard let key = withState({ $0.pairingKeyHex }) else { return "{}" }
        return "{\"\(serverId)\":\"\(key)\"}"
    }

    // MARK: - Lifecycle

    func start() throws {
        h264Keyframe = try LoopbackMediaCodec.encodeSingleH264Keyframe(width: 320, height: 240)
        let restPort = try startTlsRestListener()
        let (controlFd, controlPort) = try openLoopbackUdp()
        udpFd = controlFd
        let (videoFd, videoPort) = try openLoopbackUdp()
        mediaFd = videoFd
        ports = Ports(rest: restPort, udp: controlPort, media: videoPort)
        startControlUdpReader(fd: controlFd)
        startMediaUdpReader(fd: videoFd)
    }

    func stop() {
        restListener?.cancel()
        restListener = nil
        let openConnections: [NWConnection] = withState { _ in
            let current = restConnections
            restConnections = []
            return current
        }
        openConnections.forEach { $0.cancel() }
        mediaTimer?.cancel()
        mediaTimer = nil
        udpSource?.cancel()
        udpSource = nil
        mediaSource?.cancel()
        mediaSource = nil
        udpFd = -1
        mediaFd = -1
    }

    func withState<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }
}
