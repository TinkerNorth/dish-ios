// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
@testable import DishCore

/// A pacer judged on fewer frames than this says nothing about its pace.
let benchMinimumJudgedFrames = 8
let benchPlainRunName = "plain"
let benchLockStatsRunName = "lockstats"
/// Hot roles held to zero tracked locks across all Satellite and Moonlight scenarios.
let benchLockGateRoles = ["Input", "Send", "Receive", "Feedback", "MoonlightUdp"]

func benchFixed(_ value: Double, digits: Int = 1) -> String {
    String(format: "%.\(digits)f", locale: ProtocolConstants.posixLocale, value)
}

let benchLatencyColumns = [
    "scenario", "pad", "source", "rate Hz", "frames", "p50 us", "p95 us", "p99 us", "p99.9 us", "max us",
    "over 1 ms", "longest gap ms", "datagrams/report", "drops"
]

let benchLockColumns = [
    "scenario", "lock", "role", "acquisitions", "contended", "avg wait us", "max wait us", "avg hold us", "max hold us"
]

func benchMarkdownHeader(_ columns: [String], textColumns: Int) -> [String] {
    let names = "| " + columns.joined(separator: " | ") + " |"
    let rule = "| " + columns.indices.map { $0 < textColumns ? "---" : "---:" }.joined(separator: " | ") + " |"
    return [names, rule]
}

func benchLatencyRow(_ scenario: String, _ stream: BenchStreamResult) -> String {
    let cells = [
        scenario, stream.pad, stream.source, "\(stream.rateHz)", "\(stream.frames)",
        benchFixed(stream.p50Us), benchFixed(stream.p95Us), benchFixed(stream.p99Us),
        benchFixed(stream.p999Us), benchFixed(stream.maxUs), "\(stream.overOneMs)",
        benchFixed(stream.longestGapMs, digits: 3), benchFixed(stream.datagramsPerReport, digits: 2), "\(stream.drops)"
    ]
    return "| " + cells.joined(separator: " | ") + " |"
}

func benchLockRowText(_ scenario: String, _ row: BenchLockRow) -> String {
    let cells = [
        scenario, row.lock, row.role, "\(row.acquisitions)", "\(row.contended)",
        benchFixed(row.waitAvgUs), benchFixed(row.waitMaxUs), benchFixed(row.holdAvgUs), benchFixed(row.holdMaxUs)
    ]
    return "| " + cells.joined(separator: " | ") + " |"
}

func benchLatencyTable(_ results: [BenchScenarioResult]) -> String {
    let header = benchMarkdownHeader(benchLatencyColumns, textColumns: 3)
    let rows = results.flatMap { scenario in
        (scenario.reported?.streams ?? []).map { benchLatencyRow(scenario.name, $0) }
    }
    return (header + rows).joined(separator: "\n")
}

func benchLockTable(_ results: [BenchScenarioResult]) -> String {
    let header = benchMarkdownHeader(benchLockColumns, textColumns: 3)
    let rows = results.flatMap { scenario in
        (scenario.reported?.locks ?? []).map { benchLockRowText(scenario.name, $0) }
    }
    return (header + rows).joined(separator: "\n")
}

private let benchCsvColumns = [
    "scenario", "rep", "reported", "pad", "source", "rateHz", "frames", "received",
    "p50Us", "p95Us", "p99Us", "p999Us", "maxUs", "overOneMs", "longestGapMs", "datagramsPerReport", "drops"
]

func benchCsvRows(_ results: [BenchScenarioResult]) -> String {
    var lines = [benchCsvColumns.joined(separator: ",")]
    for scenario in results {
        for (rep, result) in scenario.reps.enumerated() {
            for stream in result.streams {
                let cells = [
                    scenario.name, "\(rep)", rep == scenario.reportedRep ? "1" : "0", stream.pad, stream.source,
                    "\(stream.rateHz)", "\(stream.frames)", "\(stream.received)",
                    benchFixed(stream.p50Us), benchFixed(stream.p95Us), benchFixed(stream.p99Us),
                    benchFixed(stream.p999Us), benchFixed(stream.maxUs), "\(stream.overOneMs)",
                    benchFixed(stream.longestGapMs, digits: 3), benchFixed(stream.datagramsPerReport, digits: 3),
                    "\(stream.drops)"
                ]
                lines.append(cells.joined(separator: ","))
            }
        }
    }
    return lines.joined(separator: "\n") + "\n"
}

func benchWriteJSON(_ value: some Encodable, to path: String) throws {
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(value).write(to: url)
}

