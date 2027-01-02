// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// One HTTP/1.1 GET over one connection, plain for the pairing phases the
// protocol fixes on the plaintext port, mutual TLS for everything after. A
// connection this opens is one it closes, and TLS session resumption is
// off: a resumed session carries the peer identity forward instead of
// presenting the client certificate again, so the host's verify callback
// never runs and Sunshine answers with a fatal internal_error alert. Never
// throws: every transport, handshake and pin failure is `unreachable`.

import DishCore
import Foundation
import Network
import Security

struct MoonlightHttpReply: Equatable {
    var status: Int
    var body: String
    var bodyData: Data
    var error: MoonlightHttpError?

    init(status: Int, body: String, bodyData: Data? = nil, error: MoonlightHttpError? = nil) {
        self.status = status
        self.body = body
        self.bodyData = bodyData ?? Data(body.utf8)
        self.error = error
    }

    static let unreachable = MoonlightHttpReply(status: 0, body: "", bodyData: Data())
    static let payloadTooLarge = MoonlightHttpReply(status: 413, body: "", bodyData: Data(), error: .payloadTooLarge)
    static let malformed = MoonlightHttpReply(status: 0, body: "", bodyData: Data(), error: .malformed)

    var unreachable: Bool {
        status == 0
    }

    var isPayloadTooLarge: Bool {
        error == .payloadTooLarge
    }

    var isMalformed: Bool {
        error == .malformed
    }

    var ok: Bool {
        error == nil && (200 ... 299).contains(status)
    }
}

/// What a TLS exchange presents and whom it trusts: the identity is looked
/// up as the handshake is set up (a `SecIdentity` is not `Sendable`, its
/// lookup is), and the leaf certificate's DER is judged by `verifyLeaf`
/// inside the handshake, so a refused host never sees a request.
struct MoonlightTls {
    let identity: @Sendable () -> SecIdentity?
    let verifyLeaf: @Sendable (Data) -> Bool
}

final class MoonlightHttpTransport: Sendable {
    static let plainTimeout: TimeInterval = 5
    /// Wider than the plain half: every call pays for its own handshake.
    static let tlsTimeout: TimeInterval = 10
    /// Pairing phase 1: the host answers only once a human has typed the
    /// PIN into its own page. This is the human's window, not the network's.
    static let pinTimeout: TimeInterval = 120

    private let queue = DispatchQueue(label: "dish.moonlight.http", qos: .userInitiated)

    func get(_ request: MoonlightHttpRequest, tls: MoonlightTls?, timeout: TimeInterval) async -> MoonlightHttpReply {
        if Task.isCancelled {
            return .unreachable
        }
        let exchange = MoonlightHttpExchange(request: request, tls: tls, timeout: timeout, queue: queue)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                exchange.start { reply in
                    continuation.resume(returning: reply)
                }
            }
        } onCancel: {
            exchange.cancel()
        }
    }
}

/// One request over one connection, finished exactly once: by the reply, the
/// close, the deadline, cancellation or a failure.
private final class MoonlightHttpExchange: Sendable {
    private struct Progress: Sendable {
        var finished = false
        var buffer = Data()
        var head: MoonlightHttpFraming.Head?
        var finish: (@Sendable (MoonlightHttpReply) -> Void)?
        var deadlineTimer: (any DispatchSourceTimer)?
    }

    private let request: MoonlightHttpRequest
    private let timeout: TimeInterval
    private let queue: DispatchQueue
    private let connection: NWConnection
    private let progress = TrackedLock(Progress(), "moonlight.httpExchange")

