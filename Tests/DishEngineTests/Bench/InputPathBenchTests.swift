// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Loopback input-latency benchmark suite for `dish-ios` (`IOS-18`):
/// - `testInputPathBenchSmoke` runs on every normal CI test run (~2 s, 50
///   reports per scenario across all 7 Satellite & Moonlight scenarios),
///   verifying zero drops, feedback delivery, pacing, and valid `BenchRecord`
///   JSON schema.
/// - `testRunInputPathBenchmark` runs only when `DISH_RUN_BENCH=1` (handed to
///   the simulator via `TEST_RUNNER_DISH_RUN_BENCH=1` by `scripts/run-bench.sh`
///   and `.github/workflows/measurements.yml`), executing full Release plain
///   and `LOCK_STATS` measurements and writing `DISH_BENCH_OUT`.
/// - `testBuildMeasurementsReport` merges `plain.json` and `lockstats.json`
///   into `measurements-<version>.json` and `.md` and enforces the lock gate.
@MainActor
final class InputPathBenchTests: XCTestCase {

    func testInputPathBenchSmoke() async throws {
        let options = BenchOptions.smokeDefaults()
        let record = try await executeBench(options)
        XCTAssertEqual(record.schema, BenchRecord.currentSchema)
        XCTAssertEqual(record.scenarios.map(\.name), iosBenchScenarios.map(\.name))
        let problems = benchAccountingProblems(record.scenarios, smoke: true)
        XCTAssertEqual(problems, [], "smoke harness accounting must be clean")
        for scenario in record.scenarios {
            let rep = try XCTUnwrap(scenario.reported, "\(scenario.name) must report one rep")
            XCTAssertFalse(rep.streams.isEmpty, "\(scenario.name) must measure at least one pad")
            for stream in rep.streams {
                XCTAssertEqual(stream.frames, 50, "\(scenario.name) \(stream.pad) must emit 50 smoke reports")
                XCTAssertEqual(stream.drops, 0, "\(scenario.name) \(stream.pad) must have 0 drops on loopback")
                XCTAssertGreaterThan(stream.p50Us, 0, "\(scenario.name) \(stream.pad) p50 must be positive")
                XCTAssertGreaterThanOrEqual(stream.p95Us, stream.p50Us)
                XCTAssertGreaterThanOrEqual(stream.p99Us, stream.p95Us)
                XCTAssertGreaterThanOrEqual(stream.maxUs, stream.p99Us)
            }
        }
        let encoded = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(BenchRecord.self, from: encoded)
        XCTAssertEqual(decoded, record)
    }

    func testRunInputPathBenchmark() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(
            env["DISH_RUN_BENCH"] == "1",
            "full Release input-latency benchmark runs only under scripts/run-bench.sh (DISH_RUN_BENCH=1)"
        )
        let options = try BenchOptions.fromEnvironment(env)
        let record = try await executeBench(options)
        print(benchLatencyTable(record.scenarios))
        if benchLockStatsBuild {
            print("\n" + benchLockTable(record.scenarios))
        }
        benchPacingNotes(record.scenarios).forEach { print($0) }
        if let jsonPath = options.jsonPath {
            try benchWriteJSON(record, to: jsonPath)
        }
        if let csvPath = options.csvPath {
            try benchWriteText(benchCsvRows(record.scenarios), to: csvPath)
        }
        let problems = benchAccountingProblems(record.scenarios, smoke: options.smoke)
        XCTAssertEqual(problems, [], "benchmark harness accounting failed: \(problems.joined(separator: "; "))")
    }

    func testBuildMeasurementsReport() throws {
        let env = ProcessInfo.processInfo.environment
        guard let inputDir = env["DISH_BENCH_REPORT_INPUT_DIR"], !inputDir.isEmpty else {
            throw XCTSkip("measurements report builder runs only when DISH_BENCH_REPORT_INPUT_DIR is set")
        }
        let outputDir = try XCTUnwrap(env["DISH_BENCH_REPORT_OUT_DIR"], "DISH_BENCH_REPORT_OUT_DIR is required")
        let version = try XCTUnwrap(env["DISH_BENCH_VERSION"], "DISH_BENCH_VERSION is required")
        let commit = env["DISH_BENCH_COMMIT"].flatMap { $0.isEmpty ? nil : $0 }
        let previousDir = env["DISH_BENCH_PREVIOUS_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let enforceLockGate = env["DISH_BENCH_ENFORCE_LOCK_GATE"] == "1"

        let runs = try loadBenchRuns(from: inputDir)
        let previous = loadPreviousBenchReport(from: previousDir)
        let report = try buildBenchReport(
            runs: runs,
            previous: previous,
            version: version,
            commit: commit,
            enforceLockGate: enforceLockGate
        )
        let base = URL(fileURLWithPath: outputDir).appendingPathComponent("measurements-\(version)").path
        try benchWriteJSON(report, to: base + ".json")
        try benchWriteText(renderBenchReport(report), to: base + ".md")
        XCTAssertFalse(
            report.lockGate.failsTheJob,
            "lock gate failed: sawLocks=\(report.lockGate.sawLocks), violations=\(report.lockGate.violations)"
        )
    }

    private func executeBench(_ options: BenchOptions) async throws -> BenchRecord {
        let timer = BenchSpinCalibration.measure()
        let machine = BenchMachineInfo.current()
        print(benchBanner(options, timer: timer, machine: machine))
        var results: [BenchScenarioResult] = []
        for scenario in options.scenarios {
            if scenario.moonlight {
                let run = try await BenchMoonlightScenarioRun.connect(scenario: scenario, options: options, timer: timer)
                await results.append(run.run())
            } else {
                let run = try await BenchSatelliteScenarioRun.start(scenario: scenario, options: options, timer: timer)
                await results.append(run.run())
            }
        }
        let settings = BenchSettings(
            rateHz: options.rateHz,
            secs: options.effectiveSecs,
            reps: options.effectiveReps,
            smoke: options.smoke,
            lockStats: benchLockStatsBuild,
            spinUs: benchMicroseconds(timer.spinNs),
            timerLateP90Us: benchMicroseconds(timer.lateP90Ns),
            timeConstrained: timer.timeConstrained,
            scenarios: options.scenarios.map(\.name)
        )
        return BenchRecord(schema: BenchRecord.currentSchema, settings: settings, machine: machine, scenarios: results)
    }
}
