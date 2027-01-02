// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import Foundation

/// One iOS input-latency benchmark scenario: what runs beside the timed pad(s).
struct BenchScenario: Equatable, Sendable {
    let name: String
    let summary: String
    /// Pad A on its input queue at `--rate`.
    let padA: Bool
    /// A second pad on its own input queue at `--rate` (contended 2-pad).
    let padB: Bool
    /// The main actor refreshing the routing table every 100 ms and reading the tally every second.
    let mainRole: Bool
    /// Rumble and light-bar/RGB-LED commands from the loopback peer into the receive path.
    let feedback: Bool
    /// Concurrent heartbeat and cold `.utility` battery traffic on the same session.
    let coldTraffic: Bool
    /// Bound to a Moonlight ENet control session instead of a Satellite session.
    let moonlight: Bool

    /// The pads it publishes through input queues.
    var inputPads: Int {
        guard padA else { return 0 }
        return padB ? 2 : 1
    }
}

/// Rates for secondary streams beside the timed pad(s).
enum BenchRates {
    static let rumbleHz = 100
    /// One light-bar/RGB-LED command with every tenth rumble: ten a second.
    static let lightbarEvery = 10
    static let batteryHz = 50
    static let refreshNs: UInt64 = 100_000_000
    static let tallyNs: UInt64 = 1_000_000_000
}

/// Complete fleet scenario coverage for `dish-ios`:
/// - Satellite: S1 (1-pad idle), S5 (2-pad contended 1000 Hz + main role),
///   S6 (1-pad + 100 Hz rumble/lightbar crossfire),
///   S8 (1-pad + concurrent heartbeat & cold `.utility` battery traffic + main role).
/// - Moonlight: S7 (1-pad + 100 Hz rumble/RGB-LED), S9 (1-pad idle),
///   S10 (2-pad contended 1000 Hz + 100 Hz rumble/RGB-LED).
let iosBenchScenarios: [BenchScenario] = [
    BenchScenario(
        name: "S1",
        summary: "pad A idle on the Satellite input path at --rate",
        padA: true,
        padB: false,
        mainRole: false,
        feedback: false,
        coldTraffic: false,
        moonlight: false
    ),
    BenchScenario(
        name: "S5",
        summary: "pad A and pad B contended at --rate on one Satellite session with main-actor routing refreshes",
        padA: true,
        padB: true,
        mainRole: true,
        feedback: false,
        coldTraffic: false,
        moonlight: false
    ),
    BenchScenario(
        name: "S6",
        summary: "pad A at --rate on Satellite with 100 Hz rumble and 10 Hz light-bar feedback crossfire",
        padA: true,
        padB: false,
        mainRole: false,
        feedback: true,
        coldTraffic: false,
        moonlight: false
    ),
    BenchScenario(
        name: "S8",
        summary: "pad A at --rate on Satellite with active heartbeat, 50 Hz cold utility battery traffic, and main-actor refreshes",
        padA: true,
        padB: false,
        mainRole: true,
        feedback: false,
        coldTraffic: true,
        moonlight: false
    ),
    BenchScenario(
        name: "S7",
        summary: "pad A at --rate on Moonlight ENet control with 100 Hz host rumble and 10 Hz RGB-LED feedback",
        padA: true,
        padB: false,
        mainRole: false,
        feedback: true,
        coldTraffic: false,
        moonlight: true
    ),
    BenchScenario(
        name: "S9",
        summary: "pad A idle at --rate on Moonlight ENet control (no host feedback)",
        padA: true,
        padB: false,
        mainRole: false,
        feedback: false,
        coldTraffic: false,
        moonlight: true
    ),
    BenchScenario(
        name: "S10",
        summary: "pad A and pad B contended at --rate on Moonlight ENet control with 100 Hz rumble and 10 Hz RGB-LED feedback",
        padA: true,
        padB: true,
        mainRole: false,
        feedback: true,
        coldTraffic: false,
        moonlight: true
    )
]

/// Bench settings parsed from `DISH_BENCH_*` environment variables (passed via
/// `TEST_RUNNER_DISH_BENCH_*` on iOS Simulator).
struct BenchOptions: Equatable, Sendable {
    static let smokeRateHz = 500
    static let smokeSecs = 0.1
    static let warmUpSecs = 0.5

    var rateHz = 1000
    var secs = 3.0
    var reps = 3
    var warmUp = true
    var smoke = false
    var only: [String] = []
    var jsonPath: String?
    var csvPath: String?

