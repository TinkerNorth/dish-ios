// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTestSupport
import Foundation
@testable import DishCore
@testable import DishEngine

/// A stream the rep paces, with the stamps its pacer wrote as it issued each frame.
struct BenchPacedStream {
    let name: String
    let schedule: BenchPaceSchedule
    let issued: BenchStampLog
}

/// A pad whose reports are timed: when each was published and which controller
/// index its arrivals carry.
struct BenchMeasuredStream {
    let pad: String
    let source: String
    let rateHz: Int
    let controllerIndex: Int
    let published: BenchStampLog
}

struct BenchRepStreams {
    var paced: [BenchPacedStream] = []
    var measured: [BenchMeasuredStream] = []
    var rumbleFrames = 0

    mutating func add(_ stream: BenchPacedStream, measuring pad: BenchMeasuredStream? = nil) {
        paced.append(stream)
        if let pad {
            measured.append(pad)
        }
    }
}

private struct BenchMainRoleWork {
    var refreshes = 0
    var tallied: UInt64 = 0
}

/// Runs one Satellite scenario (`S1`, `S5`, `S6`, `S8`) on its own production
/// rig and loopback peer: optional discarded warm-up, then the measured reps.
@MainActor
final class BenchSatelliteScenarioRun {
    private static let startDelayNs: UInt64 = 20_000_000
    private static let settleNs: UInt64 = 250_000_000

    private let scenario: BenchScenario
    private let options: BenchOptions
    private let timer: BenchTimerCalibration
    private let satellite: BenchLoopbackSatellite
    private let rig: BenchSatellitePathRig
    private let utilityQueue = DispatchQueue(label: "com.tinkernorth.dish.bench.battery", qos: .utility)
    private var repCounter: Int16 = 1

    static func start(
        scenario: BenchScenario,
        options: BenchOptions,
        timer: BenchTimerCalibration
    ) async throws -> BenchSatelliteScenarioRun {
        let satellite = try BenchLoopbackSatellite(capacity: options.arrivalCapacity)
        satellite.start()
        do {
            let rig = try BenchSatellitePathRig(
                satellitePort: satellite.port,
                token: satellite.token,
                key: satellite.key,
                pads: scenario.inputPads
            )
            let learned = await waitUntil(timeout: 2) { satellite.hasLearnedClient }
            guard learned else {
                rig.close()
                throw BenchPathRigError.handshake
            }
            if !scenario.coldTraffic {
                rig.stopHeartbeat()
            }
            rig.flushSends()
            return BenchSatelliteScenarioRun(scenario: scenario, options: options, timer: timer, satellite: satellite, rig: rig)
        } catch {
            satellite.stop()
            throw error
        }
    }

    private init(
        scenario: BenchScenario,
        options: BenchOptions,
        timer: BenchTimerCalibration,
        satellite: BenchLoopbackSatellite,
        rig: BenchSatellitePathRig
    ) {
        self.scenario = scenario
        self.options = options
        self.timer = timer
        self.satellite = satellite
        self.rig = rig
    }

    func run() async -> BenchScenarioResult {
        let result = await benchRunReps(scenario, options: options) { await runRep(secs: $0) }
        rig.close()
        satellite.stop()
        return result
    }

    private func runRep(secs: Double) async -> BenchRepResult {
        let repTag = repCounter
        repCounter &+= 1
        satellite.clear()
        benchResetLockCounts()
        if scenario.coldTraffic {
            rig.restartHeartbeat()
        }
        let feedbackBefore = rig.feedbackCounts
        let durationNs = UInt64(secs * Double(BenchPaceSchedule.nsPerSecond))
        let startNs = benchNow() + Self.startDelayNs
        let group = DispatchGroup()
        let streams = startStreams(startNs: startNs, durationNs: durationNs, repTag: repTag, group: group)
        let mainWork = await runMainRole(until: startNs + durationNs)
        await benchAllFinished(group)
        rig.flushSends()
        try? await Task.sleep(nanoseconds: Self.settleNs)
        rig.drainFeedback()
        let locks = benchCountedLocks()
        let arrivals = satellite.take()
        let feedbackAfter = rig.feedbackCounts
        let feedback = BenchFeedbackResult(
            rumbleSent: streams.rumbleFrames,
            lightbarSent: (streams.rumbleFrames + BenchRates.lightbarEvery - 1) / BenchRates.lightbarEvery,
            rumbleApplied: feedbackAfter.rumble - feedbackBefore.rumble,
            lightbarApplied: feedbackAfter.lightbar - feedbackBefore.lightbar
        )
        return BenchRepResult(
            streams: streams.measured.map { Self.streamResult($0, arrivals: arrivals, repTag: repTag) },
            pacing: streams.paced.map(benchPacingResult),
            feedback: scenario.feedback ? feedback : nil,
            refreshes: mainWork.refreshes,
            talliedReports: mainWork.tallied,
            locks: locks.rows,
            nesting: locks.nesting,
            blocking: locks.blocking
        )
    }

