// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Observation

/// Structural stream and host pipeline metadata cached off the hot path
/// (updated only on stream open, dynamic toggle, or `/api/screen` / capabilities refresh).
package struct ScreenTelemetryMetadata: Equatable, Sendable {
    package var codec: String
    package var displayMode: String
    package var strategyActive: String
    package var soundStrategyActive: String
    package var virtualRefreshHz: Int
    package var encoderName: String?
    package var softwareEncoder: Bool
    package var streamHdr10: Bool

    package init(
        codec: String = "",
        displayMode: String = "",
        strategyActive: String = "",
        soundStrategyActive: String = "",
        virtualRefreshHz: Int = 0,
        encoderName: String? = nil,
        softwareEncoder: Bool = false,
        streamHdr10: Bool = false
    ) {
        self.codec = codec
        self.displayMode = displayMode
        self.strategyActive = strategyActive
        self.soundStrategyActive = soundStrategyActive
        self.virtualRefreshHz = virtualRefreshHz
        self.encoderName = encoderName
        self.softwareEncoder = softwareEncoder
        self.streamHdr10 = streamHdr10
    }
}

/// Reference wrapper allowing `ScreenTelemetryMetadata` to ride a lock-free `Mailbox`.
final class ScreenTelemetryMetadataBox: Sendable {
    let metadata: ScreenTelemetryMetadata

    init(_ metadata: ScreenTelemetryMetadata) {
        self.metadata = metadata
    }
}

/// Numeric per-stage metrics written lock-free from `ThreadRole.mediaReceive`
/// into `ScreenTelemetrySeqlock` with zero heap allocations.
package struct ScreenTelemetryHotValues: Equatable, Sendable {
    package var captureUs: Int
    package var encodeUs: Int
    package var hostQueueUs: Int
    package var networkRttUs: Int
    package var networkOneWayUs: Int
    package var jitterUs: Int
    package var clientDecodeUs: Int
    package var clientPipelineUs: Int
    package var fps: Int
    package var bitrateBps: Int
    package var lossPerMillion: Int?
    package var framesDropped: Int
    package var hdr10Active: Bool

    package init(
        captureUs: Int = 0,
        encodeUs: Int = 0,
        hostQueueUs: Int = 0,
        networkRttUs: Int = 0,
        networkOneWayUs: Int = 0,
        jitterUs: Int = 0,
        clientDecodeUs: Int = 0,
        clientPipelineUs: Int = 0,
        fps: Int = 0,
        bitrateBps: Int = 0,
        lossPerMillion: Int? = nil,
        framesDropped: Int = 0,
        hdr10Active: Bool = false
    ) {
        self.captureUs = captureUs
        self.encodeUs = encodeUs
        self.hostQueueUs = hostQueueUs
        self.networkRttUs = networkRttUs
        self.networkOneWayUs = networkOneWayUs
        self.jitterUs = jitterUs
        self.clientDecodeUs = clientDecodeUs
        self.clientPipelineUs = clientPipelineUs
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.lossPerMillion = lossPerMillion
        self.framesDropped = framesDropped
        self.hdr10Active = hdr10Active
    }
}

