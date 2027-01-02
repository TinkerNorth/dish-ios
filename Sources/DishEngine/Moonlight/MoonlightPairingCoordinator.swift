// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Owns Moonlight 5-phase PIN pairing (`pairHost`, `cancelPairing`),
/// `pairingInFlight`, and client identity adoption.
@MainActor
@Observable
final class MoonlightPairingCoordinator {
    static let pinRange = 10000
    /// Largest multiple of `pinRange` below `2^16`; rejecting values at or above
    /// this eliminates `+16.7%` modulo bias while staying deterministic for injected RNGs.
    private static let pinRejectionLimit = 60000
    private static let pinMaxAttempts = 64

    var pairingInFlight: Set<String> = []
    @ObservationIgnored private(set) var identity: (any MoonlightPairingIdentity)?
    @ObservationIgnored var pairingGenerations: [String: Int] = [:]
    @ObservationIgnored private let gateway: any MoonlightHostGateway
    @ObservationIgnored private let store: MoonlightHostStore
    @ObservationIgnored private let prober: MoonlightHostProber
    @ObservationIgnored private let memory: MoonlightBindingMemory
    @ObservationIgnored private let uniqueIdProvider: @MainActor () -> String
    @ObservationIgnored private let random: (Int) -> Data
    @ObservationIgnored private let nonce: () -> String

    init(
        gateway: any MoonlightHostGateway,
        store: MoonlightHostStore,
        prober: MoonlightHostProber,
        memory: MoonlightBindingMemory,
        identity: (any MoonlightPairingIdentity)?,
        uniqueId: @escaping @MainActor () -> String,
        random: @escaping (Int) -> Data,
        nonce: @escaping () -> String
    ) {
        self.gateway = gateway
        self.store = store
        self.prober = prober
        self.memory = memory
        self.identity = identity
        uniqueIdProvider = uniqueId
        self.random = random
        self.nonce = nonce
    }

    func adoptIdentity(_ identity: any MoonlightPairingIdentity) {
        self.identity = identity
    }

    func cancelPairing(hostId: String) {
        pairingGenerations[hostId, default: 0] += 1
    }

    func pairHost(
        _ host: MoonlightHost,
        epoch: Int,
        isForgotten: (String, Int) -> Bool,
        emit: (MoonlightConnectionEvent) -> Void
    ) async -> Bool {
        pairingInFlight.insert(host.id)
        defer { pairingInFlight.remove(host.id) }
        let generation = pairingGenerations[host.id, default: 0]
        let answering = await answeringNow(host)
        let trusted = await prober.isPaired(answering)
        guard stillPairing(host.id, epoch: epoch, generation: generation, isForgotten: isForgotten) else { return false }
        if trusted {
            prober.markVerified(host.id)
            memory.rememberPaired(answering, paired: true, answeredUniqueId: answering.uniqueId)
            emit(.paired(answering))
            return true
        }
        return await runPairing(answering, epoch: epoch, generation: generation, isForgotten: isForgotten, emit: emit)
    }

    static func asciiFromHex(_ hex: String) -> String? {
        hexDecode(hex).flatMap { String(bytes: $0, encoding: .ascii) }
    }

    private enum PhaseOutcome: Equatable {
        case proven(Data)
        case refused(MoonlightPairingFailure)
    }

    private struct PhaseAnswer {
        let reply: MoonlightHttpReply
        let parsed: MoonlightPairReply?
    }

    private func stillPairing(_ hostId: String, epoch: Int, generation: Int, isForgotten: (String, Int) -> Bool) -> Bool {
        !isForgotten(hostId, epoch) && pairingGenerations[hostId, default: 0] == generation
    }

    private func answeringNow(_ host: MoonlightHost) async -> MoonlightHost {
        let answered = await prober.plainServerInfo(host.endpoint)?.uniqueId ?? ""
        var answering = host
        answering.uniqueId = answered.isEmpty ? (store.host(id: host.id)?.uniqueId ?? "") : answered
        return answering
    }

    private func runPairing(
        _ host: MoonlightHost,
        epoch: Int,
        generation: Int,
        isForgotten: (String, Int) -> Bool,
        emit: (MoonlightConnectionEvent) -> Void
    ) async -> Bool {
        guard let identity else {
            emit(.pairingFailed(host: host, reason: MoonlightPairingFailure(phase: 1, kind: .noIdentity, httpStatus: 0, hostSaid: "")))
            return false
        }
        let pin = randomPin()
        emit(.pairingPinReady(host: host, pin: pin))
        var pairing = MoonlightPairing(identity: identity, pin: pin, random: random)
        let outcome = await runPhases(host.endpoint, pairing: &pairing, identity: identity)
        guard stillPairing(host.id, epoch: epoch, generation: generation, isForgotten: isForgotten) else { return false }
        switch outcome {
        case let .proven(der):
            gateway.pinProven(hostId: host.id, certificateDER: der)
            prober.markVerified(host.id)
            memory.rememberPaired(host, paired: true, answeredUniqueId: host.uniqueId)
            emit(.paired(host))
            return true
        case let .refused(failure):
            emit(.pairingFailed(host: host, reason: failure))
            return false
        }
    }

