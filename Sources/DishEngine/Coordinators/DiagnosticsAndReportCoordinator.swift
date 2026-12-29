// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// Environment seams passed into `DiagnosticsAndReportCoordinator` to keep
/// stored property counts narrow and constructor signatures concise.
struct DiagnosticsEnvironment {
    let pasteboard: any Pasteboard
    let mailer: any DiagnosticsMailer
    let diagnosticsFolder: URL
    let identity: DeviceIdentity
    let deviceBattery: any DeviceBattery
    let deviceConditions: any DeviceConditions
    let devicePort: DevicePort
    let phoneHaptics: Bool
    let now: @MainActor () -> Date
}

/// Layer-3 non-`@Observable` coordinator owning live diagnostics snapshots,
/// flight recorder diffs, hardware bench runs, support bundle preparation,
/// and controller database refresh controls.
@MainActor
package final class DiagnosticsAndReportCoordinator {
    let reportSource = StateSource<ReportPreparation>(initial: .idle)

    private let diagnostics: DiagnosticsSource
    private let diagnosticsLog: DiagnosticsLogStore
    private let recorder: DiagnosticsRecorder
    private let bench: BenchStore
    private let controllerDb: ControllerDbStore
    private let pads: ControllerStack
    private let network: NetworkStack
    private let localNetwork: any LocalNetworkAccess
    private let env: DiagnosticsEnvironment

    var readControllerFacts: (@MainActor () -> [ControllerFact])?

    init(
        diagnostics: DiagnosticsSource,
        diagnosticsLog: DiagnosticsLogStore,
        bench: BenchStore,
        controllerDb: ControllerDbStore,
        pads: ControllerStack,
        network: NetworkStack,
        localNetwork: any LocalNetworkAccess,
        environment: DiagnosticsEnvironment
    ) {
        self.diagnostics = diagnostics
        self.diagnosticsLog = diagnosticsLog
        recorder = DiagnosticsRecorder(store: diagnosticsLog)
        self.bench = bench
        self.controllerDb = controllerDb
        self.pads = pads
        self.network = network
        self.localNetwork = localNetwork
        env = environment
    }

    func wireDiagnostics() {
        diagnostics.useReader { [weak self] in self?.diagnosticsReading() ?? DiagnosticsReading() }
        followDiagnostics()
    }

    var diagnosticsFacts: DiagnosticsFacts {
        DiagnosticsFacts(snapshot: diagnostics.state, events: diagnosticsLog.state)
    }

    var controllerDbFacts: ControllerDbFacts {
        ControllerDbFacts(status: controllerDb.status, strings: controllerDb.index.strings)
    }

    var localNetworkStatus: LocalNetworkStatus {
        localNetwork.status
    }

    var hardwarePort: DevicePort {
        env.devicePort
    }

    var benchFacts: BenchFacts {
        BenchFacts(controllers: readControllerFacts?() ?? [], reach: benchReaches, bench: bench.state)
    }

    var reportFacts: ReportFacts {
        ReportFacts(
            controllers: readControllerFacts?() ?? [],
            localNetwork: localNetwork.status,
            controllerDb: controllerDbFacts,
            preparation: reportSource.state
        )
    }

    var benchReaches: [String: BenchReach] {
        let listed = pads.slots.map { ($0.id, benchReach($0)) }
            + [(onScreenSlotId, onScreenBenchReach(phoneHaptics: env.phoneHaptics))]
        return Dictionary(listed) { first, _ in first }
    }

    func copyToPasteboard(_ text: String) {
        env.pasteboard.copy(text)
    }

    func livePadRates(for slotId: String) -> PadRates? {
        diagnostics.state.pads.first { $0.controller.id == slotId }?.rates
    }

    func liveHostDiagnostics(for connectionId: String) -> HostDiagnostics? {
        diagnostics.state.hosts.first { $0.summary.id == connectionId }
    }

    func setControllerDbChecks(_ enabled: Bool) {
        controllerDb.setChecksEnabled(enabled)
    }

    func checkControllerDbNow() {
        controllerDb.checkNow()
    }

    func runBenchTest(_ test: BenchTest, slotId: String) {
        guard let reach = benchReaches[slotId], benchOffers(test, reach: reach) else { return }
        bench.start(test, slotId: slotId)
    }

    func answerBenchTest(slotId: String, worked: Bool) {
        bench.answer(slotId: slotId, worked: worked)
    }

    @discardableResult
    func previewReport(_ draft: ReportDraft) -> Task<Void, Never> {
        Task { _ = await preparedReport(draft) }
    }

    @discardableResult
    func continueReport(_ draft: ReportDraft, mail: ReportMail) -> Task<Void, Never> {
        Task {
            guard let prepared = await preparedReport(draft) else { return }
            composeReport(prepared, mail: mail)
        }
    }

    private func followDiagnostics() {
        withObservationTracking {
            recorder.observeLinks(network.hub.connectionsWithoutLatency)
            recorder.observeSlots(padSnapshots)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followDiagnostics() }
        }
    }

    private var padSnapshots: [PadSnapshot] {
        let physical = pads.slots.map { slot in
            let boundId = network.hub.bindings[slot.id]
            let bound = boundId.flatMap { network.hub.summary($0) }
            let name = pads.names.name(for: slot.id) ?? slot.name
            return PadSnapshot(id: slot.id, name: .named(name), boundId: boundId ?? "", boundLabel: bound?.recordName ?? boundId ?? "")
        }
        let onScreenBoundId = network.hub.bindings[onScreenSlotId]
        let onScreenBound = onScreenBoundId.flatMap { network.hub.summary($0) }
        let onScreenSnap = PadSnapshot(
            id: onScreenSlotId,
            name: .onScreenGamepad,
            boundId: onScreenBoundId ?? "",
            boundLabel: onScreenBound?.recordName ?? onScreenBoundId ?? ""
        )
        return physical + [onScreenSnap]
    }

    private func diagnosticsReading() -> DiagnosticsReading {
        let tally = pads.source.processor.tallySnapshot()
        let readings = (readControllerFacts?() ?? []).map { controller in
            PadReading(
                controller: controller,
                reports: tally.reports[controller.id] ?? 0,
                motion: tally.motion[controller.id] ?? 0,
                touch: tally.touch[controller.id] ?? 0,
                wire: wireFacts(slotId: controller.id)
            )
        }
        return DiagnosticsReading(hosts: network.hub.connections.map(hostDiagnostics), pads: readings)
    }

    private func hostDiagnostics(_ row: ConnectionSummary) -> HostDiagnostics {
        guard row.kind != .moonlight else {
            return HostDiagnostics(summary: row, facts: .resting(id: row.id), counters: .none, moonlight: moonlightDiagnostics(row))
        }
        guard let conn = network.wifi.get(row.id) else {
            return HostDiagnostics(summary: row, facts: .resting(id: row.id), counters: .none)
        }
        return HostDiagnostics(summary: row, facts: hostSessionFacts(of: conn), counters: sessionCounters(of: conn))
    }

    private func moonlightDiagnostics(_ row: ConnectionSummary) -> MoonlightHostDiagnostics {
        let info = network.moonlight.hostFacts[row.id]
        guard let connection = network.moonlight.get(row.id) else { return .resting(info: info) }
        return .read(connection, info: info)
    }

    private func wireFacts(slotId: String) -> SlotWireFacts? {
        guard let connectionId = network.hub.bindings[slotId], let conn = network.wifi.get(connectionId) else { return nil }
        return slotWireFacts(of: conn, slotId: slotId)
    }

    private func preparedReport(_ draft: ReportDraft) async -> PreparedReport? {
        if case let .ready(made, prepared) = reportSource.state, made == draft {
            return prepared
        }
        reportSource.setState(.preparing(draft))
        let prepared = await prepareReport(draft)
        reportSource.setState(prepared.map { .ready(draft, $0) } ?? .failed(draft))
        return prepared
    }

    private func composeReport(_ prepared: PreparedReport, mail: ReportMail) {
        let subject = supportMailSubject(
            category: mail.category,
            app: DiagnosticsApp.mailName,
            version: env.identity.appVersion,
            model: env.identity.model
        )
        env.mailer.compose(DiagnosticsMail(
            recipient: DiagnosticsMailAddress.support,
            subject: subject,
            body: mail.body,
            attachment: prepared.file
        ))
    }

    private func prepareReport(_ draft: ReportDraft) async -> PreparedReport? {
        diagnostics.refresh()
        let hosts = diagnostics.state.hosts
        let replies = await snapshotReplies(hosts.filter(isAsked).map(\.id))
        let controllers = readControllerFacts?() ?? []
        let createdAtMs = Int64(env.now().timeIntervalSince1970 * 1000)
        let paths = await padPathReadings(controllers: controllers)
        let facts = DiagnosticsBundleFacts(
            createdAtMs: createdAtMs,
            identity: env.identity,
            controllerDb: controllerDb.status,
            controllers: controllers,
            hosts: hosts,
            events: diagnosticsLog.state,
            report: bundleReport(draft, controllers: controllers),
            conditions: deviceConditionsReading,
            paths: paths,
            hostReadings: keyed(hosts.map { ($0.id, hostReading($0, reply: replies[$0.id], controllers: controllers)) }),
            outcomes: bench.state.answers
        )
        return writeReport(facts)
    }

    private func isAsked(_ host: HostDiagnostics) -> Bool {
        host.summary.kind != .moonlight && asksForConnectionDiagnostics(network.wifi.capabilitiesFacts(host.id))
    }

    private func snapshotReplies(_ ids: [String]) async -> [String: SnapshotReply] {
        let wifi = network.wifi
        return await withTaskGroup(of: HostAnswer.self) { group in
            for id in ids {
                group.addTask { await askForSnapshot(id, of: wifi) }
            }
            var replies: [String: SnapshotReply] = [:]
            while let answer = await group.next() {
                replies[answer.id] = answer.reply
            }
            return replies
        }
    }

    private func bundleReport(_ draft: ReportDraft, controllers: [ControllerFact]) -> BundleReport {
        let picked = controllers.first { $0.id == draft.controllerId }
        let named = picked.map { $0.record?.id ?? ($0.name.isEmpty ? $0.id : $0.name) }
        return BundleReport(category: draft.category, text: draft.text, controller: named)
    }
}