/// Canonical D-95 per-stage telemetry snapshot (`contracts/screen-telemetry.json`)
/// combining lock-free wire/client hot metrics with cached host descriptors.
/// Unmeasured integer counters read `0`; unmeasured `lossPerMillion` reads `nil`.
package struct ScreenTelemetrySnapshot: Equatable, Sendable {
    package var captureUs: Int
    package var encodeUs: Int
    package var hostQueueUs: Int
    package var networkRttUs: Int
    package var networkOneWayUs: Int
    package var jitterUs: Int
    package var clientDecodeUs: Int
    package var clientPipelineUs: Int
    package var fps: Int
    package var bitrateBps: Int
    package var lossPerMillion: Int?
    package var framesDropped: Int
    package var codec: String
    package var hdr: String
    package var displayMode: String
    package var strategyActive: String
    package var soundStrategyActive: String
    package var virtualRefreshHz: Int
    package var encoderName: String?
    package var softwareEncoder: Bool

    package var clientPresentUs: Int {
        max(0, clientPipelineUs - clientDecodeUs)
    }

    package var decodeUs: Int {
        clientDecodeUs
    }

    package var renderUs: Int {
        clientPresentUs
    }

    package var rttMs: Double {
        Double(networkRttUs) / 1000.0
    }

    package var jitterMs: Double {
        Double(jitterUs) / 1000.0
    }

    package var lossPct: Double? {
        lossPerMillion.map { Double($0) / 10000.0 }
    }

    package var bitrateKbps: Int {
        bitrateBps / 1000
    }

    package var hdrActive: Bool {
        hdr == "hdr10"
    }

    package var activeDisplayMode: String {
        displayMode
    }

    package var encoderBackend: String? {
        encoderName
    }

    package init(
        hot: ScreenTelemetryHotValues = ScreenTelemetryHotValues(),
        metadata: ScreenTelemetryMetadata = ScreenTelemetryMetadata()
    ) {
        captureUs = hot.captureUs
        encodeUs = hot.encodeUs
        hostQueueUs = hot.hostQueueUs
        networkRttUs = hot.networkRttUs
        networkOneWayUs = hot.networkOneWayUs
        jitterUs = hot.jitterUs
        clientDecodeUs = hot.clientDecodeUs
        clientPipelineUs = hot.clientPipelineUs
        fps = hot.fps
        bitrateBps = hot.bitrateBps
        lossPerMillion = hot.lossPerMillion
        framesDropped = hot.framesDropped
        codec = metadata.codec
        hdr = (hot.hdr10Active || metadata.streamHdr10) ? "hdr10" : "sdr"
        displayMode = metadata.displayMode
        strategyActive = metadata.strategyActive
        soundStrategyActive = metadata.soundStrategyActive
        virtualRefreshHz = metadata.virtualRefreshHz
        encoderName = metadata.encoderName
        softwareEncoder = metadata.softwareEncoder
    }
}

