// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest
@testable import DishCore

/// Fast, socket-free unit tests for the iOS input-latency benchmark math,
/// pacing schedule, sequence unwrapping, environment parser, lock gate, and
/// markdown report renderer.
final class BenchUnitTests: XCTestCase {

    func testNearestRankPercentileAndMedianIndex() {
        XCTAssertNil(benchNearestRankPercentile([], 0.5))
        let samples: [UInt64] = (1 ... 100).map { $0 * 1000 }
        XCTAssertEqual(benchNearestRankPercentile(samples, 0.5), 50000)
        XCTAssertEqual(benchNearestRankPercentile(samples, 0.95), 95000)
        XCTAssertEqual(benchNearestRankPercentile(samples, 0.99), 99000)
        XCTAssertEqual(benchNearestRankPercentile(samples, 0.999), 100_000)

        XCTAssertNil(benchMedianIndex([]))
        XCTAssertEqual(benchMedianIndex([40.0, 10.0, 20.0]), 2)
        XCTAssertEqual(benchMedianIndex([15.0, 15.0, 15.0]), 1)
        XCTAssertEqual(benchMedianIndex([15.0, 15.0]), 0)
    }

    func testPaceScheduleAndPacingCheck() {
        let schedule = BenchPaceSchedule(startNs: 10_000_000, rateHz: 1000)
        XCTAssertEqual(schedule.deadline(0), 10_000_000)
        XCTAssertEqual(schedule.deadline(5), 15_000_000)
        XCTAssertEqual(schedule.frames(within: 100_000_000), 100)
        XCTAssertEqual(benchSleepBeforeSpin(nowNs: 10_000_000, deadlineNs: 12_000_000, spinNs: 500_000), 1_500_000)
        XCTAssertNil(benchSleepBeforeSpin(nowNs: 11_600_000, deadlineNs: 12_000_000, spinNs: 500_000))

        let onTime = (0 ..< 10).map { schedule.deadline(UInt64($0)) + 20000 }
        let check = BenchPacingCheck(stampsNs: onTime, schedule: schedule)
        XCTAssertEqual(check.early, 0)
        XCTAssertEqual(check.medianLateNs, 20000)
        XCTAssertTrue(check.kept)

        let earlyStamp = [schedule.deadline(0) - 1] + onTime.dropFirst()
        let bad = BenchPacingCheck(stampsNs: earlyStamp, schedule: schedule)
        XCTAssertEqual(bad.early, 1)
        XCTAssertFalse(bad.kept)
    }

    func testStreamLatencyUnwraps16BitSequencesAndComputesP95() {
        XCTAssertEqual(benchUnwrapSequence(0, near: 65536), 65536)
        XCTAssertEqual(benchUnwrapSequence(65535, near: 65536), 65535)

        let sent: [UInt64] = (0 ..< 20).map { UInt64($0) * 1_000_000 }
        var arrivals: [BenchStreamArrival] = []
        for idx in 0 ..< 19 {
            let latency: UInt64 = idx == 18 ? 1_500_000 : UInt64(idx + 1) * 10000
            arrivals.append(BenchStreamArrival(sequence: UInt16(idx), ns: sent[idx] + latency))
        }
        arrivals.append(BenchStreamArrival(sequence: 3, ns: sent[3] + 99000))

        let summary = BenchStreamLatency(sentNs: sent, arrivals: arrivals)
        XCTAssertEqual(summary.frames, 20)
        XCTAssertEqual(summary.received, 19)
        XCTAssertEqual(summary.drops, 1)
        XCTAssertEqual(summary.duplicates, 1)
        XCTAssertEqual(summary.overLimit, 1)
        XCTAssertEqual(summary.p50Ns, 100_000)
        XCTAssertEqual(summary.p95Ns, 1_500_000)
        XCTAssertEqual(summary.maxNs, 1_500_000)
    }