private extension DiagnosticsAndReportCoordinator {
    var deviceConditionsReading: BundleConditions {
        BundleConditions(
            battery: bundleBattery(env.deviceBattery.reading),
            thermal: env.deviceConditions.thermal,
            powerSave: env.deviceConditions.lowPowerMode
        )
    }

    func padPathReadings(controllers: [ControllerFact]) async -> [String: PadPathReading] {
        let rates = keyed(diagnostics.state.pads.map { ($0.id, $0.rates.reportHz) })
        let writes = await pads.steam.links.rumbleWrites()
        return keyed(controllers.map { ($0.id, padPathReading($0.id, rateHz: rates[$0.id], write: writes[$0.id])) })
    }

    func padPathReading(_ slotId: String, rateHz: Int?, write: BundleWrite?) -> PadPathReading {
        let latest = pads.source.processor.latestInput(slotId)
        return PadPathReading(
            frames: latest?.reports ?? 0,
            rateHz: rateHz,
            last: latest?.filtered,
            output: pads.source.feedback.output(for: slotId) ?? .none,
            rumbleWrite: write
        )
    }

    func hostReading(_ host: HostDiagnostics, reply: SnapshotReply?, controllers: [ControllerFact]) -> HostReading {
        let records = keyed(controllers.compactMap { fact in fact.record.map { (fact.id, $0.id) } })
        guard host.summary.kind != .moonlight else {
            let moonlight = host.moonlight
            return HostReading(
                session: moonlight.flatMap { moonlightSessionBundle($0, records: records) },
                snapshot: moonlightSnapshot(moonlight?.info)
            )
        }
        let cached = network.wifi.capabilitiesFacts(host.id)
        return HostReading(
            version: cached.flatMap { $0.serverVersion.isEmpty ? nil : $0.serverVersion },
            session: network.wifi.get(host.id).flatMap { satelliteSessionBundle(of: $0, records: records, slugs: catalogSlugs(host.id)) },
            snapshot: satelliteSnapshot(reply.map(snapshotOutcome), cached: cached)
        )
    }