func benchWriteText(_ text: String, to path: String) throws {
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

/// Harness accounting checks (never a latency judgment): every stream received
/// frames, every feedback scenario actuated rumble, and in smoke runs no pacer
/// fired before its deadline.
func benchAccountingProblems(_ results: [BenchScenarioResult], smoke: Bool) -> [String] {
    var problems: [String] = []
    for scenario in results {
        guard let rep = scenario.reported else {
            problems.append("\(scenario.name): no rep ran")
            continue
        }
        for stream in rep.streams where stream.received == 0 {
            problems.append("\(scenario.name): nothing of pad \(stream.pad) arrived")
        }
        if let feedback = rep.feedback, feedback.rumbleApplied == 0 {
            problems.append("\(scenario.name): no rumble reached the actuators")
        }
        guard smoke else { continue }
        for pacing in rep.pacing where pacing.early > 0 {
            problems.append("\(scenario.name): \(pacing.stream) at \(pacing.rateHz) Hz sent \(pacing.early) frames before their deadlines")
        }
    }
    return problems
}

func benchPacingNotes(_ results: [BenchScenarioResult]) -> [String] {
    results.flatMap { scenario in
        (scenario.reported?.pacing ?? []).filter { $0.frames >= benchMinimumJudgedFrames && !$0.kept }.map { pacing in
            let stream = "\(scenario.name) \(pacing.stream) at \(pacing.rateHz) Hz"
            return "note: \(stream) ran a median \(benchFixed(pacing.medianLateUs)) us behind its deadlines"
        }
    }
}

func benchBanner(_ options: BenchOptions, timer: BenchTimerCalibration, machine: BenchMachineInfo) -> String {
    let build = benchLockStatsBuild ? "LOCK_STATS build" : "plain build"
    let length = options.smoke
        ? "smoke: \(benchFixed(options.effectiveSecs)) s, one rep"
        : "\(benchFixed(options.secs)) s x \(options.reps) reps\(options.effectiveWarmUp ? " after a warm-up" : "")"
    let waits = timer.timeConstrained ? "time-constrained waits wake" : "waits (no time constraint granted) wake"
    let first = [
        "DishBench (iOS): \(build)", "pad A at \(options.rateHz) Hz", length,
        "\(waits) \(benchFixed(benchMicroseconds(timer.lateP90Ns), digits: 0)) us late at p90",
        "spin window \(benchFixed(benchMicroseconds(timer.spinNs), digits: 0)) us"
    ]
    let second = [
        "Machine: \(machine.cpu)", machine.model, "\(machine.cores) cores", "\(benchFixed(machine.memoryGB)) GB", machine.os
    ]
    return first.joined(separator: ", ") + "\n" + second.joined(separator: ", ") + "\n"
}

// MARK: - Measurements Report & Lock Gate

struct BenchNamedRun: Equatable, Sendable {
    let name: String
    let record: BenchRecord

    init(_ record: BenchRecord) {
        name = record.settings.lockStats ? benchLockStatsRunName : benchPlainRunName
        self.record = record
    }
}

struct BenchLatencyEntry: Codable, Equatable, Sendable {
    let run: String
    let scenario: String
    let stream: BenchStreamResult
}

struct BenchLockEntry: Codable, Equatable, Sendable {
    let run: String
    let scenario: String
    let row: BenchLockRow
}

struct BenchLockViolation: Codable, Equatable, Sendable {
    let run: String
    let scenario: String
    let role: String
    let lock: String
    let acquisitions: UInt64
}

struct BenchLockGate: Codable, Equatable, Sendable {
    let enforced: Bool
    let sawLocks: Bool
    let violations: [BenchLockViolation]

    var passed: Bool {
        sawLocks && violations.isEmpty
    }

    var failsTheJob: Bool {
        enforced && !passed
    }
}

struct BenchTrendWarning: Codable, Equatable, Sendable {
    let run: String
    let scenario: String
    let pad: String
    let figure: String
    let previousUs: Double
    let currentUs: Double
}

struct BenchTrend: Codable, Equatable, Sendable {
    static let ratio = 2.0
    static let minimumRiseUs = 100.0

    let previous: String?
    let warnings: [BenchTrendWarning]
}

struct BenchMeasurementsReport: Codable, Equatable, Sendable {
    static let currentSchema = 1

    let schema: Int
    let version: String
    let commit: String?
    let machine: BenchMachineInfo
    let settings: BenchSettings
    let lockGate: BenchLockGate
    let trend: BenchTrend
    let latency: [BenchLatencyEntry]
    let locks: [BenchLockEntry]
    let runs: [BenchRecord]
}

struct BenchMissingRunError: Error, Equatable, CustomStringConvertible {
    let name: String

    var description: String {
        "no \(name) run in the input directory"
    }
}

struct BenchDuplicateRunError: Error, Equatable, CustomStringConvertible {
    let name: String

    var description: String {
        "two \(name) runs in the input directory"
    }
}

func buildBenchReport(
    runs: [BenchNamedRun],
    previous: BenchMeasurementsReport?,
    version: String,
    commit: String?,
    enforceLockGate: Bool
) throws -> BenchMeasurementsReport {
    guard let plain = runs.first(where: { $0.name == benchPlainRunName }) else { throw BenchMissingRunError(name: benchPlainRunName) }
    guard runs.contains(where: { $0.name == benchLockStatsRunName }) else { throw BenchMissingRunError(name: benchLockStatsRunName) }
    let latency = benchLatencyEntries(runs.filter { !$0.record.settings.lockStats })
    return BenchMeasurementsReport(
        schema: BenchMeasurementsReport.currentSchema,
        version: version,
        commit: commit,
        machine: plain.record.machine,
        settings: plain.record.settings,
        lockGate: evaluateBenchLockGate(runs.filter(\.record.settings.lockStats), enforced: enforceLockGate),
        trend: BenchTrend(previous: previous?.version, warnings: benchTrendWarnings(latency, previous: previous?.latency ?? [])),
        latency: latency,
        locks: benchLockEntries(runs.filter(\.record.settings.lockStats)),
        runs: runs.map(\.record)
    )
}

func benchLatencyEntries(_ runs: [BenchNamedRun]) -> [BenchLatencyEntry] {
    runs.flatMap { run in
        run.record.scenarios.flatMap { scenario in
            (scenario.reported?.streams ?? []).map { BenchLatencyEntry(run: run.name, scenario: scenario.name, stream: $0) }
        }
    }
}

func benchLockEntries(_ runs: [BenchNamedRun]) -> [BenchLockEntry] {
    runs.flatMap { run in
        run.record.scenarios.flatMap { scenario in
            (scenario.reported?.locks ?? []).map { BenchLockEntry(run: run.name, scenario: scenario.name, row: $0) }
        }
    }
}

func evaluateBenchLockGate(_ lockStatsRuns: [BenchNamedRun], enforced: Bool) -> BenchLockGate {
    let entries = benchLockEntries(lockStatsRuns)
    let violations = entries
        .filter { benchLockGateRoles.contains($0.row.role) && $0.row.acquisitions > 0 }
        .map {
            BenchLockViolation(
                run: $0.run,
                scenario: $0.scenario,
                role: $0.row.role,
                lock: $0.row.lock,
                acquisitions: $0.row.acquisitions
            )
        }
    return BenchLockGate(enforced: enforced, sawLocks: !entries.isEmpty, violations: violations)
}

func benchTrendWarnings(_ current: [BenchLatencyEntry], previous: [BenchLatencyEntry]) -> [BenchTrendWarning] {
    current.flatMap { entry -> [BenchTrendWarning] in
        let match = previous.first { $0.run == entry.run && $0.scenario == entry.scenario && $0.stream.pad == entry.stream.pad }
        guard let before = match?.stream else { return [] }
        let figures = [("p99.9", before.p999Us, entry.stream.p999Us), ("max", before.maxUs, entry.stream.maxUs)]
        return figures.compactMap { figure, previousUs, currentUs in
            let doubled = currentUs > previousUs * BenchTrend.ratio && currentUs - previousUs > BenchTrend.minimumRiseUs
            guard doubled else { return nil }
            return BenchTrendWarning(
                run: entry.run,
                scenario: entry.scenario,
                pad: entry.stream.pad,
                figure: figure,
                previousUs: previousUs,
                currentUs: currentUs
            )
        }
    }
}

func mergedBenchLockRows(_ entries: [BenchLockEntry]) -> [BenchLockRow] {
    var merged: [String: BenchLockRow] = [:]
    for entry in entries {
        let key = entry.row.role + " " + entry.row.lock
        guard let seen = merged[key] else {
            merged[key] = entry.row
            continue
        }
        let totalAcq = seen.acquisitions + entry.row.acquisitions
        let weightedWait = (seen.waitAvgUs * Double(seen.acquisitions) + entry.row.waitAvgUs * Double(entry.row.acquisitions))
            / Double(max(totalAcq, 1))
        let weightedHold = (seen.holdAvgUs * Double(seen.acquisitions) + entry.row.holdAvgUs * Double(entry.row.acquisitions))
            / Double(max(totalAcq, 1))
        merged[key] = BenchLockRow(
            lock: seen.lock,
            role: seen.role,
            acquisitions: totalAcq,
            contended: seen.contended + entry.row.contended,
            waitAvgUs: weightedWait,
            waitMaxUs: max(seen.waitMaxUs, entry.row.waitMaxUs),
            holdAvgUs: weightedHold,
            holdMaxUs: max(seen.holdMaxUs, entry.row.holdMaxUs)
        )
    }
    return merged.values.sorted { (benchRoleOrder($0.role), $0.lock) < (benchRoleOrder($1.role), $1.lock) }
}

private func benchRoleOrder(_ role: String) -> String {
    let gated = benchLockGateRoles.firstIndex(of: role).map { "0\($0)" }
    return gated ?? "1" + role
}
