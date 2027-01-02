// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Renders `measurements-<version>.md` for the CI job summary and artifact.
func renderBenchReport(_ report: BenchMeasurementsReport) -> String {
    let sections = [
        ["# Dish iOS measurements \(report.version)", "", provenance(report), ""],
        gateSection(report),
        latencySection(report),
        lockSection(report)
    ]
    return sections.flatMap(\.self).joined(separator: "\n") + "\n"
}

private func provenance(_ report: BenchMeasurementsReport) -> String {
    let machine = report.machine
    let settings = report.settings
    let commit = report.commit.map { "Commit `\($0)`. " } ?? ""
    let host = "\(machine.cpu), \(machine.model), \(machine.cores) cores, \(benchFixed(machine.memoryGB)) GB, \(machine.os)"
    let shape = "\(benchFixed(settings.secs)) s x \(settings.reps) reps after a warm-up, pad A at \(settings.rateHz) Hz"
    let waits = settings.timeConstrained ? "time-constrained waits woke" : "waits, with no time constraint granted, woke"
    let late = benchFixed(settings.timerLateP90Us, digits: 0)
    let timer = "\(waits) \(late) us late at p90, so pacers spin \(benchFixed(settings.spinUs, digits: 0)) us"
    return commit + "Measured on \(host). Each scenario: \(shape); \(timer)."
}

private func gateSection(_ report: BenchMeasurementsReport) -> [String] {
    var lines = ["## Gates", "", lockGateLine(report.lockGate), trendLine(report.trend), ""]
    if !report.lockGate.violations.isEmpty {
        lines += ["### Locks on the gated roles", ""]
        lines += benchMarkdownHeader(["run", "scenario", "role", "lock", "acquisitions"], textColumns: 4)
        lines += report.lockGate.violations.map { violation in
            "| \(violation.run) | \(violation.scenario) | \(violation.role) | \(violation.lock) | \(violation.acquisitions) |"
        }
        lines.append("")
    }
    if !report.trend.warnings.isEmpty {
        lines += ["### Figures that doubled", ""]
        lines += benchMarkdownHeader(["run", "scenario", "pad", "figure", "previous us", "now us"], textColumns: 4)
        lines += report.trend.warnings.map { warning in
            let cells = [
                warning.run, warning.scenario, warning.pad, warning.figure,
                benchFixed(warning.previousUs), benchFixed(warning.currentUs)
            ]
            return "| " + cells.joined(separator: " | ") + " |"
        }
        lines.append("")
    }
    return lines
}

private func lockGateLine(_ gate: BenchLockGate) -> String {
    let roles = benchLockGateRoles.joined(separator: ", ")
    let rule = "the \(roles) roles take no tracked lock in the lock-stats runs"
    let enforcement = gate.enforced
        ? "Enforced: a failure fails the job."
        : "Reported, not enforced."
    let verdict = if !gate.sawLocks {
        "**FAIL**: the lock-stats runs recorded no lock at all, so nothing was judged."
    } else if gate.passed {
        "**PASS**."
    } else {
        "**FAIL**: \(gate.violations.count) lock and role pairs took locks, listed below."
    }
    return "- **Lock gate**: \(rule). \(enforcement) Today: \(verdict)"
}

private func trendLine(_ trend: BenchTrend) -> String {
    let rule = "a p99.9 or a max more than twice the previous release's and over 100 us above it is listed;"
        + " most runs on a shared runner list some"
    guard let previous = trend.previous else {
        return "- **Trend**: \(rule). Skipped: no earlier release carries measurements."
    }
    let verdict = trend.warnings.isEmpty ? "no figure doubled" : "\(trend.warnings.count) figures, listed below"
    return "- **Trend** against \(previous): \(rule). Today: \(verdict)."
}

private func latencySection(_ report: BenchMeasurementsReport) -> [String] {
    var lines = [
        "## Latency",
        "",
        "From each report's publish on `ThreadRole.input` to the loopback peer's decrypt (Satellite ChaCha20-Poly1305"
            + " or Moonlight ENet AES-GCM), in the plain Release build; the reported rep of each scenario is the one"
            + " whose pad A p99.9 is the median.",
        ""
    ]
    lines += benchMarkdownHeader(["run"] + benchLatencyColumns, textColumns: 4)
    lines += report.latency.map { "| \($0.run) " + benchLatencyRow($0.scenario, $0.stream) }
    lines.append("")
    return lines
}

private func lockSection(_ report: BenchMeasurementsReport) -> [String] {
    let entries = report.locks.filter { $0.run == benchLockStatsRunName }
    var lines = [
        "## Locks by thread role",
        "",
        "The `LOCK_STATS` Release build, every scenario's reported rep merged per lock and role: acquisitions summed,"
            + " the worst wait and hold kept.",
        ""
    ]
    lines += lockTableRows(mergedBenchLockRows(entries))
    lines.append("")
    return lines
}

private func lockTableRows(_ rows: [BenchLockRow]) -> [String] {
    let header = benchMarkdownHeader(
        ["lock", "role", "acquisitions", "contended", "avg wait us", "max wait us", "avg hold us", "max hold us"],
        textColumns: 2
    )
    return header + rows.map { row in
        let cells = [
            row.lock, row.role, "\(row.acquisitions)", "\(row.contended)",
            benchFixed(row.waitAvgUs), benchFixed(row.waitMaxUs), benchFixed(row.holdAvgUs), benchFixed(row.holdMaxUs)
        ]
        return "| " + cells.joined(separator: " | ") + " |"
    }
}

func loadBenchRuns(from directory: String) throws -> [BenchNamedRun] {
    let decoder = JSONDecoder()
    let files = try benchJsonFiles(in: directory)
    let runs = try files.map { file in
        try BenchNamedRun(decoder.decode(BenchRecord.self, from: Data(contentsOf: file)))
    }
    let names = runs.map(\.name)
    if let repeated = names.first(where: { name in names.filter { $0 == name }.count > 1 }) {
        throw BenchDuplicateRunError(name: repeated)
    }
    return runs
}

func loadPreviousBenchReport(from directory: String?) -> BenchMeasurementsReport? {
    guard let directory, let files = try? benchJsonFiles(in: directory) else { return nil }
    let reports = files.filter { $0.lastPathComponent.hasPrefix("measurements-") }
    guard let file = reports.first, let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(BenchMeasurementsReport.self, from: data)
}

private func benchJsonFiles(in directory: String) throws -> [URL] {
    let url = URL(fileURLWithPath: directory)
    let names = try FileManager.default.contentsOfDirectory(atPath: directory)
    return names.filter { $0.hasSuffix(".json") }.sorted().map { url.appendingPathComponent($0) }
}