    private func ask(
        _ endpoint: MoonlightEndpoint,
        _ params: [(String, String)],
        timeout: TimeInterval = MoonlightHttpTransport.plainTimeout
    ) async -> PhaseAnswer {
        let reply = await gateway.getPlain(MoonlightUrls.pair(endpoint, tls: false, params: params, nonce: nonce()), timeout: timeout)
        return PhaseAnswer(reply: reply, parsed: MoonlightXml.pairReply(reply.body))
    }

    private func refusal(_ phase: Int, _ kind: MoonlightPairingFailure.Kind, _ reply: MoonlightHttpReply) -> MoonlightPairingFailure {
        MoonlightPairingFailure(
            phase: phase,
            kind: kind,
            httpStatus: reply.status,
            hostSaid: MoonlightXml.status(reply.body)?.message ?? ""
        )
    }

    private func runPhases(
        _ endpoint: MoonlightEndpoint,
        pairing: inout MoonlightPairing,
        identity: any MoonlightPairingIdentity
    ) async -> PhaseOutcome {
        let der: Data
        switch await phaseOne(endpoint, pairing: &pairing) {
        case let .refused(failure): return .refused(failure)
        case let .proven(proved): der = proved
        }
        if let failure = await phaseTwo(endpoint, pairing: &pairing) {
            return .refused(failure)
        }
        if let failure = await phaseThree(endpoint, pairing: &pairing, identity: identity) {
            return .refused(failure)
        }
        if let failure = await phaseFour(endpoint, pairing: &pairing) {
            return .refused(failure)
        }
        return await phaseFive(endpoint, certificateDER: der)
    }

    private func phaseOne(_ endpoint: MoonlightEndpoint, pairing: inout MoonlightPairing) async -> PhaseOutcome {
        let answer = await ask(endpoint, pairing.phase1Params(uniqueId: uniqueIdProvider()), timeout: MoonlightHttpTransport.pinTimeout)
        guard let pem = answer.parsed?.plainCert.flatMap(Self.asciiFromHex), pairing.onPhase1(serverCertificatePem: pem),
              let der = MoonlightCertificate.der(fromPem: pem) else { return .refused(refusal(1, .noCertificate, answer.reply)) }
        return .proven(der)
    }

    private func phaseTwo(_ endpoint: MoonlightEndpoint, pairing: inout MoonlightPairing) async -> MoonlightPairingFailure? {
        guard let params = pairing.phase2Params(uniqueId: uniqueIdProvider()) else {
            return refusal(2, .noChallengeResponse, .unreachable)
        }
        let answer = await ask(endpoint, params)
        guard let challenge = answer.parsed?.challengeResponse, pairing.onPhase2(challengeResponseHex: challenge) else {
            return refusal(2, .noChallengeResponse, answer.reply)
        }
        return nil
    }

    private func phaseThree(
        _ endpoint: MoonlightEndpoint,
        pairing: inout MoonlightPairing,
        identity: any MoonlightPairingIdentity
    ) async -> MoonlightPairingFailure? {
        guard let params = pairing.phase3Params(uniqueId: uniqueIdProvider()) else {
            return refusal(3, .noPairingSecret, .unreachable)
        }
        let answer = await ask(endpoint, params)
        guard let secret = answer.parsed?.pairingSecret else { return refusal(3, .noPairingSecret, answer.reply) }
        guard pairing.onPhase3(pairingSecretHex: secret, verifier: identity) else {
            return refusal(3, .hostNotAuthentic, answer.reply)
        }
        return nil
    }

    private func phaseFour(_ endpoint: MoonlightEndpoint, pairing: inout MoonlightPairing) async -> MoonlightPairingFailure? {
        guard let params = pairing.phase4Params(uniqueId: uniqueIdProvider()) else { return refusal(4, .notConfirmed, .unreachable) }
        let answer = await ask(endpoint, params)
        guard answer.parsed?.paired == true else { return refusal(4, .notConfirmed, answer.reply) }
        return nil
    }

    private func phaseFive(_ endpoint: MoonlightEndpoint, certificateDER der: Data) async -> PhaseOutcome {
        let request = MoonlightUrls.pair(
            endpoint,
            tls: true,
            params: MoonlightPairing.phase5Params(uniqueId: uniqueIdProvider()),
            nonce: nonce()
        )
        let reply = await gateway.getSecureTrusting(request, certificateDER: der)
        guard MoonlightXml.pairReply(reply.body)?.paired == true else { return .refused(refusal(5, .notConfirmed, reply)) }
        return .proven(der)
    }

    static func generatePin(using random: (Int) -> Data) -> String {
        var lastValue = 0
        for _ in 0 ..< pinMaxAttempts {
            let bytes = [UInt8](random(2))
            let value = Int(bytes.first ?? 0) << 8 | Int(bytes.dropFirst().first ?? 0)
            lastValue = value
            if value < pinRejectionLimit {
                return String(format: "%04d", locale: ProtocolConstants.posixLocale, value % pinRange)
            }
        }
        return String(format: "%04d", locale: ProtocolConstants.posixLocale, lastValue % pinRange)
    }

    private func randomPin() -> String {
        Self.generatePin(using: random)
    }
}