/// Single-writer, lock-free, zero-allocation seqlock storing hot numeric
/// telemetry fields written from `ThreadRole.mediaReceive` and read from UI
/// or telemetry consumers without acquiring any mutex.
package final class ScreenTelemetrySeqlock: Sendable {
    private static let readAttempts = 64
    private static let lossUnmeasured: Int64 = -1

    private let sequence = AtomicWord(0)
    private let captureUs = AtomicWord(0)
    private let encodeUs = AtomicWord(0)
    private let hostQueueUs = AtomicWord(0)
    private let networkRttUs = AtomicWord(0)
    private let networkOneWayUs = AtomicWord(0)
    private let jitterUs = AtomicWord(0)
    private let clientDecodeUs = AtomicWord(0)
    private let clientPipelineUs = AtomicWord(0)
    private let fps = AtomicWord(0)
    private let bitrateBps = AtomicWord(0)
    private let lossPerMillion = AtomicWord(lossUnmeasured)
    private let framesDropped = AtomicWord(0)
    private let hdr10Active = AtomicWord(0)

    package init() {}

    /// Single-writer update called from `ThreadRole.mediaReceive` (zero locks, zero allocs).
    package func write(_ values: ScreenTelemetryHotValues) {
        let odd = sequence.loadRelaxed() &+ 1
        sequence.storeRelaxed(odd)
        atomicFenceRelease()
        captureUs.storeRelaxed(Int64(values.captureUs))
        encodeUs.storeRelaxed(Int64(values.encodeUs))
        hostQueueUs.storeRelaxed(Int64(values.hostQueueUs))
        networkRttUs.storeRelaxed(Int64(values.networkRttUs))
        networkOneWayUs.storeRelaxed(Int64(values.networkOneWayUs))
        jitterUs.storeRelaxed(Int64(values.jitterUs))
        clientDecodeUs.storeRelaxed(Int64(values.clientDecodeUs))
        clientPipelineUs.storeRelaxed(Int64(values.clientPipelineUs))
        fps.storeRelaxed(Int64(values.fps))
        bitrateBps.storeRelaxed(Int64(values.bitrateBps))
        lossPerMillion.storeRelaxed(values.lossPerMillion.map(Int64.init) ?? Self.lossUnmeasured)
        framesDropped.storeRelaxed(Int64(values.framesDropped))
        hdr10Active.storeRelaxed(values.hdr10Active ? 1 : 0)
        sequence.store(odd &+ 1)
    }

    /// Resets all hot counters to zero/unmeasured without taking a lock.
    package func reset() {
        write(ScreenTelemetryHotValues())
    }

    /// Reads a torn-free snapshot without taking a lock or calling `sched_yield`.
    /// Returns `nil` only if a concurrent writer stayed mid-write through all attempts.
    package func readHotValues() -> ScreenTelemetryHotValues? {
        var attempt = 0
        while attempt < Self.readAttempts {
            attempt += 1
            let before = sequence.load()
            guard (before & 1) == 0 else { continue }
            let rawLoss = lossPerMillion.loadRelaxed()
            let values = ScreenTelemetryHotValues(
                captureUs: Int(captureUs.loadRelaxed()),
                encodeUs: Int(encodeUs.loadRelaxed()),
                hostQueueUs: Int(hostQueueUs.loadRelaxed()),
                networkRttUs: Int(networkRttUs.loadRelaxed()),
                networkOneWayUs: Int(networkOneWayUs.loadRelaxed()),
                jitterUs: Int(jitterUs.loadRelaxed()),
                clientDecodeUs: Int(clientDecodeUs.loadRelaxed()),
                clientPipelineUs: Int(clientPipelineUs.loadRelaxed()),
                fps: Int(fps.loadRelaxed()),
                bitrateBps: Int(bitrateBps.loadRelaxed()),
                lossPerMillion: rawLoss >= 0 ? Int(rawLoss) : nil,
                framesDropped: Int(framesDropped.loadRelaxed()),
                hdr10Active: hdr10Active.loadRelaxed() != 0
            )
            atomicFenceAcquire()
            if sequence.loadRelaxed() == before {
                return values
            }
        }
        return nil
    }

    /// Reads a combined `ScreenTelemetrySnapshot` (falling back to empty hot values
    /// only in the degenerate case of continuous contention).
    package func read(metadata: ScreenTelemetryMetadata = ScreenTelemetryMetadata()) -> ScreenTelemetrySnapshot {
        ScreenTelemetrySnapshot(hot: readHotValues() ?? ScreenTelemetryHotValues(), metadata: metadata)
    }
}

/// Narrow observable holder refreshed off the hot path at 2 Hz so leaf
/// telemetry consumers (opt-in D-96 Telemetry HUD, `PcDetailPage` live
/// picture row, and D-95 per-stage telemetry observers) read live figures
/// without invalidating `PlayCover`, `HomePage`, or 120 Hz touch layers.
@MainActor
@Observable
package final class ScreenTelemetryStore {
    package private(set) var snapshot = ScreenTelemetrySnapshot()
    package internal(set) var statsByPc: [String: ScreenStreamStats] = [:]
    @ObservationIgnored private var rawStatsByPc: [String: ScreenStreamStats] = [:]

    package init() {}

    package func stats(for pcId: String) -> ScreenStreamStats {
        statsByPc[pcId] ?? ScreenStreamStats()
    }

    /// Non-observable raw telemetry lookup so `screenPlayFacts` and display-signal
    /// readers never subscribe `PlayCover` or `TVPlayCover` to 2 Hz telemetry ticks.
    package func rawStats(for pcId: String) -> ScreenStreamStats {
        rawStatsByPc[pcId] ?? ScreenStreamStats()
    }

    package func setStats(_ stats: ScreenStreamStats, for pcId: String) {
        rawStatsByPc[pcId] = stats
        if statsByPc[pcId] != stats {
            statsByPc[pcId] = stats
        }
    }

    package func removeStats(for pcId: String) {
        rawStatsByPc.removeValue(forKey: pcId)
        statsByPc.removeValue(forKey: pcId)
    }

    package func update(_ next: ScreenTelemetrySnapshot) {
        if next != snapshot {
            snapshot = next
        }
    }

    package func reset() {
        update(ScreenTelemetrySnapshot())
    }
}