    private func startStreams(startNs: UInt64, durationNs: UInt64, repTag: Int16, group: DispatchGroup) -> BenchRepStreams {
        var streams = BenchRepStreams()
        for pad in 0 ..< scenario.inputPads {
            startInputPad(pad, startNs: startNs, durationNs: durationNs, repTag: repTag, group: group, into: &streams)
        }
        if scenario.feedback {
            startFeedback(startNs: startNs, durationNs: durationNs, group: group, into: &streams)
        }
        if scenario.coldTraffic {
            startBattery(startNs: startNs, durationNs: durationNs, group: group, into: &streams)
        }
        return streams
    }

    private func startInputPad(
        _ pad: Int,
        startNs: UInt64,
        durationNs: UInt64,
        repTag: Int16,
        group: DispatchGroup,
        into streams: inout BenchRepStreams
    ) {
        let rateHz = options.rateHz
        let pacer = benchMakePacer(rateHz: rateHz, startNs: startNs, durationNs: durationNs, role: nil, timer: timer)
        let published = BenchStampLog(capacity: pacer.frames)
        let rig = rig
        let queue = rig.inputQueues[pad]
        group.enter()
        pacer.start(
            emit: { frame in
                queue.async {
                    published.record(frame, benchNow())
                    rig.publish(
                        pad: pad,
                        report: GamepadReport(rx: Int16(bitPattern: UInt16(truncatingIfNeeded: frame)), ry: repTag)
                    )
                }
            },
            finish: { queue.async { group.leave() } }
        )
        let name = pad == 0 ? "A" : "B"
        let measured = BenchMeasuredStream(
            pad: name,
            source: ThreadRole.input.name,
            rateHz: rateHz,
            controllerIndex: rig.controllerIndices[pad],
            published: published
        )
        streams.add(BenchPacedStream(name: name, schedule: pacer.schedule, issued: pacer.issued), measuring: measured)
    }

    private func startFeedback(startNs: UInt64, durationNs: UInt64, group: DispatchGroup, into streams: inout BenchRepStreams) {
        let pacer = benchMakePacer(rateHz: BenchRates.rumbleHz, startNs: startNs, durationNs: durationNs, role: nil, timer: timer)
        let satellite = satellite
        let index = UInt8(truncatingIfNeeded: rig.controllerIndices.first ?? 0)
        group.enter()
        pacer.start(
            emit: { tick in
                satellite.sendRumble(controllerIndex: index, strong: 40000, weak: 20000, durationMs: 100)
                if tick % BenchRates.lightbarEvery == 0 {
                    satellite.sendLightbar(controllerIndex: index, red: 255, green: 0, blue: 128)
                }
            },
            finish: { group.leave() }
        )
        streams.rumbleFrames = pacer.frames
        streams.add(BenchPacedStream(name: "rumble", schedule: pacer.schedule, issued: pacer.issued))
    }

    /// Cold `.utility` battery frames contending with hot pad A in `S8`.
    private func startBattery(startNs: UInt64, durationNs: UInt64, group: DispatchGroup, into streams: inout BenchRepStreams) {
        let pacer = benchMakePacer(rateHz: BenchRates.batteryHz, startNs: startNs, durationNs: durationNs, role: nil, timer: timer)
        let rig = rig
        let queue = utilityQueue
        group.enter()
        pacer.start(
            emit: { tick in
                let level = UInt8(50 + (tick % 50))
                queue.async { rig.sendBattery(pad: 0, level: level) }
            },
            finish: { queue.async { group.leave() } }
        )
        streams.add(BenchPacedStream(name: "battery", schedule: pacer.schedule, issued: pacer.issued))
    }

    private func runMainRole(until endNs: UInt64) async -> BenchMainRoleWork {
        var work = BenchMainRoleWork()
        var nextTallyNs = benchNow()
        while benchNow() < endNs {
            if scenario.mainRole {
                rig.refreshRouting()
                work.refreshes += 1
                if benchNow() >= nextTallyNs {
                    work.tallied = rig.reportsCounted()
                    _ = rig.readLatencySamples()
                    nextTallyNs += BenchRates.tallyNs
                }
            }
            let now = benchNow()
            let left = endNs > now ? endNs - now : 0
            try? await Task.sleep(nanoseconds: min(BenchRates.refreshNs, left))
        }
        return work
    }