    init(
        request: MoonlightHttpRequest,
        tls: MoonlightTls?,
        timeout: TimeInterval,
        queue: DispatchQueue
    ) {
        self.request = request
        self.timeout = timeout
        self.queue = queue
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout.rounded(.up))
        let parameters = tls.map { NWParameters(tls: Self.tlsOptions($0, queue: queue), tcp: tcp) } ?? NWParameters(tls: nil, tcp: tcp)
        connection = NWConnection(
            host: NWEndpoint.Host(request.host),
            port: NWEndpoint.Port(rawValue: request.port) ?? .http,
            using: parameters
        )
    }

    /// Starts the exchange once the caller's continuation is registered; if task
    /// cancellation raced ahead of `start`, resolves immediately.
    func start(_ finish: @escaping @Sendable (MoonlightHttpReply) -> Void) {
        let alreadyFinished = progress.withLock { progress -> Bool in
            if progress.finished {
                return true
            }
            progress.finish = finish
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler { [weak self] in self?.complete(.unreachable) }
            progress.deadlineTimer = timer
            timer.resume()
            return false
        }
        guard !alreadyFinished else {
            finish(.unreachable)
            return
        }
        connection.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
        connection.start(queue: queue)
    }

    func cancel() {
        complete(.unreachable)
    }

    /// No resumption, the client identity when there is one, and the leaf
    /// judged by the caller inside the handshake.
    private static func tlsOptions(_ tls: MoonlightTls, queue: DispatchQueue) -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let security = options.securityProtocolOptions
        sec_protocol_options_set_tls_resumption_enabled(security, false)
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
        if let identity = tls.identity(), let object = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(security, object)
        }
        let verify = tls.verifyLeaf
        let verifyBlock: sec_protocol_verify_t = { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate], let leaf = chain.first else {
                complete(false)
                return
            }
            complete(verify(SecCertificateCopyData(leaf) as Data))
        }
        sec_protocol_options_set_verify_block(security, verifyBlock, queue)
        return options
    }

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            connection.send(content: MoonlightHttpFraming.requestHead(request), completion: .contentProcessed { [weak self] error in
                if error != nil {
                    self?.complete(.unreachable)
                }
            })
            receive()
        case .failed, .cancelled, .waiting:
            // Waiting is where a refused or unroutable connect parks until the
            // network changes; for a host the user named, that is the failure.
            complete(.unreachable)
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
                    if state.buffer.count + data.count > MoonlightHttpFraming.maxBufferBytes {
                        return true
                    }
                    state.buffer.append(data)
                    return false
                }
                if overflowed {
                    complete(.payloadTooLarge)
                    return
                }
            }
            if error != nil {
                complete(.unreachable)
                return
            }
            if let reply = reply(closed: isComplete) {
                complete(reply)
                return
            }
            if isComplete {
                complete(.unreachable)
                return
            }
            receive()
        }
    }

    /// The reply once the head is in and the body is framed complete; nil while more may come.
    private func reply(closed: Bool) -> MoonlightHttpReply? {
        let isAppAsset = request.pathAndQuery.hasPrefix("/appasset")
        return progress.withLock { progress in
            if progress.head == nil {
                guard let parsed = MoonlightHttpFraming.parseHead(progress.buffer) else {
                    return MoonlightHttpFraming.headOverflowed(progress.buffer) ? .payloadTooLarge : nil
                }
                progress.head = parsed
            }
            guard let head = progress.head else { return nil }
            let framing = MoonlightHttpFraming.framing(head)
            if case let .invalid(error) = framing {
                return error == .payloadTooLarge ? .payloadTooLarge : .malformed
            }
            let body = progress.buffer.dropFirst(head.bodyStart)
            switch MoonlightHttpFraming.body(framing, from: body, closed: closed) {
            case .failure(.payloadTooLarge):
                return .payloadTooLarge
            case .failure(.malformed):
                return .malformed
            case let .success(framed):
                guard framed.complete else { return nil }
                if isAppAsset, (200 ... 299).contains(head.status), !AppArtworkValidation.isValidImagePayload(framed.body) {
                    return MoonlightHttpReply(status: 415, body: "", bodyData: Data())
                }
                return MoonlightHttpReply(
                    status: head.status,
                    body: String(bytes: framed.body, encoding: .utf8) ?? "",
                    bodyData: framed.body
                )
            }
        }
    }

    private func complete(_ reply: MoonlightHttpReply) {
        let pending = progress.withLock { progress -> (@Sendable (MoonlightHttpReply) -> Void, (any DispatchSourceTimer)?)? in
            guard !progress.finished else { return nil }
            progress.finished = true
            let callback = progress.finish
            progress.finish = nil
            let timer = progress.deadlineTimer
            progress.deadlineTimer = nil
            return callback.map { ($0, timer) }
        }
        connection.cancel()
        queue.async { [connection] in
            connection.stateUpdateHandler = nil
        }
        guard let (finish, timer) = pending else { return }
        timer?.cancel()
        finish(reply)
    }
}
