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
    /// the host named, or by the hang-up. A declared length over the cap,
    /// negative, non-numeric, or truncated on EOF is rejected immediately;
    /// full body UTF-8 decoding waits until the body is complete so split
    /// multi-byte SDP sequences never fail mid-stream.
    static func reading(_ received: Data, closed: Bool) -> HostExchange<MoonlightRtspResponse?>.Reading {
        guard received.count <= maxResponseBytes else { return .done(nil) }
        let headSeparator = received.range(of: Data("\r\n\r\n".utf8)) ?? received.range(of: Data("\n\n".utf8))
        guard let headSeparator else {
            return received.count >= maxResponseBytes ? .done(nil) : .incomplete
        }
        guard let headText = String(bytes: received[..<headSeparator.upperBound], encoding: .utf8),
              let headResponse = MoonlightRtspResponse.parse(headText) else
        {
            return .done(nil)
        }
        let bodyBytes = received[headSeparator.upperBound...]
        if let rawLength = headResponse.option("Content-length")?.trimmingCharacters(in: .whitespaces), !rawLength.isEmpty {
            guard let length = Int(rawLength), length >= 0, length <= maxResponseBytes else {
                return .done(nil)
            }
            if bodyBytes.count < length {
                return closed ? .done(nil) : .incomplete
            }
        } else if !closed {
            return .incomplete
        }
        guard let text = String(bytes: received, encoding: .utf8),
              let response = MoonlightRtspResponse.parse(text) else
        {
            return .done(nil)
        }
        return .done(response)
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
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: port) ?? .any)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(Self.timeout.rounded(.up))
        let script = HostExchange<MoonlightRtspResponse?>.Script(
            request: Data(request.encode().utf8),
            maxBytes: Self.maxResponseBytes,
            read: { Self.reading($0, closed: $1) },
            noAnswer: nil,
            tooLong: nil
        )
        return await HostExchange.run(
            script,
            over: Outbound.hostConnection(to: endpoint, using: NWParameters(tls: nil, tcp: tcp)),
            budget: Self.timeout,
            on: queue
        )
    }
}