    func catalogSlugs(_ id: String) -> [Int: String] {
        let types = network.wifi.catalogs[id]?.controllerTypes ?? []
        return Dictionary(types.map { ($0.id, $0.slug) }) { first, _ in first }
    }

    func writeReport(_ facts: DiagnosticsBundleFacts) -> PreparedReport? {
        let name = diagnosticsFileName(app: DiagnosticsApp.name, atMs: facts.createdAtMs, timeZone: .current)
        let file = env.diagnosticsFolder.appendingPathComponent(name)
        let data = encodeDiagnosticsBundle(diagnosticsBundle(facts))
        guard let text = String(bytes: data, encoding: .utf8) else { return nil }
        do {
            try FileManager.default.createDirectory(at: env.diagnosticsFolder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return PreparedReport(file: file, text: text)
        } catch {
            return nil
        }
    }
}

private struct HostAnswer {
    let id: String
    let reply: SnapshotReply?
}

@MainActor
private func askForSnapshot(_ id: String, of wifi: WifiConnectionManager) async -> HostAnswer {
    let reply = await wifi.connectionDiagnostics(id)
    return HostAnswer(id: id, reply: reply)
}

private func keyed<Value>(_ pairs: [(String, Value)]) -> [String: Value] {
    Dictionary(pairs) { first, _ in first }
}