    nonisolated static func streamResult(
        _ stream: BenchMeasuredStream,
        arrivals: [BenchLoopbackSatellite.Arrival],
        repTag: Int16
    ) -> BenchStreamResult {
        let named = arrivals.filter {
            Int($0.controllerIndex) == stream.controllerIndex
                && ($0.msgType != ProtocolConstants.msgInput || $0.ry == repTag)
        }
        let inputs = named
            .filter { $0.msgType == ProtocolConstants.msgInput }
            .map { BenchStreamArrival(sequence: UInt16(bitPattern: $0.rx), ns: $0.ns) }
        let summary = BenchStreamLatency(sentNs: stream.published.values, arrivals: inputs)
        return BenchStreamResult(summary, pad: stream.pad, source: stream.source, rateHz: stream.rateHz, datagrams: named.count)
    }
}

/// Runs one Moonlight ENet scenario (`S7`, `S9`, `S10`) on its own production
/// rig and loopback ENet host.
@MainActor
final class BenchMoonlightScenarioRun {
    private static let startDelayNs: UInt64 = 20_000_000
    private static let settleNs: UInt64 = 250_000_000

    private let scenario: BenchScenario
    private let options: BenchOptions
    private let timer: BenchTimerCalibration
    private let host: BenchLoopbackMoonlightHost
    private let rig: BenchMoonlightPathRig
    private var repCounter: Int16 = 1

    static func connect(
        scenario: BenchScenario,
        options: BenchOptions,
        timer: BenchTimerCalibration
    ) async throws -> BenchMoonlightScenarioRun {
        let host = try BenchLoopbackMoonlightHost(capacity: options.arrivalCapacity)
        host.start()
        do {
            let rig = try await BenchMoonlightPathRig.connect(to: host, pads: scenario.inputPads)
            return BenchMoonlightScenarioRun(scenario: scenario, options: options, timer: timer, host: host, rig: rig)
        } catch {
            host.stop()
            throw error
        }
    }

    private init(
        scenario: BenchScenario,
        options: BenchOptions,
        timer: BenchTimerCalibration,
        host: BenchLoopbackMoonlightHost,
        rig: BenchMoonlightPathRig
    ) {
        self.scenario = scenario
        self.options = options
        self.timer = timer
        self.host = host
        self.rig = rig
    }

    func run() async -> BenchScenarioResult {
        let result = await benchRunReps(scenario, options: options) { await runRep(secs: $0) }
        rig.close()
        host.stop()
        return result
    }

    private func runRep(secs: Double) async -> BenchRepResult {
        let repTag = repCounter
        repCounter &+= 1
        host.clear()
        benchResetLockCounts()
        let feedbackBefore = rig.feedbackCounts
        let durationNs = UInt64(secs * Double(BenchPaceSchedule.nsPerSecond))
        let startNs = benchNow() + Self.startDelayNs
        let group = DispatchGroup()
        var streams = BenchRepStreams()
        for pad in 0 ..< scenario.inputPads {
            startPad(pad, startNs: startNs, durationNs: durationNs, repTag: repTag, group: group, into: &streams)
        }
        if scenario.feedback {
            startHostEvents(startNs: startNs, durationNs: durationNs, group: group, into: &streams)
        }
        await benchAllFinished(group)
        rig.flushSends()
        try? await Task.sleep(nanoseconds: Self.settleNs)
        rig.drainFeedback()
        let locks = benchCountedLocks()
        let received = host.take()
        let feedbackAfter = rig.feedbackCounts
        let feedback = BenchFeedbackResult(
            rumbleSent: streams.rumbleFrames,
            lightbarSent: (streams.rumbleFrames + BenchRates.lightbarEvery - 1) / BenchRates.lightbarEvery,
            rumbleApplied: feedbackAfter.rumble - feedbackBefore.rumble,
            lightbarApplied: feedbackAfter.lightbar - feedbackBefore.lightbar
        )
        return BenchRepResult(
            streams: streams.measured.map { Self.streamResult($0, received: received, repTag: repTag) },
            pacing: streams.paced.map(benchPacingResult),
            feedback: scenario.feedback ? feedback : nil,
            refreshes: 0,
            talliedReports: 0,
            locks: locks.rows,
            nesting: locks.nesting,
            blocking: locks.blocking
        )
    }