    func testOptionsFromEnvironmentValidatesInputs() throws {
        let parsed = try BenchOptions.fromEnvironment([
            "DISH_BENCH_RATE": "500",
            "DISH_BENCH_SECS": "1.5",
            "DISH_BENCH_REPS": "2",
            "DISH_BENCH_WARMUP": "0",
            "DISH_BENCH_ONLY": "S1,S7,S10",
            "DISH_BENCH_OUT": "/tmp/out.json"
        ])
        XCTAssertEqual(parsed.rateHz, 500)
        XCTAssertEqual(parsed.secs, 1.5)
        XCTAssertEqual(parsed.reps, 2)
        XCTAssertFalse(parsed.effectiveWarmUp)
        XCTAssertEqual(parsed.scenarios.map(\.name), ["S1", "S7", "S10"])
        XCTAssertEqual(parsed.jsonPath, "/tmp/out.json")

        XCTAssertThrowsError(try BenchOptions.fromEnvironment(["DISH_BENCH_ONLY": "S99"]))
        XCTAssertThrowsError(try BenchOptions.fromEnvironment(["DISH_BENCH_RATE": "0"]))
        XCTAssertThrowsError(try BenchOptions.fromEnvironment(["DISH_BENCH_SECS": "nan"]))
    }

    func testCleanLockGateAndReportMarkdownRendering() throws {
        let plain = makeRecord(lockStats: false, p50: 45.0, p95: 70.0, p99: 95.0, locks: [])
        let cleanLocks = [
            BenchLockRow(
                lock: "routing.table",
                role: "Main",
                acquisitions: 30,
                contended: 0,
                waitAvgUs: 0.2,
                waitMaxUs: 1.0,
                holdAvgUs: 0.5,
                holdMaxUs: 2.0
            )
        ]
        let lockStats = makeRecord(lockStats: true, p50: 55.0, p95: 80.0, p99: 110.0, locks: cleanLocks)
        let report = try buildBenchReport(
            runs: [BenchNamedRun(plain), BenchNamedRun(lockStats)],
            previous: nil,
            version: "dev-abc1234",
            commit: "abc1234",
            enforceLockGate: true
        )
        XCTAssertTrue(report.lockGate.passed)
        XCTAssertFalse(report.lockGate.failsTheJob)
        let md = renderBenchReport(report)
        XCTAssertTrue(md.contains("# Dish iOS measurements dev-abc1234"))
        XCTAssertTrue(md.contains("p95 us"))
        XCTAssertTrue(md.contains("**PASS**"))
        XCTAssertTrue(md.contains("routing.table"))
    }

    func testLockGateFailsOnHotRoleOrEmptyLockStats() throws {
        let plain = makeRecord(lockStats: false, p50: 45.0, p95: 70.0, p99: 95.0, locks: [])
        let hotViolation = [
            BenchLockRow(
                lock: "bad.lock",
                role: "Input",
                acquisitions: 1,
                contended: 0,
                waitAvgUs: 0.1,
                waitMaxUs: 0.1,
                holdAvgUs: 0.2,
                holdMaxUs: 0.2
            )
        ]
        let violated = try buildBenchReport(
            runs: [BenchNamedRun(plain), BenchNamedRun(makeRecord(lockStats: true, p50: 50, p95: 80, p99: 100, locks: hotViolation))],
            previous: nil,
            version: "dev-bad",
            commit: nil,
            enforceLockGate: true
        )
        XCTAssertFalse(violated.lockGate.passed)
        XCTAssertTrue(violated.lockGate.failsTheJob)
        XCTAssertEqual(violated.lockGate.violations.count, 1)

        let emptyLocks = try buildBenchReport(
            runs: [BenchNamedRun(plain), BenchNamedRun(makeRecord(lockStats: true, p50: 50, p95: 80, p99: 100, locks: []))],
            previous: nil,
            version: "dev-empty",
            commit: nil,
            enforceLockGate: true
        )
        XCTAssertFalse(emptyLocks.lockGate.sawLocks)
        XCTAssertTrue(emptyLocks.lockGate.failsTheJob)
    }

