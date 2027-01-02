// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The plaintext RTSP handshake over TCP, one connection per message because
// a Moonlight host answers exactly one message per connection and hangs up:
// an idle read straight after the OPTIONS reply returns end of stream, and a
// second message written into that socket is never seen at all. The reply
// is framed by that hang-up as much as by Content-length; the DESCRIBE SDP
// arrives with no length at all. Message text is the pure MoonlightRtsp codec;
// this owns the sockets, the CSeq and the session the host assigned.

import DishCore
import Foundation
import Network

/// What the handshake negotiated: the control port the ENet link dials with
/// the connect token, the media ports the pings keep open (a host may name
/// none for one), and the per-session ping payload.
struct MoonlightStreamPorts: Equatable {
    var controlPort: UInt16
    var videoPort: UInt16?
    var audioPort: UInt16?
    var connectData: UInt32
    var pingPayload: String
}

final class MoonlightRtspClient: Sendable {
    static let timeout: TimeInterval = 5
    /// Hard 64 KiB cap on any single RTSP response (headers + SDP) so a rogue host cannot OOM the client.
    static let maxResponseBytes = 64 * 1024

    enum FramingReading: Equatable {
        case incomplete
        case done(MoonlightRtspResponse?)
    }

    /// The facts the steps leave behind, under one lock: the next CSeq, the
    /// session the first SETUP named, the ports.
    private struct Negotiation {
        var cseq = 0
        var sessionId = ""
        var ports = MoonlightStreamPorts(controlPort: 0, videoPort: nil, audioPort: nil, connectData: 0, pingPayload: "")
    }

    private let address: String
    private let port: UInt16
    private let queue: DispatchQueue
    private let negotiation = TrackedLock(Negotiation(), "moonlight.rtspNegotiation")

    init(address: String, port: UInt16, queue: DispatchQueue = DispatchQueue(label: "dish.moonlight.rtsp")) {
        self.address = address
        self.port = port
        self.queue = queue
    }

    var target: String {
        "rtsp://\(uriHost(address)):\(port)"
    }

    /// The reply once its head is in and its body is complete: by the length
    /// the host named, or by the hang-up. A declared length over the cap is
    /// rejected immediately on the head alone, before buffering 64 KiB.
    static func reading(_ received: Data, closed: Bool) -> FramingReading {
        guard received.count <= maxResponseBytes else { return .done(nil) }
        let hasHeadEnd = received.range(of: Data("\r\n\r\n".utf8)) != nil
            || received.range(of: Data("\n\n".utf8)) != nil
        guard hasHeadEnd else {
            return received.count >= maxResponseBytes ? .done(nil) : .incomplete
        }
        guard let text = String(bytes: received, encoding: .utf8),
              let response = MoonlightRtspResponse.parse(text) else
        {
            return .done(nil)
        }
        if let rawLength = response.option("Content-length")?.trimmingCharacters(in: .whitespaces), !rawLength.isEmpty {
            if let length = Int(rawLength) {
                if length > maxResponseBytes {
                    return .done(nil)
                }
            } else if rawLength.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return .done(nil)
            }
        }
        let bodyIsIn = response.contentLength().map { response.payload.utf8.count >= $0 } ?? false
        return bodyIsIn || closed ? .done(response) : .incomplete
    }

    /// The whole handshake in the steps' order; nil at the first step the host
    /// refuses or drops.
    func handshake(config: MoonlightStreamConfig = MoonlightStreamConfig()) async -> MoonlightStreamPorts? {
        for step in MoonlightRtspStep.allCases {
            guard await perform(step, config: config) else { return nil }
        }
        return negotiated
    }

    /// Once every step has passed: the control port is required, the media ports are not.
    var negotiated: MoonlightStreamPorts? {
        negotiation.withLock { $0.ports.controlPort == 0 ? nil : $0.ports }
    }

    /// One step, as the session reducer asks for it: true on a 200.
    func perform(_ step: MoonlightRtspStep, config: MoonlightStreamConfig = MoonlightStreamConfig()) async -> Bool {
        let (cseq, sessionId) = negotiation.withLock { state -> (Int, String) in
            state.cseq += 1
            return (state.cseq, state.sessionId)
        }
        let request = request(for: step, cseq: cseq, sessionId: sessionId, config: config)
        guard let response = await exchange(request), response.ok else { return false }
        negotiation.withLock { Self.absorb(step, response, into: &$0) }
        return true
    }

    private func request(for step: MoonlightRtspStep, cseq: Int, sessionId: String, config: MoonlightStreamConfig) -> MoonlightRtspRequest {
        switch step {
        case .options: MoonlightRtsp.options(cseq: cseq, target: target)
        case .describe: MoonlightRtsp.describe(cseq: cseq, target: target)
        case .setupAudio: MoonlightRtsp.setup(cseq: cseq, streamId: "audio", sessionId: sessionId)
        case .setupVideo: MoonlightRtsp.setup(cseq: cseq, streamId: "video", sessionId: sessionId)
        case .setupControl: MoonlightRtsp.setup(cseq: cseq, streamId: "control", sessionId: sessionId)
        case .announce: MoonlightRtsp.announce(cseq: cseq, sessionId: sessionId, sdp: MoonlightRtsp.announceSdp(config))
        case .play: MoonlightRtsp.play(cseq: cseq, target: target, sessionId: sessionId)
        }
    }

    /// The facts each SETUP leaves behind: the session the first one named,
    /// the ports, the connect token, the ping payload.
    private static func absorb(_ step: MoonlightRtspStep, _ response: MoonlightRtspResponse, into state: inout Negotiation) {
        if state.sessionId.isEmpty, let named = response.sessionId() {
            state.sessionId = named
        }
        switch step {
        case .setupAudio:
            state.ports.audioPort = response.serverPort()
            if state.ports.pingPayload.isEmpty, let payload = response.pingPayload() {
                state.ports.pingPayload = payload
            }
        case .setupVideo:
            state.ports.videoPort = response.serverPort()
            if state.ports.pingPayload.isEmpty, let payload = response.pingPayload() {
                state.ports.pingPayload = payload
            }
        case .setupControl:
            state.ports.controlPort = response.serverPort() ?? 0
            state.ports.connectData = response.connectData() ?? 0
        case .options, .describe, .announce, .play:
            break
        }
    }

    /// One request over one connection: connect, write, read until the host
    /// hangs up or Content-length is satisfied, parse.
    private func exchange(_ request: MoonlightRtspRequest) async -> MoonlightRtspResponse? {
        await withCheckedContinuation { continuation in
            let exchange = MoonlightRtspExchange(
                host: address,
                port: port,
                text: request.encode(),
                timeout: Self.timeout,
                queue: queue
            ) { response in
                continuation.resume(returning: response)
            }
            exchange.start()
        }
    }
}