    private func startPad(
        _ pad: Int,
        startNs: UInt64,
        durationNs: UInt64,
        repTag: Int16,
        group: DispatchGroup,
        into streams: inout BenchRepStreams
    ) {
        let rateHz = options.rateHz
        let pacer = benchMakePacer(rateHz: rateHz, startNs: startNs, durationNs: durationNs, role: nil, timer: timer)
        let published = BenchStampLog(capacity: pacer.frames)
        let rig = rig
        let queue = rig.inputQueues[pad]
        group.enter()
        pacer.start(
            emit: { frame in
                queue.async {
                    published.record(frame, benchNow())
                    rig.publish(
                        pad: pad,
                        report: GamepadReport(rx: Int16(bitPattern: UInt16(truncatingIfNeeded: frame)), ry: repTag)
                    )
                }
            },
            finish: { queue.async { group.leave() } }
        )
        let name = pad == 0 ? "A" : "B"
        let measured = BenchMeasuredStream(
            pad: name,
            source: ThreadRole.input.name,
            rateHz: rateHz,
            controllerIndex: Int(rig.padNumbers[pad]),
            published: published
        )
        streams.add(BenchPacedStream(name: name, schedule: pacer.schedule, issued: pacer.issued), measuring: measured)
    }

    private func startHostEvents(startNs: UInt64, durationNs: UInt64, group: DispatchGroup, into streams: inout BenchRepStreams) {
        let pacer = benchMakePacer(rateHz: BenchRates.rumbleHz, startNs: startNs, durationNs: durationNs, role: nil, timer: timer)
        let host = host
        let number = rig.padNumbers[0]
        group.enter()
        pacer.start(
            emit: { tick in
                host.sendRumble(controller: number, low: 40000, high: 20000)
                if tick % BenchRates.lightbarEvery == 0 {
                    host.sendRgbLed(controller: number, red: 255, green: 0, blue: 128)
                }
            },
            finish: { group.leave() }
        )
        streams.rumbleFrames = pacer.frames
        streams.add(BenchPacedStream(name: "rumble", schedule: pacer.schedule, issued: pacer.issued))
    }

    nonisolated static func streamResult(
        _ stream: BenchMeasuredStream,
        received: [BenchLoopbackMoonlightHost.Received],
        repTag: Int16
    ) -> BenchStreamResult {
        let named = received.filter {
            $0.inputType != nil
                && $0.controller.map(Int.init) == stream.controllerIndex
                && ($0.inputType != MoonlightInputType.controllerMulti || $0.rightY == repTag)
        }
        let frames = named
            .filter { $0.inputType == MoonlightInputType.controllerMulti }
            .map { BenchStreamArrival(sequence: UInt16(bitPattern: $0.rightX), ns: $0.ns) }
        let summary = BenchStreamLatency(sentNs: stream.published.values, arrivals: frames)
        return BenchStreamResult(summary, pad: stream.pad, source: stream.source, rateHz: stream.rateHz, datagrams: named.count)
    }
}

/// Optional discarded warm-up pass, then the measured reps; the reported rep is
/// the one whose pad A p99.9 is the median.
@MainActor
func benchRunReps(_ scenario: BenchScenario, options: BenchOptions, rep: (Double) async -> BenchRepResult) async -> BenchScenarioResult {
    if options.effectiveWarmUp {
        _ = await rep(BenchOptions.warmUpSecs)
    }
    var reps: [BenchRepResult] = []
    for _ in 0 ..< options.effectiveReps {
        await reps.append(rep(options.effectiveSecs))
    }
    let figures = reps.map { $0.streams.first?.p999Us ?? 0 }
    return BenchScenarioResult(
        name: scenario.name,
        summary: scenario.summary,
        reportedRep: benchMedianIndex(figures) ?? 0,
        reps: reps
    )
}

func benchMakePacer(rateHz: Int, startNs: UInt64, durationNs: UInt64, role: ThreadRole?, timer: BenchTimerCalibration) -> BenchPacer {
    let schedule = BenchPaceSchedule(startNs: startNs, rateHz: UInt64(rateHz))
    let frames = Int(schedule.frames(within: durationNs))
    return BenchPacer(
        schedule: schedule,
        frames: frames,
        spinNs: timer.spinNs,
        role: role,
        timeConstrained: true,
        issued: BenchStampLog(capacity: frames)
    )
}

func benchPacingResult(_ stream: BenchPacedStream) -> BenchPacingResult {
    let stamps = stream.issued.values
    let check = BenchPacingCheck(stampsNs: stamps, schedule: stream.schedule)
    return BenchPacingResult(
        check,
        stream: stream.name,
        rateHz: Int(stream.schedule.rateHz),
        frames: stamps.count,
        timeConstrained: stream.issued.timeConstrained
    )
}

func benchAllFinished(_ group: DispatchGroup) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        group.notify(queue: .global()) { continuation.resume() }
    }
}