    func testSatelliteStreamResultFiltersStaleRepTags() {
        let published = BenchStampLog(capacity: 3)
        published.record(0, 10_000_000)
        published.record(1, 11_000_000)
        published.record(2, 12_000_000)
        let stream = BenchMeasuredStream(pad: "A", source: "Input", rateHz: 1000, controllerIndex: 0, published: published)
        let arrivals: [BenchLoopbackSatellite.Arrival] = [
            .init(msgType: ProtocolConstants.msgInput, controllerIndex: 0, rx: 0, ry: 2, ns: 9_900_000),
            .init(msgType: ProtocolConstants.msgInput, controllerIndex: 0, rx: 1, ry: 2, ns: 10_050_000),
            .init(msgType: ProtocolConstants.msgInput, controllerIndex: 0, rx: 2, ry: 2, ns: 10_100_000),
            .init(msgType: ProtocolConstants.msgInput, controllerIndex: 0, rx: 0, ry: 3, ns: 10_120_000),
            .init(msgType: ProtocolConstants.msgInput, controllerIndex: 0, rx: 1, ry: 3, ns: 11_140_000),
            .init(msgType: ProtocolConstants.msgBattery, controllerIndex: 0, rx: 0, ry: 0, ns: 11_500_000)
        ]

        let result = BenchSatelliteScenarioRun.streamResult(stream, arrivals: arrivals, repTag: 3)
        XCTAssertEqual(result.frames, 3)
        XCTAssertEqual(result.received, 2)
        XCTAssertEqual(result.drops, 1)
        XCTAssertEqual(result.p50Us, 120.0, accuracy: 0.01)
        XCTAssertEqual(result.maxUs, 140.0, accuracy: 0.01)
        XCTAssertEqual(result.datagramsPerReport, 1.0, accuracy: 0.001)
    }

    func testMoonlightStreamResultFiltersStaleRepTags() {
        let published = BenchStampLog(capacity: 3)
        published.record(0, 10_000_000)
        published.record(1, 11_000_000)
        published.record(2, 12_000_000)
        let stream = BenchMeasuredStream(pad: "A", source: "Input", rateHz: 1000, controllerIndex: 0, published: published)
        let multi = MoonlightInputType.controllerMulti
        let received: [BenchLoopbackMoonlightHost.Received] = [
            .init(command: 6, channel: 0, reliableSequence: 1, inputType: multi, controller: 0, rightX: 0, rightY: 2, ns: 9_900_000),
            .init(command: 6, channel: 0, reliableSequence: 2, inputType: multi, controller: 0, rightX: 2, rightY: 2, ns: 10_100_000),
            .init(command: 6, channel: 0, reliableSequence: 3, inputType: multi, controller: 0, rightX: 0, rightY: 3, ns: 10_120_000),
            .init(command: 6, channel: 0, reliableSequence: 4, inputType: multi, controller: 0, rightX: 1, rightY: 3, ns: 11_160_000)
        ]

        let result = BenchMoonlightScenarioRun.streamResult(stream, received: received, repTag: 3)
        XCTAssertEqual(result.frames, 3)
        XCTAssertEqual(result.received, 2)
        XCTAssertEqual(result.drops, 1)
        XCTAssertEqual(result.p50Us, 120.0, accuracy: 0.01)
        XCTAssertEqual(result.maxUs, 160.0, accuracy: 0.01)
        XCTAssertEqual(result.datagramsPerReport, 2.0 / 3.0, accuracy: 0.001)
    }

    private func makeRecord(
        lockStats: Bool,
        p50: Double,
        p95: Double,
        p99: Double,
        locks: [BenchLockRow]
    ) -> BenchRecord {
        let stream = BenchStreamResult(
            pad: "A",
            source: "Input",
            rateHz: 1000,
            frames: 1000,
            received: 1000,
            p50Us: p50,
            p95Us: p95,
            p99Us: p99,
            p999Us: p99 * 1.5,
            maxUs: p99 * 2.0,
            overOneMs: 0,
            longestGapMs: 1.1,
            datagramsPerReport: 1.0,
            drops: 0
        )
        let rep = BenchRepResult(
            streams: [stream],
            pacing: [],
            feedback: nil,
            refreshes: 10,
            talliedReports: 1000,
            locks: locks,
            nesting: [],
            blocking: []
        )
        let scenario = BenchScenarioResult(name: "S1", summary: "S1", reportedRep: 0, reps: [rep])
        let settings = BenchSettings(
            rateHz: 1000,
            secs: 3.0,
            reps: 3,
            smoke: false,
            lockStats: lockStats,
            spinUs: 200,
            timerLateP90Us: 80,
            timeConstrained: true,
            scenarios: ["S1"]
        )
        let machine = BenchMachineInfo(model: "iPhone17,1", cpu: "arm64", cores: 4, memoryGB: 16.0, os: "iOS 26.0")
        return BenchRecord(schema: BenchRecord.currentSchema, settings: settings, machine: machine, scenarios: [scenario])
    }
}