/// One message on one connection, finished exactly once.
private final class MoonlightRtspExchange: Sendable {
    private struct Progress {
        var finished = false
        var buffer = Data()
    }

    private let text: String
    private let timeout: TimeInterval
    private let queue: DispatchQueue
    private let connection: NWConnection
    private let finish: @Sendable (MoonlightRtspResponse?) -> Void
    private let progress = TrackedLock(Progress(), "moonlight.rtspExchange")

    init(
        host: String,
        port: UInt16,
        text: String,
        timeout: TimeInterval,
        queue: DispatchQueue,
        finish: @escaping @Sendable (MoonlightRtspResponse?) -> Void
    ) {
        self.text = text
        self.timeout = timeout
        self.queue = queue
        self.finish = finish
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout.rounded(.up))
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? .any,
            using: NWParameters(tls: nil, tcp: tcp)
        )
    }

    /// The deadline closure holds the exchange until the reply or the timeout.
    func start() {
        connection.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { self.complete(nil) }
    }

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            let processed = NWConnection.SendCompletion.contentProcessed { [weak self] error in
                if error != nil {
                    self?.complete(nil)
                }
            }
            connection.send(content: Data(text.utf8), completion: processed)
            receive()
        case .failed, .cancelled, .waiting:
            // Waiting is where a refused or unroutable connect parks until the
            // network changes; for a host the user named, that is the failure.
            complete(nil)
        case .setup, .preparing:
            break
        @unknown default:
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data {
                let overflowed = progress.withLock { state -> Bool in
                    if state.buffer.count + data.count > MoonlightRtspClient.maxResponseBytes {
                        return true
                    }
                    state.buffer.append(data)
                    return false
                }
                if overflowed {
                    complete(nil)
                    return
                }
            }
            if error != nil {
                complete(nil)
                return
            }
            let buffer = progress.withLock { $0.buffer }
            switch MoonlightRtspClient.reading(buffer, closed: isComplete) {
            case let .done(response):
                complete(response)
                return
            case .incomplete:
                if isComplete {
                    complete(nil)
                    return
                }
            }
            receive()
        }
    }

    private func complete(_ response: MoonlightRtspResponse?) {
        let first = progress.withLock { progress -> Bool in
            let first = !progress.finished
            progress.finished = true
            return first
        }
        guard first else { return }
        connection.stateUpdateHandler = nil
        connection.cancel()
        finish(response)
    }
}