    static func smokeDefaults() -> BenchOptions {
        BenchOptions(
            rateHz: smokeRateHz,
            secs: smokeSecs,
            reps: 1,
            warmUp: false,
            smoke: true,
            only: [],
            jsonPath: nil,
            csvPath: nil
        )
    }

    static func fromEnvironment(_ env: [String: String]) throws -> BenchOptions {
        var options = BenchOptions()
        if env["DISH_BENCH_SMOKE"] == "1" {
            options = smokeDefaults()
        }
        if let rawRate = env["DISH_BENCH_RATE"], !rawRate.isEmpty {
            options.rateHz = try parsePositiveInt(rawRate, name: "DISH_BENCH_RATE")
        }
        if let rawSecs = env["DISH_BENCH_SECS"], !rawSecs.isEmpty {
            options.secs = try parsePositiveDouble(rawSecs, name: "DISH_BENCH_SECS")
        }
        if let rawReps = env["DISH_BENCH_REPS"], !rawReps.isEmpty {
            options.reps = try parsePositiveInt(rawReps, name: "DISH_BENCH_REPS")
        }
        if let rawWarmup = env["DISH_BENCH_WARMUP"], !rawWarmup.isEmpty {
            options.warmUp = rawWarmup != "0"
        }
        if let rawOnly = env["DISH_BENCH_ONLY"], !rawOnly.isEmpty {
            options.only = try parseScenarioNames(rawOnly)
        }
        if let out = env["DISH_BENCH_OUT"], !out.isEmpty {
            options.jsonPath = out
        }
        if let csv = env["DISH_BENCH_CSV"], !csv.isEmpty {
            options.csvPath = csv
        }
        return options
    }

    var effectiveSecs: Double {
        smoke ? min(secs, Self.smokeSecs) : secs
    }

    var effectiveReps: Int {
        smoke ? 1 : reps
    }

    var effectiveWarmUp: Bool {
        smoke ? false : warmUp
    }

    /// The selected scenarios in canonical fleet order.
    var scenarios: [BenchScenario] {
        iosBenchScenarios.filter { only.isEmpty || only.contains($0.name) }
    }

    /// Room for every datagram the busiest scenario's longest pass sends, twice over.
    var arrivalCapacity: Int {
        let perSecond = Double(rateHz * 2 + BenchRates.batteryHz + BenchRates.rumbleHz)
        return Int((perSecond * max(effectiveSecs, Self.warmUpSecs) * 2).rounded(.up)) + 10000
    }
}

struct BenchConfigError: Error, Equatable, CustomStringConvertible {
    let message: String

    var description: String {
        message
    }
}

private func parsePositiveInt(_ text: String, name: String) throws -> Int {
    guard let value = Int(text), value > 0 else {
        throw BenchConfigError(message: "\(name) must be a positive integer, got \(text)")
    }
    return value
}

private func parsePositiveDouble(_ text: String, name: String) throws -> Double {
    guard let value = Double(text), value.isFinite, value > 0 else {
        throw BenchConfigError(message: "\(name) must be a positive number, got \(text)")
    }
    return value
}

private func parseScenarioNames(_ raw: String) throws -> [String] {
    let names = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let known = Set(iosBenchScenarios.map(\.name))
    guard !names.isEmpty, names.allSatisfy(known.contains) else {
        throw BenchConfigError(
            message: "DISH_BENCH_ONLY takes comma-separated names from \(iosBenchScenarios.map(\.name).joined(separator: ","))"
        )
    }
    return names
}

/// The host/simulator environment a run was measured on.
struct BenchMachineInfo: Codable, Equatable, Sendable {
    private static let bytesPerGigabyte = 1_073_741_824.0

    let model: String
    let cpu: String
    let cores: Int
    let memoryGB: Double
    let os: String

    static func current() -> BenchMachineInfo {
        let info = ProcessInfo.processInfo
        let gigabytes = Double(info.physicalMemory) / bytesPerGigabyte
        let cpu = benchSysctlString("machdep.cpu.brand_string")
        let resolvedCpu = cpu == "unknown" ? benchSysctlString("hw.machine") : cpu
        return BenchMachineInfo(
            model: benchSysctlString("hw.model"),
            cpu: resolvedCpu,
            cores: info.activeProcessorCount,
            memoryGB: (gigabytes * 10).rounded() / 10,
            os: info.operatingSystemVersionString
        )
    }
}

private func benchSysctlString(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
    var bytes = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "unknown" }
    return String(bytes: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8) ?? "unknown"
}
